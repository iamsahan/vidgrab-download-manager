import Foundation
import Testing
@testable import VidGrabCore

struct AppSettingsTests {
    @Test func settingsSavedByOlderVersionsLoadWithDefaults() throws {
        let old = #"{"downloadDirectory":"file:///Users/me/Movies/","maxConcurrentDownloads":5}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(settings.downloadDirectory.path(percentEncoded: false) == "/Users/me/Movies/")
        #expect(settings.maxConcurrentDownloads == 5)
        #expect(settings.speedLimit == nil)
        #expect(settings.filenameStyle == .titleAndID)
        #expect(settings.notifyWhenFinished && settings.showMenuBarIcon && settings.showInDock)
    }

    @Test func unknownFilenameStyleFallsBackToDefault() throws {
        let data = Data(#"{"filenameStyle":"fancy"}"#.utf8)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data).filenameStyle == .titleAndID)
    }

    @Test func normalizationClampsAndKeepsTheAppReachable() {
        let settings = AppSettings(maxConcurrentDownloads: 99, speedLimit: -1, showMenuBarIcon: false, showInDock: false).normalized()
        #expect(settings.maxConcurrentDownloads == 8)
        #expect(settings.speedLimit == nil)
        #expect(settings.showInDock)
    }

    @Test func roundTripsThroughUserDefaults() throws {
        let suite = "vidgrab-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(maxConcurrentDownloads: 2, speedLimit: 5_000_000, filenameStyle: .siteFolder, notifyWhenFinished: false)
        settings.save(to: defaults)
        #expect(AppSettings.load(from: defaults) == settings)
    }
}
