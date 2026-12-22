import Foundation
import SuguEngines
import Testing

@Suite struct RimeLeftoversTests {
    private let files = FileManager.default
    private let support = FileManager.default.temporaryDirectory.appendingPathComponent("sugu-leftovers-\(UUID().uuidString)")

    private func make(_ paths: [String]) throws {
        for path in paths {
            let url = support.appendingPathComponent(path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
    }

    private func exists(_ path: String) -> Bool { files.fileExists(atPath: support.appendingPathComponent(path).path) }

    private static let old = [
        "Rime/build/sugu.prism.bin", "Rime/trash/sugu.schema.yaml", "Rime/installation.yaml", "Rime/user.yaml", "Rime/sugu.schema.yaml",
        "Rime/sugu_learned.txt", "Rime/sugu_ice.dict.yaml", "Rime/rime-ice/base.dict.yaml", "Rime/wanxiang-lts-zh-hans.gram",
        "Rime/wanxiang-lts-zh-hans-9eedac1d.gram", "Rime/.wanxiang-lts-zh-hans-9eedac1d.gram.partial",
        "Models/rime-ice-install/.cn_dicts.zip.partial", "Models/rime-ice-install/extracted/cn_dicts/base.dict.yaml",
    ]

    @Test func librimesFilesGo() throws {
        defer { try? files.removeItem(at: support) }
        try make(Self.old + ["Rime/.DS_Store", "Learning/learned.sqlite", "Models/zenzai.gguf"])
        RimeLeftovers.remove(in: support)
        #expect(!exists("Rime") && !exists("Models/rime-ice-install"))
        #expect(exists("Learning/learned.sqlite") && exists("Models/zenzai.gguf"))
        // Nothing to do from then on.
        RimeLeftovers.remove(in: support)
        #expect(exists("Learning/learned.sqlite"))
    }

    @Test func otherFilesStay() throws {
        defer { try? files.removeItem(at: support) }
        let others = ["Rime/sugu.custom.yaml", "Rime/my-model.gram", "Rime/notes/rime-ice"]
        try make(Self.old + others)
        RimeLeftovers.remove(in: support)
        #expect(others.allSatisfy(exists))
        #expect(!Self.old.contains(where: exists))
    }

    @Test func aLinkedFolderIsLeftAlone() throws {
        defer { try? files.removeItem(at: support) }
        try make(["Elsewhere/build/default.yaml", "Elsewhere/user.yaml"])
        try files.createSymbolicLink(at: support.appendingPathComponent("Rime"), withDestinationURL: support.appendingPathComponent("Elsewhere"))
        RimeLeftovers.remove(in: support)
        #expect(exists("Elsewhere/build/default.yaml") && exists("Elsewhere/user.yaml"))
    }
}
