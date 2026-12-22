import Foundation
import os
import SuguCore
import SuguDownloads

/// Where `ModelLibrary` installs files, and who reloads them afterwards.
@MainActor
public protocol ModelHost: AnyObject {
    var locations: EngineHub.Locations { get }
    func modelDidChange(_ item: ModelLibrary.Item)
}

extension EngineHub: ModelHost {}

/// Optional data the user can download from settings. Each item is pinned
/// to a file and checksum reviewed for this release of Sugu, and moves with
/// it. Nothing is downloaded without the user asking.
@MainActor
public final class ModelLibrary {
    public enum Item: String, CaseIterable, Sendable {
        /// Zenzai neural model for Japanese conversion (CC-BY-SA-4.0).
        case zenzaiModel
        /// Foreign words from JMdict and Wiktionary (CC-BY-SA-4.0), on top of
        /// the bundled ones.
        case loanwordDictionary

        public var download: Download {
            switch self {
            case .zenzaiModel:
                Download(
                    url: URL(string: "https://huggingface.co/Miwa-Keita/zenz-v3.1-small-gguf/resolve/ddf6e44b2e05ab7ea9a3e31559c5e7948761365c/ggml-model-Q5_K_M.gguf")!,
                    sha256: "4de930c06bef8c263aa1aa40684af206db4ce1b96375b3b8ed0ea508e0b14f6c",
                    size: 73_871_968
                )
            case .loanwordDictionary:
                // Compiled by scripts/build-loanword-download.sh, not an
                // upstream file, so it is served from Sugu's site.
                Download(
                    url: URL(string: "https://sugu.zheng-she.com/models/loanwords-extended-\(LoanwordDownload.sha256.prefix(8)).bin")!,
                    sha256: LoanwordDownload.sha256,
                    size: LoanwordDownload.size
                )
            }
        }

        public var license: String { "CC-BY-SA-4.0" }

        /// The release name shown with the item.
        public var version: String {
            switch self {
            case .zenzaiModel: "zenz-v3.1-small"
            case .loanwordDictionary: LoanwordDownload.version
            }
        }

        /// The file reviewed for this release of Sugu.
        public var pinned: Release { Release(version: version, download: download) }
    }

    public enum State: Equatable, Sendable {
        case notInstalled
        case downloading(Double)
        case installed
        case failed(Failure)
    }

    /// Why an install failed; the settings window words it.
    public enum Failure: Equatable, Sendable {
        case checksumMismatch
        case server(status: Int)
        case notEnoughSpace
        case other(String)
    }

    public private(set) var states: [Item: State] = [:]
    /// Installed items whose pinned file is another one now.
    public private(set) var updates: [Item: Release] = [:]
    /// Called on every state change, including progress.
    public var onChange: ((Item) -> Void)?

    private let engines: any ModelHost
    /// The pinned release; tests substitute it.
    private let pinned: (Item) -> Release
    private var tasks: [Item: Task<Void, Never>] = [:]
    /// Items whose removal waits for a cancelled download to unwind.
    private var removing: Set<Item> = []

    /// What each item was installed from, by file checksum.
    private struct Installed: Codable {
        var version: String
        var sha256: String
    }

    private var installed: [String: Installed]

    public init(engines: any ModelHost, pinned: @escaping (Item) -> Release = \.pinned) {
        self.engines = engines
        self.pinned = pinned
        let record = engines.locations.models.appendingPathComponent("installed.json")
        installed = ((try? JSONDecoder().decode([String: Installed].self, from: Data(contentsOf: record))) ?? [:])
            // Without what earlier versions offered.
            .filter { Item(rawValue: $0.key) != nil }
        for item in Item.allCases {
            guard isInstalled(item) else { states[item] = .notInstalled; continue }
            states[item] = .installed
            // Installs from before the record could only be the pinned file.
            if let sha256 = installed[item.rawValue]?.sha256, sha256 != pinned(item).download.sha256 { updates[item] = pinned(item) }
        }
    }

    public func state(of item: Item) -> State { states[item] ?? .notInstalled }

    private func record(_ item: Item, _ release: Release?) {
        installed[item.rawValue] = release.map { Installed(version: $0.version, sha256: $0.download.sha256) }
        let url = engines.locations.models.appendingPathComponent("installed.json")
        try? FileManager.default.createDirectory(at: engines.locations.models, withIntermediateDirectories: true)
        try? JSONEncoder().encode(installed).write(to: url, options: .atomic)
    }

    public func isInstalled(_ item: Item) -> Bool { FileManager.default.fileExists(atPath: file(of: item).path) }

    /// Installs an item, or its update.
    public func install(_ item: Item) {
        guard tasks[item] == nil, !removing.contains(item) else { return }
        set(item, .downloading(0))
        tasks[item] = Task {
            do {
                try await perform(item, pinned(item))
                updates[item] = nil
                set(item, .installed)
                engines.modelDidChange(item)
            } catch where Self.isCancellation(error) {
                // A cancel can arrive after the files were moved in.
                let installed = isInstalled(item)
                set(item, installed ? .installed : .notInstalled)
                if installed { engines.modelDidChange(item) }
            } catch {
                Log.downloads.error("\(String(describing: item), privacy: .public) failed: \(String(describing: error), privacy: .public)")
                set(item, .failed(Self.failure(for: error)))
            }
            tasks[item] = nil
        }
    }

    public func cancel(_ item: Item) {
        tasks[item]?.cancel()
    }

    /// Removes an installed item. A download still running is cancelled
    /// and allowed to finish unwinding first, so it cannot move files back
    /// in after they were deleted.
    public func remove(_ item: Item) {
        let running = tasks[item]
        running?.cancel()
        removing.insert(item)
        Task {
            await running?.value
            try? FileManager.default.removeItem(at: file(of: item))
            record(item, nil)
            updates[item] = nil
            removing.remove(item)
            set(item, .notInstalled)
            engines.modelDidChange(item)
        }
    }

    private func file(of item: Item) -> URL {
        switch item {
        case .zenzaiModel: engines.locations.zenzaiModel
        case .loanwordDictionary: engines.locations.loanwordDictionary
        }
    }

    private func perform(_ item: Item, _ release: Release) async throws {
        try await Downloader.fetch(release.download, to: file(of: item)) { [weak self] fraction in self?.set(item, .downloading(fraction)) }
        record(item, release)
        try Task.checkCancellation()
    }

    private func set(_ item: Item, _ state: State) {
        guard states[item] != state else { return }
        states[item] = state
        onChange?(item)
    }

    /// A cancelled download surfaces as URLSession's own error, not as
    /// `CancellationError`.
    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private static func failure(for error: any Error) -> Failure {
        switch error {
        case DownloadError.checksumMismatch: .checksumMismatch
        case DownloadError.server(let status): .server(status: status)
        case DownloadError.notEnoughSpace: .notEnoughSpace
        default: .other(error.localizedDescription)
        }
    }
}

/// The compiled download `ModelLibrary` offers; scripts/build-loanword-download.sh
/// prints these values.
enum LoanwordDownload {
    static let version = "2026-12-22"
    static let sha256 = "1d449c074cf742de5102891f2e1d9c8b1b07c5361c57f25063ba353392f35c63"
    static let size: Int64 = 1_552_505
}
