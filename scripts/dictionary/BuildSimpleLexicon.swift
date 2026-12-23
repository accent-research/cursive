import Foundation

/// Compiles a 2-column weighted word list (`spelling\tcount`) into Cursive's binary `.lexicon`
/// trie using the app's own `LexiconFormat` and `LexiconBuilder`.
///
/// Usage: build-simple-lexicon IN_TSV OUT_LEXICON [MAX_WORDS]
@main
struct BuildSimpleLexicon {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3 || args.count == 4 else {
            let usage = "usage: build-simple-lexicon IN_TSV OUT_LEXICON [MAX_WORDS]\n"
            FileHandle.standardError.write(Data(usage.utf8))
            exit(2)
        }
        let maxWords = args.count == 4 ? Int(args[3]) : nil
        let text = try String(contentsOfFile: args[1], encoding: .utf8)
        var words: [LexiconBuilder.Word] = []
        var skipped = 0
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            guard fields.count >= 2, let count = Double(fields[1]), count > 0 else { continue }
            let spelling = String(fields[0])
            guard LexiconFormat.key(for: spelling) != nil else {
                skipped += 1
                continue
            }
            words.append(LexiconBuilder.Word(spelling: spelling, count: count))
        }
        if let maxWords, words.count > maxWords {
            words.sort { lhs, rhs in
                lhs.count != rhs.count ? lhs.count > rhs.count : lhs.spelling < rhs.spelling
            }
            words = Array(words.prefix(maxWords))
        }
        let data = try LexiconBuilder.build(words)
        try data.write(to: URL(fileURLWithPath: args[2]), options: .atomic)
        guard let lexicon = Lexicon(data: data) else {
            FileHandle.standardError.write(Data("error: built lexicon doesn't load\n".utf8))
            exit(1)
        }
        print("  \(words.count) words (\(skipped) unswipeable skipped), \(lexicon.nodeCount) nodes, "
            + "\(data.count / 1024) KB")
    }
}
