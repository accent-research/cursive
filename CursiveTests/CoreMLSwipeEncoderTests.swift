import CoreML
@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Cursive's Core ML encoder as bundled with the keyboard (`scripts/export-cursive-encoder.sh`),
/// decoding synthetic swipes through the key centres. Skipped when the model isn't installed.
@MainActor
struct CoreMLSwipeEncoderTests {
    nonisolated static let appex = Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex")
    nonisolated static let modelURL = appex.flatMap { Bundle(url: $0)?.url(
        forResource: "CursiveEncoder",
        withExtension: "mlmodelc"
    ) }
    /// The device timing/plan harnesses (roadmap 1.2.1): off in PR runs, on with
    /// `CURSIVE_COREML_BENCH` set.
    nonisolated static let coreMLBench = ProcessInfo.processInfo.environment["CURSIVE_COREML_BENCH"] != nil

    @Test(.enabled(if: modelURL != nil))
    func decoderReadsSwipesWithTheCoreMLEncoder() throws {
        let appex = try #require(Self.appex)
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let decoder = try #require(TestModels.engine(lexicon: lexicon))
        let view = KeyboardView(theme: .amber)
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        view.layoutIfNeeded()
        let keys = view.swipeKeys()
        let centres = Dictionary(keys.map { ($0.label, CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }) { a, _ in a }
        func swipe(_ word: String) -> SwipePath {
            var points: [SwipePoint] = []
            let letters = word.map { centres[String($0)] ?? .zero }
            for (from, to) in zip(letters, letters.dropFirst()) {
                for step in 0 ..< 8 {
                    let t = Double(step) / 8
                    points.append(SwipePoint(
                        x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t,
                        time: Double(points.count) * 0.012
                    ))
                }
            }
            return SwipePath(points: points, width: 430, height: 230)
        }
        for word in ["hello", "world", "keyboard", "people", "thanks"] {
            #expect(decoder.decode(swipe(word), keys: keys, context: []).first == word, "\(word)")
        }
        let timing = try #require(decoder.lastTiming)
        print(String(format: "COREML encoder %.2f ms", timing.inference))
    }
}

/// Which compute unit Core ML plans for each operation of our encoder (`MLComputePlan`), weighted
/// by its cost estimate. Meaningful on the device: run with `-destination id=<device>`.
struct CoreMLComputePlanTests {
    @Test(
        .enabled(if: CoreMLSwipeEncoderTests.modelURL != nil && CoreMLSwipeEncoderTests.coreMLBench),
        arguments: ["all", "cpuAndGPU"]
    )
    func reportComputeUnits(setting: String) async throws {
        let url = try #require(CoreMLSwipeEncoderTests.modelURL)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = setting == "all" ? .all : .cpuAndGPU
        print("COMPUTEPLAN setting \(setting)")
        let plan = try await MLComputePlan.load(contentsOf: url, configuration: configuration)
        guard case let .program(program) = plan.modelStructure, let main = program.functions["main"] else {
            Issue.record("not an ML Program")
            return
        }
        var counts: [String: Int] = [:]
        var cost: [String: Double] = [:]
        var supportsNE = 0
        var byType: [String: Double] = [:]
        for operation in main.block.operations {
            guard let usage = plan.deviceUsage(for: operation) else { continue }
            let name = switch usage.preferred {
            case .cpu: "CPU"
            case .gpu: "GPU"
            case .neuralEngine: "Neural Engine"
            @unknown default: "other"
            }
            counts[name, default: 0] += 1
            cost[name, default: 0] += plan.estimatedCost(of: operation)?.weight ?? 0
            let key = "\(name) \(operation.operatorName)"
            byType[key, default: 0] += plan.estimatedCost(of: operation)?.weight ?? 0
            if usage.supported.contains(where: {
                if case .neuralEngine = $0 {
                    true
                } else {
                    false
                }
            }) {
                supportsNE += 1
            }
        }
        let total = counts.values.reduce(0, +)
        for (name, count) in counts.sorted(by: { $0.key < $1.key }) {
            print(String(
                format: "COMPUTEPLAN %@: %d of %d ops, %.1f %% of estimated cost",
                name,
                count,
                total,
                100 * (cost[name] ?? 0)
            ))
        }
        print("COMPUTEPLAN ops that could run on the Neural Engine: \(supportsNE) of \(total)")
        for (key, weight) in byType.sorted(by: { $0.value > $1.value }).prefix(12) {
            print(String(format: "COMPUTEPLAN cost %.1f %%: %@", 100 * weight, key))
        }
    }
}

/// Load and prediction times of our encoder per compute-unit setting, each from a fresh copy of
/// the model (a new path, so Core ML can't reuse a compiled cache). Meaningful on the device.
struct CoreMLComputeUnitTimingTests {
    @Test(.enabled(if: CoreMLSwipeEncoderTests.modelURL != nil && CoreMLSwipeEncoderTests.coreMLBench))
    func timeEachComputeUnitSetting() throws {
        let source = try #require(CoreMLSwipeEncoderTests.modelURL)
        let settings: [(String, MLComputeUnits)] = [
            ("cpuOnly", .cpuOnly), ("cpuAndNeuralEngine", .cpuAndNeuralEngine), ("all", .all), (
                "cpuAndGPU",
                .cpuAndGPU
            ),
        ]
        var features = [Float](repeating: 0, count: 128)
        for index in 0 ..< 64 {
            features[index] = Float(index) / 64
            features[64 + index] = 0.3 + 0.2 * sin(Float(index) / 8)
        }
        var centres = [Float](repeating: 0, count: 128)
        for key in 0 ..< 26 {
            centres[2 * key] = Float(key % 10) / 10 + 0.05
            centres[2 * key + 1] = Float(key / 10) / 3 + 0.17
        }
        let used = (0 ..< 64).map { $0 < 26 }
        for (name, units) in settings {
            for run in ["fresh path", "same path again"] {
                let copy = FileManager.default.temporaryDirectory.appending(path: "enc-\(name).mlmodelc")
                if run == "fresh path" {
                    try? FileManager.default.removeItem(at: copy)
                    try FileManager.default.copyItem(at: source, to: copy)
                }
                let start = ProcessInfo.processInfo.systemUptime
                // The initialiser loads and runs one warm-up prediction.
                let encoder = try #require(CoreMLSwipeEncoder(compiledModelURL: copy, computeUnits: units))
                let loadMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
                var times: [Double] = []
                for _ in 0 ..< 300 {
                    let t = ProcessInfo.processInfo.systemUptime
                    _ = encoder.run(features: features, centres: centres, used: used)
                    times.append((ProcessInfo.processInfo.systemUptime - t) * 1000)
                }
                times.sort()
                print(String(
                    format: "COREML-UNITS %@ (%@): load+warm-up %.1f ms, predict p50 %.3f ms, p95 %.3f ms",
                    name, run, loadMs, times[150], times[285]
                ))
            }
        }
    }

    /// The one operation the Neural Engine can't run.
    @Test(.enabled(if: CoreMLSwipeEncoderTests.modelURL != nil && CoreMLSwipeEncoderTests.coreMLBench))
    func listOperationsTheNeuralEngineCantRun() async throws {
        let url = try #require(CoreMLSwipeEncoderTests.modelURL)
        let plan = try await MLComputePlan.load(contentsOf: url, configuration: MLModelConfiguration())
        guard case let .program(program) = plan.modelStructure, let main = program.functions["main"] else { return }
        for operation in main.block.operations {
            guard let usage = plan.deviceUsage(for: operation) else { continue }
            let onNE = usage.supported.contains {
                if case .neuralEngine = $0 {
                    true
                } else {
                    false
                }
            }
            if !onNE {
                print("COREML-NOT-NE \(operation.operatorName) outputs \(operation.outputs.map(\.name))")
            }
        }
    }
}
