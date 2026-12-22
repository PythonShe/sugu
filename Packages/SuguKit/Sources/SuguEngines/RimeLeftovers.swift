import Foundation
import os
import SuguCore

/// What versions up to 1.2 kept for librime, which Sugu no longer has: its
/// build, a copy of the user's words, and the downloads it alone read,
/// 400 MB with the grammar model.
public enum RimeLeftovers {
    private static let names = [
        "build", "trash", "installation.yaml", "user.yaml", "sugu.schema.yaml", "sugu_learned.txt", "sugu_ice.dict.yaml", "rime-ice",
    ]
    private static let grammarModel = "wanxiang-lts-zh-hans"

    /// Removes them from Sugu's folder in Application Support. Only files
    /// Sugu or librime made there: any other stays, and the folder with it.
    public static func remove(in support: URL) {
        let files = FileManager.default, folder = support.appendingPathComponent("Rime", isDirectory: true)
        // Where rime-ice was unpacked, left when Sugu quit meanwhile.
        try? files.removeItem(at: support.appendingPathComponent("Models/rime-ice-install"))
        // A link leads to files that may be another program's.
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
              let found = try? files.contentsOfDirectory(atPath: folder.path) else { return }
        for name in found where names.contains(name) || isGrammarModel(name) {
            do {
                try files.removeItem(at: folder.appendingPathComponent(name))
            } catch {
                Log.engines.error("\(name, privacy: .public) was not removed: \(String(describing: error), privacy: .public)")
            }
        }
        // Finder's own file does not keep the folder.
        if let left = try? files.contentsOfDirectory(atPath: folder.path), left.allSatisfy({ $0 == ".DS_Store" }) { try? files.removeItem(at: folder) }
    }

    /// The model, or a download of it that Sugu quit in the middle of.
    private static func isGrammarModel(_ name: String) -> Bool {
        name.hasPrefix(grammarModel) && name.hasSuffix(".gram") || name.hasPrefix(".\(grammarModel)") && name.hasSuffix(".gram.partial")
    }
}
