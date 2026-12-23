import CursiveKeyboardKit
import SwiftUI

/// Settings → Languages: choose primary language, filter per-language layouts, manage quick-switch
/// languages in the keyboard's top-bar menu, and download/remove Apple-hosted language packs on demand.
struct LanguagesSettingsView: View {
    @Binding var settings: KeyboardSettings
    @State private var manager: LanguagePackManager

    init(settings: Binding<KeyboardSettings>, manager: LanguagePackManager? = nil) {
        _settings = settings
        _manager = State(initialValue: manager ?? LanguagePackManager())
    }

    private var installedLanguages: [KeyboardLanguage] {
        KeyboardLanguage.allCases.filter { manager.isInstalled($0) }
    }

    private var availableLanguages: [KeyboardLanguage] {
        KeyboardLanguage.allCases.filter { !manager.isInstalled($0) }
    }

    var body: some View {
        Form {
            Section {
                ForEach(installedLanguages, id: \.self) { language in
                    installedRow(for: language)
                }
            } header: {
                Text("Installed")
            } footer: {
                Text("""
                    Only layouts suited to each language are offered. When more than one language is \
                    enabled, a Language dropdown appears at the top of the keyboard's settings menu.
                    """)
            }

            if !availableLanguages.isEmpty {
                Section {
                    ForEach(availableLanguages, id: \.self) { language in
                        availableRow(for: language)
                    }
                } header: {
                    Text("Available language packs")
                } footer: {
                    Text("""
                        Language packs are hosted by Apple and downloaded only when you tap Download. \
                        Nothing is downloaded automatically, and the keyboard itself never has network access.
                        """)
                }
            }
        }
        .accessibilityIdentifier("languagesList")
        .navigationTitle("Languages")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { manager.refresh() }
    }

    private func installedRow(for language: KeyboardLanguage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            primaryLanguageButton(for: language)
            Picker(
                "Layout",
                selection: Binding(
                    get: { settings.layout(for: language) },
                    set: { settings.setLayout($0, for: language) }
                )
            ) {
                ForEach(language.allowedLayouts, id: \.self) { layout in
                    Text(layout.title).tag(layout)
                }
            }
            .font(.subheadline)
            if settings.primaryLanguage != language {
                Toggle("Show in keyboard menu", isOn: menuToggleBinding(for: language))
                    .font(.subheadline)
            }
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !language.isBundled {
                Button("Remove", role: .destructive) {
                    Task {
                        await manager.remove(language) { removed in
                            LanguagePackManager.applyRemoved(removed, to: &settings)
                        }
                    }
                }
                .accessibilityIdentifier("removeLanguage-\(language.rawValue)")
            }
        }
    }

    private func primaryLanguageButton(for language: KeyboardLanguage) -> some View {
        Button {
            settings.primaryLanguage = language
            settings.letterLayout = settings.layout(for: language)
            settings.enabledLanguages = KeyboardSettings.normalizedEnabledLanguages(
                settings.enabledLanguages,
                primary: language
            )
        } label: {
            HStack {
                languageTitleStack(for: language, detail: statusLabel(for: language))
                Spacer()
                if settings.primaryLanguage == language {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("languageRow-\(language.rawValue)")
    }

    private func availableRow(for language: KeyboardLanguage) -> some View {
        let packState = manager.state(for: language)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                languageTitleStack(for: language, detail: nil)
                Spacer()
                switch packState {
                case let .downloading(progress):
                    ProgressView(value: progress)
                        .frame(width: 72)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                case .available, .failed:
                    Button("Download") {
                        Task {
                            await manager.download(language) { installed in
                                LanguagePackManager.applyInstalled(installed, to: &settings)
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("downloadLanguage-\(language.rawValue)")
                case .bundled, .installed:
                    EmptyView()
                }
            }
            if case let .failed(message) = packState {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 2)
        .accessibilityIdentifier("languageRow-\(language.rawValue)")
    }

    private func languageTitleStack(for language: KeyboardLanguage, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(language.title)
                .foregroundStyle(.primary)
            let subtitle = [
                language.nativeTitle != language.title ? language.nativeTitle : nil,
                detail,
            ].compactMap(\.self).joined(separator: " · ")
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func statusLabel(for language: KeyboardLanguage) -> String {
        switch manager.state(for: language) {
        case .bundled: String(localized: "Bundled")
        case let .installed(bytes):
            ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        default: ""
        }
    }

    private func menuToggleBinding(for language: KeyboardLanguage) -> Binding<Bool> {
        Binding(
            get: { settings.enabledLanguages.contains(language) },
            set: { included in
                if included {
                    LanguagePackManager.applyInstalled(language, to: &settings)
                } else {
                    settings.enabledLanguages.removeAll { $0 == language }
                    settings.enabledLanguages = KeyboardSettings.normalizedEnabledLanguages(
                        settings.enabledLanguages,
                        primary: settings.primaryLanguage
                    )
                }
            }
        )
    }
}
