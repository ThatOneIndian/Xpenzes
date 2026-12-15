import Foundation
import Observation

/// State of the Activity sheet (specs/activity-log.md).
@Observable @MainActor
final class ActivityModel {
    enum Phase: Equatable { case loading, loaded, failed }

    let groupID: UUID
    private(set) var phase: Phase = .loading
    private(set) var entries: [ActivityEntry] = []
    /// The last page came back full: "Load more" is shown.
    private(set) var hasMore = false
    private(set) var isLoadingMore = false
    /// "Load more" failed: the list stays, the error shows under it.
    private(set) var moreFailed = false

    private let service: ActivityService

    init(groupID: UUID, service: ActivityService = .live) {
        self.groupID = groupID
        self.service = service
    }

    /// First page (open, retry, pull to refresh). A refresh that fails keeps what is shown.
    func load() async {
        if phase != .loaded { phase = .loading }
        do {
            let page = try await service.load(groupID, nil)
            entries = page
            hasMore = page.count >= ActivityLogic.pageSize
            moreFailed = false
            phase = .loaded
        } catch is CancellationError {
            return
        } catch {
            if phase != .loaded { phase = .failed }
        }
    }

    func loadMore() async {
        guard phase == .loaded, !isLoadingMore, let last = entries.last else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await service.load(groupID, last.id)
            entries = ActivityLogic.merge(entries, page)
            hasMore = page.count >= ActivityLogic.pageSize
            moreFailed = false
        } catch is CancellationError {
            return
        } catch {
            moreFailed = true
        }
    }
}
