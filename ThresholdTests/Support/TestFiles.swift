import Foundation

/// Where tests find files of the checkout, whichever folder the test is in.
enum TestFiles {
    /// The checkout: the closest folder above this file that holds the project.
    static let repo: URL = {
        var folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while folder.path != "/",
              !FileManager.default.fileExists(atPath: folder.appendingPathComponent("Threshold.xcodeproj").path) {
            folder.deleteLastPathComponent()
        }
        return folder
    }()
    static let tests = repo.appendingPathComponent("ThresholdTests")
}
