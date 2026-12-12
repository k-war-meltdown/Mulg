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
        let other = GameSettings(bundleIdentifier: "test.other")
        try store.save(other)
        try actions.setMenuCompatibility(true, for: id)
        #expect(actions.usesMenuCompatibility(id))
        #expect(!actions.usesMenuCompatibility(other.bundleIdentifier))
        let saved = store.load(bundleIdentifier: id).settings
        #expect(saved.resolution == ResolutionMode.native4K.rawValue)
        #expect(saved.targetRenderHeight == nil)
        #expect(saved.mulg.display.frameRateCap == 90)
        try actions.setMenuCompatibility(false, for: id)
        #expect(store.load(bundleIdentifier: id).settings == settings)
        #expect(store.load(bundleIdentifier: other.bundleIdentifier).settings == other)
    }
}
#endif
