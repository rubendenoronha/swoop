// SPDX-License-Identifier: MIT
import Foundation

/// How much clipboard history Swoop keeps. Copied text is stored in full: nothing is cut
/// short, only the list shows a preview. Small texts live inline in the history file;
/// big ones get a file of their own so the history loads and saves quickly.
public struct ClipboardLimits: Equatable {
    /// Largest single copy that is recorded (bigger copies are skipped, not truncated).
    public var maxItemBytes: Int
    /// Texts up to this size are kept inline in clipboard.json; bigger ones go to a file.
    public var inlineBytes: Int
    /// Characters of a big text kept in memory for the list, titles and search.
    public var previewChars: Int
    /// How many unpinned entries are kept.
    public var maxEntries: Int
    /// Bytes the whole history may use on disk (text + images). The oldest unpinned go first.
    public var totalBudgetBytes: Int64

    public init(maxItemBytes: Int = 10 * 1024 * 1024, inlineBytes: Int = 8 * 1024, previewChars: Int = 2_000,
                maxEntries: Int = 1_000, totalBudgetBytes: Int64 = 200 * 1024 * 1024) {
        self.maxItemBytes = maxItemBytes
        self.inlineBytes = inlineBytes
        self.previewChars = previewChars
        self.maxEntries = maxEntries
        self.totalBudgetBytes = totalBudgetBytes
    }

    public static let standard = ClipboardLimits()
    /// Choices offered in Settings › Clipboard.
    public static let entryChoices = [200, 500, 1_000, 2_500, 5_000]
}

/// Files that hold big clipboard texts, one UTF-8 file per entry.
public struct ClipboardTextStore {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func url(for name: String) -> URL { directory.appendingPathComponent(name) }

    public func write(_ text: String, name: String) throws {
        try Data(text.utf8).write(to: url(for: name), options: .atomic)
    }

    public func read(_ name: String) -> String? {
        guard let d = try? Data(contentsOf: url(for: name)) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    public func delete(_ name: String) { try? FileManager.default.removeItem(at: url(for: name)) }

    /// Deletes files no entry refers to (left behind by a crash or an older version).
    @discardableResult
    public func removeUnreferenced(keeping names: Set<String>) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var n = 0
        for f in files where f.hasSuffix(".txt") && !names.contains(f) { delete(f); n += 1 }
        return n
    }
}

public enum ClipboardIngest {
    /// FNV-1a 64-bit over the UTF-8 bytes, plus the length: enough to spot a repeated copy.
    public static func digest(_ s: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        var n = 0
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01B3; n += 1 }
        return String(h, radix: 16) + "-" + String(n)
    }

    /// Builds the history entry for a copied text. Texts over `inlineBytes` are written in full
    /// to `store`; returns nil when the copy is bigger than `maxItemBytes` (or empty) so it is
    /// skipped rather than cut short.
    public static func textEntry(_ s: String, sourceApp: String?, date: Date = Date(),
                                 limits: ClipboardLimits = .standard, store: ClipboardTextStore) -> ClipboardEntry? {
        let bytes = s.utf8.count
        guard bytes > 0, bytes <= limits.maxItemBytes else { return nil }
        if bytes <= limits.inlineBytes {
            return ClipboardEntry(kind: .text, text: s, date: date, sourceApp: sourceApp, byteCount: bytes)
        }
        let name = UUID().uuidString + ".txt"
        do { try store.write(s, name: name) } catch { return nil }
        return ClipboardEntry(kind: .text, date: date, sourceApp: sourceApp, textFile: name,
                              preview: String(s.prefix(limits.previewChars)), byteCount: bytes, digest: digest(s))
    }

    /// The complete text of an entry, read from disk when it was stored there.
    public static func fullText(of e: ClipboardEntry, store: ClipboardTextStore) -> String? {
        if let t = e.text { return t }
        if let f = e.textFile { return store.read(f) }
        return nil
    }
}
