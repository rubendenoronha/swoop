// SPDX-License-Identifier: MIT
import XCTest
@testable import SwoopCore

final class ClipboardFullTextTests: XCTestCase {
    var dir: URL!
    var store: ClipboardTextStore!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("swoop-clip-\(UUID().uuidString)")
        store = ClipboardTextStore(directory: dir)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func longText(_ bytes: Int, tail: String) -> String {
        let line = "The quick brown fox jumps over the lazy dog. 0123456789 ünïcödé ✓\n"
        var s = String(repeating: line, count: bytes / line.utf8.count + 1)
        s += tail
        return s
    }

    func testLongTextIsStoredInFullWithoutTruncation() {
        let s = longText(3 * 1024 * 1024, tail: "THE-VERY-END")
        guard let e = ClipboardIngest.textEntry(s, sourceApp: "Notes", store: store) else { return XCTFail("rejected") }
        XCTAssertTrue(e.isStoredOnDisk)
        XCTAssertNil(e.text)
        XCTAssertEqual(e.byteCount, s.utf8.count)
        XCTAssertEqual(e.preview?.count, ClipboardLimits.standard.previewChars)
        XCTAssertLessThanOrEqual(e.title.count, 121)
        let back = ClipboardIngest.fullText(of: e, store: store)
        XCTAssertEqual(back, s)
        XCTAssertTrue(back?.hasSuffix("THE-VERY-END") == true)
    }

    func testTenMegabyteTextIsKept() {
        let s = longText(ClipboardLimits.standard.maxItemBytes - 200, tail: "end")
        XCTAssertLessThanOrEqual(s.utf8.count, ClipboardLimits.standard.maxItemBytes)
        let e = ClipboardIngest.textEntry(s, sourceApp: nil, store: store)
        XCTAssertNotNil(e)
        XCTAssertEqual(e.flatMap { ClipboardIngest.fullText(of: $0, store: store) }?.utf8.count, s.utf8.count)
    }

    func testSmallTextStaysInline() {
        let e = ClipboardIngest.textEntry("hello", sourceApp: nil, store: store)
        XCTAssertEqual(e?.text, "hello")
        XCTAssertFalse(e?.isStoredOnDisk ?? true)
        XCTAssertEqual(e.flatMap { ClipboardIngest.fullText(of: $0, store: store) }, "hello")
    }

    func testOverCapIsSkippedNotCut() {
        let limits = ClipboardLimits(maxItemBytes: 1000, inlineBytes: 100)
        XCTAssertNil(ClipboardIngest.textEntry(String(repeating: "a", count: 1001), sourceApp: nil, limits: limits, store: store))
        let ok = ClipboardIngest.textEntry(String(repeating: "a", count: 1000), sourceApp: nil, limits: limits, store: store)
        XCTAssertEqual(ok.flatMap { ClipboardIngest.fullText(of: $0, store: store) }?.count, 1000)
    }

    func testDuplicateBigTextMovesUpAndDropsOldFile() {
        var h = ClipboardHistory()
        let s = longText(50_000, tail: "x")
        let a = ClipboardIngest.textEntry(s, sourceApp: nil, store: store)!
        h.add(a)
        h.add(ClipboardIngest.textEntry("other", sourceApp: nil, store: store)!)
        let b = ClipboardIngest.textEntry(s, sourceApp: nil, store: store)!
        let dropped = h.add(b)
        XCTAssertEqual(h.entries.count, 2)
        XCTAssertEqual(h.entries[0].textFile, b.textFile)
        XCTAssertEqual(dropped.map { $0.textFile }, [a.textFile])
    }

    func testBudgetDropsOldestButKeepsNewest() {
        var h = ClipboardHistory(maxEntries: 100, retentionDays: 0, totalBudgetBytes: 250_000)
        let limits = ClipboardLimits(inlineBytes: 1000)
        for i in 0..<5 {
            h.add(ClipboardIngest.textEntry(longText(100_000, tail: "\(i)"), sourceApp: nil, limits: limits, store: store)!)
        }
        XCTAssertLessThanOrEqual(h.storedBytes, 250_000)
        XCTAssertEqual(h.entries.count, 2)
        // A single copy bigger than the budget is still kept (it's the newest).
        var h2 = ClipboardHistory(maxEntries: 100, retentionDays: 0, totalBudgetBytes: 10)
        h2.add(ClipboardEntry(kind: .text, text: String(repeating: "z", count: 500)))
        XCTAssertEqual(h2.entries.count, 1)
        XCTAssertEqual(h2.entries[0].text?.count, 500)
    }

    func testOldHistoryDecodesAndExternalizes() throws {
        let big = String(repeating: "b", count: 20_000)
        let json = """
        {"entries":[{"id":"\(UUID().uuidString)","kind":"text","text":"\(big)","date":"2026-12-01T10:00:00Z","pinned":true},
                    {"id":"\(UUID().uuidString)","kind":"text","text":"small","date":"2026-12-01T10:00:00Z","pinned":false}],
         "maxEntries":300,"retentionDays":30}
        """
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        var h = try d.decode(ClipboardHistory.self, from: Data(json.utf8))
        XCTAssertEqual(h.totalBudgetBytes, ClipboardLimits.standard.totalBudgetBytes)
        XCTAssertEqual(h.externalizeLargeTexts(limits: .standard, store: store), 1)
        XCTAssertTrue(h.entries[0].pinned)
        XCTAssertTrue(h.entries[0].isStoredOnDisk)
        XCTAssertEqual(ClipboardIngest.fullText(of: h.entries[0], store: store), big)
        XCTAssertEqual(h.entries[1].text, "small")
        XCTAssertEqual(store.removeUnreferenced(keeping: h.referencedTextFiles), 0)
        try "stale".write(to: dir.appendingPathComponent("stale.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(store.removeUnreferenced(keeping: h.referencedTextFiles), 1)
    }

    func testRoundTripKeepsNewFields() throws {
        var h = ClipboardHistory()
        h.add(ClipboardIngest.textEntry(longText(20_000, tail: "q"), sourceApp: "Safari", date: Date(timeIntervalSince1970: 1_800_000_000), store: store)!, now: Date(timeIntervalSince1970: 1_800_000_000))
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let back = try d.decode(ClipboardHistory.self, from: e.encode(h))
        XCTAssertEqual(back, h)
    }

    func testSearchFindsBigTextByPreview() {
        var h = ClipboardHistory()
        h.add(ClipboardIngest.textEntry("needle " + longText(20_000, tail: ""), sourceApp: nil, store: store)!)
        XCTAssertEqual(h.search("needle").count, 1)
    }
}

final class BackgroundHealthTests: XCTestCase {
    func testHealthy() {
        let h = BackgroundHealth(wantsOpenAtLogin: true, loginItem: .enabled, launcherHotkeyRegistered: true)
        XCTAssertTrue(h.isHealthy)
        XCTAssertEqual(h.fixes, [])
        XCTAssertEqual(h.runningText, "Yes")
        XCTAssertEqual(h.openAtLoginText, "On")
    }

    func testRegistersWhenWantedButNotRegistered() {
        let h = BackgroundHealth(wantsOpenAtLogin: true, loginItem: .notRegistered, launcherHotkeyRegistered: true)
        XCTAssertFalse(h.isHealthy)
        XCTAssertEqual(h.fixes, [.registerLoginItem])
    }

    func testApprovalNeeded() {
        let h = BackgroundHealth(wantsOpenAtLogin: true, loginItem: .requiresApproval, launcherHotkeyRegistered: true)
        XCTAssertEqual(h.fixes, [.askForApproval])
        XCTAssertEqual(h.openAtLoginText, "Needs approval")
    }

    func testAdoptsSystemSetting() {
        let h = BackgroundHealth(wantsOpenAtLogin: false, loginItem: .enabled, launcherHotkeyRegistered: true)
        XCTAssertEqual(h.fixes, [.adoptSystemLoginSetting])
        XCTAssertEqual(h.openAtLoginText, "On")
    }

    func testOffIsHealthyWhenHotkeyWorks() {
        let h = BackgroundHealth(wantsOpenAtLogin: false, loginItem: .notRegistered, launcherHotkeyRegistered: true)
        XCTAssertTrue(h.isHealthy)
        XCTAssertEqual(h.openAtLoginText, "Off")
    }

    func testHotkeyMissingIsReregistered() {
        let h = BackgroundHealth(wantsOpenAtLogin: true, loginItem: .enabled, launcherHotkeyRegistered: false,
                                 launcherHotkeyError: "⌥Space is already used by another app.")
        XCTAssertEqual(h.fixes, [.reregisterHotkeys])
        XCTAssertFalse(h.isHealthy)
        XCTAssertTrue(h.runningText.contains("already used"))
    }

    func testLoginLaunchDetection() {
        XCTAssertTrue(LaunchContext.isLoginLaunch(launchedAsLoginItem: true, systemUptime: 99_999))
        XCTAssertTrue(LaunchContext.isLoginLaunch(launchedAsLoginItem: false, systemUptime: 40))
        XCTAssertFalse(LaunchContext.isLoginLaunch(launchedAsLoginItem: false, systemUptime: 3_600))
    }

    func testMenuBarMigrationTurnsItOffOnce() {
        let suite = "swoop-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.set(true, forKey: "showMenuBarMonitor")
        d.set(true, forKey: "menuBarShowsStats")
        d.set(true, forKey: "shieldMenuBarCounter")
        PrefsMigration.run(d)
        XCTAssertFalse(d.bool(forKey: "showMenuBarIcon"))
        XCTAssertFalse(d.bool(forKey: "shieldMenuBarCounter"))
        XCTAssertNil(d.object(forKey: "showMenuBarMonitor"))
        XCTAssertNil(d.object(forKey: "menuBarShowsStats"))
        // A later choice survives the next launch.
        d.set(true, forKey: "showMenuBarIcon")
        PrefsMigration.run(d)
        XCTAssertTrue(d.bool(forKey: "showMenuBarIcon"))
        XCTAssertNil(PrefsMigration.steps(from: PrefsMigration.current))
        d.removePersistentDomain(forName: suite)
    }
}
