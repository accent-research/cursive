import CursiveKeyboardKit
import SwiftUI

/// Live preview, swipe-up capitalization, tap drift, and the swipe trail.
struct SwipingSettingsView: View {
    @Binding var settings: KeyboardSettings

    var body: some View {
        Form {
            if !settings.letterLayout.supportsSwiping {
                Section {
                    Label(
                        String(
                            localized: "The current layout is tap-only. Swipe settings apply to swipeable layouts.",
                            bundle: AppStrings.bundle
                        ),
                        systemImage: "hand.tap"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("swipingTapOnlyBanner")
                }
            }
            Section {
                Toggle("Live preview", isOn: $settings.liveSwipePreview)
                    .accessibilityIdentifier("liveSwipePreviewToggle")
                Toggle("Swipe up to capitalize", isOn: $settings.swipeUpToCapitalize)
                    .accessibilityIdentifier("swipeUpToCapitalizeToggle")
                NavigationLink {
                    SwipeUpTutorialView(settings: $settings)
                } label: {
                    Label("How it works & try it", systemImage: "hand.draw")
                }
                .accessibilityIdentifier("swipingTutorialLink")
            } footer: {
                Text("""
                    While you swipe, the suggestions bar shows, greyed out, the word you'd get if you \
                    let go now. It becomes the real suggestions when you lift your finger. \
                    Swipe up to capitalize lets you slide from a word's first letter up into the \
                    suggestions bar and back onto the keys to capitalize its first letter, loop above \
                    the keys (or dip into the bar twice) for ALL CAPS, or lift above the keys to type \
                    that capital letter.
                    """)
            }

            Section {
                SettingSlider(
                    title: "Swipe start distance", value: $settings.tapDriftThreshold,
                    spec: KeyboardSettings.tapDriftThresholdSpec, step: 0.1, unit: .keyWidths
                )
                .accessibilityIdentifier("tapDriftThresholdSlider")
            } header: {
                Text("Tap drift")
            } footer: {
                Text("""
                    How far a finger must slide before a tap turns into a swipe, long press cancel, \
                    or space-bar cursor drag. Raising this past 1.0 key keeps shaky taps that drift \
                    across a neighboring key from starting a swipe by mistake.
                    """)
            }

            Section {
                SettingSlider(
                    title: "Fade time", value: $settings.trailFadeDuration,
                    spec: KeyboardSettings.trailFadeDurationSpec, step: 0.05, unit: .seconds
                )
                SettingSlider(
                    title: "Width", value: $settings.trailWidth,
                    spec: KeyboardSettings.trailWidthSpec, step: 1, unit: .points
                )
                SettingSlider(
                    title: "Opacity", value: $settings.trailOpacity,
                    spec: KeyboardSettings.trailOpacitySpec, step: 0.05, unit: .percent
                )
            } header: {
                Text("Swipe trail")
            } footer: {
                Text("""
                    The line your finger leaves while swiping, in the theme's accent color. Width is at \
                    the finger; the line narrows to nothing behind it over the fade time.
                    """)
            }
        }
        .navigationTitle("Swiping")
        .navigationBarTitleDisplayMode(.inline)
    }
}
