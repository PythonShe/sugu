import Foundation

/// The tensors of a model in ONNX Runtime's ORT format, a FlatBuffer. Reads
/// only what `BuildTransformer` needs of it, checking every offset: the file
/// is pinned by checksum, but a wrong one should fail, not crash.
struct ONNXRuntimeModel {
    enum DataType: Int32 {
        case float = 1, uint8 = 2, int8 = 3, int32 = 6, int64 = 7, bool = 9
    }

    struct Tensor {
        var dimensions: [Int]
        var type: DataType
        var bytes: [UInt8]

        var floats: [Float] {
            bytes.withUnsafeBytes { raw in (0..<(raw.count / 4)).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } }
        }
    }

    enum FormatError: Error {
        case malformed
    }

    private(set) var tensors: [String: Tensor] = [:]

    init(contentsOf url: URL) throws {
        let buffer = Buffer(bytes: [UInt8](try Data(contentsOf: url)))
        // Field slots from onnxruntime/core/flatbuffers/schema/ort.fbs.
        guard let model = try buffer.table(at: try buffer.offset(0)).table(1), let graph = try model.table(7) else { throw FormatError.malformed }
        for tensor in try graph.tables(0) {
            guard let name = try tensor.string(0), let type = DataType(rawValue: try tensor.int32(3) ?? 0) else { continue }
            tensors[name] = Tensor(dimensions: try tensor.int64s(2).map(Int.init), type: type, bytes: try tensor.bytes(4))
        }
    }

    private struct Buffer {
        let bytes: [UInt8]

        func load<T: BitwiseCopyable>(_ position: Int, as type: T.Type) throws -> T {
            guard position >= 0, position + MemoryLayout<T>.size <= bytes.count else { throw FormatError.malformed }
            return bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: position, as: type) }
        }

        /// Where the unsigned offset stored at `position` leads.
        func offset(_ position: Int) throws -> Int {
            position + Int(try load(position, as: UInt32.self))
        }

        func table(at position: Int) throws -> Table {
            Table(buffer: self, position: position, fields: position - Int(try load(position, as: Int32.self)))
        }
    }

    private struct Table {
        let buffer: Buffer
        let position: Int
        let fields: Int

        private func field(_ slot: Int) throws -> Int? {
            let entry = 4 + slot * 2
            guard entry < Int(try buffer.load(fields, as: UInt16.self)) else { return nil }
            let offset = Int(try buffer.load(fields + entry, as: UInt16.self))
            return offset == 0 ? nil : position + offset
        }

        func table(_ slot: Int) throws -> Table? {
            try field(slot).map { try buffer.table(at: buffer.offset($0)) }
        }

        func int32(_ slot: Int) throws -> Int32? {
            try field(slot).map { try buffer.load($0, as: Int32.self) }
        }

        private func vector(_ slot: Int, stride: Int) throws -> (start: Int, count: Int) {
            guard let field = try field(slot) else { return (0, 0) }
            let start = try buffer.offset(field), count = Int(try buffer.load(start, as: UInt32.self))
            guard start + 4 + count * stride <= buffer.bytes.count else { throw FormatError.malformed }
            return (start + 4, count)
        }

        func tables(_ slot: Int) throws -> [Table] {
            let (start, count) = try vector(slot, stride: 4)
            return try (0..<count).map { try buffer.table(at: buffer.offset(start + $0 * 4)) }
        }

        func int64s(_ slot: Int) throws -> [Int64] {
            let (start, count) = try vector(slot, stride: 8)
            return try (0..<count).map { try buffer.load(start + $0 * 8, as: Int64.self) }
        }

        func bytes(_ slot: Int) throws -> [UInt8] {
            let (start, count) = try vector(slot, stride: 1)
            return Array(buffer.bytes[start..<(start + count)])
        }

        func string(_ slot: Int) throws -> String? {
            String(decoding: try bytes(slot), as: UTF8.self)
        }
    }
}
