import CoreML
import Foundation

// What the player needs from a network, so that its decisions can be tested
// without one.
struct KataOutput {
    // Probability per point, softmaxed over the moves legal under simple ko
    // and no suicide (the way the network masks itself); 0 elsewhere.
    var policy: [Float]
    var pass: Float
    var winForMover: Float
    // From the mover's point of view, -1...1.
    var ownership: [Float]
    // How many points the mover is expected to be ahead by (behind, when
    // negative), komi included. Only the main network's is meaningful.
    var leadForMover: Float = 0
}

protocol KataEvaluating {
    func evaluate(_ input: KataInput, board: KataBoard, next: KataColour) throws -> KataOutput
}

enum KataNetworkError: LocalizedError {
    case missingOutput(String)

    var errorDescription: String? {
        switch self {
        case let .missingOutput(name):
            return "The network gave no \(name)."
        }
    }
}

// One converted KataGo network, run by Core ML on the GPU.
//
// Never the Neural Engine: on an iPhone 14 compiling a network for it did not
// finish in ten minutes, and on an iPhone XR it ran four times slower than the
// GPU. Measured, not assumed; see the notes in scripts/katago/README.md.
//
// The model is converted for a 19x19 frame and serves every board size: a
// smaller board sits in the corner and the rest is masked off, which gave
// identical answers to models converted per size.
//
// Not thread-safe: one caller at a time, off the main thread.
final class KataCoreMLNetwork: KataEvaluating {
    static let frame = 19

    private let model: MLModel
    private let isHuman: Bool

    /// `url` is a compiled model (`.mlmodelc`, what Xcode puts in the app) or,
    /// for tools and tests, a `.mlpackage`, which is compiled on the spot.
    init(url: URL, isHuman: Bool) throws {
        let compiled = url.pathExtension == "mlpackage" ? try MLModel.compileModel(at: url) : url
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndGPU
        model = try MLModel(contentsOf: compiled, configuration: configuration)
        self.isHuman = isHuman
    }

    private func array(_ shape: [Int], _ values: [Float]) throws -> MLMultiArray {
        let a = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
        values.withUnsafeBufferPointer { source in
            a.dataPointer.copyMemory(from: source.baseAddress!, byteCount: values.count * MemoryLayout<Float>.size)
        }
        return a
    }

    // Core ML pads the rows of its outputs, so they are read through their
    // strides into plain row-major order.
    private func floats(_ a: MLMultiArray) -> [Float] {
        let shape = a.shape.map { $0.intValue }, strides = a.strides.map { $0.intValue }
        precondition(a.dataType == .float32)
        let source = a.dataPointer.assumingMemoryBound(to: Float.self)
        var out = [Float](repeating: 0, count: a.count)
        for i in 0..<a.count {
            var rest = i, offset = 0
            for d in stride(from: shape.count - 1, through: 0, by: -1) {
                offset += (rest % shape[d]) * strides[d]
                rest /= shape[d]
            }
            out[i] = source[offset]
        }
        return out
    }

    // Copies a board's planes into the top-left corner of the frame.
    private func padded(_ values: [Float], planes: Int, from n: Int) -> [Float] {
        let s = Self.frame
        if n == s { return values }
        var out = [Float](repeating: 0, count: planes * s * s)
        for c in 0..<planes {
            for y in 0..<n {
                for x in 0..<n { out[c * s * s + y * s + x] = values[c * n * n + y * n + x] }
            }
        }
        return out
    }

    func evaluate(_ input: KataInput, board: KataBoard, next: KataColour) throws -> KataOutput {
        let s = Self.frame, n = board.size
        var mask = [Float](repeating: 0, count: s * s)
        for y in 0..<n { for x in 0..<n { mask[y * s + x] = 1 } }

        var features: [String: MLFeatureValue] = [
            "spatial_input": MLFeatureValue(multiArray: try array([1, 22, s, s], padded(input.spatial, planes: 22, from: n))),
            "global_input": MLFeatureValue(multiArray: try array([1, 19], input.global)),
            "input_mask": MLFeatureValue(multiArray: try array([1, 1, s, s], mask)),
        ]
        if isHuman { features["meta_input"] = MLFeatureValue(multiArray: try array([1, 192], input.meta)) }
        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: features))

        func output(_ name: String) throws -> [Float] {
            guard let array = out.featureValue(for: name)?.multiArrayValue else { throw KataNetworkError.missingOutput(name) }
            return floats(array)
        }
        let policyAll = try output("policy_p2_conv")  // channel 0 is the policy
        let passLogit = try output("policy_pass")[0]
        let value = try output("value_v3_bias")
        let ownershipAll = try output("value_ownership_conv")
        // KataGo's "miscvalue": channel 2 is the lead, scaled by its default
        // multiplier of 20 (checked against KataGo's own numbers).
        let scoreValues = try output("value_sv3_bias")

        func logit(_ p: Int) -> Float { policyAll[(p / n) * s + (p % n)] }

        // Softmax over the legal points and pass.
        var legal = [Bool](repeating: false, count: n * n)
        var peak = passLogit
        for p in 0..<(n * n) where board.isLegal(next, p) {
            legal[p] = true
            peak = max(peak, logit(p))
        }
        var policy = [Float](repeating: 0, count: n * n)
        var total = exp(passLogit - peak)
        for p in 0..<(n * n) where legal[p] {
            policy[p] = exp(logit(p) - peak)
            total += policy[p]
        }
        for p in 0..<(n * n) { policy[p] /= total }

        let top = max(value[0], value[1], value[2])
        let e = value.map { exp($0 - top) }
        var ownership = [Float](repeating: 0, count: n * n)
        for p in 0..<(n * n) { ownership[p] = tanh(ownershipAll[(p / n) * s + (p % n)]) }

        return KataOutput(
            policy: policy,
            pass: exp(passLogit - peak) / total,
            winForMover: e[0] / (e[0] + e[1] + e[2]),
            ownership: ownership,
            leadForMover: scoreValues[2] * 20
        )
    }
}
