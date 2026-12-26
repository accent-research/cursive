import Foundation

/// Compiles a 2-column weighted word list (`spelling\tcount`) into Cursive's binary `.lexicon`
/// trie using the app's own `LexiconFormat` and `LexiconBuilder`.
///
/// Usage: build-simple-lexicon IN_TSV OUT_LEXICON [MAX_WORDS] [--script <name>]
@main
struct BuildSimpleLexicon {
    private static let scriptsByName: [String: ScriptAlphabet] = [
        "latin": .latin,
        "cyrillic": .cyrillic,
        "greek": .greek,
        "armenian": .armenian,
        "georgian": .georgian,
        "hebrew": .hebrew,
        "arabic": .arabic,
        "hangul": .hangul,
        "thai": .thai,
    ]

    private struct Options {
        var inputPath: String
        var outputPath: String
        var maxWords: Int?
        var script: ScriptAlphabet
    }

    private static func parseOptions(_ args: [String]) -> Options {
        var positional: [String] = []
        var script: ScriptAlphabet = .latin
        var index = 1
        while index < args.count {
            if args[index] == "--script" {
                guard index + 1 < args.count, let parsed = scriptsByName[args[index + 1]] else {
                    let msg = "error: invalid --script value (expected one of: "
                        + "\(scriptsByName.keys.sorted().joined(separator: ", ")))\n"
                    FileHandle.standardError.write(Data(msg.utf8))
                    exit(2)
                }
                script = parsed
                index += 2
            } else {
                positional.append(args[index])
                index += 1
            }
        }
        guard positional.count == 2 || positional.count == 3 else {
            let usage = "usage: build-simple-lexicon IN_TSV OUT_LEXICON [MAX_WORDS] [--script <name>]\n"
            FileHandle.standardError.write(Data(usage.utf8))
            exit(2)
        }
        return Options(
            inputPath: positional[0],
            outputPath: positional[1],
            maxWords: positional.count == 3 ? Int(positional[2]) : nil,
            script: script
        )
    }

    static func main() throws {
        let opts = parseOptions(CommandLine.arguments)
        let text = try String(contentsOfFile: opts.inputPath, encoding: .utf8)
        var words: [LexiconBuilder.Word] = []
        var skipped = 0
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            let explicitKey: String?
            let spelling: String
            let count: Double
            if fields.count >= 3, let parsedCount = Double(fields[2]), parsedCount > 0 {
                explicitKey = String(fields[0])
                spelling = String(fields[1])
                count = parsedCount
            } else if fields.count == 2, let parsedCount = Double(fields[1]), parsedCount > 0 {
                explicitKey = nil
                spelling = String(fields[0])
                count = parsedCount
            } else {
                continue
            }
            guard LexiconFormat.key(for: explicitKey ?? spelling, script: opts.script) != nil else {
                skipped += 1
                continue
            }
            words.append(LexiconBuilder.Word(spelling: spelling, count: count, explicitKey: explicitKey))
        }
        if let maxWords = opts.maxWords, words.count > maxWords {
            words.sort { lhs, rhs in
                lhs.count != rhs.count ? lhs.count > rhs.count : lhs.spelling < rhs.spelling
            }
            words = Array(words.prefix(maxWords))
        }
        let data = try LexiconBuilder.build(words, script: opts.script)
        try data.write(to: URL(fileURLWithPath: opts.outputPath), options: .atomic)
        guard let lexicon = Lexicon(data: data) else {
            FileHandle.standardError.write(Data("error: built lexicon doesn't load\n".utf8))
            exit(1)
        }
        print("  \(words.count) words (\(skipped) unswipeable skipped), \(lexicon.nodeCount) nodes, "
            + "\(data.count / 1024) KB [script=\(opts.script)]")
    }
}
