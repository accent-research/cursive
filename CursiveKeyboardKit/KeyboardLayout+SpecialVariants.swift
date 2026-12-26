import Foundation

extension KeyboardLayout {
    static func specialVariants(_ character: String, letters: LetterLayout) -> [String]? {
        switch letters {
        case .japaneseKana: JapaneseKanaFlick.variants(for: character)
        case .devanagariInScript: DevanagariTransliterator.inScriptVariants[character]
        case .thaiKedmanee: ThaiSegmenter.kedmaneeVariants[character]
        default: nil
        }
    }
}
