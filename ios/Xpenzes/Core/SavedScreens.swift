import Foundation

/// What Home and Groups last loaded, one file per screen, so they can open with it (specs/saved-data.md).
/// Holds one account's data: `clear()` on sign-out deletes everything.
final class SavedScreens: Sendable {
    static let shared = SavedScreens(directory: URL.applicationSupportDirectory.appending(path: "SavedScreens"))

    struct Saved<Content> {
        let data: Content
        let savedAt: Date
    }

    private struct Stored<Content: Codable>: Codable {
        let user: UUID
        let savedAt: Date
        let data: Content
    }

    private let directory: URL
    /// Every file access runs here, one after another, so a sign-out can't cross a save.
    private let queue = DispatchQueue(label: "saved-screens")
    /// Only touched on `queue`.
    nonisolated(unsafe) private var generation = 0

    init(directory: URL) { self.directory = directory }

    /// Take one before loading and pass it to `save`: a sign-out in between makes it void (rule 5).
    var ticket: Int { queue.sync { generation } }

    /// nil when nothing is saved for this account or it can't be read.
    func read<T: Codable>(_ type: T.Type, screen: String, userID: UUID) -> Saved<T>? {
        queue.sync {
            guard let data = try? Data(contentsOf: file(screen)),
                  let stored = try? JSONDecoder().decode(Stored<T>.self, from: data), stored.user == userID else { return nil }
            return Saved(data: stored.data, savedAt: stored.savedAt)
        }
    }

    /// Best effort: a full disk must not break the screen that just loaded.
    func save<T: Codable & Sendable>(_ data: T, screen: String, userID: UUID, ticket: Int, at date: Date = .now) {
        queue.async { [self] in
            guard ticket == generation, let encoded = try? JSONEncoder().encode(Stored(user: userID, savedAt: date, data: data)) else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            try? encoded.write(to: file(screen), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func clear() {
        queue.sync {
            generation += 1
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func file(_ screen: String) -> URL { directory.appending(path: "\(screen).json") }
}

/// A screen is showing data an earlier run saved; `failed` once loading fresh data didn't work.
struct SavedState: Equatable {
    let savedAt: Date
    var failed = false
}

/// Money in a saved file: text, so it never passes through Double.
struct MoneyText: Codable, Equatable, Sendable {
    let value: Decimal

    init(_ value: Decimal) { self.value = value }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let value = Money.parse(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a decimal")
        }
        self.value = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value.description)
    }
}
