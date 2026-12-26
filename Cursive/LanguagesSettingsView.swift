import CursiveKeyboardKit
import SwiftUI

/// Settings → Languages: choose the active language, filter per-language layouts, and
/// download/remove Apple-hosted language packs on demand.
struct LanguagesSettingsView: View {
    @Binding var settings: KeyboardSettings
    @State private var manager: LanguagePackManager
    @State private var searchText = ""
    @State private var hasCheckedUpdates = false

    init(settings: Binding<KeyboardSettings>, manager: LanguagePackManager? = nil) {
        _settings = settings
        _manager = State(initialValue: manager ?? LanguagePackManager())
    }

    private func sortedAndFiltered(_ languages: [KeyboardLanguage]) -> [KeyboardLanguage] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return languages
            .filter { language in
                trimmed.isEmpty
                    || language.title.localizedCaseInsensitiveContains(trimmed)
                    || language.nativeTitle.localizedCaseInsensitiveContains(trimmed)
                    || language.rawValue.localizedCaseInsensitiveContains(trimmed)
            }
            .sorted { lhs, rhs in
                lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
    }

    private var installedLanguages: [KeyboardLanguage] {
        sortedAndFiltered(KeyboardLanguage.allCases.filter { manager.isInstalled($0) })
    }

    private var availableLanguages: [KeyboardLanguage] {
        sortedAndFiltered(KeyboardLanguage.allCases.filter { !manager.isInstalled($0) })
    }

    var body: some View {
        Form {
            if !installedLanguages.isEmpty {
                Section {
                    ForEach(installedLanguages, id: \.self) { language in
                        installedRow(for: language)
                    }
                } header: {
                    if manager.updatableLanguages.count > 1 {
                        HStack {
                            Text("Installed")
                            Spacer()
                            if manager.isUpdatingAll {
                                ProgressView().controlSize(.small)
                            } else {
                                Button(String(localized: "Update all", bundle: AppStrings.bundle)) {
                                    Task { await manager.updateAll() }
                                }
                                .font(.footnote.weight(.semibold))
                                .textCase(nil)
                                .accessibilityIdentifier("updateAllLanguages")
                            }
                        }
                    } else {
                        Text("Installed")
                    }
                } footer: {
                    Text("""
                        Tap an installed language to set it as the active language. \
                        Only layouts suited to each language are offered.
                        """)
                }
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
                        Language packs are hosted by Apple. On first launch, Cursive downloads your \
                        device language if available; additional packs and updates download only when \
                        you tap Download or Update, and the keyboard itself never has network access.
                        """)
                }
            }
        }
        .searchable(
            text: $searchText,
            prompt: Text(String(localized: "Search languages", bundle: AppStrings.bundle))
        )
        .accessibilityIdentifier("languagesList")
        .navigationTitle(String(localized: "Languages", bundle: AppStrings.bundle))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { manager.refresh() }
        .id(settings.primaryLanguage)
        .task {
            guard !hasCheckedUpdates else { return }
            hasCheckedUpdates = true
            await manager.checkForUpdates()
        }
    }

    private func installedRow(for language: KeyboardLanguage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                primaryLanguageButton(for: language)
                if !language.isBundled {
                    installedUpdateControl(for: language)
                }
            }
            if let error = manager.updateError(for: language) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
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
            if !settings.layout(for: language).supportsSwiping {
                Text(String(
                    localized: "Tap-only layout (swiping isn't available on this layout).",
                    bundle: AppStrings.bundle
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("tapOnlyLayoutNote-\(language.rawValue)")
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

    @ViewBuilder
    private func installedUpdateControl(for language: KeyboardLanguage) -> some View {
        if let progress = manager.updateProgress(for: language) {
            ProgressView(value: progress)
                .frame(width: 72)
            Text("\(Int((progress * 100).rounded()))%")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        } else if manager.hasUpdate(for: language) {
            Button(String(localized: "Update", bundle: AppStrings.bundle)) {
                Task { await manager.update(language) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityIdentifier("updateLanguage-\(language.rawValue)")
        }
    }

    private func primaryLanguageButton(for language: KeyboardLanguage) -> some View {
        Button {
            KeyboardKitStrings.setActiveLanguage(language)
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
        VStack(alignment: .leading, spacing: 3) {
            Text(language.title)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
            if language.nativeTitle != language.title {
                Text(language.nativeTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func statusLabel(for language: KeyboardLanguage) -> String {
        switch manager.state(for: language) {
        case .bundled: String(localized: "Bundled", bundle: AppStrings.bundle)
        case let .installed(bytes):
            ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        default: ""
        }
    }
}
