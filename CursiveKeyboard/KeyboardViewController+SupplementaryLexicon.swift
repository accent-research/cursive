import CursiveKeyboardKit
import UIKit

/// In-memory `UILexicon` loading (Contacts names + Text Replacements) and Text Replacement expansion.
extension KeyboardViewController {
    func startSupplementaryLexiconLoadIfNeeded() {
        guard usesAsyncBackgroundIO else { return }
        let state = backgroundIO
        guard !state.didLoadSupplementaryLexicon, !state.isLoadingSupplementaryLexicon else { return }
        state.isLoadingSupplementaryLexicon = true
        #if DEBUG
            if let loader = state.supplementaryLexiconLoader {
                Task.detached(priority: .utility) { [weak self] in
                    let parsed = SupplementaryLexicon(entries: await loader())
                    await MainActor.run {
                        Self.finishSupplementaryLexiconLoad(state: state, controller: self, lexicon: parsed)
                    }
                }
                return
            }
        #endif
        let box = WeakControllerBox(self)
        requestSupplementaryLexicon(completion: Self.makeSupplementaryLexiconHandler(state: state, controllerBox: box))
    }

    private final class WeakControllerBox: @unchecked Sendable {
        weak var value: KeyboardViewController?
        nonisolated init(_ value: KeyboardViewController) { self.value = value }
    }

    nonisolated private static func makeSupplementaryLexiconHandler(
        state: BackgroundIOState,
        controllerBox: WeakControllerBox
    ) -> @Sendable (UILexicon) -> Void {
        { uiLexicon in
            let entries = uiLexicon.entries.map {
                SupplementaryLexicon.Entry(userInput: $0.userInput, documentText: $0.documentText)
            }
            let parsed = SupplementaryLexicon(entries: entries)
            Task { @MainActor in
                finishSupplementaryLexiconLoad(state: state, controller: controllerBox.value, lexicon: parsed)
            }
        }
    }

    @MainActor
    private static func finishSupplementaryLexiconLoad(
        state: BackgroundIOState,
        controller: KeyboardViewController?,
        lexicon parsed: SupplementaryLexicon
    ) {
        state.isLoadingSupplementaryLexicon = false
        state.didLoadSupplementaryLexicon = true
        state.supplementaryLexicon = parsed
        if state === Self.sharedBackgroundIO {
            Self.sharedDecoder?.decoder.setSupplementaryWords(parsed.words)
        }
        controller?.decoderEngine?.setSupplementaryWords(parsed.words)
    }

    var allowsTextReplacement: Bool {
        let proxy = textDocumentProxy
        guard !isFieldBlind, proxy.isSecureTextEntry != true else { return false }
        switch proxy.keyboardType ?? .default {
        case .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad:
            return false
        default:
            break
        }
        let excluded: Set<UITextContentType> = [
            .oneTimeCode, .creditCardNumber, .creditCardSecurityCode, .password, .newPassword,
        ]
        if let contentType = proxy.textContentType ?? nil, excluded.contains(contentType) {
            return false
        }
        return true
    }

    func supplementaryReplacement(for text: String) -> SupplementaryLexicon.Replacement? {
        guard allowsTextReplacement else { return nil }
        guard let hit = supplementaryLexicon.replacement(forTextBeforeCursor: text),
              !keptOriginals.contains(hit.shortcut.lowercased())
        else { return nil }
        return hit
    }

    func expandTextReplacement(before separator: String) -> LastCorrection? {
        guard !wordContinuesPastCursor else { return nil }
        let proxy = textDocumentProxy
        let before = proxy.documentContextBeforeInput ?? ""
        guard let hit = supplementaryReplacement(for: before), before.hasSuffix(hit.shortcut) else { return nil }
        for _ in 0 ..< hit.shortcut.count {
            proxy.deleteBackward()
        }
        proxy.insertText(hit.replacement)
        return LastCorrection(original: hit.shortcut, replacement: hit.replacement, separator: separator)
    }

    func showTextReplacementChip(_ hit: SupplementaryLexicon.Replacement, predictions: [String] = []) {
        let left = predictions.first.map { pred in
            SuggestionBarView.Action(title: pred, style: .prediction) { [weak self] in
                self?.insertPrediction(pred)
            }
        }
        let right = predictions.dropFirst().first.map { pred in
            SuggestionBarView.Action(title: pred, style: .prediction) { [weak self] in
                self?.insertPrediction(pred)
            }
        }
        suggestionBar.showActions([
            left,
            .init(title: hit.replacement) { [weak self] in self?.applyTextReplacementChip(hit) },
            right,
        ], keepRevisionPill: true)
    }

    private func applyTextReplacementChip(_ hit: SupplementaryLexicon.Replacement) {
        let proxy = textDocumentProxy
        let before = proxy.documentContextBeforeInput ?? ""
        guard before.hasSuffix(hit.shortcut) else { return }
        for _ in 0 ..< hit.shortcut.count {
            proxy.deleteBackward()
        }
        proxy.insertText(hit.replacement + " ")
        let expected = String(before.dropLast(hit.shortcut.count)) + hit.replacement + " "
        noteAutomaticSpace(expectedBefore: expected)
        lastCorrection = LastCorrection(
            original: hit.shortcut, replacement: hit.replacement, separator: " ", showsBar: false
        )
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }
}
