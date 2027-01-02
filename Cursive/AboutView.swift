import SwiftUI

/// Version, the FUTO Swipe attribution its license requires, a privacy summary, and the
/// license of everything third-party that ships in the app (`Acknowledgement`).
struct AboutView: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: BuildInfo.version)
                LabeledContent("Commit") {
                    Text(BuildInfo.commit ?? String(localized: "Unknown", bundle: AppStrings.bundle))
                        .monospaced()
                        .textSelection(.enabled)
                }
                .accessibilityIdentifier("aboutCommit")
                NavigationLink {
                    LicenseTextView(item: .cursive)
                } label: {
                    LabeledContent("License", value: Acknowledgement.cursive.license)
                }
                .accessibilityIdentifier("aboutLicense")
            } footer: {
                if let copyright = BuildInfo.copyright {
                    Text(copyright)
                }
            }

            // Stays near the top now that our own models have replaced FUTO's (user decision
            // 2026-11-11; switched 2026-11-13): only the first line changed.
            Section {
                Text("Swipe recognition is built on FUTO's swipe typing research and data.")
            } footer: {
                Text("""
                    Thank you to FUTO for their swipe typing research and for publishing their models, \
                    data and methods openly. Cursive wouldn't exist without them.
                    """)
            }

            Section("Privacy") {
                Text("""
                    Cursive keeps what you type on this \(UIDevice.current.model). The keyboard works with \
                    Full Access turned off, so iOS itself blocks it from the network. The app has no \
                    analytics, ads, tracking, or custom servers; its only network activity is downloading \
                    your device's matching Apple-hosted language pack once on first launch (if available), \
                    checking Apple for updates to installed packs, and downloading packs or updates when \
                    you tap Download, Update, or Update all.
                    """)
                PrivacyRow(
                    title: "What it keeps",
                    detail: """
                        Only words you finish typing or swiping, and how often you use them, so it can \
                        suggest them and swipe new ones; with Learn word pairs on, also which word you use \
                        after which. Also your personal dictionary, dictionary packs you import, words you \
                        turn down or ask to see less, recent emoji, and your settings.
                        """
                )
                PrivacyRow(
                    title: "When",
                    detail: """
                        Only while Learn my words is on. Never in private mode, and never in password, \
                        email, web address, number or other sensitive fields.
                        """
                )
                PrivacyRow(
                    title: "What it never keeps",
                    detail: """
                        The shape of your swipes, where your taps landed, your sentences (at most a pair \
                        of words, if you turn that on), or the text around a word. The words before the \
                        cursor, short runs in the current text field, and your Contacts names and iOS Text \
                        Replacements stay only in memory and are never written to disk.
                        """
                )
                PrivacyRow(
                    title: "Where it stays",
                    detail: """
                        On this \(UIDevice.current.model), inside the keyboard. Learned words stay out \
                        of \(UIDevice.current.model) backups unless you turn backups on, and you can lock \
                        your word lists with Face ID, Touch ID, or your passcode. See and delete them in \
                        the keyboard's settings, or delete everything with Delete learned data.
                        """
                )
            }

            Section("Swipe recognition") {
                ForEach(Acknowledgement.swipeModels) { AcknowledgementRow(item: $0) }
            }

            Section("Dictionary") {
                ForEach(Acknowledgement.dictionary) { AcknowledgementRow(item: $0) }
            }

            Section("Keyboard layouts") {
                ForEach(Acknowledgement.layouts, id: \.name) { layout in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(layout.name)
                        Text(layout.credit)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Theme colors") {
                ForEach(Acknowledgement.themes) { AcknowledgementRow(item: $0) }
            }

            if let rateURL = ExternalLinks.appStoreReview {
                Section {
                    Link(destination: rateURL) {
                        Label("Rate Cursive on the App Store", systemImage: "star")
                    }
                    .accessibilityIdentifier("aboutRateAppStore")
                }
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AcknowledgementRow: View {
    let item: Acknowledgement

    var body: some View {
        NavigationLink {
            LicenseTextView(item: item)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                Text(item.license)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct LicenseTextView: View {
    let item: Acknowledgement

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !item.about.isEmpty {
                    Text(item.about)
                }
                Text(
                    item.text.map(Self.reflow)
                        ?? String(localized: """
                            This build doesn't include the license text. Run the fetch scripts and rebuild.
                            """, bundle: AppStrings.bundle)
                )
                .font(.footnote)
                .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// License files are hard-wrapped at about 80 columns, which wraps raggedly on a phone.
    /// Joins a line onto the one before when that one ran to the wrap width, unless the line
    /// starts something of its own: a list item or a copyright line.
    static func reflow(_ text: String) -> String {
        var result: [String] = []
        var previousLength = 0
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if previousLength >= 50, !trimmed.isEmpty, !startsOwnLine(trimmed) {
                result[result.count - 1] += " " + trimmed
            } else {
                result.append(line)
            }
            previousLength = line.count
        }
        return result.joined(separator: "\n")
    }

    private static func startsOwnLine(_ line: String) -> Bool {
        if ["*", "-", "•", "#", "Copyright", "All contributions", "From "].contains(where: line.hasPrefix) {
            return true
        }
        // "1.", "(a)", "a)" and the like.
        return line.range(of: #"^(\(?[0-9a-z]{1,2}[.)])"#, options: .regularExpression) != nil
    }
}

/// What the build put in the bundle: version from Info.plist, the git commit from
/// `BuildInfo.plist` (written by the "About: build info and license notices" build phase,
/// with "-modified" when there were uncommitted changes), and the copyright line from NOTICE.
enum BuildInfo {
    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    static let commit: String? = {
        guard let url = Bundle.main.url(forResource: "BuildInfo", withExtension: "plist"),
              let dictionary = NSDictionary(contentsOf: url),
              let commit = dictionary["SourceCommit"] as? String, !commit.isEmpty
        else { return nil }
        return commit
    }()

    static let copyright: String? = Acknowledgement.licenseFile("Cursive-NOTICE.txt")?
        .split(separator: "\n")
        .first { $0.hasPrefix("Copyright") }
        .map(String.init)
}

#Preview {
    NavigationStack {
        AboutView()
    }
}

/// One point of the privacy summary: a short heading over a sentence or two.
private struct PrivacyRow: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
