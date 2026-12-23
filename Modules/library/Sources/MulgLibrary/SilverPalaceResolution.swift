#if os(macOS) && !targetEnvironment(macCatalyst)
import Foundation
import MachO
import MulgContracts

/// Let Unreal size its own attachments while UIKit retains the working menu scale.
public enum SilverPalaceResolution {
    public static let identifier = "com.elementagames.silverpalace.apple"

    public static func usesEnginePreset(_ settings: GameSettings) -> Bool {
        settings.bundleIdentifier == identifier && settings.unrealRenderSize != nil
    }
}

public enum UnrealResolution {
    // Migrate only the exact file created by the original Silver Palace preset.
    static let preset = Data("""
    ; Mulg managed Silver Palace 4K
    [SystemSettings]
    r.SetRes=3840x2160
    r.Mobile.DesiredResX=0
    r.Mobile.DesiredResY=2160
    r.ScreenPercentage=100

    """.utf8)

    private static func projectName(bundleURL: URL, identifier: String) -> String? {
        if identifier == SilverPalaceResolution.identifier { return "SilverPalace" }
        for name in ["uecommandline.txt", "ue4commandline.txt"] {
            let url = bundleURL.appendingPathComponent(name)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let count = values.fileSize, count <= 65536,
                  let line = try? String(contentsOf: url, encoding: .utf8) else { continue }
            // Never use a bundle-supplied path. Accept only the project basename.
            let pattern = #"(?i)(?:^|(?<=[/\\="\s]))[a-z0-9_-]+\.uproject(?=["\s]|$)"#
            if let match = line.range(of: pattern, options: .regularExpression) {
                return String(line[match].dropLast(".uproject".count))
            }
        }
        return nil
    }

    private static let start = "\n; Mulg Unreal resolution begin\n"
    private static let end = "; Mulg Unreal resolution end\n"

    // Let Unreal derive the other mobile axis from its viewport. Keep the game's
    // cooked rendering and AA methods, tuning quality only where supported.
    private static func block(width: Int, height: Int, silver: Bool, version: Int = 4) -> String {
        // Silver Palace's mobile renderer has two additional height overrides
        // that take priority over the stock UE screen percentages.
        let game = silver ? """
        r.CustomScreenPercentage=\(height)
        r.BaseHeightScreenPercentage=100 \(height)
        r.RayTracing.BaseHeightScreenPercentage=100 \(height)
        r.PostProcessAAQuality=4
        r.ShadowQuality=5
        r.LightFunctionQuality=1

        """ : ""
        // Screen effects follow the primary scene. Shadow maps are square and
        // packed by UE, so raise their limits without resizing atlas textures.
        let shadowLimit = height > 1440 ? 4096 : 2048
        let minHeight = Int((Double(width) * Double(height) * 9 / 16).squareRoot().rounded(.down))
        let effects = version == 1 ? "" : """
        r.ScreenPercentage.MinResolution=\(minHeight)
        r.ScreenPercentage.MaxResolution=0
        r.DynamicRes.ThrottlingMaxScreenPercentage=100
        r.Mobile.SeparateTranslucencyScreenPercentage=100
        r.SeparateTranslucencyScreenPercentage=100
        r.Translucency.DynamicRes.MinScreenPercentage=100
        r.Translucency.DynamicRes.MaxScreenPercentage=100
        r.Mobile.SSAOHalfResolution=0
        r.Mobile.AmbientOcclusionQuality=3
        r.Mobile.DOF.DownsampleFactor=1
        r.Mobile.PixelFogQuality=1
        r.Mobile.PixelProjectedReflectionQuality=3
        r.SSR.HalfResSceneColor=0
        r.SSR.Quality=4
        r.Shadow.MaxResolution=\(shadowLimit)
        r.Shadow.MaxCSMResolution=\(shadowLimit)
        r.Shadow.TexelsPerPixel=2
        r.Bloom.ScreenPercentage=100
        r.Mobile.BloomQuality=2
        r.Mobile.Bloom.FilterQuality=2
        r.MaxAnisotropy=16

        """
        // Silver Palace uses a separate character shadow mask even at 100%
        // screen percentage. Its resolution is relative to the selected scene.
        let lighting = version < 3 ? "" : """
        r.LocalFogVolume.HalfResolution=0
        r.DiffuseIndirect.HalfRes=0
        r.SSS.HalfRes=0
        r.LightShaftDownSampleFactor=1
        r.MotionBlur.HalfResInput=0
        r.MotionBlur.HalfResGather=0
        r.Water.SingleLayer.RefractionDownsampleFactor=1
        r.VRS.Enable=0

        """ + (silver ? """
        r.Cartoon.Mobile.SpecialMaskShadow.HalfRes=0
        r.Mobile.UseDeferredShadowShading=1
        r.Mobile.UseDeferredProbeGIShading=1
        r.Mobile.UseDeferredSkyReflection=1
        r.Mobile.DistantShadow.Enabled=1
        r.SPFogVRS=0
        r.SPFogVRCS=0

        """ : "")
        // Let the streamer request finer cooked mips at 4K and above. Keep
        // the game's pool budget and eviction policy for long sessions.
        let textures = version >= 4 && height >= 2160 ? """
        r.Streaming.MaxEffectiveScreenSize=0
        r.Streaming.MipBias=0
        r.Streaming.UseAllMips=1
        r.Streaming.Boost=1.5

        """ : ""
        return start + """
        [SystemSettings]
        r.SetRes=\(width)x\(height)
        r.Mobile.DesiredResX=0
        r.Mobile.DesiredResY=\(height)
        r.ScreenPercentage=100
        r.SecondaryScreenPercentage.GameViewport=100
        r.DynamicRes.OperationMode=0
        r.DynamicRes.MinScreenPercentage=100
        r.DynamicRes.MaxScreenPercentage=100
        r.ScreenPercentage.Default.Mobile.Mode=0
        r.ScreenPercentage.Default=100

        """ + game + effects + lighting + textures + end
    }

    private static let rateStart = "\n; Mulg Unreal frame rate begin\n"
    private static let rateEnd = "; Mulg Unreal frame rate end\n"

    // Mirrors the display module's launch policy. Battery, thermal and background
    // limits stay live in the display and presentation hooks.
    static func frameTarget(_ settings: GameSettings, displayMaximum: Int) -> Int? {
        let display = settings.mulg.display
        guard settings.mulg.engine.isModuleEnabled(.display),
              display.uncapFrameRate || ResolutionMode(setting: settings.resolution) == .display,
              displayMaximum > 60 else { return nil }
        let ceiling = display.frameRateCap > 0 ? display.frameRateCap : displayMaximum
        let refresh = display.frameCapBelowRefresh ? displayMaximum - (displayMaximum >= 100 ? 4 : 2) : displayMaximum
        let target = min(ceiling, refresh, 1000)
        return target > 60 ? target : nil
    }

    // Keep every emitted variant recognisable on downgrade to a smaller CPU,
    // disabling thread priority, or a recovery launch.
    enum Scheduling: CaseIterable {
        case legacy, parallel, expanded

        static func select(fast: Int, active: Int, silver: Bool) -> Self {
            guard fast >= 4, active >= 6 else { return .legacy }
            // Only Silver Palace has been checked for the paired startup overrides.
            // Reserve three fast cores for the game, render and RHI threads.
            // Only request the extra lane when three foreground workers fit
            // alongside those threads and two more cores are available for IO.
            // Keep the platform's wider pool on machines with more free lanes.
            let available = min(fast, active - 2) - 3
            return silver && available == 3 ? .expanded : .parallel
        }

        var commands: String {
            guard self != .legacy else { return "" }
            let parallel = """
            ios.UseHighQoSForPerformanceThreads=1
            r.MeshDrawCommands.ParallelPassSetup=1
            r.MeshDrawCommands.CacheMultithreaded=1
            r.RHICmd.ParallelTranslate.Enable=1

            """
            guard self == .expanded else { return parallel }
            return parallel + """
            TaskGraph.ConfiguredNumForegroundWorkers=3
            TaskGraph.ConfiguredNumBackgroundWorkers=2

            """
        }
    }

    // Reserve a fast lane each for game, render and RHI, plus three for
    // recording independent passes. Leave headroom for streaming and the OS.
    static func canParallelizeMobile(fast: Int, active: Int) -> Bool {
        fast >= 6 && active >= 8
    }

    // Engine forks ship different sets of console variables. Require evidence
    // of both controls before changing either one. Only inspect the mapped
    // string table, never copy or search the entire executable at game launch.
    static func mobileRenderWork(in image: Data, checkStreaming: Bool) -> RenderWork {
        guard image.startIndex == 0, let commands = try? MachOImage.loadCommands(in: image) else { return .standard }
        let header = MemoryLayout<segment_command_64>.size
        let stride = MemoryLayout<section_64>.size
        for segment in commands where segment.command == UInt32(LC_SEGMENT_64) && segment.size >= header {
            let count = Int(image.uint32(at: segment.offset + 64))
            guard count <= (segment.size - header) / stride else { return .standard }
            for index in 0..<count {
                let section = segment.offset + header + index * stride
                guard image[section..<(section + 16)].starts(with: "__ustring\0".utf8),
                      image[(section + 16)..<(section + 32)].starts(with: "__TEXT\0".utf8) else { continue }
                let start = Int(image.uint32(at: section + 48))
                let size = image.uint64(at: section + 40)
                guard size > 0, size <= 32 * 1024 * 1024, start <= image.count,
                      Int(size) <= image.count - start else { return .standard }
                let range = start..<(start + Int(size))
                func supported(_ line: Substring) -> Bool {
                    let name = String(line.prefix { $0 != "=" }) + "\0"
                    guard let key = name.data(using: .utf16LittleEndian) else { return false }
                    return image.range(of: key, in: range) != nil
                }
                guard RenderWork.parallelMobile.commands.split(separator: "\n").allSatisfy(supported) else {
                    return .standard
                }
                return checkStreaming && supported(RenderWork.streamingCommand[...]) ? .parallelStreaming : .parallelMobile
            }
        }
        return .standard
    }

    private static func mobileRenderWork(_ bundle: URL, checkStreaming: Bool) -> RenderWork {
        guard let executable = Bundle(url: bundle)?.executableURL?.resolvingSymlinksInPath(),
              executable.deletingLastPathComponent().path == bundle.resolvingSymlinksInPath().path,
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let image = try? Data(contentsOf: executable, options: .alwaysMapped) else { return .standard }
        return mobileRenderWork(in: image, checkStreaming: checkStreaming)
    }

    enum RenderWork: CaseIterable {
        case standard, parallelMobile, parallelStreaming

        // This fork's texture streamer tracks hazards on its own. Avoid draining
        // the RHI thread on each streaming lock while loading high-resolution mips.
        static let streamingCommand = "r.FlushRHIThreadOnSTreamingTextureLocks=0\n"

        var commands: String {
            if self == .parallelStreaming { return Self.parallelMobile.commands + Self.streamingCommand }
            guard self == .parallelMobile else { return "" }
            // Mobile RDG has its own gate. Let UE choose eligible passes and
            // honor the platform's execution mode. Keep serial command lists
            // from pulling parallel translation jobs back onto the RHI thread.
            return """
            r.RDG.ParallelMobile=1
            r.RHICmd.ParallelTranslate.CombineSingleAndParallel=0

            """
        }
    }

    private static func fastCoreCount() -> Int {
        func read(_ key: String) -> Int {
            var value: Int32 = 0
            var size = MemoryLayout.size(ofValue: value)
            return sysctlbyname(key, &value, &size, nil, 0) == 0 ? Int(value) : 0
        }
        let levels = read("hw.nperflevels")
        guard (2...8).contains(levels) else { return 0 }
        return (0..<(levels - 1)).reduce(0) { $0 + read("hw.perflevel\($1).physicalcpu") }
    }

    private enum Pacing: CaseIterable {
        case original, native, previousSleep, overlap

        var commands: String {
            // The iOS pacer divides maximumFramesPerSecond by rhi.SyncInterval.
            // Two refreshes at the reported 120 Hz would still restrict UE to 60.
            // Keep VSync and let t.MaxFPS and the Metal cap enforce the chosen rate.
            guard self != .original else { return "" }
            let native = "rhi.SyncInterval=1\nrhi.SyncAllowEarlyKick=1\n"
            switch self {
            case .previousSleep:
                // Read-only migration of the first pacing build. Its extra
                // deadline consistently missed the intended frame budget.
                return native + "t.FramePacing.SleepForFrameRemainder=1\n"
            case .overlap:
                // Let the game prepare N+1 while the renderer finishes N.
                // Sync at the render thread instead of waiting for a GPU flip.
                return native + "r.OneFrameThreadLag=1\nr.GTSyncType=0\n"
            default:
                return native
            }
        }
    }

    private static func rateBlock(_ target: Int, _ scheduling: Scheduling, _ pacing: Pacing,
                                  _ work: RenderWork = .standard) -> String {
        // UE's iOS pacer and engine tick limiter are independent. Avoid fixed
        // time steps, which would change simulation speed on slower hardware.
        rateStart + """
        [/Script/Engine.Engine]
        bSmoothFrameRate=False
        bUseFixedFrameRate=False
        [/Script/IOSRuntimeSettings.IOSRuntimeSettings]
        FrameRateLock=PUFRL_None
        bEnableDynamicMaxFPS=True
        [SystemSettings]
        t.MaxFPS=\(target)
        rhi.Metal.PresentFramePacing=0

        """ + pacing.commands + scheduling.commands + work.commands + rateEnd
    }

    /// Called under the launch lease. Preserve unrelated bytes and skip ambiguous
    /// ownership, unsupported encodings and symlinks.
    public static func prepare(root: URL, bundleURL: URL, settings: GameSettings, recovery: Bool,
                               displayMaximum: Int = 60) throws {
        let identifier = settings.bundleIdentifier
        let support = root.deletingLastPathComponent()
        guard root.lastPathComponent == identifier, support.lastPathComponent == "Support",
              let project = projectName(bundleURL: bundleURL, identifier: identifier) else { return }
        let size = recovery ? nil : settings.unrealRenderSize
        let target = recovery ? nil : frameTarget(settings, displayMaximum: displayMaximum)
        let files = FileManager.default
        var directory = support.deletingLastPathComponent()
        for (index, part) in ["Support", identifier, "Data", "Library", project, "Saved", "Config", "IOS"].enumerated() {
            directory.appendPathComponent(part, isDirectory: true)
            if !files.fileExists(atPath: directory.path) {
                guard size != nil || target != nil, index >= 4 else { return }
                try files.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            let attributes = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attributes.isDirectory == true, attributes.isSymbolicLink == false else { return }
        }
        // Each override can be restored independently even if the other file
        // is missing, read-only or was rewritten by the game.
        do {
            let ue5 = files.fileExists(atPath: bundleURL.appendingPathComponent("uecommandline.txt").path)
            let tune = target != nil && settings.mulg.engine.prioritizeGameThreads && ue5
            let fast = tune ? fastCoreCount() : 0
            let active = tune ? ProcessInfo.processInfo.activeProcessorCount : 0
            let scheduling: Scheduling = tune ? .select(fast: fast, active: active,
                silver: identifier == SilverPalaceResolution.identifier) : .legacy
            let checkStreaming = identifier == SilverPalaceResolution.identifier && (size?.height ?? 0) >= 2160
            let work: RenderWork = canParallelizeMobile(fast: fast, active: active)
                ? mobileRenderWork(bundleURL, checkStreaming: checkStreaming) : .standard
            try prepareEngine(directory: directory, identifier: identifier, size: size, target: target,
                              scheduling: scheduling, nativePacing: ue5, allowOverlap: !settings.mulg.display.lowLatency,
                              renderWork: work)
        } catch {
            try? UnrealFrameLimit.prepare(directory: directory, target: target)
            throw error
        }
        try UnrealFrameLimit.prepare(directory: directory, target: target)
    }

    static func prepareEngine(directory: URL, identifier: String,
                              size: (width: Int, height: Int)?, target: Int?, scheduling: Scheduling,
                              nativePacing: Bool = true, allowOverlap: Bool = false, renderWork: RenderWork = .standard) throws {
        let files = FileManager.default
        let file = directory.appendingPathComponent("Engine.ini")
        let silver = identifier == SilverPalaceResolution.identifier
        func request(existing: String) -> String {
            let resolution = size.map { block(width: $0.width, height: $0.height, silver: silver) } ?? ""
            guard let target else { return resolution }
            // Preserve explicit overrides outside the managed block. A custom
            // worker count should not turn off the independent pacer fix.
            func customized(_ commands: String) -> Bool {
                commands.split(separator: "\n").contains { line in
                    existing.localizedCaseInsensitiveContains(String(line.prefix { $0 != "=" }))
                }
            }
            let policy: Scheduling = customized(scheduling.commands) ? .legacy : scheduling
            guard nativePacing else { return resolution + rateBlock(target, policy, .original) }
            var pacing: Pacing = allowOverlap && policy != .legacy ? .overlap : .native
            if customized(pacing.commands) {
                pacing = customized(Pacing.native.commands) ? .original : .native
            }
            let useParallel = renderWork != .standard && policy != .legacy
                && !customized(RenderWork.parallelMobile.commands)
                && !customized("r.RDG.ParallelExecute\nr.RDG.ImmediateMode\nr.RHICmdBypass")
            let stream = renderWork == .parallelStreaming && silver && (size?.height ?? 0) >= 2160
                && !customized(RenderWork.streamingCommand)
            let work: RenderWork = useParallel ? (stream ? .parallelStreaming : .parallelMobile) : .standard
            return resolution + rateBlock(target, policy, pacing, work)
        }
        guard files.fileExists(atPath: file.path) else {
            let requested = request(existing: "")
            if !requested.isEmpty { try Data(requested.utf8).write(to: file, options: .withoutOverwriting) }
            return
        }
        let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard values.isSymbolicLink == false, values.isRegularFile == true,
              let count = values.fileSize, count <= 4 * 1024 * 1024 else { return }
        let original = try Data(contentsOf: file)
        guard var content = String(validating: original, as: UTF8.self), !content.contains("\0") else { return }
        let emptyMarker = "; Mulg restore empty Engine.ini\n"
        var restoreEmpty = original.isEmpty
        if let begin = content.range(of: rateStart) {
            guard let finish = content.range(of: rateEnd, range: begin.upperBound..<content.endIndex) else { return }
            let body = content[begin.upperBound..<finish.lowerBound]
            restoreEmpty = body.hasPrefix(emptyMarker)
            let existing = rateStart + String(body.dropFirst(restoreEmpty ? emptyMarker.count : 0)) + rateEnd
            guard let line = body.split(separator: "\n").first(where: { $0.hasPrefix("t.MaxFPS=") }),
                  let fps = Int(line.dropFirst("t.MaxFPS=".count)), (61...1000).contains(fps),
                  Scheduling.allCases.contains(where: { policy in
                      Pacing.allCases.contains { pacing in
                          RenderWork.allCases.contains { existing == rateBlock(fps, policy, pacing, $0) }
                      }
                  })
            else { return }
            content.removeSubrange(begin.lowerBound..<finish.upperBound)
        }
        guard !content.contains("; Mulg Unreal frame rate ") else { return }
        if identifier == SilverPalaceResolution.identifier && original == preset {
            content = ""
        } else if let begin = content.range(of: start) {
            guard let finish = content.range(of: end, range: begin.upperBound..<content.endIndex) else { return }
            let body = content[begin.upperBound..<finish.lowerBound]
            restoreEmpty = body.hasPrefix(emptyMarker)
            // An engine rewrite or user edit inside our markers is no longer ours to remove.
            guard let resolution = body.split(separator: "\n").first(where: { $0.hasPrefix("r.SetRes=") }) else { return }
            let dimensions = resolution.dropFirst("r.SetRes=".count).split(separator: "x")
            guard dimensions.count == 2, let width = Int(dimensions[0]), let height = Int(dimensions[1]),
                  (1...16384).contains(width), (1...16384).contains(height) else { return }
            let existing = start + String(body.dropFirst(restoreEmpty ? emptyMarker.count : 0)) + end
            guard (1...4).contains(where: {
                existing == block(width: width, height: height, silver: silver, version: $0)
            }) else { return }
            content.removeSubrange(begin.lowerBound..<finish.upperBound)
        }
        guard !content.contains("; Mulg Unreal resolution ") else { return }
        let requested = request(existing: content)
        let first = size == nil ? rateStart : start
        let managed = restoreEmpty ? requested.replacingOccurrences(of: first, with: first + emptyMarker) : requested
        let updated = Data((content + managed).utf8)
        guard updated != original else { return }
        if updated.isEmpty && !restoreEmpty {
            try files.removeItem(at: file)
        } else {
            try updated.write(to: file, options: .atomic)
        }
    }
}
#endif
