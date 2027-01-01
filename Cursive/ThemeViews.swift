import CursiveKeyboardKit
import SwiftUI
import UIKit

/// The theme the keyboard uses in Light or Dark Mode; also where the user's own themes are
/// made and opened for editing.
struct ThemePickerView: View {
    @Binding var library: ThemeLibrary
    let isDark: Bool
    var settings: KeyboardSettings = .load()
    /// The theme open in the editor.
    @State private var editingID: String?

    var body: some View {
        List {
            // Live preview card at top, above Liquid Glass and the theme list.
            Section {
                KeyboardPreview(
                    theme: library.theme(isDark: isDark),
                    language: settings.primaryLanguage,
                    layout: settings.layout(for: settings.primaryLanguage)
                )
                .frame(height: 210)
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("themeKeyboardPreview")
                .accessibilityHidden(true)
            }
            // Above the lists (UI rule: long lists at the bottom of the page).
            Section {
                Toggle("Liquid Glass", isOn: liquidGlass)
                    .accessibilityIdentifier("liquidGlass")
            } footer: {
                Text("""
                    \(library.theme(isDark: isDark).displayName): glass keys over Apple's keyboard background, \
                    light or dark with the iPhone, like Apple's keyboard; off, the theme's own \
                    background and solid keys. On by default for most built-in themes.
                    """)
            }
            Section {
                ForEach(KeyboardTheme.presets) { row($0) }
            } header: {
                Text("Built in")
            } footer: {
                Text("""
                    Colors from Solarized (Ethan Schoonover), gruvbox (Pavel Pertsev), Nord (Sven Greb) \
                    and Dracula (Dracula Theme), used under the MIT License; see About. A few \
                    in-between key shades are Cursive's. Cursive isn't affiliated with these projects.
                    """)
            }
            Section {
                ForEach(library.custom) { theme in
                    row(theme)
                        .swipeActions {
                            Button("Delete", role: .destructive) {
                                library.remove(id: theme.id)
                            }
                        }
                }
                Button("New Theme", systemImage: "plus") {
                    let copy = library.addCopy(of: library.theme(isDark: isDark))
                    library.setThemeID(copy.id, isDark: isDark)
                    editingID = copy.id
                }
                .accessibilityIdentifier("newTheme")
            } header: {
                Text("My themes")
            } footer: {
                Text("A new theme starts as a copy of the one selected here. Built-in themes can't be changed.")
            }
        }
        .navigationTitle(isDark ? "Dark Mode" : "Light Mode")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $editingID) { id in
            ThemeEditorView(library: $library, themeID: id, settings: settings)
        }
    }

    /// The selected theme's Liquid Glass (user, 2026-11-24; was two switches, the background
    /// and the keys).
    private var liquidGlass: Binding<Bool> {
        Binding(
            get: { library.theme(isDark: isDark).liquidGlass },
            set: { library.setLiquidGlass($0, themeID: library.themeID(isDark: isDark)) }
        )
    }

    private func row(_ theme: KeyboardTheme) -> some View {
        HStack(spacing: 12) {
            Button {
                library.setThemeID(theme.id, isDark: isDark)
            } label: {
                HStack(spacing: 12) {
                    ThemeSwatch(theme: theme)
                    Text(theme.displayName)
                        .foregroundStyle(.primary)
                    Spacer()
                    if library.themeID(isDark: isDark) == theme.id {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .accessibilityLabel("Selected")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(library.themeID(isDark: isDark) == theme.id ? .isSelected : [])
            if !theme.isPreset {
                Button("Edit \(theme.name)", systemImage: "slider.horizontal.3") {
                    editingID = theme.id
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
        }
        .accessibilityIdentifier("theme-\(theme.name)")
    }
}

/// Edits one of the user's themes, with the real keyboard drawn above the colors.
struct ThemeEditorView: View {
    @Binding var library: ThemeLibrary
    let themeID: String
    var settings: KeyboardSettings = .load()
    @Environment(\.dismiss) private var dismiss
    @State private var isConfirmingDelete = false

    var body: some View {
        if let index = library.custom.firstIndex(where: { $0.id == themeID }) {
            editor($library.custom[index])
        } else {
            ContentUnavailableView("Theme Deleted", systemImage: "paintpalette")
        }
    }

    private func editor(_ theme: Binding<KeyboardTheme>) -> some View {
        Form {
            Section {
                KeyboardPreview(
                    theme: theme.wrappedValue, language: settings.primaryLanguage,
                    layout: settings.layout(for: settings.primaryLanguage)
                )
                .frame(height: KeyboardView.preferredHeight(isLandscape: false))
                .listRowInsets(EdgeInsets())
                .accessibilityHidden(true)
            }
            Section("Name") {
                TextField("Name", text: theme.name)
                    .accessibilityIdentifier("themeName")
            }
            Section {
                ForEach(KeyboardTheme.Role.allCases, id: \.self) { role in
                    ColorPicker(role.title, selection: color(theme, role), supportsOpacity: role == .barText)
                }
            } header: {
                Text("Colors")
            } footer: {
                Text(colorsFooter(theme.wrappedValue))
            }
            Section {
                Toggle("Use in Light Mode", isOn: use(theme.wrappedValue, isDark: false))
                Toggle("Use in Dark Mode", isOn: use(theme.wrappedValue, isDark: true))
            }
            Section {
                Button("Duplicate Theme") {
                    library.addCopy(of: theme.wrappedValue)
                }
                Button("Delete Theme", role: .destructive) {
                    isConfirmingDelete = true
                }
                .confirmationDialog(
                    "Delete “\(theme.wrappedValue.name)”?", isPresented: $isConfirmingDelete,
                    titleVisibility: .visible
                ) {
                    Button("Delete Theme", role: .destructive) {
                        let id = themeID
                        dismiss()
                        library.remove(id: id)
                    }
                } message: {
                    Text("This can't be undone.")
                }
            }
        }
        .navigationTitle(theme.wrappedValue.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func color(_ theme: Binding<KeyboardTheme>, _ role: KeyboardTheme.Role) -> Binding<Color> {
        Binding {
            Color(uiColor: theme.wrappedValue[role].uiColor)
        } set: { newValue in
            var color = ThemeColor(UIColor(newValue))
            if role != .barText {
                color.alpha = 1
            }
            theme.wrappedValue[role] = color
        }
    }

    private func use(_ theme: KeyboardTheme, isDark: Bool) -> Binding<Bool> {
        Binding {
            library.themeID(isDark: isDark) == theme.id
        } set: { isOn in
            // Turning it off goes back to that appearance's default theme.
            library.setThemeID(isOn ? theme.id : ThemeLibrary.defaultThemeID(isDark: isDark), isDark: isDark)
        }
    }

    private func colorsFooter(_ theme: KeyboardTheme) -> String {
        var text = String(localized: """
            Suggestions colors the other words in the bar and the keyboard's hints, and \
            can be see-through. Accent colors the swipe trail and switches.
            """, bundle: AppStrings.bundle)
        let warnings = ThemeContrast.warnings(for: theme)
        if !warnings.isEmpty {
            let list = warnings.joined(separator: "; ")
            text += "\n\n" + String(
                localized: "Hard to read: \(list). Aim for at least 4.5:1.",
                bundle: AppStrings.bundle
            )
        }
        return text
    }
}

/// Text colors that are hard to read on what they're drawn over (WCAG contrast ratio).
enum ThemeContrast {
    static let minimum = 4.5

    static func warnings(for theme: KeyboardTheme) -> [String] {
        let background = theme[.background]
        let pairs = [
            Pair(
                name: String(localized: "key labels on letter keys", bundle: AppStrings.bundle),
                text: theme[.keyText],
                fill: theme[.keyFill]
            ),
            Pair(
                name: String(localized: "key labels on other keys", bundle: AppStrings.bundle),
                text: theme[.keyText],
                fill: theme[.specialKeyFill]
            ),
            Pair(
                name: String(localized: "suggestions on the background", bundle: AppStrings.bundle),
                text: theme[.barText],
                fill: background
            ),
        ]
        return pairs.compactMap { pair in
            let fill = pair.fill.composited(over: background)
            let ratio = ThemeColor.contrast(pair.text.composited(over: fill), fill)
            let formatted = ratio.formatted(.number.precision(.fractionLength(1)))
            return ratio < minimum ? "\(pair.name) (\(formatted):1)" : nil
        }
    }

    private struct Pair {
        var name: String
        var text: ThemeColor
        var fill: ThemeColor
    }
}

/// A small sample of a theme: two keys on its background.
struct ThemeSwatch: View {
    let theme: KeyboardTheme

    var body: some View {
        HStack(spacing: 3) {
            key(fill: .keyFill, label: "a")
            key(fill: .specialKeyFill, label: nil)
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 6).fill(color(.background)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.3)))
        .overlay(alignment: .bottom) {
            Capsule()
                .fill(color(.accent))
                .frame(width: 20, height: 3)
                .offset(y: -2)
        }
        .accessibilityHidden(true)
    }

    private func key(fill: KeyboardTheme.Role, label: String?) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(color(fill))
            .frame(width: 20, height: 24)
            .overlay {
                if let label {
                    Text(label)
                        .font(.system(size: 14))
                        .foregroundStyle(color(.keyText))
                } else {
                    Image(systemName: "delete.left")
                        .font(.system(size: 9))
                        .foregroundStyle(color(.keyText))
                }
            }
    }

    private func color(_ role: KeyboardTheme.Role) -> Color {
        Color(uiColor: theme[role].uiColor)
    }
}
