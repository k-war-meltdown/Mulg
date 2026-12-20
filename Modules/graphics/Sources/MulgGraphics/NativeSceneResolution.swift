import Foundation
import MulgGraphicsHooks

/// A scene adapter must use the renderer's own API and be able to undo its request.
/// Capability discovery is read-only; stripped engines require an exact verified binary ABI.
@MainActor
protocol NativeSceneResolutionAdapter: AnyObject {
    func probe() -> MulgNativeSceneState
    func apply(_ enabled: Bool) -> MulgNativeSceneState
    var ownsEngineValues: Bool { get }
    var diagnostics: [String: Any] { get }
}

@MainActor
final class UnityNativeSceneResolutionAdapter: NativeSceneResolutionAdapter {
    func probe() -> MulgNativeSceneState { mulg_native_scene_probe() }
    func apply(_ enabled: Bool) -> MulgNativeSceneState { mulg_native_scene_update(enabled) }
    var ownsEngineValues: Bool { mulg_native_scene_owns_values() }
    var diagnostics: [String: Any] { mulg_native_scene_report() }
}

@MainActor
final class PostProcessNativeSceneResolutionAdapter: NativeSceneResolutionAdapter {
    func probe() -> MulgNativeSceneState { mulg_post_process_scene_probe() }
    func apply(_ enabled: Bool) -> MulgNativeSceneState { mulg_post_process_scene_update(enabled) }
    var ownsEngineValues: Bool { mulg_post_process_scene_owns_values() }
    var diagnostics: [String: Any] { mulg_post_process_scene_report() }
}

@MainActor
final class MobilePresetNativeSceneResolutionAdapter: NativeSceneResolutionAdapter {
    func probe() -> MulgNativeSceneState { mulg_mobile_preset_scene_probe() }
    func apply(_ enabled: Bool) -> MulgNativeSceneState { mulg_mobile_preset_scene_update(enabled) }
    var ownsEngineValues: Bool { mulg_mobile_preset_scene_owns_values() }
    var diagnostics: [String: Any] { mulg_mobile_preset_scene_report() }
}

/// Owns exactly one verified engine adapter at a time. Refusing an unsupported engine leaves
/// the existing output/legacy settings alone. An active trial must restore before it can hand
/// ownership back, even if a user turns the setting off or enables MetalFX in the meantime.
@MainActor
final class NativeSceneResolution {
    private let adapters: [any NativeSceneResolutionAdapter]
    private var active: (any NativeSceneResolutionAdapter)?
    private var observed: (any NativeSceneResolutionAdapter)?
    private var restorationAttempts = 0
    private var status = "off"
    private var enabled = false
    private var retryAt: TimeInterval?
    private var retryDelay: TimeInterval = 1
    private var lastOverride: TimeInterval?
    private var retryCount = 0
    private var targetWidth = 0
    private var targetHeight = 0

    init(adapters: [any NativeSceneResolutionAdapter] = [
        UnityNativeSceneResolutionAdapter(), PostProcessNativeSceneResolutionAdapter(),
        MobilePresetNativeSceneResolutionAdapter(),
    ]) {
        self.adapters = adapters
    }

    var managesScene: Bool { active != nil }
    var acceptsLightingOnly: Bool {
        status == "engineAccepted" && (active is MobilePresetNativeSceneResolutionAdapter ||
            active is PostProcessNativeSceneResolutionAdapter)
    }
    var unsupported: Bool { status == "unsupported" }
    var hasRequest: Bool { enabled || managesScene }
    var needsRestoreRetry: Bool { active?.ownsEngineValues == true && restorationAttempts < 3 }
    var waitingForEngine: Bool { retryAt != nil || status == "waitingForEngine" || status == "presetStaged" }

    // This is a readback-triggered refresh of the current owner only. A
    // handoff, retry or failed restore must still go through reconciliation.
    func refreshPublishedScene(width: Int, height: Int) {
        guard enabled, restorationAttempts == 0, retryAt == nil,
              width == targetWidth, height == targetHeight,
              let active, active is PostProcessNativeSceneResolutionAdapter,
              active.ownsEngineValues else { return }
        record(active.apply(true), now: ProcessInfo.processInfo.systemUptime)
    }

    func reconcile(requested: Bool, outputForced: Bool, metalFXActive: Bool,
                   width: Int = 0, height: Int = 0, now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                   releaseEffects: () -> Bool = { true }, releaseLegacy: () -> Void) {
        enabled = requested
        let eligible = requested && outputForced && !metalFXActive
        // Unity may reselect its mobile preset after login, a scene load or
        // a quality change. Restart discovery with the new game-owned values.
        // Never repeat expensive allocation on duplicate layout notifications.
        let changed = width != targetWidth || height != targetHeight
        targetWidth = width
        targetHeight = height
        if changed || !eligible {
            retryDelay = 1
            lastOverride = nil
            retryCount = 0
        }
        let recovering = retryAt != nil
        if eligible, !changed, let retryAt, now < retryAt { return }
        if !eligible || recovering || restorationAttempts > 0 {
            if let active {
                if restorationAttempts < 3 {
                    restorationAttempts += 1
                    _ = active.apply(false)
                }
                guard !active.ownsEngineValues else {
                    status = restorationAttempts < 3 ? "restorationPending" : "restartToRestore"
                    return
                }
                self.active = nil
            }
            restorationAttempts = 0
            retryAt = nil
            if !eligible {
                status = !requested ? "off" : metalFXActive ? "metalFXActive" : "requiresForcedOutput"
                return
            }
        }
        restorationAttempts = 0
        if active == nil {
            var discovery = "unsupported"
            observed = adapters.first
            for adapter in adapters {
                switch adapter.probe() {
                case .ready:
                    guard releaseEffects() else { status = "restorationPending"; return }
                    releaseLegacy()
                    active = adapter
                    observed = adapter
                case .waiting where discovery != "waitingForEngine":
                    discovery = "waitingForEngine"
                    observed = adapter
                case .failed where discovery == "unsupported":
                    discovery = "engineQueryFailed"
                    observed = adapter
                default: break
                }
                if active != nil { break }
            }
            guard active != nil else { status = discovery; return }
        }
        if let active { record(active.apply(true), now: now) }
    }

    private func record(_ state: MulgNativeSceneState, now: TimeInterval) {
        switch state {
        case .applied: status = "engineAccepted"
        case .waiting: status = "waitingForEngine"
        case .presetStaged: status = "presetStaged"
        case .overridden:
            if let lastOverride, now - lastOverride < 30 {
                retryDelay = min(8, retryDelay * 2)
            } else {
                retryDelay = 1
            }
            lastOverride = now
            retryAt = now + retryDelay
            retryCount += 1
            status = "retryingGameOverride"
        case .unsupported:
            status = "unsupported"
            if active?.ownsEngineValues == false { active = nil }
        default: status = "engineRequestFailed"
        }
    }

    var report: [String: Any] {
        var values: [String: Any] = ["enabled": enabled, "status": status, "nativeSceneVerified": false]
        values["overrideRetries"] = retryCount
        if let observed {
            let diagnostics = observed.diagnostics
            if enabled || managesScene {
                values["engine"] = diagnostics
                // Screen size alone can describe an upscaled presentation.
                // Expose an independent readback only for a known scene target.
                if let w = diagnostics["cameraTargetWidth"] as? Int,
                   let h = diagnostics["cameraTargetHeight"] as? Int,
                   diagnostics["cameraUsesLayerSceneTarget"] as? Bool == true {
                    values["cameraMatchesRequestedSize"] = status == "engineAccepted" &&
                        w > 0 && h > 0 && w == targetWidth && h == targetHeight
                }
            } else if let rollback = diagnostics["directPresetRollbackResult"] as? String {
                values["lastPresetRollback"] = rollback
            }
        }
        return values
    }
}
