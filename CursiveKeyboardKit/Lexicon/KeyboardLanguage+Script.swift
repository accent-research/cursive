import Foundation

/// Script family used by each `KeyboardLanguage`.
public extension KeyboardLanguage {
    var script: ScriptAlphabet {
        switch self {
        case .ru, .kk, .uk, .bg, .be, .sr, .mk, .ky, .mn, .tg:
            .cyrillic
        case .el:
            .greek
        case .hy:
            .armenian
        case .ka:
            .georgian
        case .he:
            .hebrew
        case .ar, .fa, .ur:
            .arabic
        case .ko:
            .hangul
        case .th:
            .thai
        default:
            .latin
        }
    }
}
