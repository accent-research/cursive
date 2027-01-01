import CursiveKeyboardKit
import UIKit

/// Japanese Romaji (QWERTY) and 12-key Kana flick/multi-tap/`゛゜小` composition lifecycle.
extension KeyboardViewController {
    private static let japaneseCommitPunctuation: Set<String> = [
        "。", "、", "？", "！", "，", "；", "：", ".", ",", "?", "!", ";", ":",
    ]
    private static let kanaMultiTapWindow: TimeInterval = 0.8

    var isComposingJapanese: Bool {
        activeLanguage.usesJapaneseComposition && !japaneseDisplayBuffer.isEmpty
    }

    func handleJapaneseAction(_ action: KeyAction, in view: KeyboardView) -> Bool {
        guard activeLanguage.usesJapaneseComposition, !isSensitiveField else {
            return false
        }
        switch action {
        case let .character(char):
            return handleJapaneseCharacter(char, in: view)
        case .backspace:
            return handleJapaneseBackspace()
        case .space:
            guard isComposingJapanese else { return false }
            commitTopJapaneseCandidate(fallbackToRaw: true)
            return true
        case .returnKey:
            guard isComposingJapanese else { return false }
            clearJapaneseComposition()
            updatePredictions()
            return true
        default:
            if isComposingJapanese, !action.keepsTextUnchanged {
                commitTopJapaneseCandidate(fallbackToRaw: true)
            }
            return false
        }
    }

    func selectJapaneseCandidate(_ text: String) -> Bool {
        guard isComposingJapanese, let candidate = japaneseCandidates.first(where: { $0.text == text }) else {
            return false
        }
        commitJapaneseCandidate(candidate)
        return true
    }

    func commitJapaneseBeforeSwipe() {
        guard isComposingJapanese else { return }
        commitTopJapaneseCandidate(fallbackToRaw: true)
    }

    func clearJapaneseComposition() {
        japaneseRomajiRaw = ""
        japaneseDisplayBuffer = ""
        japaneseCandidates = []
        lastKanaTapBase = nil
        lastKanaTapTime = 0
    }

    private func handleJapaneseCharacter(_ char: String, in view: KeyboardView) -> Bool {
        if Self.japaneseCommitPunctuation.contains(char) {
            if isComposingJapanese {
                commitTopJapaneseCandidate(fallbackToRaw: true)
            }
            return false
        }
        if view.letterLayout == .japaneseKana {
            return handleKanaCharacter(char, in: view)
        }
        if isComposingJapanese, char == "-" || char == "'" {
            appendRomajiCharacter(char)
            return true
        }
        guard view.currentLayer == .letters, view.shiftState == .off,
              char.count == 1, let scalar = char.unicodeScalars.first,
              scalar.value >= 97, scalar.value <= 122
        else {
            if isComposingJapanese {
                commitTopJapaneseCandidate(fallbackToRaw: true)
            }
            return false
        }
        appendRomajiCharacter(char)
        return true
    }

    private func handleKanaCharacter(_ char: String, in view: KeyboardView) -> Bool {
        guard view.currentLayer == .letters else {
            if isComposingJapanese { commitTopJapaneseCandidate(fallbackToRaw: true) }
            return false
        }
        if char == "゛" {
            return applyDakutenToggle()
        }
        let now = ProcessInfo.processInfo.systemUptime
        let wasFlick = view.lastActionWasKanaFlick
        if !wasFlick, isComposingJapanese, lastKanaTapBase == char,
           now - lastKanaTapTime <= Self.kanaMultiTapWindow,
           let last = japaneseDisplayBuffer.last,
           let cycled = JapaneseKanaFlick.cycleTap(current: last, baseKey: char)
        {
            textDocumentProxy.deleteBackward()
            japaneseDisplayBuffer.removeLast()
            japaneseDisplayBuffer.append(cycled)
            textDocumentProxy.insertText(String(cycled))
            lastKanaTapTime = now
            refreshJapaneseCandidates()
            return true
        }
        clearSuggestions()
        japaneseRomajiRaw = ""
        japaneseDisplayBuffer.append(char)
        textDocumentProxy.insertText(char)
        lastKanaTapBase = wasFlick ? nil : char
        lastKanaTapTime = now
        refreshJapaneseCandidates()
        return true
    }

    private func applyDakutenToggle() -> Bool {
        if isComposingJapanese, let last = japaneseDisplayBuffer.last,
           let toggled = JapaneseKanaFlick.toggleDakutenSmall(last)
        {
            textDocumentProxy.deleteBackward()
            japaneseDisplayBuffer.removeLast()
            japaneseDisplayBuffer.append(toggled)
            textDocumentProxy.insertText(String(toggled))
            lastKanaTapBase = nil
            refreshJapaneseCandidates()
            return true
        }
        if !isComposingJapanese, let before = textDocumentProxy.documentContextBeforeInput,
           let last = before.last, let toggled = JapaneseKanaFlick.toggleDakutenSmall(last)
        {
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(String(toggled))
            return true
        }
        return true
    }

    private func appendRomajiCharacter(_ char: String) {
        clearSuggestions()
        japaneseRomajiRaw.append(char)
        let conversion = JapaneseRomajiConverter.convertRomaji(japaneseRomajiRaw)
        replaceJapanesePreedit(with: conversion.display)
        refreshJapaneseCandidates(conversion: conversion)
    }

    private func handleJapaneseBackspace() -> Bool {
        guard isComposingJapanese else { return false }
        lastKanaTapBase = nil
        if !japaneseRomajiRaw.isEmpty {
            japaneseRomajiRaw.removeLast()
            let conversion = JapaneseRomajiConverter.convertRomaji(japaneseRomajiRaw)
            replaceJapanesePreedit(with: conversion.display)
            if conversion.display.isEmpty {
                clearJapaneseComposition()
                updatePredictions()
            } else {
                refreshJapaneseCandidates(conversion: conversion)
            }
            return true
        }
        textDocumentProxy.deleteBackward()
        japaneseDisplayBuffer.removeLast()
        if japaneseDisplayBuffer.isEmpty {
            clearJapaneseComposition()
            updatePredictions()
        } else {
            refreshJapaneseCandidates()
        }
        return true
    }

    private func replaceJapanesePreedit(with newDisplay: String) {
        let old = japaneseDisplayBuffer
        let shared = zip(old, newDisplay).prefix { $0 == $1 }.count
        for _ in 0 ..< (old.count - shared) {
            textDocumentProxy.deleteBackward()
        }
        let suffix = newDisplay.dropFirst(shared)
        if !suffix.isEmpty {
            textDocumentProxy.insertText(String(suffix))
        }
        japaneseDisplayBuffer = newDisplay
    }

    private func refreshJapaneseCandidates(conversion: JapaneseRomajiConverter.Conversion? = nil) {
        guard !japaneseDisplayBuffer.isEmpty else {
            clearJapaneseComposition()
            updatePredictions()
            return
        }
        let hiragana: String
        let pendingLatin: String
        if let conversion {
            hiragana = conversion.hiragana
            pendingLatin = conversion.pendingLatin
        } else {
            let split = japaneseDisplayBuffer.prefix { !$0.isASCII }
            hiragana = String(split)
            pendingLatin = String(japaneseDisplayBuffer.dropFirst(split.count))
        }
        let lexicons = decoderEngine?.lexiconsForTyping ?? []
        let before = String((textDocumentProxy.documentContextBeforeInput ?? "")
            .dropLast(japaneseDisplayBuffer.count))
        let context = SwipeContext.words(before: before)
        let candidates = JapaneseComposer.candidates(
            forHiragana: hiragana,
            pendingLatin: pendingLatin,
            lexicons: lexicons,
            contextModel: decoderEngine?.contextModel,
            connectionMatrix: decoderEngine?.japaneseConnectionMatrix,
            before: context,
            deprioritized: offensiveWordsToSuggestLess
        )
        japaneseCandidates = candidates
        typingSession.bar.clearOverlay()
        suggestionBar.showComposition(candidates.map(\.text))
    }

    private func commitTopJapaneseCandidate(fallbackToRaw: Bool) {
        if let first = japaneseCandidates.first {
            commitJapaneseCandidate(first)
        } else if fallbackToRaw {
            clearJapaneseComposition()
            updatePredictions()
        }
    }

    private func commitJapaneseCandidate(_ candidate: JapaneseComposer.Candidate) {
        let buffer = japaneseDisplayBuffer
        let consumed = min(max(candidate.consumedLength, 0), buffer.count)
        let remainder = String(buffer.dropFirst(consumed))
        let proxy = textDocumentProxy
        for _ in 0 ..< buffer.count {
            proxy.deleteBackward()
        }
        proxy.insertText(candidate.text + remainder)
        if learnsInThisField, candidate.text != buffer, !candidate.text.isEmpty {
            learnedWords.record(candidate.text, weight: 1)
            recordSessionWord(candidate.text, weight: 1)
            recordsSinceSave += 1
        }
        if remainder.isEmpty {
            clearJapaneseComposition()
            updatePredictions()
        } else {
            japaneseRomajiRaw = ""
            japaneseDisplayBuffer = remainder
            lastKanaTapBase = nil
            refreshJapaneseCandidates()
        }
        noteOwnEdit()
    }
}
