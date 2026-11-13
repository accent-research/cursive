@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Cursive's Core ML encoder as bundled with the keyboard (`scripts/export-cursive-encoder.sh`),
/// decoding synthetic swipes through the key centres. Skipped when the model isn't installed.
@MainActor
struct CoreMLSwipeEncoderTests {
    nonisolated static let appex = Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex")
    nonisolated static let modelURL = appex.flatMap { Bundle(url: $0)?.url(forResource: "CursiveEncoder", withExtension: "mlmodelc") }

    @Test(.enabled(if: modelURL != nil))
    func decoderReadsSwipesWithTheCoreMLEncoder() throws {
        let appex = try #require(Self.appex)
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let decoder = try #require(FUTOSwipeDecoder(
            encoderPath: appex.appending(path: "honorable_sturgeon_fp32.pte").path, lexicon: lexicon, contextModel: nil
        ))
        let url = try #require(Self.modelURL)
        let encoder = CoreMLSwipeEncoder(compiledModelURL: url)
        #expect(encoder != nil)
        decoder.coreMLEncoder = encoder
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
                        x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t, time: Double(points.count) * 0.012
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

import CoreML

/// Which compute unit Core ML plans for each operation of our encoder (`MLComputePlan`), weighted
/// by its cost estimate. Meaningful on the device: run with `-destination id=<device>`.
struct CoreMLComputePlanTests {
    @Test(.enabled(if: CoreMLSwipeEncoderTests.modelURL != nil))
    func reportComputeUnits() async throws {
        let url = try #require(CoreMLSwipeEncoderTests.modelURL)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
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
            if usage.supported.contains(where: { if case .neuralEngine = $0 { true } else { false } }) {
                supportsNE += 1
            }
        }
        let total = counts.values.reduce(0, +)
        for (name, count) in counts.sorted(by: { $0.key < $1.key }) {
            print(String(format: "COMPUTEPLAN %@: %d of %d ops, %.1f %% of estimated cost", name, count, total, 100 * (cost[name] ?? 0)))
        }
        print("COMPUTEPLAN ops that could run on the Neural Engine: \(supportsNE) of \(total)")
        for (key, weight) in byType.sorted(by: { $0.value > $1.value }).prefix(12) {
            print(String(format: "COMPUTEPLAN cost %.1f %%: %@", 100 * weight, key))
        }
    }
}
