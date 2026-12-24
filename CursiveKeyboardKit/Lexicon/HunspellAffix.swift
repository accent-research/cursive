import Foundation

/// Pure-Swift parser and bounded expander for Hunspell `.aff` (`PFX`/`SFX`) rules (`docs/roadmap.md` §5.3.2).
/// Supports `FLAG` modes (single-character ASCII/UTF-8, `long`, `num`), `AF` flag aliases,
/// `FORBIDDENWORD`, `ONLYINCOMPOUND`, `NEEDAFFIX`, bracket/wildcard conditions, cross-product
/// `PFX × SFX` expansion, and at most one continuation-flag hop to guarantee termination.
public nonisolated struct HunspellAffix: Sendable {
    public enum FlagMode: Sendable, Equatable {
        case singleChar
        case long
        case numeric
    }

    enum ConditionToken: Sendable, Equatable {
        case wildcard
        case literal(Character)
        case anyOf(Set<Character>)
        case noneOf(Set<Character>)

        func matches(_ char: Character) -> Bool {
            switch self {
            case .wildcard: true
            case let .literal(expected): char == expected
            case let .anyOf(set): set.contains(char)
            case let .noneOf(set): !set.contains(char)
            }
        }
    }

    struct Rule: Sendable {
        let strip: [Character]
        let add: String
        let continuationFlags: [String]
        let condition: [ConditionToken]
        let isPrefix: Bool

        func matches(stem: [Character]) -> Bool {
            guard stem.count >= strip.count, stem.count >= condition.count else { return false }
            if isPrefix {
                for index in strip.indices where stem[index] != strip[index] {
                    return false
                }
                for index in condition.indices where !condition[index].matches(stem[index]) {
                    return false
                }
            } else {
                let stripStart = stem.count - strip.count
                for index in strip.indices where stem[stripStart + index] != strip[index] {
                    return false
                }
                let condStart = stem.count - condition.count
                for index in condition.indices where !condition[index].matches(stem[condStart + index]) {
                    return false
                }
            }
            return true
        }

        func apply(to stem: [Character]) -> String {
            isPrefix
                ? add + String(stem.dropFirst(strip.count))
                : String(stem.dropLast(strip.count)) + add
        }
    }

    struct RuleGroup: Sendable {
        let crossProduct: Bool
        var rules: [Rule] = []
    }

    public let flagMode: FlagMode
    let afAliases: [String]
    let forbiddenFlag: String?
    let onlyInCompoundFlag: String?
    let needAffixFlag: String?
    let prefixes: [String: RuleGroup]
    let suffixes: [String: RuleGroup]

    public init(data: Data) {
        self.init(text: WordListFile.text(from: data))
    }

    public init(text: String) {
        var parser = Parser()
        parser.parse(text)
        flagMode = parser.flagMode
        afAliases = parser.afAliases
        forbiddenFlag = parser.forbiddenFlag
        onlyInCompoundFlag = parser.onlyInCompoundFlag
        needAffixFlag = parser.needAffixFlag
        prefixes = parser.prefixes
        suffixes = parser.suffixes
    }

    /// Parses a raw `/FLAGS` substring using `AF` aliases and the active `FLAG` mode.
    public func parseFlags(_ raw: Substring) -> [String] {
        let trimmed = raw.prefix { !$0.isWhitespace }
        guard !trimmed.isEmpty else { return [] }
        let resolved: Substring
        if !afAliases.isEmpty, let alias = Int(trimmed), alias >= 1, alias <= afAliases.count {
            resolved = Substring(afAliases[alias - 1])
        } else {
            resolved = trimmed
        }
        return Self.splitFlags(resolved, mode: flagMode)
    }

    /// Expands `stem` using `rawFlags`, returning unique derived forms capped at `maxOut`.
    public func expand(stem: String, rawFlags: Substring?, maxOut: Int) -> [String] {
        guard maxOut > 0 else { return [] }
        let flags = rawFlags.map(parseFlags) ?? []
        if isSuppressed(flags) { return [] }
        var seen = Set<String>()
        var output: [String] = []
        func emit(_ word: String) -> Bool {
            guard output.count < maxOut else { return false }
            if !word.isEmpty, seen.insert(word).inserted {
                output.append(word)
            }
            return output.count < maxOut
        }
        if !needsAffix(flags) {
            if !emit(stem) { return output }
        }
        let stemChars = Array(stem)
        let prefixed = applyPrefixes(flags: flags, to: stemChars, emit: emit)
        if output.count >= maxOut { return output }
        applySuffixes(flags: flags, to: stemChars, allowCross: false, emit: emit)
        if output.count >= maxOut { return output }
        for item in prefixed where item.crossProduct {
            applySuffixes(flags: flags, to: Array(item.word), allowCross: true, emit: emit)
            if output.count >= maxOut { break }
        }
        return output
    }

    private func isSuppressed(_ flags: [String]) -> Bool {
        if let forbiddenFlag, flags.contains(forbiddenFlag) { return true }
        if let onlyInCompoundFlag, flags.contains(onlyInCompoundFlag) { return true }
        return false
    }

    private func needsAffix(_ flags: [String]) -> Bool {
        guard let needAffixFlag else { return false }
        return flags.contains(needAffixFlag)
    }

    private struct PrefixedForm {
        let word: String
        let crossProduct: Bool
    }

    private func applyPrefixes(
        flags: [String], to stem: [Character], emit: (String) -> Bool
    ) -> [PrefixedForm] {
        var collected: [PrefixedForm] = []
        for flag in flags {
            guard let group = prefixes[flag] else { continue }
            for rule in group.rules where rule.matches(stem: stem) {
                let derived = rule.apply(to: stem)
                let cont = rule.continuationFlags
                if isSuppressed(cont) { continue }
                if !needsAffix(cont) {
                    if !emit(derived) { return collected }
                    collected.append(PrefixedForm(word: derived, crossProduct: group.crossProduct))
                }
                if !cont.isEmpty {
                    let derivedChars = Array(derived)
                    applyOneHop(flags: cont, to: derivedChars, emit: emit)
                }
            }
        }
        return collected
    }

    private func applySuffixes(
        flags: [String], to stem: [Character], allowCross: Bool, emit: (String) -> Bool
    ) {
        for flag in flags {
            guard let group = suffixes[flag] else { continue }
            if allowCross && !group.crossProduct { continue }
            for rule in group.rules where rule.matches(stem: stem) {
                let derived = rule.apply(to: stem)
                let cont = rule.continuationFlags
                if isSuppressed(cont) { continue }
                if !needsAffix(cont), !emit(derived) { return }
                if !cont.isEmpty {
                    applyOneHop(flags: cont, to: Array(derived), emit: emit)
                }
            }
        }
    }

    /// Single continuation hop (prevents unbounded recursion on cyclic `.aff` flag graphs).
    private func applyOneHop(flags: [String], to stem: [Character], emit: (String) -> Bool) {
        for flag in flags {
            if let group = prefixes[flag] {
                for rule in group.rules where rule.matches(stem: stem) {
                    if isSuppressed(rule.continuationFlags) || needsAffix(rule.continuationFlags) { continue }
                    if !emit(rule.apply(to: stem)) { return }
                }
            }
            if let group = suffixes[flag] {
                for rule in group.rules where rule.matches(stem: stem) {
                    if isSuppressed(rule.continuationFlags) || needsAffix(rule.continuationFlags) { continue }
                    if !emit(rule.apply(to: stem)) { return }
                }
            }
        }
    }

    static func splitFlags(_ raw: Substring, mode: FlagMode) -> [String] {
        switch mode {
        case .singleChar:
            return raw.map(String.init)
        case .long:
            let chars = Array(raw)
            var result: [String] = []
            var idx = 0
            while idx + 1 < chars.count {
                result.append(String([chars[idx], chars[idx + 1]]))
                idx += 2
            }
            return result
        case .numeric:
            return raw.split(separator: ",").map(String.init)
        }
    }

    static func compileCondition(_ raw: Substring) -> [ConditionToken] {
        if raw.isEmpty || raw == "." { return [] }
        let chars = Array(raw)
        var tokens: [ConditionToken] = []
        var idx = 0
        while idx < chars.count {
            let char = chars[idx]
            if char == "." {
                tokens.append(.wildcard)
                idx += 1
            } else if char == "[" {
                idx += 1
                let negated = idx < chars.count && chars[idx] == "^"
                if negated { idx += 1 }
                var set = Set<Character>()
                while idx < chars.count, chars[idx] != "]" {
                    set.insert(chars[idx])
                    idx += 1
                }
                if idx < chars.count { idx += 1 }
                tokens.append(negated ? .noneOf(set) : .anyOf(set))
            } else {
                tokens.append(.literal(char))
                idx += 1
            }
        }
        return tokens
    }
}

nonisolated extension HunspellAffix {
    private struct Parser {
        var flagMode: FlagMode = .singleChar
        var afAliases: [String] = []
        var forbiddenFlag: String?
        var onlyInCompoundFlag: String?
        var needAffixFlag: String?
        var prefixes: [String: RuleGroup] = [:]
        var suffixes: [String: RuleGroup] = [:]
        private var headerCross: [String: Bool] = [:]

        mutating func parse(_ text: String) {
            var lines = text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
            if let first = lines.first, first.hasPrefix("\u{FEFF}") {
                lines[0] = first.dropFirst()
            }
            for rawLine in lines {
                let body = rawLine.prefix { $0 != "#" }
                let parts = body.split(whereSeparator: \.isWhitespace)
                guard parts.count >= 2 else { continue }
                handleDirective(parts)
            }
        }

        private mutating func handleDirective(_ parts: [Substring]) {
            switch parts[0] {
            case "FLAG":
                flagMode = parts[1] == "long" ? .long : parts[1] == "num" ? .numeric : .singleChar
            case "AF":
                if afAliases.isEmpty, Int(parts[1]) != nil { return }
                afAliases.append(String(parts[1]))
            case "FORBIDDENWORD":
                forbiddenFlag = String(parts[1])
            case "ONLYINCOMPOUND":
                onlyInCompoundFlag = String(parts[1])
            case "NEEDAFFIX":
                needAffixFlag = String(parts[1])
            case "PFX":
                parseAffixLine(parts, isPrefix: true)
            case "SFX":
                parseAffixLine(parts, isPrefix: false)
            default:
                break
            }
        }

        private mutating func parseAffixLine(_ parts: [Substring], isPrefix: Bool) {
            guard parts.count >= 4 else { return }
            let flag = String(parts[1])
            let key = (isPrefix ? "P:" : "S:") + flag
            if parts.count == 4, parts[2] == "Y" || parts[2] == "N", Int(parts[3]) != nil {
                let cross = parts[2] == "Y"
                headerCross[key] = cross
                if isPrefix {
                    prefixes[flag] = prefixes[flag] ?? RuleGroup(crossProduct: cross)
                } else {
                    suffixes[flag] = suffixes[flag] ?? RuleGroup(crossProduct: cross)
                }
                return
            }
            guard parts.count >= 5 else { return }
            let strip = parts[2] == "0" ? [] : Array(parts[2])
            let addParts = parts[3].split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            let add = addParts[0] == "0" ? "" : String(addParts[0])
            let cont: [String] = addParts.count > 1
                ? resolveContinuation(addParts[1])
                : []
            let condition = HunspellAffix.compileCondition(parts[4])
            let rule = Rule(strip: strip, add: add, continuationFlags: cont, condition: condition, isPrefix: isPrefix)
            let cross = headerCross[key] ?? false
            if isPrefix {
                var group = prefixes[flag] ?? RuleGroup(crossProduct: cross)
                group.rules.append(rule)
                prefixes[flag] = group
            } else {
                var group = suffixes[flag] ?? RuleGroup(crossProduct: cross)
                group.rules.append(rule)
                suffixes[flag] = group
            }
        }

        private func resolveContinuation(_ raw: Substring) -> [String] {
            if !afAliases.isEmpty, let alias = Int(raw), alias >= 1, alias <= afAliases.count {
                return HunspellAffix.splitFlags(Substring(afAliases[alias - 1]), mode: flagMode)
            }
            return HunspellAffix.splitFlags(raw, mode: flagMode)
        }
    }
}
