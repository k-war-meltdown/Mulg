#if os(macOS) && !targetEnvironment(macCatalyst)
import Foundation
import Testing
@testable import MulgLibrary

@Suite struct UnrealFrameLimitTests {
    private let header = "[/Script/Engine.GameUserSettings]\r\n"

    private func fixture(_ body: (URL, URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory, directory.appendingPathComponent("GameUserSettings.ini"))
    }

    @Test func preservesOtherSettingsAndRestoresOriginalBytes() throws {
        try fixture { directory, file in
            let prefix = "\u{feff}" + header + "bUseVSync=True\r\nFrameRateLimit = "
            let suffix = " ; cap\r\n[Other]\r\nFrameRateLimit=30"
            let original = Data((prefix + "60.00" + suffix).utf8)
            try original.write(to: file)
            for target in [120, 120, 90] {
                try UnrealFrameLimit.prepare(directory: directory, target: target)
                #expect(try Data(contentsOf: file) == Data((prefix + "\(target).000000" + suffix).utf8))
            }
            try UnrealFrameLimit.prepare(directory: directory, target: nil)
            #expect(try Data(contentsOf: file) == original)
        }
    }

    @Test func derivedSettingsRoundTrip() throws {
        try fixture { directory, file in
            let prefix = "[Other]\nFrameRateLimit=30\n[/Script/My_Project2.CustomGameUserSettings] ; local\nframeratelimit = "
            let original = Data((prefix + "60.00").utf8)
            try original.write(to: file)
            try UnrealFrameLimit.prepare(directory: directory, target: 120)
            #expect(try Data(contentsOf: file) == Data((prefix + "120.000000").utf8))
            try UnrealFrameLimit.prepare(directory: directory, target: nil)
            #expect(try Data(contentsOf: file) == original)
        }
    }

    @Test func skipsUnknownAndConflictingSections() throws {
        try fixture { directory, file in
            for prefix in ["", "[Other]\n", "[/Script/Project.VideoSettings]\n",
                           "[/Script/.GameUserSettings]\n", header + "FrameRateLimit=30\n[/Script/P.PGameUserSettings]\n"] {
                let original = Data((prefix + "FrameRateLimit=60").utf8)
                try original.write(to: file)
                try UnrealFrameLimit.prepare(directory: directory, target: 120)
                #expect(try Data(contentsOf: file) == original)
                #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(".mulg-frame-limit.json").path))
            }
        }
    }

    @Test func legacyOverrideOnlyRestoresEngineSection() throws {
        try fixture { directory, file in
            for section in [header, "[/Script/P.PGameUserSettings]\n"] {
                let record = directory.appendingPathComponent(".mulg-frame-limit.json")
                try Data(#"{"original":"60.00","target":120}"#.utf8).write(to: record)
                try Data((section + "FrameRateLimit=120").utf8).write(to: file)
                try UnrealFrameLimit.prepare(directory: directory, target: nil)
                let expected = section == header ? "60.00" : "120"
                #expect(try Data(contentsOf: file) == Data((section + "FrameRateLimit=" + expected).utf8))
                #expect(!FileManager.default.fileExists(atPath: record.path))
            }
        }
    }

    @Test func respectsRewrites() throws {
        try fixture { directory, file in
            try Data((header + "FrameRateLimit=60.000000").utf8).write(to: file)
            try UnrealFrameLimit.prepare(directory: directory, target: 120)
            let edited = Data((header + "FrameRateLimit=45.000000").utf8)
            try edited.write(to: file)
            try UnrealFrameLimit.prepare(directory: directory, target: 120)
            try UnrealFrameLimit.prepare(directory: directory, target: nil)
            #expect(try Data(contentsOf: file) == edited)
        }
    }

    @Test func skipsAbsentAmbiguousAndUnrestrictedLimits() throws {
        try fixture { directory, file in
            try UnrealFrameLimit.prepare(directory: directory, target: 120)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            for token in ["0.000000", "-1", "144", "60\nFrameRateLimit=30", "invalid"] {
                let original = Data((header + "FrameRateLimit=" + token).utf8)
                try original.write(to: file)
                try UnrealFrameLimit.prepare(directory: directory, target: 120)
                #expect(try Data(contentsOf: file) == original)
            }
        }
    }

    @Test func skipsSymlinks() throws {
        try fixture { directory, file in
            let other = directory.appendingPathComponent("other")
            let original = Data((header + "FrameRateLimit=60").utf8)
            try original.write(to: other)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
            try UnrealFrameLimit.prepare(directory: directory, target: 120)
            #expect(try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
            #expect(try Data(contentsOf: other) == original)
        }
    }
}
#endif
