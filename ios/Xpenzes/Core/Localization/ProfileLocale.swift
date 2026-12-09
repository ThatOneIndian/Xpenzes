import Foundation

/// specs/localization.md rule 14: the effective app language is saved on the profile so push
/// notifications arrive in it. Fire and forget: errors are ignored and never block the UI.
enum ProfileLocaleAPI {
    /// The value `set_my_locale` accepts: en, ja, zh-Hans or zh-Hant. `.system` is not a language
    /// (callers pass the resolved one); it maps to English defensively.
    static func wireValue(for effective: AppLanguage) -> String {
        effective == .system ? AppLanguage.en.rawValue : effective.rawValue
    }

    static func save(_ language: AppLanguage) async {
        _ = try? await Backend.client.rpc("set_my_locale", params: ["p_locale": wireValue(for: language)]).execute()
    }
}

/// Calls the save at most once per (user, language): after sign-in, on a restored session and on
/// every language change, without repeating the same write.
@MainActor
final class LocaleSync {
    typealias Save = @Sendable (AppLanguage) async -> Void

    private let save: Save
    private var last: (user: UUID, language: AppLanguage)?
    /// Saves run one after another so a slow earlier request can't land after a later one
    /// and leave the profile on the older language.
    private var tail: Task<Void, Never>?

    init(save: @escaping Save = { await ProfileLocaleAPI.save($0) }) { self.save = save }

    /// Saves `language` for `user` unless it was already saved for them. Returns whether it saved.
    @discardableResult
    func sync(user: UUID, language: AppLanguage) async -> Bool {
        if let last, last.user == user, last.language == language { return false }
        last = (user, language)
        let previous = tail
        let save = save
        let task = Task { await previous?.value; await save(language) }
        tail = task
        await task.value
        return true
    }

    /// Sign-out: the next sign-in saves again (the profile keeps its value; this only resets the memo).
    func reset() { last = nil }
}
