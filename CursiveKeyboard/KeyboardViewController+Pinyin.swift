import CursiveKeyboardKit
import UIKit

/// Simplified Chinese Pinyin composition lifecycle inside `KeyboardViewController`.
///
/// Tap-typed lowercase Latin letters accumulate in `pinyinBuffer` (mirrored directly in the
/// host text field so every app shows live pre-edit text with zero overlay APIs). Space commits
/// the top Hanzi candidate (no trailing space), Return commits raw Latin, Backspace edits the
/// pre-edit buffer, and Chinese/attaching punctuation commits the top candidate then inserts
/// the punctuation immediately.
extension KeyboardViewController {
    private static let pinyinCommitPunctuation: Set<String> = [
        "，", "。", "？", "！", "、", "；", "：", ".", ",", "?", "!", ";", ":",
    ]

    var isComposingPinyin: Bool {
        activeLanguage.usesPinyinComposition && !pinyinBuffer.isEmpty
    }

    var isComposingPreedit: Bool {
        isComposingPinyin || isComposingJapanese || isComposingHindi
    }

    func commitActiveCompositionBeforeOverlay() {
        commitPinyinBeforeSwipe()
        commitJapaneseBeforeSwipe()
        commitHindiBeforeOverlay()
        isComposingHangul = false
    }

    func handleSpecialModeAction(_ action: KeyAction, in view: KeyboardView) -> Bool {
        if isPanelSearching {
            typeIntoPanelSearch(action, in: view)
            return true
        }
        if isEmojiSearching {
            typeIntoEmojiSearch(action, in: view)
            return true
        }
        if handlePinyinAction(action, in: view) {
            noteOwnEdit()
            return true
        }
        if handleJapaneseAction(action, in: view) {
            noteOwnEdit()
            return true
        }
        if handleHindiAction(action, in: view) {
            noteOwnEdit()
            return true
        }
        return false
    }

    func handlePinyinAction(_ action: KeyAction, in view: KeyboardView) -> Bool {
        guard activeLanguage.usesPinyinComposition, !isSensitiveField else {
            return false
        }
        switch action {
        case let .character(char):
            return handlePinyinCharacter(char, in: view)
        case .backspace:
            guard isComposingPinyin else { return false }
            textDocumentProxy.deleteBackward()
            pinyinBuffer.removeLast()
            if pinyinBuffer.isEmpty {
                clearPinyinComposition()
                updatePredictions()
            } else {
                refreshPinyinCandidates()
            }
            return true
        case .space:
            guard isComposingPinyin else { return false }
            commitTopPinyinCandidate(fallbackToRaw: true)
            return true
        case .returnKey:
            guard isComposingPinyin else { return false }
            clearPinyinComposition()
            updatePredictions()
            return true
        default:
            if isComposingPinyin, !action.keepsTextUnchanged {
                commitTopPinyinCandidate(fallbackToRaw: true)
            }
            return false
        }
    }

    func selectPinyinCandidate(_ text: String) -> Bool {
        guard isComposingPinyin, let candidate = pinyinCandidates.first(where: { $0.text == text }) else {
            return false
        }
        commitPinyinCandidate(candidate)
        return true
    }

    func commitPinyinBeforeSwipe() {
        guard isComposingPinyin else { return }
        commitTopPinyinCandidate(fallbackToRaw: true)
    }

    func clearPinyinComposition() {
        pinyinBuffer = ""
        pinyinCandidates = []
        keyboardView.clearWordTaps()
    }

    private static func cleanPinyinLetterCount(in slice: Substring) -> Int {
        slice.lowercased().reduce(0) { count, char in
            (char == "ü" || (char >= "a" && char <= "z")) ? count + 1 : count
        }
    }

    private func handlePinyinCharacter(_ char: String, in view: KeyboardView) -> Bool {
        if isComposingPinyin, Self.pinyinCommitPunctuation.contains(char) {
            commitTopPinyinCandidate(fallbackToRaw: true)
            return false
        }
        if view.letterLayout == .zhuyin {
            guard view.currentLayer == .letters, char.count == 1,
                  let scalar = char.unicodeScalars.first, ZhuyinConverter.isZhuyinScalar(scalar)
            else {
                if isComposingPinyin {
                    commitTopPinyinCandidate(fallbackToRaw: true)
                }
                return false
            }
            appendPinyinCharacter(char)
            return true
        }
        if isComposingPinyin, char == "'" {
            appendPinyinCharacter("'")
            return true
        }
        guard view.currentLayer == .letters, view.shiftState == .off,
              char.count == 1, let scalar = char.unicodeScalars.first,
              scalar.value >= 97, scalar.value <= 122
        else {
            if isComposingPinyin {
                commitTopPinyinCandidate(fallbackToRaw: true)
            }
            return false
        }
        appendPinyinCharacter(char)
        return true
    }

    private func appendPinyinCharacter(_ char: String) {
        clearSuggestions()
        pinyinBuffer.append(char)
        textDocumentProxy.insertText(char)
        refreshPinyinCandidates()
    }

    private func refreshPinyinCandidates() {
        guard !pinyinBuffer.isEmpty else {
            clearPinyinComposition()
            updatePredictions()
            return
        }
        let lexicons = decoderEngine?.lexiconsForTyping ?? []
        let context = SwipeContext.words(before: String((textDocumentProxy.documentContextBeforeInput ?? "")
            .dropLast(pinyinBuffer.count)))
        let candidates: [PinyinComposer.Candidate]
        if keyboardView.letterLayout == .zhuyin {
            candidates = PinyinComposer.candidates(
                forZhuyin: pinyinBuffer,
                lexicons: lexicons,
                contextModel: decoderEngine?.contextModel,
                before: context,
                deprioritized: offensiveWordsToSuggestLess
            )
        } else {
            let cleanLetters = pinyinBuffer.lowercased().compactMap { char -> Character? in
                if char == "ü" { return "v" }
                return (char >= "a" && char <= "z") ? char : nil
            }
            let calibratedTaps = keyboardView.currentPinyinTapContext(for: String(cleanLetters))
                .map { touchCalibration.calibrated($0) }
            candidates = PinyinComposer.candidates(
                for: pinyinBuffer,
                lexicons: lexicons,
                contextModel: decoderEngine?.contextModel,
                before: context,
                tapContext: calibratedTaps,
                deprioritized: offensiveWordsToSuggestLess
            )
        }
        pinyinCandidates = candidates
        typingSession.bar.clearOverlay()
        suggestionBar.showComposition(candidates.map(\.text))
    }

    private func commitTopPinyinCandidate(fallbackToRaw: Bool) {
        if let first = pinyinCandidates.first {
            commitPinyinCandidate(first)
        } else if fallbackToRaw {
            clearPinyinComposition()
            updatePredictions()
        }
    }

    private func commitPinyinCandidate(_ candidate: PinyinComposer.Candidate) {
        let buffer = pinyinBuffer
        let consumed = min(max(candidate.consumedLength, 0), buffer.count)
        let cleanConsumed = Self.cleanPinyinLetterCount(in: buffer.prefix(consumed))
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
            clearPinyinComposition()
            updatePredictions()
        } else {
            pinyinBuffer = remainder
            keyboardView.dropLeadingWordTaps(cleanConsumed)
            refreshPinyinCandidates()
        }
        noteOwnEdit()
    }
}
