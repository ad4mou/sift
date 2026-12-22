import Foundation

@MainActor
enum KeyActions {
    /// The id to select after the selected messages leave the list.
    static func nextSelection(after removed: Set<Int64>, in list: [MailMessage]) -> Int64? {
        guard let last = list.lastIndex(where: { removed.contains($0.rowID) }) else { return list.first?.rowID }
        return list[(last + 1)...].first { !removed.contains($0.rowID) }?.rowID
            ?? list[..<last].last { !removed.contains($0.rowID) }?.rowID
    }
}
