import Foundation

/// Stands in for the swipe decoder while its models load in the background (after a reboot Core
/// ML compiles the encoder for the device, ~800 ms on the iPhone 14 Pro Max, 2026-11-13). A swipe
/// that arrives meanwhile waits for the real decoder instead of going to another model, so the
/// keyboard reads every swipe with the same model; that only happens in the first second after
/// the first keyboard open after a reboot.
public final nonisolated class PendingSwipeDecoder: SwipeDecoder, @unchecked Sendable {
    private let condition = NSCondition()
    private var engine: SwipeDecoderEngine?
    private var failed = false
    /// How long a swipe waits for the models before giving up (no words for it).
    static let maxWait: TimeInterval = 5

    public init() {}

    /// The loaded decoder, or nil if loading failed.
    public func finish(with engine: SwipeDecoderEngine?) {
        condition.lock()
        self.engine = engine
        failed = engine == nil
        condition.broadcast()
        condition.unlock()
    }

    public func decode(_ path: SwipePath, keys: [SwipeKey], context: [String]) -> [String] {
        condition.lock()
        let deadline = Date(timeIntervalSinceNow: Self.maxWait)
        while engine == nil, !failed, condition.wait(until: deadline) {}
        let engine = engine
        condition.unlock()
        return engine?.decode(path, keys: keys, context: context) ?? []
    }

    public func cancelPreviews() {
        condition.lock()
        let engine = engine
        condition.unlock()
        engine?.cancelPreviews()
    }

    /// Nothing until the models have loaded (a preview never waits).
    public func preview(_ path: SwipePath, keys: [SwipeKey], context: [String]) -> [String] {
        condition.lock()
        let engine = engine
        condition.unlock()
        return engine?.preview(path, keys: keys, context: context) ?? []
    }
}
