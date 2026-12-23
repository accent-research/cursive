import Foundation

/// Script family used by each `KeyboardLanguage` (expanded in Phase 2 as non-Latin languages land).
public extension KeyboardLanguage {
    var script: ScriptAlphabet { .latin }
}
