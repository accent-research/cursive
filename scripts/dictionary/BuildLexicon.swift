import Foundation

/// Compiles the weighted word list (`en-US.tsv` from build_wordlist.py) into the keyboard's
/// binary lexicon. Compiled by scripts/fetch-dictionary.sh together with the app's own
/// `LexiconFormat.swift` and `LexiconBuilder.swift`, so the dev-time build and the app share
/// one implementation of the format.
///
/// Usage: build-lexicon IN_TSV OUT_FILE MAX_SIZE EXTRA_SIZE EXTRA_MIN_COUNT
///   Keeps words of SCOWL size ≤ MAX_SIZE, plus words of size EXTRA_SIZE with a count of at
///   least EXTRA_MIN_COUNT (common words from the larger list, mostly technical terms), plus
///   every web word (source `web`, build_wordlist.py), whatever its size.
@main
struct BuildLexicon {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 6, let maxSize = Int(args[3]), let extraSize = Int(args[4]),
              let extraMinCount = Double(args[5])
        else {
            let usage = "usage: build-lexicon IN_TSV OUT_FILE MAX_SIZE EXTRA_SIZE EXTRA_MIN_COUNT\n"
            FileHandle.standardError.write(Data(usage.utf8))
            exit(2)
        }
        let text = try String(contentsOfFile: args[1], encoding: .utf8)
        var words: [LexiconBuilder.Word] = []
        var skipped = 0
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            guard fields.count >= 3, let count = Double(fields[1]), let size = Int(fields[2]),
                  size <= maxSize || (size == extraSize && count >= extraMinCount)
                  || (fields.count >= 4 && fields[3] == "web") else { continue }
            let spelling = String(fields[0])
            if LexiconFormat.key(for: spelling) == nil {
                skipped += 1
                continue
            }
            words.append(LexiconBuilder.Word(spelling: spelling, count: count))
        }
        let data = try LexiconBuilder.build(words)
        try data.write(to: URL(fileURLWithPath: args[2]))
        guard let lexicon = Lexicon(data: data) else {
            FileHandle.standardError.write(Data("error: built lexicon doesn't load\n".utf8))
            exit(1)
        }
        print("  \(words.count) words (\(skipped) unswipeable skipped), \(lexicon.nodeCount) nodes, "
            + "\(data.count / 1024) KB")
    }
}
