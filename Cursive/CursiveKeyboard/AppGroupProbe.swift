import Foundation

/// Answers the open question in `docs/decisions.md`: with Full Access OFF, what can the
/// keyboard read or write in the App Group container shared with the container app?
/// The container app writes a marker (UserDefaults key + file); this probe tries to read it
/// back and to write its own. Temporary: remove once the result is recorded.
enum AppGroupProbe {
    static let groupID = "group.net.willis936.cursive"
    static let defaultsKey = "probe.writtenByApp"
    static let fileName = "probe-from-app.txt"

    struct Result {
        var defaultsRead: String
        var fileRead: String
        var groupWrite: String
        var ownContainerWrite: String

        var summary: String {
            "group defaults: \(defaultsRead) · group file: \(fileRead) · "
                + "group write: \(groupWrite) · own write: \(ownContainerWrite)"
        }
    }

    static func run() -> Result {
        var result = Result(defaultsRead: "?", fileRead: "?", groupWrite: "?", ownContainerWrite: "?")

        if let value = UserDefaults(suiteName: groupID)?.string(forKey: defaultsKey) {
            result.defaultsRead = "read \"\(value)\""
        } else {
            result.defaultsRead = "nil"
        }

        let fileManager = FileManager.default
        if let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
            do {
                let text = try String(contentsOf: groupURL.appending(path: fileName), encoding: .utf8)
                result.fileRead = "read \"\(text)\""
            } catch {
                result.fileRead = "fail (\(shortError(error)))"
            }
            do {
                try Data("from keyboard".utf8).write(to: groupURL.appending(path: "probe-from-keyboard.txt"))
                result.groupWrite = "ok"
            } catch {
                result.groupWrite = "fail (\(shortError(error)))"
            }
        } else {
            result.fileRead = "no container URL"
            result.groupWrite = "no container URL"
        }

        do {
            let support = try fileManager.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            try Data("ok".utf8).write(to: support.appending(path: "probe.txt"))
            result.ownContainerWrite = "ok"
        } catch {
            result.ownContainerWrite = "fail (\(shortError(error)))"
        }
        return result
    }

    private static func shortError(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) \(nsError.code)"
    }
}
