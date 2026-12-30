import AppIntents
import CursiveKeyboardKit
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Offline Shortcuts action that strips tracking parameters from passed text or URLs.
struct CleanLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Clean Link"
    static let description = IntentDescription("Removes tracking parameters from web links offline.")

    @Parameter(title: "Link or Text")
    var text: String

    init() {}

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let output = URLCleaner.cleanSharePayload(urls: [], texts: [text])?.text ?? text
        return .result(value: output)
    }
}

/// Offline Shortcuts / Control Center action that cleans any web link currently on the clipboard
/// before pasting into apps such as Messages that turn pasted URLs into previews immediately.
struct CleanClipboardLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Clean Clipboard Link"
    static let description = IntentDescription(
        "Removes tracking parameters from any web link currently on the clipboard."
    )

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let pasteboard = UIPasteboard.general
        let urls = pasteboard.urls ?? (pasteboard.url.map { [$0] } ?? [])
        let texts = pasteboard.strings ?? (pasteboard.string.map { [$0] } ?? [])
        guard let result = URLCleaner.cleanSharePayload(urls: urls, texts: texts) else {
            return .result(value: "")
        }
        if let singleURL = result.singleURL {
            pasteboard.items = [
                [
                    UTType.url.identifier: singleURL,
                    UTType.utf8PlainText.identifier: result.text,
                ],
            ]
        } else {
            pasteboard.string = result.text
        }
        return .result(value: result.text)
    }
}
