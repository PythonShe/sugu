import CSuguTransformer
import Foundation

/// The language model sentences are read with: how likely each character is
/// after the text before it.
///
/// Unchecked: the runtime's model never changes once open.
public final class CharacterModel: @unchecked Sendable {
    fileprivate let model: OpaquePointer

    public init?(contentsOf url: URL) {
        guard let model = sgt_model_open(url.path) else { return nil }
        self.model = model
    }

    deinit { sgt_model_close(model) }

    static let unknownToken = sgt_unknown_token

    func token(of scalar: Unicode.Scalar) -> Int32 { sgt_model_token(model, scalar.value) }

    /// Characters a text can have, the one that opens it included.
    var positions: Int { Int(sgt_model_max_positions(model)) }
}

/// Texts that share a context, as a tree the model reads each node of once.
final class TextTree {
    typealias Node = Int32

    let model: CharacterModel
    private let session: OpaquePointer
    /// Stands for the context; its children are the first characters.
    private(set) var root: Node

    init(model: CharacterModel, threads: Int = 0) {
        self.model = model
        session = sgt_session_create(model.model, Int32(threads))
        var start = sgt_start_token
        root = sgt_session_set_context(session, &start, 1)
    }

    deinit { sgt_session_destroy(session) }

    /// Starts over after `tokens`, keeping what they share with the texts
    /// read so far.
    func setContext(_ tokens: [Int32]) {
        root = ([sgt_start_token] + tokens).withUnsafeBufferPointer { sgt_session_set_context(session, $0.baseAddress!, Int32($0.count)) }
    }

    /// The text of `node` with one more character, to be read by the next
    /// `evaluate`; nil when the model has no position left.
    func child(of node: Node, _ token: Int32) -> Node? {
        let child = sgt_session_child(session, node, token)
        return child < 0 ? nil : child
    }

    func evaluate() { sgt_session_evaluate(session) }

    /// Natural log probability of each token after a node that was
    /// evaluated.
    func logProbabilities(of tokens: UnsafeBufferPointer<Int32>, after node: Node, into result: UnsafeMutableBufferPointer<Float>) {
        guard let tokens = tokens.baseAddress.map({ UnsafeBufferPointer(start: $0, count: tokens.count) }), let start = tokens.baseAddress else { return }
        sgt_session_log_probabilities(session, node, start, Int32(tokens.count), result.baseAddress!)
    }

    /// Nodes read since the tree was made, for tests and measurements.
    var nodesRun: Int { Int(sgt_session_nodes_run(session)) }
    var nodeCount: Int { Int(sgt_session_node_count(session)) }
}
