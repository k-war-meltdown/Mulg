// Host-side module: the Mulg app is a native macOS app, never Mac Catalyst.
#if os(macOS) && !targetEnvironment(macCatalyst)
import Darwin
import Foundation
import Testing
@testable import MulgLibrary

/// An IPA with a read-only file failed to install at quarantine removal; these keep that fixed.
@Suite struct UnpackedFilesTests {
    private let attribute = "com.apple.quarantine"

    private func quarantine(_ file: URL) {
        let value = Array("0083;00000000;Test;".utf8)
        #expect(setxattr(file.path, attribute, value, value.count, 0, 0) == 0)
    }

    private func isQuarantined(_ file: URL) -> Bool { getxattr(file.path, attribute, nil, 0, 0, 0) >= 0 }

    private func mode(_ file: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        return try #require(attributes[.posixPermissions] as? Int)
    }

    private func setMode(_ mode: Int, _ file: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }

    @Test func readOnlyAndUnreadableItemsDoNotStopQuarantineRemoval() throws {
        let files = FileManager.default
        let folder = try temporaryFolder()
        defer {
            try? GameInstaller.makeOwnerWritable(folder)
            try? files.removeItem(at: folder)
        }
        let app = folder.appendingPathComponent("Game.app")
        let sealed = app.appendingPathComponent("Sealed")
        try files.createDirectory(at: sealed, withIntermediateDirectories: true)
        let readOnly = app.appendingPathComponent("Service-Info.plist")
        let unreadable = sealed.appendingPathComponent("asset")
        for file in [readOnly, unreadable] {
            try Data("x".utf8).write(to: file)
            quarantine(file)
        }
        try setMode(0o444, readOnly)
        try setMode(0o000, unreadable)
        try setMode(0o555, sealed)
        #expect(throws: Command.Failure.self) {
            try Command.run("/usr/bin/xattr", GameInstaller.quarantineRemovalArguments(app))
        }

        try GameInstaller.makeOwnerWritable(app)
        try Command.run("/usr/bin/xattr", GameInstaller.quarantineRemovalArguments(app))

        #expect(!isQuarantined(readOnly))
        #expect(!isQuarantined(unreadable))
        #expect(try Data(contentsOf: unreadable) == Data("x".utf8))
    }

    @Test func symbolicLinksAreNeverFollowedOutOfTheApp() throws {
        let files = FileManager.default
        let folder = try temporaryFolder()
        defer {
            try? GameInstaller.makeOwnerWritable(folder)
            try? files.removeItem(at: folder)
        }
        let app = folder.appendingPathComponent("Game.app")
        try files.createDirectory(at: app, withIntermediateDirectories: true)
        let outside = folder.appendingPathComponent("outside")
        try Data("keep".utf8).write(to: outside)
        quarantine(outside)
        try setMode(0o444, outside)
        try files.createSymbolicLink(at: app.appendingPathComponent("link"), withDestinationURL: outside)
        try files.createSymbolicLink(atPath: app.appendingPathComponent("dangling").path,
                                     withDestinationPath: "missing-file")

        try GameInstaller.makeOwnerWritable(app)
        try Command.run("/usr/bin/xattr", GameInstaller.quarantineRemovalArguments(app))

        #expect(isQuarantined(outside))
        #expect(try mode(outside) == 0o444)
    }
}
#endif
