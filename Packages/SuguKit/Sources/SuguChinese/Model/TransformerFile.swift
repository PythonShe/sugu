import Foundation

/// The weights of a character transformer, and the file the runtime maps
/// them from (`CSuguTransformer/format.h`).
public struct TransformerFile {
    /// Weights as released, `scale * (value - zeroPoint)`: a row for each
    /// input, a column for each output.
    public struct Matrix {
        public var inputs: Int
        public var outputs: Int
        public var values: [UInt8]
        public var scale: Float
        public var zeroPoint: Int

        public init(inputs: Int, outputs: Int, values: [UInt8], scale: Float, zeroPoint: Int) {
            precondition(values.count == inputs * outputs)
            self.inputs = inputs
            self.outputs = outputs
            self.values = values
            self.scale = scale
            self.zeroPoint = zeroPoint
        }
    }

    /// A linear layer or a norm's gain and bias.
    public struct Layer {
        public var norm1: [Float], norm1Bias: [Float]
        public var queryKeyValue: Matrix, queryKeyValueBias: [Float]
        public var projection: Matrix, projectionBias: [Float]
        public var norm2: [Float], norm2Bias: [Float]
        public var up: Matrix, upBias: [Float]
        public var down: Matrix, downBias: [Float]

        public init(norm1: [Float], norm1Bias: [Float], queryKeyValue: Matrix, queryKeyValueBias: [Float], projection: Matrix, projectionBias: [Float],
                    norm2: [Float], norm2Bias: [Float], up: Matrix, upBias: [Float], down: Matrix, downBias: [Float]) {
            self.norm1 = norm1
            self.norm1Bias = norm1Bias
            self.queryKeyValue = queryKeyValue
            self.queryKeyValueBias = queryKeyValueBias
            self.projection = projection
            self.projectionBias = projectionBias
            self.norm2 = norm2
            self.norm2Bias = norm2Bias
            self.up = up
            self.upBias = upBias
            self.down = down
            self.downBias = downBias
        }
    }

    public var heads: Int
    /// Each token's character; nil for the reserved ones.
    public var characters: [Unicode.Scalar?]
    /// Tokens by width, as outputs by inputs of the prediction.
    public var embeddings: Matrix
    /// A vector for each position, the segment's added in.
    public var positions: [[Float]]
    public var layers: [Layer]
    public var norm: [Float], normBias: [Float]
    /// The credit the training corpora's licenses ask to keep with the
    /// weights.
    public var attribution: String

    public init(heads: Int, characters: [Unicode.Scalar?], embeddings: Matrix, positions: [[Float]], layers: [Layer], norm: [Float], normBias: [Float], attribution: String) {
        self.heads = heads
        self.characters = characters
        self.embeddings = embeddings
        self.positions = positions
        self.layers = layers
        self.norm = norm
        self.normBias = normBias
        self.attribution = attribution
    }

    static let magic: UInt32 = 0x4D54_4753 // "SGTM"
    static let version: UInt32 = 1
    static let alignment = 64
    static let lane = 8

    public func data() -> Data {
        let width = norm.count
        precondition(embeddings.inputs == width && embeddings.outputs == characters.count && width % Self.lane == 0)
        var data = Data()
        func section(_ bytes: UnsafeRawBufferPointer) {
            data.append(Data(count: (Self.alignment - data.count % Self.alignment) % Self.alignment))
            data.append(contentsOf: bytes)
        }
        func write<T: BitwiseCopyable>(_ values: [T]) { values.withUnsafeBytes(section) }
        func write(_ matrix: Matrix) {
            var stored = Int32(128 - matrix.zeroPoint)
            write([matrix.scale])
            withUnsafeBytes(of: &stored) { data.append(contentsOf: $0) }
            let (sums, panels) = Self.pack(matrix)
            write(sums)
            write(panels)
        }
        write([Self.magic, Self.version, UInt32(characters.count), UInt32(layers.count), UInt32(heads), UInt32(width), UInt32(positions.count), 0])
        write(characters.map { $0?.value ?? 0 })
        write(embeddings)
        write(positions.flatMap { $0 })
        for layer in layers {
            write(layer.norm1)
            write(layer.norm1Bias)
            write(layer.queryKeyValue)
            write(layer.queryKeyValueBias)
            write(layer.projection)
            write(layer.projectionBias)
            write(layer.norm2)
            write(layer.norm2Bias)
            write(layer.up)
            write(layer.upBias)
            write(layer.down)
            write(layer.downBias)
        }
        write(norm)
        write(normBias)
        let credit = Array(attribution.utf8)
        write([UInt32(credit.count)])
        data.append(contentsOf: credit)
        return data
    }

    /// Column sums, and the weights in panels of 8 columns by 8 inputs.
    private static func pack(_ matrix: Matrix) -> (sums: [Int32], panels: [Int8]) {
        func padded(_ count: Int) -> Int { (count + lane - 1) / lane * lane }
        let inputs = padded(matrix.inputs)
        var sums = [Int32](repeating: 0, count: padded(matrix.outputs))
        var panels = [Int8](repeating: 0, count: inputs * padded(matrix.outputs))
        for input in 0..<matrix.inputs {
            for output in 0..<matrix.outputs {
                let stored = Int8(Int(matrix.values[input * matrix.outputs + output]) - 128)
                panels[output / lane * lane * inputs + input / lane * lane * lane + output % lane * lane + input % lane] = stored
                sums[output] += Int32(stored)
            }
        }
        return (sums, panels)
    }
}
