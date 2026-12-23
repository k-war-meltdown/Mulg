import Testing
import Foundation
@testable import MulgContracts

struct RetinaTests {
    @Test func retinaDefaultsOnAndDecodesMissingKey() throws {
        #expect(DisplaySettings().retina)
        let decoded = try JSONDecoder().decode(DisplaySettings.self, from: Data("{}".utf8))
        #expect(decoded.retina)
    }

    @Test func retinaOffUsesLiveWindowInsteadOfSavedRenderHeight() {
        var settings = GameSettings()
        settings.resolution = ResolutionMode.display.rawValue
        settings.windowWidth = 1440; settings.windowHeight = 900; settings.customScaler = 2
        #expect(settings.targetRenderHeight == 1800)
        settings.mulg.display.retina = false
        // Modes that follow a screen or window use its current size, including after a resize.
        for mode in [ResolutionMode.off, .auto, .custom, .resizable, .matchDevice, .display] {
            settings.resolution = mode.rawValue
            #expect(settings.targetRenderHeight == nil)
        }
        settings.resolution = ResolutionMode.display.rawValue
        settings.mulg.display.retina = true
        #expect(settings.targetRenderHeight == 1800)
    }

    /// Picking 4K means 4K. Retina is about screens and windows, not about a size the player named.
    @Test(arguments: [(ResolutionMode.p1080, 1080), (.p1440, 1440), (.p2160, 2160), (.native4K, 2160), (.native5K, 2880)])
    func namedPixelSizesIgnoreRetina(mode: ResolutionMode, height: Int) {
        var settings = GameSettings()
        settings.resolution = mode.rawValue
        settings.windowWidth = 1920; settings.windowHeight = 1080
        for retina in [true, false] {
            settings.mulg.display.retina = retina
            #expect(settings.targetRenderHeight == height)
            if mode == .native4K { #expect(settings.fixedRenderSize?.width == 3840 && settings.fixedRenderSize?.height == 2160) }
            if mode == .native5K { #expect(settings.fixedRenderSize?.width == 5120 && settings.fixedRenderSize?.height == 2880) }
        }
    }

    @Test func retinaTogglePersistsWithoutChangingOtherSettings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = "retina.persistence"
        let store = SettingsStore(paths: ContainerPaths(home: root))
        var settings = GameSettings(bundleIdentifier: id)
        settings.mulg.graphics.fullResolution = true
        settings.mulg.graphics.forceRenderResolution = true
        settings.mulg.graphics.metalFX.enabled = true
        settings.mulg.display.frameRateCap = 60
        for enabled in [false, true] {
            settings.mulg.display.retina = enabled
            try store.save(settings)
            let loaded = store.load(bundleIdentifier: id)
            #expect(loaded.problem == nil)
            #expect(loaded.settings == settings)
        }
    }
}
