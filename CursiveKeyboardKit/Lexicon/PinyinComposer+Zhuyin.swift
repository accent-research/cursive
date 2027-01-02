import Foundation

/// Taiwan Zhuyin (Bopomofo) composition adapter on top of `PinyinComposer`.
public extension PinyinComposer {
    static func candidates(
        forZhuyin raw: String,
        lexicons: [Lexicon],
        contextModel: (any ContextModel)? = nil,
        before context: [String] = [],
        deprioritized: Set<String> = [],
        limit: Int = SuggestionBarView.maxSlots
    ) -> [Candidate] {
        guard !raw.isEmpty, limit > 0 else { return [] }
        let conversion = ZhuyinConverter.convert(raw)
        guard !conversion.pinyin.isEmpty else {
            return [Candidate(text: raw, consumedLength: raw.count)]
        }
        let converted = candidates(
            for: conversion.pinyin,
            lexicons: lexicons,
            contextModel: contextModel,
            before: context,
            deprioritized: deprioritized,
            limit: limit
        )
        return converted.map { candidate in
            if candidate.text == conversion.pinyin {
                return Candidate(text: raw, consumedLength: raw.count)
            }
            return Candidate(
                text: candidate.text,
                consumedLength: conversion.rawConsumed(forPinyinConsumed: candidate.consumedLength)
            )
        }
    }
}
