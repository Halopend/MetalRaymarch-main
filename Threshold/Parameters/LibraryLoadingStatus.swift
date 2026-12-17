import Foundation

/// UI progress follows catalog loading, file discovery, and first-run seeding.
struct LibraryLoadingStatus: Equatable, Sendable {
    let title: String
    var completed: Int? = nil
    var total: Int? = nil

    var detail: String {
        if let completed, let total, total > 0 {
            return String(localized: "\(completed) of \(total) files · You can keep exploring")
        }
        return String(localized: "You can keep exploring while your library opens.")
    }

    var fractionCompleted: Double? {
        guard let completed, let total, total > 0 else { return nil }
        return min(1, max(0, Double(completed) / Double(total)))
    }
}
