import Foundation

/// Everything third-party that ships in Cursive and needs its license or notice shown to the
/// people using it. Kept in step with `LICENSES.md`: add a row here whenever something is
/// added there that ships in the app.
///
/// The texts aren't in git. The fetch scripts download them pinned by SHA-256, and the app's
/// "About: build info and license notices" build phase copies them into the bundle's
/// `Licenses` folder, where `text` reads them.
struct Acknowledgement: Identifiable {
    var name: String
    /// What it does in Cursive, and any copyright line the license files themselves leave out.
    var about: String
    var license: String
    /// File names in the bundle's `Licenses` folder, shown one after the other.
    var files: [String]
    var id: String {
        name
    }

    /// The license texts, or nil if this build doesn't include them (the fetch scripts haven't
    /// been run).
    var text: String? {
        let texts = files.compactMap(Self.licenseFile)
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n———\n\n")
    }

    static func licenseFile(_ name: String) -> String? {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        guard let url = Bundle.main.url(forResource: base, withExtension: ext, subdirectory: "Licenses") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Cursive's own license and notice.
    static let cursive = Acknowledgement(
        name: "Cursive", about: "", license: "Apache License 2.0",
        files: ["Cursive-NOTICE.txt", "Cursive-LICENSE.txt"]
    )

    static let swipeModels: [Acknowledgement] = [
        Acknowledgement(
            name: "FUTO Swipe models",
            about: "Swipe recognition: the encoder that reads the shape of a swipe (honorable_sturgeon) "
                + "and the context model that ranks words by the words before them (chosen_planarian). "
                + "© FUTO. Used unmodified.",
            license: "FUTO Model Weights License 1.0", files: ["FUTO-Model-Weights-License.md"]
        ),
        Acknowledgement(
            name: "ExecuTorch", about: "Runs the swipe models on the iPhone (version 1.6.0).",
            license: "BSD 3-Clause", files: ["ExecuTorch.txt"]
        ),
        Acknowledgement(
            name: "PyTorch", about: "Core headers (c10) that ExecuTorch includes.",
            license: "BSD 3-Clause", files: ["PyTorch.txt"]
        ),
        Acknowledgement(
            name: "XNNPACK", about: "Fast neural-network operations for ExecuTorch.",
            license: "BSD 3-Clause", files: ["XNNPACK.txt"]
        ),
        Acknowledgement(
            name: "KleidiAI",
            about: "Arm-optimised matrix routines used by XNNPACK. "
                + "Copyright 2024–2026 Arm Limited and/or its affiliates.",
            license: "Apache License 2.0 (some files BSD 3-Clause)",
            files: ["KleidiAI-Apache-2.0.txt", "KleidiAI-BSD-3-Clause.txt"]
        ),
        Acknowledgement(
            name: "FlatBuffers", about: "Reads the model files. Copyright Google Inc.",
            license: "Apache License 2.0", files: ["FlatBuffers.txt"]
        ),
        Acknowledgement(
            name: "pthreadpool", about: "Spreads model work across the CPU cores.",
            license: "BSD 2-Clause", files: ["pthreadpool.txt"]
        ),
        Acknowledgement(
            name: "cpuinfo", about: "Detects which CPU features the models can use.",
            license: "BSD 2-Clause", files: ["cpuinfo.txt"]
        ),
        Acknowledgement(
            name: "FP16", about: "Half-precision number conversion in XNNPACK.",
            license: "MIT", files: ["FP16.txt"]
        ),
        Acknowledgement(
            name: "pocketfft", about: "Fourier transforms in ExecuTorch's optimised kernels.",
            license: "BSD 3-Clause", files: ["pocketfft.txt"]
        ),
    ]

    /// Color palettes behind the community themes (`KeyboardTheme.community`). Their license
    /// texts are committed in `ThirdParty/Themes/`.
    static let themes: [Acknowledgement] = [
        Acknowledgement(
            name: "Solarized", about: "Colors of the Solarized Dark and Light themes. By Ethan Schoonover.",
            license: "MIT", files: ["Solarized-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "gruvbox", about: "Colors of the Gruvbox Dark and Light themes. By Pavel Pertsev (morhetz).",
            license: "MIT", files: ["Gruvbox-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "Nord", about: "Colors of the Nord theme. By Sven Greb.",
            license: "MIT", files: ["Nord-LICENSE.txt"]
        ),
        Acknowledgement(
            name: "Dracula", about: "Colors of the Dracula theme. By Dracula Theme.",
            license: "MIT", files: ["Dracula-LICENSE.txt"]
        ),
    ]

    static let dictionary: [Acknowledgement] = [
        Acknowledgement(
            name: "SCOWL (English Speller Database)", about: "The English word list.",
            license: "SCOWL license (MIT-like)", files: ["SCOWL-Copyright.txt"]
        ),
        Acknowledgement(
            name: "Google Books Ngram dataset", about: "How common each word is.",
            license: "CC BY 3.0", files: ["GoogleBooksNgram-NOTICE.txt"]
        ),
        Acknowledgement(
            name: "C4 (Allen Institute for AI)",
            about: "Hyphenated words, how common they and words with apostrophes are, and the experimental "
                + "context model's word pairs and triples.",
            license: "ODC-By 1.0", files: ["C4-NOTICE.txt"]
        ),
    ]
}
