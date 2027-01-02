import CursiveKeyboardKit
import UIKit

/// Space-free Thai suggestion/prediction analysis and segmented word learning helpers.
extension KeyboardViewController {
    struct BarInput {
        var context: [String]
        var canPredict: Bool
        var typed: WordAtCursor?
        var typedContext: [String]?
    }

    func resolveBarInput(before text: String, after: String, engine: SwipeDecoderEngine?) -> BarInput? {
        if let thai = resolveThaiBarState(before: text, after: after, engine: engine) {
            if thai.canPredict, !isFieldBlind {
                engine?.prepareContext(thai.context)
            }
            return BarInput(
                context: thai.context, canPredict: thai.canPredict,
                typed: thai.typed, typedContext: thai.typedContext
            )
        }
        guard let (context, canPredict) = barContext(before: text, after: after) else { return nil }
        let typed = suggestions == nil ? wordBeingTyped(before: text, after: textAfterCursorForWord) : nil
        let typedContext = typed != nil && !isFieldBlind
            ? SwipeContext.words(before: String(text.dropLast(typed?.head.count ?? 0))) : nil
        return BarInput(context: context, canPredict: canPredict, typed: typed, typedContext: typedContext)
    }

    func resolveThaiBarState(before text: String, after: String, engine: SwipeDecoderEngine?) -> BarInput? {
        guard activeLanguage == .th, suggestions == nil, !WordAtCursor.startsWord(after), let engine else {
            return nil
        }
        let thai = ThaiSegmenter.analyze(
            before: text, lexicons: engine.lexiconsForTyping,
            contextModel: isFieldBlind ? nil : engine.contextModel
        )
        if !thai.activePrefix.isEmpty {
            return BarInput(
                context: thai.context, canPredict: false,
                typed: WordAtCursor(head: thai.activePrefix, tail: ""),
                typedContext: isFieldBlind ? nil : thai.context
            )
        }
        let canPredict = !thai.context.isEmpty
            && (thai.exactBoundary || text.last == " " || isAfterPendingPunctuationSpace)
        return BarInput(context: thai.context, canPredict: canPredict, typed: nil, typedContext: nil)
    }

    func learnFinishedThaiWord(_ finished: FinishedWord, text: String, keepingCasing: Bool) {
        let contextModel = isFieldBlind ? nil : decoderEngine?.contextModel
        let segments = ThaiSegmenter.segment(
            finished.word, lexicons: decoderEngine?.lexiconsForTyping ?? [], contextModel: contextModel
        )
        let wordToLearn: String
        let previousWord: String?
        let prePreviousWord: String?
        if segments.count >= 2 {
            wordToLearn = segments[segments.count - 1]
            previousWord = segments[segments.count - 2]
            if segments.count >= 3 {
                prePreviousWord = segments[segments.count - 3]
            } else {
                let sentence = SwipeContext.words(before: text)
                prePreviousWord = sentence.count >= 3 ? sentence[sentence.count - 3] : nil
            }
        } else if let only = segments.first, only.unicodeScalars.count <= 16 {
            wordToLearn = only
            let sentence = SwipeContext.words(before: text)
            previousWord = sentence.count >= 2 ? sentence[sentence.count - 2] : nil
            prePreviousWord = sentence.count >= 3 ? sentence[sentence.count - 3] : nil
        } else {
            pendingWord = nil
            return
        }
        guard !isForeign(wordToLearn) else {
            pendingWord = nil
            return
        }
        foreignWord = nil
        pendingWord = (wordToLearn, false)
        pendingWordKeptCasing = keepingCasing
        pendingPrevious = previousWord.map { (wordToLearn, $0) }
        if let first = prePreviousWord, let second = previousWord {
            pendingPrePrevious = PendingTriple(word: wordToLearn, first: first, second: second)
        } else {
            pendingPrePrevious = nil
        }
    }
}
