import Foundation
import Testing
@testable import TethersnapApp

@Suite("View preferences")
struct AppPreferencesTests {
    @Test
    func `Thumbnails start in Fit and remember both choices across launches`() throws {
        let name = "TethersnapTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        #expect(!AppPreferences.fillThumbnails(in: store))

        AppPreferences.saveFillThumbnails(true, in: store)
        let reopened = try #require(UserDefaults(suiteName: name))
        #expect(AppPreferences.fillThumbnails(in: reopened))

        AppPreferences.saveFillThumbnails(false, in: reopened)
        #expect(!AppPreferences.fillThumbnails(in: store))
    }
}
