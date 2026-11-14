import AudioToolbox
import CoreHaptics

/// The tap felt when a finger lands on a key (`KeyHaptics`). Light and Firm play system sounds
/// that tap the Taptic Engine; Adjustable plays a Core Haptics transient at the set intensity,
/// to match the system keyboard's lighter tap (user, 2026-11-14). Whether Core Haptics plays in
/// a keyboard without Full Access is a device test; if the engine fails it stays silent.
@MainActor
final class KeyTapHaptics {
    private var engine: CHHapticEngine?
    private var engineFailed = false

    func play(_ haptics: KeyHaptics, strength: Double) {
        if let sound = haptics.systemSoundID {
            AudioServicesPlaySystemSound(sound)
            return
        }
        guard haptics == .adjustable, let engine = startedEngine() else { return }
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(strength)),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.8),
            ],
            relativeTime: 0
        )
        do {
            let player = try engine.makePlayer(with: CHHapticPattern(events: [event], parameters: []))
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Restart on the next tap (the system stops the engine when it isn't needed).
            self.engine = nil
        }
    }

    /// Stops the engine, e.g. when the keyboard goes away.
    func stop() {
        engine?.stop()
        engine = nil
    }

    private func startedEngine() -> CHHapticEngine? {
        if let engine { return engine }
        guard !engineFailed, CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return nil }
        do {
            let engine = try CHHapticEngine()
            engine.isAutoShutdownEnabled = true
            engine.playsHapticsOnly = true
            engine.stoppedHandler = { [weak self] _ in
                Task { @MainActor in self?.engine = nil }
            }
            engine.resetHandler = { [weak self] in
                Task { @MainActor in self?.engine = nil }
            }
            try engine.start()
            self.engine = engine
            return engine
        } catch {
            engineFailed = true
            return nil
        }
    }
}
