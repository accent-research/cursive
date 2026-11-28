import CoreML
@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Time and memory of context models by size and precision, run on the phone
/// (`scripts/benchmark-context-models.sh`; `docs/training-plan.md` → Neural context model for 0.5).
/// The models are `training/cursive_train/lm_bench.py`'s random-weight copies, bundled only for
/// the run (`CursiveTests/ContextBenchmark/`, gitignored), so the test skips when there are none.
/// Each model in turn, smallest first, Core ML CPU only as the keyboard runs it: load time, first
/// call, p50/p95 of 200 calls on sentences of 1–16 words, and this process's footprint after
/// loading, after the calls and after letting go of the model. One `BENCH` line per model.
/// Memory is only clean when each model runs in a fresh process: the script passes one name at a
/// time in `CURSIVE_BENCH_MODEL` (all of them in one process otherwise).
struct ContextModelBenchmarkTests {
    nonisolated static let only = ProcessInfo.processInfo.environment["CURSIVE_BENCH_MODEL"]
    nonisolated static let models: [URL] = {
        let bundle = Bundle.main.builtInPlugInsURL?.appending(path: "CursiveTests.xctest")
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey]
        let files = bundle.flatMap {
            try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: keys)
        } ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("Bench") && $0.pathExtension == "mlmodelc" }
            .filter { only == nil || $0.deletingPathExtension().lastPathComponent == only }
            .sorted { size(of: $0) < size(of: $1) }
    }()

    nonisolated static func size(of folder: URL) -> Int {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        return (files?.allObjects as? [URL] ?? []).reduce(0) {
            $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    @Test(.enabled(if: !models.isEmpty))
    func timeAndMemoryBySize() throws {
        print("BENCH model\tMB_file\tload_ms\tfirst_ms\tp50_ms\tp95_ms"
            + "\tMB_before\tMB_after_load\tMB_after_calls\tMB_retained")
        for url in Self.models {
            try measure(url)
        }
    }

    private func measure(_ url: URL) throws {
        let name = url.deletingPathExtension().lastPathComponent
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let before = MemoryFootprint.megabytes()
        var loaded = 0.0, called = 0.0, loadTime = 0.0, first = 0.0
        var times: [Double] = []
        try autoreleasepool {
            var start = ProcessInfo.processInfo.systemUptime
            let model = try MLModel(contentsOf: url, configuration: configuration)
            loadTime = ProcessInfo.processInfo.systemUptime - start
            loaded = MemoryFootprint.megabytes()
            let tokens = try MLMultiArray(shape: [1, 16], dataType: .int32)
            var generator = SystemRandomNumberGenerator()
            for call in 0 ..< 201 {
                let words = 1 + call % 16
                for slot in 0 ..< 16 {
                    let value: Int32 = slot < 16 - words ? 0
                        : slot == 16 - words ? 1 : Int32.random(in: 3 ..< 32768, using: &generator)
                    tokens[slot] = NSNumber(value: value)
                }
                let input = try MLDictionaryFeatureProvider(dictionary: ["tokens": MLFeatureValue(multiArray: tokens)])
                start = ProcessInfo.processInfo.systemUptime
                let output = try model.prediction(from: input)
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                #expect(output.featureValue(for: "log_probs")?.multiArrayValue?.count == 32768)
                if call == 0 { first = elapsed } else { times.append(elapsed) }
            }
            called = MemoryFootprint.megabytes()
        }
        let after = MemoryFootprint.megabytes()
        times.sort()
        let millis = { (seconds: Double) in String(format: "%.2f", 1000 * seconds) }
        let megabytes = { (value: Double) in String(format: "%.1f", value) }
        print("BENCH \(name)\t\(megabytes(Double(Self.size(of: url)) / 1e6))\t\(millis(loadTime))\t\(millis(first))\t"
            + "\(millis(times[times.count / 2]))\t\(millis(times[times.count * 95 / 100]))\t\(megabytes(before))\t"
            + "\(megabytes(loaded - before))\t\(megabytes(called - before))\t\(megabytes(after - before))")
    }
}
