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
            try UnrealResolution.prepare(root: root, bundleURL: home, settings: settings, recovery: recovery)
        }
        try apply()
        try apply()
        #expect(try String(contentsOf: file, encoding: .utf8).contains("r.Mobile.DesiredResY=2160"))
        #expect(SilverPalaceResolution.usesEnginePreset(settings))
        try UnrealResolution.preset.write(to: file)
        settings.resolution = ResolutionMode.native5K.rawValue
        try apply()
        let migrated = try String(contentsOf: file, encoding: .utf8)
        #expect(migrated.contains("r.SetRes=5120x2880"))
        #expect(migrated.contains("r.BaseHeightScreenPercentage=100 2880"))
        #expect(migrated.contains("r.CustomScreenPercentage=2880"))
        #expect(migrated.contains("r.ShadowQuality=5"))
        #expect(migrated.contains("r.ScreenPercentage.MinResolution=2880"))
        #expect(migrated.contains("r.Mobile.SSAOHalfResolution=0"))
        #expect(migrated.contains("r.Mobile.SeparateTranslucencyScreenPercentage=100"))
        #expect(migrated.contains("r.Shadow.MaxCSMResolution=4096"))
        #expect(migrated.contains("r.SSR.HalfResSceneColor=0"))
        #expect(migrated.contains("r.Cartoon.Mobile.SpecialMaskShadow.HalfRes=0"))
        #expect(migrated.contains("r.Streaming.UseAllMips=1"))
        let version3 = migrated.components(separatedBy: "r.Streaming.MaxEffectiveScreenSize=")[0]
            + "; Mulg Unreal resolution end\n"
        try Data(version3.utf8).write(to: file)
        try apply()
        #expect(try String(contentsOf: file, encoding: .utf8) == migrated)
        let previous = migrated.components(separatedBy: "r.LocalFogVolume.HalfResolution=")[0]
            + "; Mulg Unreal resolution end\n"
        try Data(previous.utf8).write(to: file)
        try apply()
        #expect(try String(contentsOf: file, encoding: .utf8) == migrated)
        let oldBlock = migrated.components(separatedBy: "r.ScreenPercentage.MinResolution=")[0]
            + "; Mulg Unreal resolution end\n"
        try Data(oldBlock.utf8).write(to: file)
        try apply()
        #expect(try String(contentsOf: file, encoding: .utf8) == migrated)
        #expect(!migrated.contains("3840x2160"))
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

    @Test func genericUnrealProject() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let root = home.appendingPathComponent("Support/com.test.game")
        let folder = root.appendingPathComponent("Data/Library/Example/Saved/Config/IOS")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Engine.ini")
        var settings = GameSettings(bundleIdentifier: "com.test.game")
        settings.mulg.graphics.forceRenderResolution = true
        settings.resolution = ResolutionMode.native4K.rawValue
        func apply(_ recovery: Bool = false) throws {
            try UnrealResolution.prepare(root: root, bundleURL: home, settings: settings, recovery: recovery)
        }
        try apply()
        #expect(!files.fileExists(atPath: file.path))
        let command = home.appendingPathComponent("uecommandline.txt")
        try Data(#"-project="../../../Example/Example.uproject" -game"#.utf8).write(to: command)
        let custom = Data("[SystemSettings]\r\nr.ScreenPercentage=70".utf8)
        try custom.write(to: file)
        try apply()
        try apply()
        let active = try String(contentsOf: file, encoding: .utf8)
        #expect(active.components(separatedBy: "r.ScreenPercentage=100").count == 2)
        #expect(active.contains("r.DynamicRes.OperationMode=0"))
        #expect(!active.contains("r.CustomScreenPercentage"))
        #expect(active.components(separatedBy: "r.Streaming.UseAllMips=1").count == 2)
        #expect(active.contains("r.Streaming.MaxEffectiveScreenSize=0"))
        #expect(active.contains("r.Streaming.MipBias=0"))
        #expect(active.contains("r.Streaming.Boost=1.5"))
        #expect(!active.contains("r.Streaming.FullyLoadUsedTextures"))
        settings.resolution = ResolutionMode.p1440.rawValue
        try apply()
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("r.Streaming."))
        settings.resolution = ResolutionMode.native5K.rawValue
        try apply()
        let changed = try String(contentsOf: file, encoding: .utf8)
        #expect(changed.contains("r.Mobile.DesiredResY=2880"))
        #expect(!changed.contains("3840x2160"))
        try apply(true)
        #expect(try Data(contentsOf: file) == custom)

        try Data().write(to: file)
        try apply()
        try apply(true)
        #expect(try Data(contentsOf: file).isEmpty)
        try files.removeItem(at: file)
        try files.createSymbolicLink(at: file, withDestinationURL: command)
        try apply()
        #expect(try files.destinationOfSymbolicLink(atPath: file.path) == command.path)
    }
}
