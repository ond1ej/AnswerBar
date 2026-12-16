import Foundation

/// AnswerBar's private storage inside its sandbox container.
nonisolated enum AppDirectories {
    /// `~/Library/Containers/<bundle id>/Data/Library/Application Support/AnswerBar`
    static func applicationSupport() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let directory = base.appendingPathComponent("AnswerBar", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    static func studyLibrary() throws -> URL {
        let directory = try applicationSupport().appendingPathComponent("StudyLibrary", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }
}
