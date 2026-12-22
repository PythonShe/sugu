import Foundation
import Testing
@testable import SuguDownloads

@Suite struct DownloaderTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func verifiesAndMovesFile() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.bin")
        try Data("sugu".utf8).write(to: source)
        let digest = try Downloader.sha256(of: source)
        #expect(digest.count == 64)

        let destination = directory.appendingPathComponent("models/model.bin")
        try await Downloader.fetch(Download(url: source, sha256: digest, size: 4), to: destination)
        #expect(try Data(contentsOf: destination) == Data("sugu".utf8))
    }

    @Test func rejectsChecksumMismatch() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.bin")
        try Data("sugu".utf8).write(to: source)
        let destination = directory.appendingPathComponent("model.bin")
        await #expect(throws: DownloadError.checksumMismatch) {
            try await Downloader.fetch(Download(url: source, sha256: String(repeating: "0", count: 64), size: 4), to: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func replacesAnOlderFile() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.bin"), destination = directory.appendingPathComponent("model.bin")
        try Data("sugu".utf8).write(to: source)
        try Data("old".utf8).write(to: destination)
        try await Downloader.fetch(Download(url: source, sha256: try Downloader.sha256(of: source), size: 4), to: destination)
        #expect(try Data(contentsOf: destination) == Data("sugu".utf8))
    }

    @Test func refusesWhatTheDiskCannotHold() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.bin")
        try Data("sugu".utf8).write(to: source)
        await #expect(throws: DownloadError.notEnoughSpace) {
            try await Downloader.fetch(Download(url: source, sha256: try Downloader.sha256(of: source), size: Int64.max), to: directory.appendingPathComponent("model.bin"))
        }
    }
}
