#if os(macOS) && !targetEnvironment(macCatalyst)
import Foundation
import Testing
import MulgContracts
@testable import MulgGUI

@Suite("Automatic scaling for stuck dialogs")
struct DialogScalingTests {
    @Test func savesOnlyForSelectedGame() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = ContainerPaths(home: home)
        let store = SettingsStore(paths: paths)
        let actions = GameActions(paths: paths)
        let id = "test.dialog"
        var settings = GameSettings(bundleIdentifier: id)
        settings.resolution = ResolutionMode.native4K.rawValue
        settings.mulg.graphics.forceRenderResolution = true
        settings.mulg.display.frameRateCap = 90
        try store.save(settings)
        try actions.useAutomaticScalingForDialogs(id)
        let saved = store.load(bundleIdentifier: id).settings
        #expect(saved.resolution == ResolutionMode.auto.rawValue)
        #expect(saved.targetRenderHeight == nil)
        #expect(!saved.mulg.graphics.forceRenderResolution)
        #expect(saved.resizableAspectRatioType == 3)
        #expect(saved.resizableAspectRatioWidth == 16 && saved.resizableAspectRatioHeight == 9)
        #expect(saved.mulg.display.frameRateCap == 90)
        try actions.useAutomaticScalingForDialogs(id)
        #expect(store.load(bundleIdentifier: id).settings == saved)
        #expect(!FileManager.default.fileExists(atPath: paths.settingsFile(for: "test.other").path))
    }

    @Test func keepsCustomAndFreeWindows() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = ContainerPaths(home: home)
        let store = SettingsStore(paths: paths)
        for mode in [ResolutionMode.custom, .resizable] {
            let id = "test.window"
            var settings = GameSettings(bundleIdentifier: id)
            settings.resolution = mode.rawValue
            settings.windowWidth = 2100
            settings.windowHeight = 900
            try store.save(settings)
            try GameActions(paths: paths).useAutomaticScalingForDialogs(id)
            let saved = store.load(bundleIdentifier: id).settings
            #expect(saved.resizableAspectRatioWidth == (mode == .custom ? 7 : 0))
            #expect(saved.resizableAspectRatioHeight == (mode == .custom ? 3 : 0))
        }
    }
}
#endif
