import CursiveKeyboardKit
import UIKit

/// Hindi (`hi`) QWERTY phonetic transliteration composition lifecycle.
///
/// On `.qwerty`, lowercase Latin letters accumulate in `hindiBuffer` (mirrored into the host
/// field for live pre-edit text). Space and bar picks commit the candidate **plus a trailing
/// space** (`usesWordSpaces == true`), while Return and punctuation commit the top candidate
/// without adding a space. On `.devanagariInScript`, characters insert directly.
extension KeyboardViewController {
    private static let hindiCommitPunctuation: Set<String> = [
        "।", "॥", ".", ",", "!", "?", ";", ":",
    ]

    var isComposingHindi: Bool {
        activeLanguage.usesDevanagariComposition && !hindiBuffer.isEmpty
    }

    func handleHindiAction(_ action: KeyAction, in view: KeyboardView) -> Bool {
        guard activeLanguage.usesDevanagariComposition, !isSensitiveField, view.letterLayout == .qwerty else {
            return false
        }
        switch action {
        case let .character(char):
            return handleHindiCharacter(char, in: view)
        case .backspace:
            guard isComposingHindi else { return false }
            textDocumentProxy.deleteBackward()
            hindiBuffer.removeLast()
            if hindiBuffer.isEmpty {
                clearHindiComposition()
                updatePredictions()
            } else {
                refreshHindiCandidates()
            }
            return true
        case .space:
            guard isComposingHindi else { return false }
            commitTopHindiCandidate(addSpace: true)
            return true
        case .returnKey:
            guard isComposingHindi else { return false }
            commitTopHindiCandidate(addSpace: false)
            return false
        default:
            if isComposingHindi, !action.keepsTextUnchanged {
                commitTopHindiCandidate(addSpace: false)
            }
            return false
        }
    }

    func selectHindiCandidate(_ text: String) -> Bool {
        guard isComposingHindi, hindiCandidates.contains(text) else { return false }
        commitHindiCandidate(text, addSpace: true)
        return true
    }

    func commitHindiBeforeSwipe() {
        guard isComposingHindi else { return }
        commitTopHindiCandidate(addSpace: true)
    }

    func commitHindiBeforeOverlay() {
        guard isComposingHindi else { return }
        commitTopHindiCandidate(addSpace: false)
    }

    func clearHindiComposition() {
        hindiBuffer = ""
        hindiCandidates = []
    }

    private func handleHindiCharacter(_ char: String, in view: KeyboardView) -> Bool {
        if isComposingHindi, Self.hindiCommitPunctuation.contains(char) {
            commitTopHindiCandidate(addSpace: false)
            return false
        }
        guard view.currentLayer == .letters, view.shiftState == .off,
              char.count == 1, let scalar = char.unicodeScalars.first,
              scalar.value >= 97, scalar.value <= 122
        else {
            if isComposingHindi {
                commitTopHindiCandidate(addSpace: false)
            }
            return false
        }
        clearSuggestions()
        hindiBuffer.append(char)
        textDocumentProxy.insertText(char)
        refreshHindiCandidates()
        return true
    }

    private func refreshHindiCandidates() {
        guard !hindiBuffer.isEmpty else {
            clearHindiComposition()
            updatePredictions()
            return
        }
        let lexicons = decoderEngine?.lexiconsForTyping ?? []
        let before = String((textDocumentProxy.documentContextBeforeInput ?? "").dropLast(hindiBuffer.count))
        let context = SwipeContext.words(before: before)
        let candidates = DevanagariComposer.candidates(
            forLatin: hindiBuffer,
            lexicons: lexicons,
            contextModel: decoderEngine?.contextModel,
            before: context,
            transliterator: decoderEngine?.devanagariTransliterator,
            deprioritized: offensiveWordsToSuggestLess
        )
        hindiCandidates = candidates
        typingSession.bar.clearOverlay()
        suggestionBar.showComposition(candidates)
    }

    private func commitTopHindiCandidate(addSpace: Bool) {
        let chosen = hindiCandidates.first ?? hindiBuffer
        commitHindiCandidate(chosen, addSpace: addSpace)
    }

    private func commitHindiCandidate(_ text: String, addSpace: Bool) {
        let buffer = hindiBuffer
        let proxy = textDocumentProxy
        for _ in 0 ..< buffer.count {
            proxy.deleteBackward()
        }
        proxy.insertText(addSpace ? text + " " : text)
        if learnsInThisField, text != buffer, !text.isEmpty {
            learnedWords.record(text, weight: 1)
            recordSessionWord(text, weight: 1)
            recordsSinceSave += 1
        }
        clearHindiComposition()
        updatePredictions()
        noteOwnEdit()
    }
}
