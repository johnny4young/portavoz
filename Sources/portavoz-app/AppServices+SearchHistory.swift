import ApplicationKit
import Foundation
import PortavozCore

/// Bridges the Command Palette to device-local search history without creating a
/// strong cycle back to `AppServices`.
final class AppCommandPaletteHistoryClient: CommandPaletteHistoryClient {
    private let manager: ManageSearchQueryHistory

    init(manager: ManageSearchQueryHistory) {
        self.manager = manager
    }

    func observeCommandPaletteSearchHistory()
        -> AsyncThrowingStream<SearchQueryHistoryState, Error> {
        manager.observeHistory(scope: .commandPalette)
    }

    func recordCommandPaletteSearchQuery(_ query: String, expectedGeneration: Int?) async {
        _ = try? await manager.record(
            query,
            scope: .commandPalette,
            expectedGeneration: expectedGeneration)
    }

    func removeCommandPaletteSearchQuery(_ id: UUID) async {
        try? await manager.remove(id: id)
    }
}
