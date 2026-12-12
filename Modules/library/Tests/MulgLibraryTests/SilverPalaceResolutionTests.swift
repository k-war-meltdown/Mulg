import Foundation
import Testing
import MulgContracts
@testable import MulgLibrary

@Suite struct SilverPalaceResolutionTests {
    @Test func enginePreset() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent("Support").appendingPathComponent(SilverPalaceResolution.identifier)
        let folder = root.appendingPathComponent("Data/Library/SilverPalace/Saved/Config/IOS")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Data/Library"), withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Engine.ini")
        var settings = GameSettings(bundleIdentifier: SilverPalaceResolution.identifier)
        settings.mulg.graphics.menuCompatibility = true
        settings.resolution = ResolutionMode.native4K.rawValue
        func apply(_ recovery: Bool = false) throws {
            try SilverPalaceResolution.prepare(root: root, settings: settings, recovery: recovery)
        }
        try apply()
        try apply()
        #expect(try String(contentsOf: file, encoding: .utf8).contains("r.Mobile.DesiredResY=2160"))
        #expect(settings.targetRenderHeight == nil)
        try apply(true)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try apply()
        settings.mulg.graphics.forceRenderResolution = false
        try apply()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        settings.mulg.graphics.forceRenderResolution = true
        try apply()
        settings.resolution = ResolutionMode.auto.rawValue
        try apply()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let custom = Data("[SystemSettings]".utf8)
        try custom.write(to: file)
        settings.resolution = ResolutionMode.native4K.rawValue
        try apply()
        try apply(true)
        #expect(try Data(contentsOf: file) == custom)
    }
}
