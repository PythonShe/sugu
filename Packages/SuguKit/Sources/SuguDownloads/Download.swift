import Foundation

/// A file Sugu downloads on the user's request, pinned to a checksum so
/// that what arrives is exactly what was reviewed.
public struct Download: Sendable, Equatable {
    public var url: URL
    /// Lowercase hex SHA-256 of the file.
    public var sha256: String
    /// Expected size in bytes, for progress before the server reports one,
    /// and for the space it needs.
    public var size: Int64

    public init(url: URL, sha256: String, size: Int64) {
        self.url = url
        self.sha256 = sha256.lowercased()
        self.size = size
    }
}

/// A downloadable file at a version.
public struct Release: Sendable, Equatable {
    public var version: String
    public var download: Download

    public init(version: String, download: Download) {
        self.version = version
        self.download = download
    }
}

public enum DownloadError: Error, Equatable {
    case server(status: Int)
    case checksumMismatch
    /// The disk lacks room for the file.
    case notEnoughSpace
}
