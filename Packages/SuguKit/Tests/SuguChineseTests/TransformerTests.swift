import Foundation
@testable import SuguChinese
import Testing

/// The runtime against the plain arithmetic it stands for, on a model of
/// random weights small enough to work through directly.
@Suite struct TransformerTests {
    static let vocabulary = 43, width = 24, heads = 3, positions = 20

    static func randomModel(seed: UInt64 = 1, characters: [Unicode.Scalar?]? = nil) -> TransformerFile {
        var generator = Seeded(state: seed)
        func floats(_ count: Int, _ range: ClosedRange<Float>) -> [Float] { (0..<count).map { _ in Float.random(in: range, using: &generator) } }
        func matrix(_ inputs: Int, _ outputs: Int) -> TransformerFile.Matrix {
            .init(inputs: inputs, outputs: outputs, values: (0..<(inputs * outputs)).map { _ in UInt8.random(in: 0...255, using: &generator) },
                  scale: Float.random(in: 0.002...0.004, using: &generator), zeroPoint: Int.random(in: 100...156, using: &generator))
        }
        let layers = (0..<2).map { _ in
            TransformerFile.Layer(norm1: floats(width, 0.5...1.5), norm1Bias: floats(width, -0.2...0.2), queryKeyValue: matrix(width, 3 * width),
                                  queryKeyValueBias: floats(3 * width, -0.2...0.2), projection: matrix(width, width), projectionBias: floats(width, -0.2...0.2),
                                  norm2: floats(width, 0.5...1.5), norm2Bias: floats(width, -0.2...0.2), up: matrix(width, 4 * width),
                                  upBias: floats(4 * width, -0.2...0.2), down: matrix(4 * width, width), downBias: floats(width, -0.2...0.2))
        }
        let known = characters ?? (0..<vocabulary).map { $0 < 3 ? nil : Unicode.Scalar(0x4E00 + UInt32($0)) }
        return TransformerFile(heads: heads, characters: known, embeddings: matrix(width, vocabulary), positions: (0..<positions).map { _ in floats(width, -0.5...0.5) },
                               layers: layers, norm: floats(width, 0.5...1.5), normBias: floats(width, -0.2...0.2), attribution: "Test corpus")
    }

    static func open(_ file: TransformerFile) throws -> CharacterModel {
        let url = try temporaryFile(file.data())
        defer { try? FileManager.default.removeItem(at: url) }
        return try #require(CharacterModel(contentsOf: url))
    }

    /// Every token's log probability after `tokens`, one number at a time.
    static func reference(_ model: TransformerFile, _ tokens: [Int]) -> [Float] {
        let width = model.norm.count, headWidth = width / model.heads
        func weight(_ matrix: TransformerFile.Matrix, _ input: Int, _ output: Int) -> Float {
            matrix.scale * Float(Int(matrix.values[input * matrix.outputs + output]) - matrix.zeroPoint)
        }
        /// The activations rounded to 255 steps of their range, as the
        /// model was released to be run.
        func rounded(_ x: [Float]) -> [Float] {
            let low = min(0, x.min()!), high = max(0, x.max()!), scale = high > low ? (high - low) / 255 : 1
            let zero = (low / scale).rounded(.toNearestOrEven)
            return x.map { min(255, max(0, ($0 / scale).rounded(.toNearestOrEven) - zero)) + zero }.map { $0 * scale }
        }
        func product(_ x: [Float], _ matrix: TransformerFile.Matrix, _ bias: [Float]? = nil, isRounded: Bool = true) -> [Float] {
            let x = isRounded ? rounded(x) : x
            return (0..<matrix.outputs).map { output in x.indices.reduce(bias?[output] ?? 0) { $0 + x[$1] * weight(matrix, $1, output) } }
        }
        func norm(_ x: [Float], _ gain: [Float], _ bias: [Float]) -> [Float] {
            let mean = x.reduce(0, +) / Float(x.count), variance = x.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(x.count)
            return x.indices.map { (x[$0] - mean) / (variance + 1e-5).squareRoot() * gain[$0] + bias[$0] }
        }
        var rows = tokens.enumerated().map { position, token in (0..<width).map { weight(model.embeddings, $0, token) + model.positions[position][$0] } }
        for layer in model.layers {
            let projected = rows.map { product(norm($0, layer.norm1, layer.norm1Bias), layer.queryKeyValue, layer.queryKeyValueBias) }
            for row in rows.indices {
                var attended = [Float](repeating: 0, count: width)
                for head in 0..<model.heads {
                    let place = (head * headWidth)..<((head + 1) * headWidth)
                    let scores = (0...row).map { other in place.reduce(Float(0)) { $0 + projected[row][$1] * projected[other][width + $1] } / Float(headWidth).squareRoot() }
                    let top = scores.max()!, total = scores.reduce(0) { $0 + exp($1 - top) }
                    for (other, score) in scores.enumerated() {
                        for index in place { attended[index] += exp(score - top) / total * projected[other][2 * width + index] }
                    }
                }
                let added = product(attended, layer.projection, layer.projectionBias)
                for index in 0..<width { rows[row][index] += added[index] }
            }
            for row in rows.indices {
                let up = product(norm(rows[row], layer.norm2, layer.norm2Bias), layer.up, layer.upBias).map { $0 * 0.5 * (1 + erf($0 / Float(2).squareRoot())) }
                let added = product(up, layer.down, layer.downBias)
                for index in 0..<width { rows[row][index] += added[index] }
            }
        }
        let state = norm(rows.last!, model.norm, model.normBias)
        let scores = product(state, model.embeddings), top = scores.max()!
        let normalizer = top + log(scores.reduce(0) { $0 + exp($1 - top) })
        // The few tokens asked for are scored without the rounding.
        return product(state, model.embeddings, isRounded: false).map { $0 - normalizer }
    }

    private func predictions(_ tree: TextTree, after node: TextTree.Node) -> [Float] {
        let tokens = (0..<Int32(Self.vocabulary)).map { $0 }
        var result = [Float](repeating: 0, count: tokens.count)
        tokens.withUnsafeBufferPointer { tokens in result.withUnsafeMutableBufferPointer { tree.logProbabilities(of: tokens, after: node, into: $0) } }
        return result
    }

    private func node(_ tokens: [Int32], below tree: TextTree) -> TextTree.Node? {
        let node = tokens.reduce(Optional(tree.root)) { node, token in node.flatMap { tree.child(of: $0, token) } }
        tree.evaluate()
        return node
    }

    private static func difference(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).map { abs($0 - $1) }.max()! }

    @Test(arguments: [1, 3]) func matchesTheArithmetic(threads: Int) throws {
        let file = Self.randomModel(), tree = TextTree(model: try Self.open(file), threads: threads)
        tree.setContext([5, 9, 11, 7])
        #expect(Self.difference(predictions(tree, after: tree.root), Self.reference(file, [2, 5, 9, 11, 7])) < 0.001)
        let last = try #require(node([20, 3, 41, 8], below: tree))
        #expect(Self.difference(predictions(tree, after: last), Self.reference(file, [2, 5, 9, 11, 7, 20, 3, 41, 8])) < 0.001)
    }

    /// Texts side by side do not see each other, and each is read once.
    @Test func branchesAreSeparate() throws {
        let file = Self.randomModel(seed: 2), tree = TextTree(model: try Self.open(file))
        tree.setContext([4])
        let first = tree.child(of: tree.root, 6)!, second = tree.child(of: tree.root, 12)!
        let longer = tree.child(of: first, 12)!
        #expect(tree.child(of: tree.root, 6) == first)
        tree.evaluate()
        #expect(Self.difference(predictions(tree, after: first), Self.reference(file, [2, 4, 6])) < 0.001)
        #expect(Self.difference(predictions(tree, after: second), Self.reference(file, [2, 4, 12])) < 0.001)
        #expect(Self.difference(predictions(tree, after: longer), Self.reference(file, [2, 4, 6, 12])) < 0.001)
        let run = tree.nodesRun
        #expect(tree.child(of: first, 12) == longer)
        tree.evaluate()
        #expect(tree.nodesRun == run)
    }

    /// Text that becomes the context is not read again, and predicts to
    /// the bit what it did, whatever it came from.
    @Test func contextsGrowFromWhatWasRead() throws {
        let model = try Self.open(Self.randomModel(seed: 3)), tree = TextTree(model: model)
        tree.setContext([5, 9])
        let last = try #require(node([11, 7, 30], below: tree))
        _ = node([11, 8], below: tree)
        let expected = predictions(tree, after: last), run = tree.nodesRun
        tree.setContext([5, 9, 11, 7, 30])
        #expect(tree.nodesRun == run)
        #expect(tree.nodeCount == 0)
        #expect(predictions(tree, after: tree.root) == expected)
        let fresh = TextTree(model: model)
        fresh.setContext([5, 9, 11, 7, 30])
        #expect(predictions(fresh, after: fresh.root) == expected)
        // Shorter, longer and different ones read what they must.
        for context: [Int32] in [[5, 9, 11], [5, 9, 11, 40, 3], [], [17], [5, 9, 11, 7, 30]] {
            tree.setContext(context)
            fresh.setContext([1, 1, 1])
            fresh.setContext(context)
            #expect(predictions(tree, after: tree.root) == predictions(fresh, after: fresh.root))
        }
    }

    /// Queued texts that were never read are not taken for ones that were.
    @Test func unreadTextIsNotReused() throws {
        let file = Self.randomModel(seed: 4), tree = TextTree(model: try Self.open(file))
        tree.setContext([5])
        _ = tree.child(of: tree.root, 9)
        tree.setContext([5, 9])
        #expect(Self.difference(predictions(tree, after: tree.root), Self.reference(file, [2, 5, 9])) < 0.001)
    }

    @Test func positionsRunOut() throws {
        let model = try Self.open(Self.randomModel()), tree = TextTree(model: model)
        #expect(model.positions == Self.positions)
        tree.setContext([Int32](repeating: 5, count: Self.positions - 2))
        let last = try #require(tree.child(of: tree.root, 6))
        #expect(tree.child(of: last, 6) == nil)
        // A context longer than the model reads keeps to its room.
        tree.setContext([Int32](repeating: 5, count: Self.positions * 2))
        #expect(tree.child(of: tree.root, 6) == nil)
    }

    @Test func charactersHaveTokens() throws {
        let model = try Self.open(Self.randomModel())
        #expect(model.token(of: Unicode.Scalar(0x4E05)!) == 5)
        #expect(model.token(of: "a") == CharacterModel.unknownToken)
    }

    /// A file cut short or with a broken header is refused.
    @Test func damagedFilesDoNotOpen() throws {
        let data = Self.randomModel().data()
        func opens(_ data: Data) throws -> Bool {
            let url = try temporaryFile(data)
            defer { try? FileManager.default.removeItem(at: url) }
            return CharacterModel(contentsOf: url) != nil
        }
        #expect(try opens(data))
        let credit = "Test corpus".utf8.count + 4
        for length in [0, 3, 31, 32, 200, data.count / 3, data.count / 2, data.count - credit - 64, data.count - 1] { #expect(try !opens(data.prefix(length))) }
        for (offset, value) in [(0, UInt32(7)), (4, 2), (8, 0), (8, 2_000_000), (12, 0), (12, 1000), (16, 5), (16, 0), (20, 9), (24, 1), (24, 1 << 20)] {
            var broken = data
            withUnsafeBytes(of: value.littleEndian) { broken.replaceSubrange(offset..<(offset + 4), with: $0) }
            #expect(try !opens(broken), "\(offset) \(value)")
        }
        #expect(try !opens(data + [0]))
        #expect(CharacterModel(contentsOf: URL(fileURLWithPath: "/nonexistent")) == nil)
    }
}
