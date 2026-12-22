import Foundation
import Observation

/// Root dependency container for the app: database, settings, library and playback.
/// Created once at launch by `RyotunesApp` and injected into the SwiftUI tree.
@MainActor
@Observable
final class AppEnvironment {
    let db: AppDatabase
    let settings: SettingsStore
    let library: LibraryStore
    let playback: PlaybackController

    /// Builds the store graph, reloads the library from disk/SQLite and restores
    /// the persisted playback queue in a paused state.
    init(db: AppDatabase, musicRoot: URL = LocalPaths.musicRoot) throws {
        self.db = db
        let settings = SettingsStore(db: db)
        self.settings = settings
        let library = LibraryStore(db: db, settings: settings, musicRoot: musicRoot)
        self.library = library
        let playback = PlaybackController(settings: settings, musicRoot: musicRoot)
        self.playback = playback
        try library.reload()
        playback.restore()
    }

    /// Opens the default on-device database and builds the live environment.
    /// A failure here means the app cannot function, so we trap with a clear message.
    static func live() -> AppEnvironment {
        do {
            let db = try AppDatabase.openDefault()
            return try AppEnvironment(db: db)
        } catch {
            fatalError("Ryotunes failed to open its library database: \(error)")
        }
    }
}
