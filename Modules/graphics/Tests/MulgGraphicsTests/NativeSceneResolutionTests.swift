import Foundation
import MulgContracts
import MulgGraphicsHooks
import Testing
@testable import MulgGraphics

@Suite("Native scene resolution") @MainActor
struct NativeSceneResolutionTests {
    final class Adapter: NativeSceneResolutionAdapter {
        var availability: MulgNativeSceneState = .unsupported
        var ownsEngineValues = false
        var restoreAllowed = true
        var overridden = false
        var requests: [Bool] = []
        var diagnostics: [String: Any] = [:]
        func probe() -> MulgNativeSceneState { availability }
        func apply(_ enabled: Bool) -> MulgNativeSceneState {
            requests.append(enabled)
            if enabled && overridden { return .overridden }
            if enabled { ownsEngineValues = true; return .applied }
            if !restoreAllowed { return .failed }
            ownsEngineValues = false
            return .restored
        }
    }

    @Test func settingIsExplicitlyOptInAndRoundTrips() throws {
        var settings = try JSONDecoder().decode(GraphicsSettings.self, from: Data("{}".utf8))
        #expect(!settings.nativeSceneResolution)
        settings.nativeSceneResolution = true
        #expect(try JSONDecoder().decode(GraphicsSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func unsupportedLeavesLegacyAloneAndOffRestoresASelectedAdapter() {
        let unknown = Adapter(), supported = Adapter()
        let controller = NativeSceneResolution(adapters: [unknown, supported])
        var legacyReleases = 0
        func update(_ on: Bool, metalFX: Bool = false) {
            controller.reconcile(requested: on, outputForced: true, metalFXActive: metalFX) { legacyReleases += 1 }
        }
        update(true)
        #expect(!controller.managesScene && legacyReleases == 0 && unknown.requests.isEmpty)
        #expect(controller.report["status"] as? String == "unsupported")
        supported.availability = .ready
        update(true, metalFX: true)
        #expect(supported.requests.isEmpty && legacyReleases == 0)
        update(true)
        #expect(controller.managesScene && legacyReleases == 1 && supported.requests == [true])
        #expect(controller.report["nativeSceneVerified"] as? Bool == false)
        update(false)
        #expect(supported.requests == [true, false] && !controller.managesScene)
        #expect(controller.report["status"] as? String == "off")
    }

    @Test func forcedSceneRecoversAfterGamePresetRefresh() {
        let adapter = Adapter()
        adapter.availability = .ready
        let controller = NativeSceneResolution(adapters: [adapter])
        func tick(_ time: Double, width: Int = 3840, enabled: Bool = true) {
            controller.reconcile(requested: enabled, outputForced: true, metalFXActive: false,
                                 width: width, height: width * 9 / 16, now: time) {}
        }
        adapter.diagnostics = ["cameraUsesLayerSceneTarget": true, "cameraTargetWidth": 2292, "cameraTargetHeight": 1288]
        tick(0)
        #expect(controller.report["cameraMatchesRequestedSize"] as? Bool == false)
        adapter.overridden = true
        tick(1)
        for _ in 0..<30 { tick(1.1) }
        #expect(adapter.requests == [true, true])
        adapter.overridden = false
        adapter.diagnostics["cameraTargetWidth"] = 3840
        adapter.diagnostics["cameraTargetHeight"] = 2160
        tick(2)
        #expect(controller.report["cameraMatchesRequestedSize"] as? Bool == true)
        #expect(adapter.requests == [true, true, false, true])
        #expect(controller.report["status"] as? String == "engineAccepted")
        adapter.overridden = true
        tick(3)
        tick(4)
        #expect(adapter.requests.count == 5)
        adapter.overridden = false
        tick(4, width: 5120)
        #expect(controller.report["cameraMatchesRequestedSize"] as? Bool == false)
        #expect(adapter.requests.suffix(2) == [false, true])
        adapter.overridden = true
        tick(5, width: 5120)
        tick(5.1, width: 5120, enabled: false)
        #expect(!controller.managesScene && adapter.requests.last == false)
    }

    @Test func failedRestorationDoesNotReleaseOwnershipOrRetryForever() {
        let adapter = Adapter()
        adapter.availability = .ready
        let controller = NativeSceneResolution(adapters: [adapter])
        controller.reconcile(requested: true, outputForced: true, metalFXActive: false) {}
        adapter.restoreAllowed = false
        for _ in 0..<5 { controller.reconcile(requested: false, outputForced: false, metalFXActive: false) {} }
        #expect(adapter.requests == [true, false, false, false])
        #expect(controller.managesScene && !controller.needsRestoreRetry)
        #expect(controller.report["status"] as? String == "restartToRestore")
    }

    #if os(macOS) && !targetEnvironment(macCatalyst)
    @Test func productionAdapterUsesOnlyVerifiedReversibleEngineCalls() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let source = root.appendingPathComponent("Modules/graphics/Sources/MulgGraphicsHooks")
        let binary = work.appendingPathComponent("native-scene-fixture")
        func run(_ executable: String, _ arguments: [String]) throws {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = pipe; process.standardError = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0, Comment(rawValue: String(decoding: output, as: UTF8.self)))
        }
        for name in ["NativeSceneResolution.m", "MobilePresetSceneResolution.m", "UnityDisplayAdoption.m", "GenshinSceneResolution.m"] {
            let fixture = root.appendingPathComponent("Modules/graphics/Tests/HookFixtures/\(name)")
            try run("/usr/bin/xcrun", ["clang", "-fobjc-arc", "-fblocks", "-I", source.path,
                "-I", root.appendingPathComponent("Modules/engine/Sources/MulgEngineHooks/include").path,
                "-I", source.appendingPathComponent("include").path, fixture.path,
                "-framework", "Foundation", "-framework", "CoreGraphics", "-o", binary.path])
            try run(binary.path, [])
        }
    }

    /// The picked size keeps its shape at every window size, although Unity's view starts upright.
    @Test func unityPictureKeepsItsProportionsWhenResized() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let binary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: binary) }
        func run(_ executable: String, _ arguments: [String]) throws -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = pipe; process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            try #require(process.terminationStatus == 0, Comment(rawValue: output))
            return output
        }
        let sdk = try run("/usr/bin/xcrun", ["--sdk", "macosx", "--show-sdk-path"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let source = root.appendingPathComponent("Modules/graphics/Sources/MulgGraphicsHooks")
        _ = try run("/usr/bin/xcrun", ["--sdk", "macosx", "clang", "-target", "arm64-apple-ios17.0-macabi", "-isysroot", sdk,
            "-iframework", sdk + "/System/iOSSupport/System/Library/Frameworks", "-fobjc-arc", "-fblocks", "-w",
            "-I", source.path, "-I", source.appendingPathComponent("include").path,
            "-I", root.appendingPathComponent("Modules/engine/Sources/MulgEngineHooks/include").path,
            root.appendingPathComponent("Modules/graphics/Tests/HookFixtures/UnityOrientation.m").path,
            "-framework", "UIKit", "-framework", "MetalKit", "-framework", "Metal", "-framework", "QuartzCore",
            "-framework", "Foundation", "-framework", "CoreGraphics", "-o", binary.path])
        _ = try run(binary.path, [])
    }

    /// Each build stands for another game version: other addresses, registers and field offsets.
    @Test(arguments: [["-O1"], ["-O2"], ["-Os", "-DGAP=8"], ["-O3", "-DGAP=16"], ["-Oz", "-DGAP=24"],
                      ["-O2", "-DBRANCHED_INDEX"], ["-Os", "-DOPTIONAL_OBJECT"], ["-O2", "-DGETTER_ARGUMENT"],
                      ["-O2", "-DNO_PUBLISHER"], ["-O2", "-DTWO_PUBLISHERS"]])
    func sceneScaleIsFoundInAnyEngineVersion(flags: [String]) throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let source = root.appendingPathComponent("Modules/graphics/Sources/MulgGraphicsHooks")
        let fixtures = root.appendingPathComponent("Modules/graphics/Tests/HookFixtures")
        let engine = work.appendingPathComponent("engine.o"), binary = work.appendingPathComponent("discovery")
        func run(_ executable: String, _ arguments: [String]) throws {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = pipe; process.standardError = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0, Comment(rawValue: String(decoding: output, as: UTF8.self)))
        }
        try run("/usr/bin/xcrun", ["clang"] + flags + ["-c",
            fixtures.appendingPathComponent("ScenePublisherEngine.c").path, "-o", engine.path])
        try run("/usr/bin/xcrun", ["clang", "-fobjc-arc", "-fblocks", "-I", source.appendingPathComponent("include").path,
            fixtures.appendingPathComponent("ScenePublisherDiscovery.m").path,
            source.appendingPathComponent("MulgMobilePresetSceneResolution.m").path, engine.path,
            "-framework", "Foundation", "-framework", "CoreGraphics", "-o", binary.path])
        let refused = flags.contains("-DNO_PUBLISHER") || flags.contains("-DGETTER_ARGUMENT") ? ["not found"] : flags.contains("-DTWO_PUBLISHERS") ? ["ambiguous"] : []
        try run(binary.path, refused)
    }
    #endif
}
