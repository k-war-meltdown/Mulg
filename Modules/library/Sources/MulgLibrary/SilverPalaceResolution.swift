#if os(macOS) && !targetEnvironment(macCatalyst)
import Foundation
import MulgContracts

/// Let Unreal size its own attachments while UIKit retains the working menu scale.
public enum SilverPalaceResolution {
    public static let identifier = "com.elementagames.silverpalace.apple"

    public static func usesEnginePreset(_ settings: GameSettings) -> Bool {
        settings.bundleIdentifier == identifier && settings.mulg.graphics.menuCompatibility
            && settings.mulg.display.retina && settings.resolution == ResolutionMode.native4K.rawValue
    }

    // Only one mobile axis is requested. Unreal derives the other from the viewport.
    static let preset = Data("""
    ; Mulg managed Silver Palace 4K
    [SystemSettings]
    r.SetRes=3840x2160
    r.Mobile.DesiredResX=0
    r.Mobile.DesiredResY=2160
    r.ScreenPercentage=100

    """.utf8)

    /// Called under the launch lease. Never merge into user-authored files or
    /// overwrite an engine rewrite. Remove only an unchanged Mulg preset.
    public static func prepare(root: URL, settings: GameSettings, recovery: Bool) throws {
        guard settings.bundleIdentifier == identifier, root.lastPathComponent == identifier else { return }
        let files = FileManager.default
        let enabled = usesEnginePreset(settings) && settings.mulg.graphics.forceRenderResolution
            && settings.mulg.engine.isModuleEnabled(.graphics) && !recovery
        let support = root.deletingLastPathComponent()
        guard support.lastPathComponent == "Support" else { return }
        var directory = support.deletingLastPathComponent()
        for part in ["Support", identifier, "Data", "Library", "SilverPalace", "Saved", "Config", "IOS"] {
            directory.appendPathComponent(part, isDirectory: true)
            if !files.fileExists(atPath: directory.path) {
                guard enabled, !["Support", identifier, "Data", "Library"].contains(part) else { return }
                try files.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            let attributes = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attributes.isDirectory == true, attributes.isSymbolicLink == false else { return }
        }
        let file = directory.appendingPathComponent("Engine.ini")
        if files.fileExists(atPath: file.path) {
            guard !enabled else { return }
            let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard values.isSymbolicLink == false, values.isRegularFile == true, values.fileSize == preset.count,
                  try Data(contentsOf: file) == preset else { return }
            try files.removeItem(at: file)
        } else if enabled {
            try preset.write(to: file, options: .withoutOverwriting)
        }
    }
}
#endif
