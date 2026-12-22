import Foundation

/// The toneless pinyin syllables a dictionary is written in, numbered in
/// alphabetical order, so the syllables that begin with the same letters
/// are a run of numbers.
public struct Syllabary: Sendable, Equatable {
    public typealias ID = UInt16

    public let names: [String]
    private let ids: [String: ID]

    public init(_ names: some Sequence<String>) {
        self.names = Set(names).sorted()
        precondition(self.names.count < Int(ID.max))
        ids = Dictionary(uniqueKeysWithValues: self.names.enumerated().map { ($1, ID($0)) })
    }

    public var count: Int { names.count }

    public func id(of name: String) -> ID? { ids[name] }

    /// The syllables that begin with `prefix`, itself included.
    public func ids(startingWith prefix: String) -> Range<ID> {
        // Names are ASCII, so String's order is the order of their bytes.
        let start = names.partitioningIndex { $0 >= prefix }
        let end = names[start...].partitioningIndex { !$0.hasPrefix(prefix) }
        return ID(start)..<ID(end)
    }
}

extension RandomAccessCollection {
    /// The first index whose element satisfies `predicate`, in a collection
    /// where every element after one that does also does.
    func partitioningIndex(where predicate: (Element) throws -> Bool) rethrows -> Index {
        var low = startIndex, remaining = count
        while remaining > 0 {
            let half = remaining / 2
            let middle = index(low, offsetBy: half)
            if try predicate(self[middle]) {
                remaining = half
            } else {
                low = index(after: middle)
                remaining -= half + 1
            }
        }
        return low
    }
}
