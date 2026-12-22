import Foundation
import SuguChinese

/// Repacks the released reranking model (ONNX Runtime's format, uint8
/// weights) into the file Sugu's own runtime maps, weight for weight.
enum BuildTransformer {
    /// `model.json`, released beside the weights.
    private struct Configuration: Decodable {
        var layers: Int
        var heads: Int
        var width: Int
        var max_positions: Int
        var attribution: String
    }

    private struct Vocabulary: Decodable {
        var tokens: [String]
    }

    enum BuildError: Error {
        case missing(String)
        case unexpectedShape(String)
    }

    static func run(directory: URL, output: URL) throws {
        let decoder = JSONDecoder()
        let configuration = try decoder.decode(Configuration.self, from: Data(contentsOf: directory.appendingPathComponent("model.json")))
        let vocabulary = try decoder.decode(Vocabulary.self, from: Data(contentsOf: directory.appendingPathComponent("vocab.json")))
        let model = try ONNXRuntimeModel(contentsOf: directory.appendingPathComponent("lm_step.ort"))
        let width = configuration.width

        func tensor(_ name: String) throws -> ONNXRuntimeModel.Tensor {
            guard let tensor = model.tensors[name] else { throw BuildError.missing(name) }
            return tensor
        }
        func floats(_ name: String, count: Int) throws -> [Float] {
            let values = try tensor(name).floats
            guard values.count == count else { throw BuildError.unexpectedShape(name) }
            return values
        }
        func matrix(_ name: String, inputs: Int, outputs: Int, quantizedAs scaleName: String? = nil) throws -> TransformerFile.Matrix {
            let values = try tensor("\(name)_quantized"), scale = try tensor("\(scaleName ?? name)_scale"), zero = try tensor("\(scaleName ?? name)_zero_point")
            guard values.dimensions == [inputs, outputs], values.type == .uint8, values.bytes.count == inputs * outputs, scale.floats.count == 1, zero.bytes.count == 1 else { throw BuildError.unexpectedShape(name) }
            return .init(inputs: inputs, outputs: outputs, values: values.bytes, scale: scale.floats[0], zeroPoint: Int(zero.bytes[0]))
        }

        // The exporter names the products' weights by number, in the order
        // the graph runs them: four for each layer, then the predictions'.
        let products = model.tensors.keys.compactMap { name -> (number: Int, name: String)? in
            guard name.hasPrefix("onnx::MatMul_"), name.hasSuffix("_quantized") else { return nil }
            let base = name.dropLast("_quantized".count)
            return Int(base.dropFirst("onnx::MatMul_".count)).map { ($0, String(base)) }
        }.sorted { $0.number < $1.number }.map(\.name)
        guard products.count == configuration.layers * 4 + 1 else { throw BuildError.missing("onnx::MatMul") }

        let layers = try (0..<configuration.layers).map { layer in
            let prefix = "model.blocks.\(layer)."
            return TransformerFile.Layer(
                norm1: try floats(prefix + "ln1.weight", count: width), norm1Bias: try floats(prefix + "ln1.bias", count: width),
                queryKeyValue: try matrix(products[layer * 4], inputs: width, outputs: 3 * width),
                queryKeyValueBias: try floats(prefix + "qkv.bias", count: 3 * width),
                projection: try matrix(products[layer * 4 + 1], inputs: width, outputs: width),
                projectionBias: try floats(prefix + "proj.bias", count: width),
                norm2: try floats(prefix + "ln2.weight", count: width), norm2Bias: try floats(prefix + "ln2.bias", count: width),
                up: try matrix(products[layer * 4 + 2], inputs: width, outputs: 4 * width),
                upBias: try floats(prefix + "mlp.0.bias", count: 4 * width),
                down: try matrix(products[layer * 4 + 3], inputs: 4 * width, outputs: width),
                downBias: try floats(prefix + "mlp.2.bias", count: width)
            )
        }
        // The one float constant added to every embedding: the segment's.
        guard let segment = model.tensors.first(where: { $0.key.hasPrefix("onnx::Add_") && $0.value.type == .float })?.value.floats, segment.count == width else {
            throw BuildError.missing("segment vector")
        }
        let table = try matrix("model.positions.weight", inputs: configuration.max_positions, outputs: width)
        let positions = (0..<configuration.max_positions).map { position in
            (0..<width).map { table.scale * Float(Int(table.values[position * width + $0]) - table.zeroPoint) + segment[$0] }
        }
        let file = TransformerFile(
            heads: configuration.heads,
            characters: vocabulary.tokens.map { $0.unicodeScalars.count == 1 ? $0.unicodeScalars.first : nil },
            embeddings: try matrix(products[configuration.layers * 4], inputs: width, outputs: vocabulary.tokens.count),
            positions: positions,
            layers: layers,
            norm: try floats("model.ln_f.weight", count: width),
            normBias: try floats("model.ln_f.bias", count: width),
            attribution: configuration.attribution
        )
        let data = file.data()
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: output, options: .atomic)
        print("transformer: \(configuration.layers) layers of \(width), \(vocabulary.tokens.count) characters, \(String(format: "%.1f", Double(data.count) / 1_048_576)) MB")
    }
}
