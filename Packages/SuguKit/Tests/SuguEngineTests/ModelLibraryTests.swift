import CryptoKit
import Foundation
import Testing
import SuguDownloads
import SuguEngines

@MainActor
private final class StubHost: ModelHost {
    let locations: EngineHub.Locations
    var changes = 0

    init(root: URL) {
        locations = EngineHub.Locations(
            chinese: root.appendingPathComponent("chinese"),
            azooKey: root.appendingPathComponent("azookey"),
            models: root.appendingPathComponent("models"),
            lexicon: root.appendingPathComponent("lexicon")
        )
    }

    func modelDidChange(_ item: ModelLibrary.Item) { changes += 1 }
}

@MainActor
@Suite struct ModelLibraryTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-models-\(UUID().uuidString)", isDirectory: true)

    /// A local file standing in for a pinned download.
    private func download(_ contents: String, checksum: String? = nil) throws -> Download {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source-\(UUID().uuidString)")
        let data = Data(contents.utf8)
        try data.write(to: source)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return Download(url: source, sha256: checksum ?? digest, size: Int64(data.count))
    }

    /// site/server/updates.ts answers 404 for any other name, which no build
    /// or test would otherwise notice until someone pressed Download.
    @Test func downloadsFromTheSiteUseANameItServes() {
        for item in ModelLibrary.Item.allCases where item.download.url.host == "sugu.zheng-she.com" {
            let file = item.download.url.deletingPathExtension().lastPathComponent
            #expect(file.hasSuffix("-\(item.download.sha256.prefix(8))"), "\(item)")
            #expect(["gguf", "bin"].contains(item.download.url.pathExtension), "\(item)")
        }
    }

    private func wait(for library: ModelLibrary, _ item: ModelLibrary.Item, until done: (ModelLibrary.State) -> Bool) async {
        for _ in 0..<500 where !done(library.state(of: item)) {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func installsAndRemovesAVerifiedDownload() async throws {
        let host = StubHost(root: root)
        let file = try download("words")
        let library = ModelLibrary(engines: host, pinned: { _ in Release(version: "1", download: file) })
        #expect(library.state(of: .loanwordDictionary) == .notInstalled)

        library.install(.loanwordDictionary)
        await wait(for: library, .loanwordDictionary) { $0 == .installed }
        #expect(library.state(of: .loanwordDictionary) == .installed)
        #expect(host.locations.hasLoanwordDictionary)
        #expect(host.changes == 1)

        library.remove(.loanwordDictionary)
        await wait(for: library, .loanwordDictionary) { $0 == .notInstalled }
        #expect(!host.locations.hasLoanwordDictionary)
        #expect(host.changes == 2)
    }

    @Test func aChecksumMismatchFailsAndInstallsNothing() async throws {
        let host = StubHost(root: root)
        let file = try download("words", checksum: String(repeating: "0", count: 64))
        let library = ModelLibrary(engines: host, pinned: { _ in Release(version: "1", download: file) })
        library.install(.zenzaiModel)
        await wait(for: library, .zenzaiModel) { if case .failed = $0 { true } else { false } }
        #expect(library.state(of: .zenzaiModel) == .failed(.checksumMismatch))
        #expect(!host.locations.hasZenzaiModel)
        #expect(host.changes == 0)
    }

    @Test func removingDuringADownloadLeavesNothingBehind() async throws {
        let host = StubHost(root: root)
        let file = try download(String(repeating: "g", count: 1 << 20))
        let library = ModelLibrary(engines: host, pinned: { _ in Release(version: "1", download: file) })
        library.install(.loanwordDictionary)
        library.remove(.loanwordDictionary)
        // Installing again is refused until the removal has finished.
        library.install(.loanwordDictionary)
        await wait(for: library, .loanwordDictionary) { $0 == .notInstalled }
        try await Task.sleep(for: .milliseconds(100))
        #expect(library.state(of: .loanwordDictionary) == .notInstalled)
        #expect(!host.locations.hasLoanwordDictionary)
    }

    /// A release of Sugu with another file offers it for the one installed.
    @Test func offersAPinnedFileThatChanged() async throws {
        let host = StubHost(root: root)
        let old = Release(version: "1", download: try download("zenzai 1"))
        let new = Release(version: "2", download: try download("zenzai 2"))
        let library = ModelLibrary(engines: host, pinned: { _ in old })
        library.install(.zenzaiModel)
        await wait(for: library, .zenzaiModel) { $0 == .installed }
        #expect(ModelLibrary(engines: host, pinned: { _ in old }).updates.isEmpty)

        let updated = ModelLibrary(engines: host, pinned: { _ in new })
        #expect(updated.updates == [.zenzaiModel: new])
        updated.install(.zenzaiModel)
        await wait(for: updated, .zenzaiModel) { $0 == .installed }
        #expect(updated.updates.isEmpty)
        #expect(try String(contentsOf: host.locations.zenzaiModel, encoding: .utf8) == "zenzai 2")
        #expect(ModelLibrary(engines: host, pinned: { _ in new }).updates.isEmpty)
    }
}
