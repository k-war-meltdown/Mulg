#if os(macOS) && !targetEnvironment(macCatalyst)
import Foundation

enum UnrealFrameLimit {
    private struct Override: Codable {
        let original: String
        let target: Int
        let section: String?
    }

    /// The caller holds the launch lease and has checked the path down to IOS.
    static func prepare(directory: URL, target: Int?) throws {
        let file = directory.appendingPathComponent("GameUserSettings.ini")
        let record = directory.appendingPathComponent(".mulg-frame-limit.json")
        let files = FileManager.default
        let requested = target.flatMap { $0 > 60 ? $0 : nil }
        var previous: Override?
        // Inspect the directory entry itself, including dangling links.
        do {
            let attributes = try files.attributesOfItem(atPath: record.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber, size.intValue <= 1024,
                  let saved = try? JSONDecoder().decode(Override.self, from: Data(contentsOf: record)),
                  saved.target > 60, let value = positiveLimit(saved.original),
                  value < Double(saved.target) else { return }
            previous = saved
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            guard requested != nil else { return }
        }

        guard files.fileExists(atPath: file.path) else {
            if previous != nil { try files.removeItem(at: record) }
            return
        }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink == false,
              let count = info.fileSize, count <= 4 * 1024 * 1024,
              var text = String(validating: try Data(contentsOf: file), as: UTF8.self),
              !text.contains("\0") else { return }

        // UE may change decimal formatting or reset the limit on shutdown.
        // Reapply a reset on launch. Retain any genuinely new in-game choice.
        guard let (section, range) = limitEntry(in: text),
              let current = positiveLimit(String(text[range])) else {
            if previous != nil && requested == nil { try files.removeItem(at: record) }
            return
        }
        // Older records could only have been created for the engine section.
        if let previous, (previous.section ?? "[/script/engine.gameusersettings]") != section {
            if requested == nil { try files.removeItem(at: record) }
            return
        }
        let original = previous?.original ?? String(text[range])
        guard let value = positiveLimit(original) else { return }
        if let previous, current != Double(previous.target) && current != value {
            if requested == nil { try files.removeItem(at: record) }
            return
        }
        let next = requested.flatMap { value < Double($0) ? $0 : nil }
        if next == nil && current == value {
            if previous != nil { try files.removeItem(at: record) }
            return
        }
        if let next, current == Double(next), previous?.target == next { return }

        if let next {
            let data = try JSONEncoder().encode(Override(original: original, target: next, section: section))
            guard data.count <= 1024 else { return }
            try data.write(to: record, options: previous == nil ? .withoutOverwriting : .atomic)
        }
        text.replaceSubrange(range, with: next.map { "\($0).000000" } ?? original)
        do {
            try Data(text.utf8).write(to: file, options: .atomic)
        } catch {
            if let previous, next != nil {
                try JSONEncoder().encode(previous).write(to: record, options: .atomic)
            } else if previous == nil {
                try files.removeItem(at: record)
            }
            throw error
        }
        if next == nil { try files.removeItem(at: record) }
    }

    private static func positiveLimit(_ token: String) -> Double? {
        guard token.utf8.count <= 64, token.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
              let value = Double(token), value > 0 else { return nil }
        return value
    }

    private static func limitEntry(in text: String) -> (String, Range<String.Index>)? {
        let pattern = #/\[/script/[a-z_][a-z0-9_]*\.(?:[a-z_][a-z0-9_]*)?gameusersettings\]/#
        var settings: String?
        var result: (String, Range<String.Index>)?
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let content = line.prefix { $0 != ";" }.drop { $0.isWhitespace || $0 == "\u{feff}" }
            if content.first == "[" {
                let section = content.trimmingCharacters(in: .whitespaces).lowercased()
                settings = section.wholeMatch(of: pattern) == nil ? nil : section
            } else if let settings, let equal = content.firstIndex(of: "="),
                      content[..<equal].trimmingCharacters(in: .whitespaces).lowercased() == "frameratelimit" {
                guard result == nil else { return nil }
                let value = content[content.index(after: equal)...].drop(while: { $0.isWhitespace })
                guard let last = value.lastIndex(where: { !$0.isWhitespace }) else { return nil }
                result = (settings, value.startIndex..<value.index(after: last))
            }
        }
        return result
    }
}
#endif
