import Foundation
import MachO
import Testing
import MulgContracts
@testable import MulgLibrary

@Suite struct SilverPalaceResolutionTests {
    @Test func genericUnrealPacerTracksDisplayWithoutChangingGraphics() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let root = home.appendingPathComponent("Support/com.test.pacer")
        let folder = root.appendingPathComponent("Data/Library/Example/Saved/Config/IOS")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Engine.ini")
        try Data("../../../Example/Example.uproject".utf8).write(to: home.appendingPathComponent("uecommandline.txt"))
        var settings = GameSettings(bundleIdentifier: "com.test.pacer")
        settings.mulg.graphics.forceRenderResolution = false
        settings.mulg.display.uncapFrameRate = true
        settings.mulg.display.frameRateCap = 120
        settings.mulg.display.frameCapBelowRefresh = false
        let source = Data("[SystemSettings]\r\nr.ShadowQuality=5\r\nr.ScreenPercentage=100\r\n".utf8)
        try source.write(to: file)
        for hz in [60, 75, 90, 100, 120, 144, 165, 180, 240, 360, 60] {
            try UnrealResolution.prepare(root: root, bundleURL: home, settings: settings, recovery: false, displayMaximum: hz)
            let data = try Data(contentsOf: file)
            #expect(data.starts(with: source))
            if hz <= 60 { #expect(data == source); continue }
            let extra = String(decoding: data.dropFirst(source.count), as: UTF8.self)
            #expect(extra.contains("t.MaxFPS=\(min(hz, 120))\n"))
            #expect(extra.components(separatedBy: "rhi.SyncInterval=1\n").count == 2)
            #expect(!extra.contains("FrameRemainder") && !extra.contains("TaskGraph.Configured"))
            #expect(!extra.contains("ScreenPercentage") && !extra.contains("r.SetRes") && !extra.contains("Quality"))
        }
    }

    @Test func schedulingBudget() {
        typealias Policy = UnrealResolution.Scheduling
        #expect(Policy.select(fast: 0, active: 12, silver: true) == .legacy)
        #expect(Policy.select(fast: 6, active: 12, silver: false) == .parallel)
        #expect(Policy.select(fast: 6, active: 12, silver: true) == .expanded)
        #expect(Policy.select(fast: 6, active: 8, silver: true) == .expanded)
        #expect(Policy.select(fast: 6, active: 6, silver: true) == .parallel)
        #expect(Policy.select(fast: 12, active: 16, silver: true) == .parallel)
    }

    @Test func parallelMobileBudget() {
        #expect(!UnrealResolution.canParallelizeMobile(fast: 0, active: 16))
        #expect(!UnrealResolution.canParallelizeMobile(fast: 4, active: 12))
        #expect(!UnrealResolution.canParallelizeMobile(fast: 6, active: 6))
        #expect(UnrealResolution.canParallelizeMobile(fast: 6, active: 8))
        #expect(UnrealResolution.canParallelizeMobile(fast: 12, active: 16))
    }

    @Test func mobileRenderControlsRequireBothNamesInsideTheStringTable() throws {
        let gate = "r.RDG.ParallelMobile"
        let batching = "r.RHICmd.ParallelTranslate.CombineSingleAndParallel"
        func image(_ strings: String) throws -> Data {
            let table = try #require(strings.data(using: .utf16LittleEndian))
            var data = Data(count: 184) // 64-bit header, one segment and one section
            data.setUInt32(MH_MAGIC_64, at: 0)
            data.setUInt32(UInt32(bitPattern: CPU_TYPE_ARM64), at: 4)
            data.setUInt32(1, at: 16)
            data.setUInt32(152, at: 20)
            data.setUInt32(UInt32(LC_SEGMENT_64), at: 32)
            data.setUInt32(152, at: 36)
            data.setUInt32(1, at: 96)
            data.replaceSubrange(104..<113, with: "__ustring".utf8)
            data.replaceSubrange(120..<126, with: "__TEXT".utf8)
            data.setUInt32(UInt32(table.count), at: 144)
            data.setUInt32(184, at: 152)
            data.append(table)
            return data
        }
        let valid = try image(gate + "\0" + batching + "\0")
        func work(_ data: Data) -> UnrealResolution.RenderWork {
            UnrealResolution.mobileRenderWork(in: data, checkStreaming: true)
        }
        let streaming = try image(gate + "\0" + batching + "\0r.FlushRHIThreadOnSTreamingTextureLocks\0")
        #expect(work(streaming) == .parallelStreaming)
        #expect(UnrealResolution.mobileRenderWork(in: streaming, checkStreaming: false) == .parallelMobile)
        #expect(work(valid) == .parallelMobile)
        #expect(work(Data()) == .standard)
        #expect(try work(image(gate + "\0")) == .standard)
        #expect(try work(image(gate + "Other\0" + batching + "\0")) == .standard)
        var short = valid
        short.setUInt32(2, at: 144)
        #expect(work(short) == .standard)
        for field in [96, 144, 148, 152] {
            var broken = valid
            broken.setUInt32(.max, at: field)
            #expect(work(broken) == .standard)
        }
    }

    @Test func mobileRenderWorkIsAdditiveAndReversible() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Engine.ini")
        let original = Data("[SystemSettings]\r\nr.ShadowQuality=5\r\nr.ScreenPercentage=100\r\n".utf8)
        let commands = "r.RDG.ParallelMobile=1\nr.RHICmd.ParallelTranslate.CombineSingleAndParallel=0\n"
        for id in ["com.example.generic", SilverPalaceResolution.identifier] {
            func apply(_ enabled: Bool, target: Int? = 120, native: Bool = true,
                       policy: UnrealResolution.Scheduling = .parallel, streaming: Bool = false,
                       height: Int = 2160) throws -> String {
                try UnrealResolution.prepareEngine(directory: folder, identifier: id,
                    size: target == nil ? nil : (3840, height), target: target, scheduling: policy,
                    nativePacing: native, allowOverlap: true, renderWork: enabled ? (streaming ? .parallelStreaming : .parallelMobile) : .standard)
                return try String(contentsOf: file, encoding: .utf8)
            }
            try original.write(to: file)
            let previous = try apply(false)
            let enabled = try apply(true)
            #expect(enabled.components(separatedBy: commands).count == 2)
            #expect(enabled.replacingOccurrences(of: commands, with: "") == previous)
            let flush = "r.FlushRHIThreadOnSTreamingTextureLocks=0\n"
            let streaming = try apply(true, streaming: true)
            #expect(streaming == (id == SilverPalaceResolution.identifier
                ? enabled.replacingOccurrences(of: commands, with: commands + flush) : enabled))
            #expect(try apply(true, streaming: true) == streaming)
            #expect(try !apply(true, streaming: true, height: 1440).contains(flush))
            #expect(try apply(true) == enabled)
            let customFlush = original + Data("r.FlushRHIThreadOnStreamingTextureLocks = 1\r\n".utf8)
            try customFlush.write(to: file)
            let configured = try apply(true, streaming: true)
            #expect(configured.contains(commands) && !configured.contains(flush))
            _ = try apply(false, target: nil)
            #expect(try Data(contentsOf: file) == customFlush)
            try original.write(to: file)
            _ = try apply(true, streaming: true)
            #expect(try apply(false) == previous)
            #expect(try !apply(true, native: false).contains(commands))
            #expect(try !apply(true, policy: .legacy).contains(commands))
            #expect(try apply(true, target: 90).contains("t.MaxFPS=90\n"))
            _ = try apply(false, target: nil)
            #expect(try Data(contentsOf: file) == original)
            for override in ["r.RDG.ParallelMobile = 0", "r.rdg.parallelexecute=0", "r.RHICmdBypass=1",
                             "r.RHICmd.ParallelTranslate.CombineSingleAndParallel=1"] {
                let custom = original + Data((override + "\r\n").utf8)
                try custom.write(to: file)
                let configured = try apply(true)
                #expect(!configured.contains(commands))
                #expect(configured.contains("r.RHICmd.ParallelTranslate.Enable=1\n"))
                _ = try apply(false, target: nil)
                #expect(try Data(contentsOf: file) == custom)
            }
            let edited = enabled.replacingOccurrences(of: "r.RDG.ParallelMobile=1", with: "r.RDG.ParallelMobile=0")
            try Data(edited.utf8).write(to: file)
            #expect(try apply(false, target: nil) == edited)
        }
    }

    @Test func schedulingMigrationAndRecovery() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Engine.ini")
        let original = Data("\u{feff}[SystemSettings]\r\nr.ShadowQuality=5\r\n".utf8)
        try original.write(to: file)
        func apply(_ policy: UnrealResolution.Scheduling, fps: Int? = 120) throws -> String {
            try UnrealResolution.prepareEngine(directory: directory, identifier: SilverPalaceResolution.identifier,
                                               size: nil, target: fps, scheduling: policy)
            return try String(contentsOf: file, encoding: .utf8)
        }
        let legacy = try apply(.legacy)
        #expect(legacy.contains("t.MaxFPS=120\n"))
        #expect(legacy.contains("rhi.SyncInterval=1\n"))
        #expect(!legacy.contains("SleepForFrameRemainder"))
        #expect(!legacy.contains("r.VSync="))
        let prior = legacy.replacingOccurrences(of: "rhi.SyncInterval=1\nrhi.SyncAllowEarlyKick=1\n", with: "")
        try Data(("\u{feff}" + prior).utf8).write(to: file)
        #expect(try apply(.legacy) == legacy)
        let expanded = try apply(.expanded)
        #expect(expanded.contains("TaskGraph.ConfiguredNumForegroundWorkers=3\nTaskGraph.ConfiguredNumBackgroundWorkers=2"))
        #expect(try apply(.expanded) == expanded)
        let sleep = expanded.replacingOccurrences(of: "rhi.SyncAllowEarlyKick=1\n",
            with: "rhi.SyncAllowEarlyKick=1\nt.FramePacing.SleepForFrameRemainder=1\n")
        try Data(("\u{feff}" + sleep).utf8).write(to: file)
        try UnrealResolution.prepareEngine(directory: directory, identifier: SilverPalaceResolution.identifier,
                                           size: nil, target: 120, scheduling: .expanded, allowOverlap: true)
        let overlap = try String(contentsOf: file, encoding: .utf8)
        #expect(!overlap.contains("SleepForFrameRemainder"))
        #expect(overlap.contains("r.OneFrameThreadLag=1\nr.GTSyncType=0\n"))
        #expect(try apply(.expanded) == expanded)
        let generic = try apply(.parallel)
        #expect(generic.contains("r.MeshDrawCommands.ParallelPassSetup=1"))
        #expect(!generic.contains("TaskGraph."))
        #expect(try apply(.legacy) == legacy)
        _ = try apply(.expanded)
        _ = try apply(.legacy, fps: nil)
        #expect(try Data(contentsOf: file) == original)
        let userPacer = "[SystemSettings]\nrhi.SyncInterval = 2\n"
        try Data(userPacer.utf8).write(to: file)
        let custom = try apply(.parallel)
        #expect(!custom.contains("rhi.SyncInterval=1"))
        #expect(custom.contains("r.MeshDrawCommands.ParallelPassSetup=1"))
        #expect(try apply(.legacy, fps: nil) == userPacer)
        try Data("[SystemSettings]\nTaskGraph.ConfiguredNumForegroundWorkers = 5".utf8).write(to: file)
        #expect(try !apply(.expanded).contains("ConfiguredNumBackgroundWorkers"))
        let edited = expanded.replacingOccurrences(of: "Workers=3", with: "Workers=7")
        try Data(edited.utf8).write(to: file)
        #expect(try apply(.legacy, fps: nil) == edited)
    }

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
