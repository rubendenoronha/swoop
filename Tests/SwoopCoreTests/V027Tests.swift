// SPDX-License-Identifier: MIT
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SwoopCore

final class SemVerTests: XCTestCase {
    func testParse() {
        XCTAssertEqual(SemVer("0.2.7")?.numbers, [0, 2, 7])
        XCTAssertEqual(SemVer("v0.2.7")?.numbers, [0, 2, 7])
        XCTAssertEqual(SemVer("0.3")?.numbers, [0, 3, 0])
        XCTAssertEqual(SemVer("1.0.0-beta.2")?.prerelease, ["beta", "2"])
        XCTAssertEqual(SemVer("1.2.3+build.9")?.numbers, [1, 2, 3])
        XCTAssertNil(SemVer(""))
        XCTAssertNil(SemVer("heartbeat"))
        XCTAssertNil(SemVer("0.2.x"))
        XCTAssertNil(SemVer("0..2"))
        XCTAssertNil(SemVer("1.0.0-"))
        XCTAssertNil(SemVer("dev"))
    }

    func testOrdering() {
        XCTAssertLessThan(SemVer("0.2.6")!, SemVer("0.2.7")!)
        XCTAssertLessThan(SemVer("0.2.9")!, SemVer("0.2.10")!)      // numeric, not string
        XCTAssertLessThan(SemVer("0.2.10")!, SemVer("0.3.0")!)
        XCTAssertLessThan(SemVer("0.9.9")!, SemVer("1.0.0")!)
        XCTAssertEqual(SemVer("0.3")!, SemVer("0.3.0")!)
        XCTAssertEqual(SemVer("v0.2.7")!, SemVer("0.2.7")!)
        XCTAssertLessThan(SemVer("1.0.0-beta")!, SemVer("1.0.0")!)
        XCTAssertLessThan(SemVer("1.0.0-beta.2")!, SemVer("1.0.0-beta.10")!)
        XCTAssertLessThan(SemVer("1.0.0-alpha")!, SemVer("1.0.0-beta")!)
        XCTAssertFalse(SemVer("0.2.7")! < SemVer("0.2.7")!)
        XCTAssertFalse(SemVer("0.2.8")! < SemVer("0.2.7")!)
        XCTAssertEqual(SemVer("0.2.7")!.description, "0.2.7")
    }
}

final class AppUpdateTests: XCTestCase {
    private func asset(_ name: String, tag: String = "v0.2.8", size: Int64 = 10_196_458, host: String? = nil) -> ReleaseAsset {
        ReleaseAsset(name: name, browserDownloadURL: (host ?? AppUpdate.assetURLPrefix + tag + "/") + name, size: size)
    }
    private func release(_ tag: String = "v0.2.8", prerelease: Bool = false, draft: Bool = false, assets: [ReleaseAsset]? = nil) -> GitHubRelease {
        GitHubRelease(tagName: tag, name: "Swoop \(tag)", htmlURL: "https://github.com/rubendenoronha/swoop/releases/tag/\(tag)",
                      draft: draft, prerelease: prerelease, assets: assets ?? [asset("Swoop.dmg", tag: tag), asset("Swoop-\(tag.dropFirst()).dmg", tag: tag)])
    }

    func testDecodesGitHubJSON() {
        let json = """
        {"tag_name":"v0.2.8","name":"Swoop 0.2.8","html_url":"https://github.com/rubendenoronha/swoop/releases/tag/v0.2.8",
         "draft":false,"prerelease":false,"body":"Notes","assets":[
          {"name":"Swoop.dmg","size":123,"browser_download_url":"https://github.com/rubendenoronha/swoop/releases/download/v0.2.8/Swoop.dmg","id":1},
          {"name":"Swoop-0.2.8.dmg","size":123,"browser_download_url":"https://github.com/rubendenoronha/swoop/releases/download/v0.2.8/Swoop-0.2.8.dmg"}]}
        """
        let r = GitHubRelease.decode(Data(json.utf8))
        XCTAssertEqual(r?.tagName, "v0.2.8")
        XCTAssertEqual(r?.assets.count, 2)
        XCTAssertEqual(r?.version, SemVer("0.2.8"))
        XCTAssertNil(GitHubRelease.decode(Data("{\"message\":\"API rate limit exceeded\"}".utf8)))
    }

    func testReleaseVersionIgnoresHeartbeatDraftsAndPrereleases() {
        XCTAssertNil(release("heartbeat", prerelease: true).version)
        XCTAssertNil(release("heartbeat").version)
        XCTAssertNil(release("v0.2.9", prerelease: true).version)
        XCTAssertNil(release("v0.2.9", draft: true).version)
        XCTAssertNil(release("v1.0.0-beta.1").version)
        XCTAssertNil(release("0.2.9").version)                 // tags are vX.Y.Z
        XCTAssertEqual(release("v0.2.9").version, SemVer("0.2.9"))
    }

    func testAssetSelection() {
        // Prefers the versioned DMG.
        XCTAssertEqual(UpdateAssetSelector.select(from: release())?.name, "Swoop-0.2.8.dmg")
        // Falls back to Swoop.dmg.
        XCTAssertEqual(UpdateAssetSelector.select(from: release(assets: [asset("Swoop.dmg")]))?.name, "Swoop.dmg")
        // Nothing usable.
        XCTAssertNil(UpdateAssetSelector.select(from: release(assets: [])))
        XCTAssertNil(UpdateAssetSelector.select(from: release(assets: [asset("Swoop-Shield-chromium-0.2.8.zip"), asset("ping.txt")])))
        // Wrong host / repo / tag / size are refused.
        XCTAssertNil(UpdateAssetSelector.select(from: release(assets: [asset("Swoop.dmg", host: "https://evil.example.com/")])))
        XCTAssertNil(UpdateAssetSelector.select(from: release(assets: [asset("Swoop.dmg", host: "https://github.com/someone/swoop/releases/download/v0.2.8/")])))
        XCTAssertNil(UpdateAssetSelector.select(from: release(assets: [asset("Swoop.dmg", tag: "v0.2.7")])))
        XCTAssertNil(UpdateAssetSelector.select(from: release(assets: [asset("Swoop.dmg", size: 0)])))
        XCTAssertNil(UpdateAssetSelector.select(from: release(assets: [asset("Swoop.dmg", size: 900_000_000)])))
        // Never for the heartbeat release.
        XCTAssertNil(UpdateAssetSelector.select(from: release("heartbeat", prerelease: true)))
    }

    func testDecisionInstallsOnlyWhenEverythingAllows() {
        let r = release()
        XCTAssertEqual(UpdatePolicy.decide(currentVersion: "0.2.8", release: r, autoInstall: true, userInitiated: false, location: .writable), .upToDate)
        XCTAssertEqual(UpdatePolicy.decide(currentVersion: "0.2.9", release: r, autoInstall: true, userInitiated: false, location: .writable), .upToDate)
        XCTAssertEqual(UpdatePolicy.decide(currentVersion: "garbage", release: r, autoInstall: true, userInitiated: false, location: .writable), .upToDate)
        guard case .install(let v, let a) = UpdatePolicy.decide(currentVersion: "0.2.7", release: r, autoInstall: true, userInitiated: false, location: .writable) else {
            return XCTFail("expected install")
        }
        XCTAssertEqual(v, SemVer("0.2.8"))
        XCTAssertEqual(a.name, "Swoop-0.2.8.dmg")
    }

    func testDecisionOffersInsteadOfInstalling() {
        let r = release()
        func reason(_ d: UpdateDecision) -> UpdateDecision.Reason? { if case .offer(_, _, _, let x) = d { return x }; return nil }
        func canInstall(_ d: UpdateDecision) -> Bool? { if case .offer(_, _, let c, _) = d { return c }; return nil }

        let off = UpdatePolicy.decide(currentVersion: "0.2.7", release: r, autoInstall: false, userInitiated: false, location: .writable)
        XCTAssertEqual(reason(off), .autoInstallOff); XCTAssertEqual(canInstall(off), true)

        let admin = UpdatePolicy.decide(currentVersion: "0.2.7", release: r, autoInstall: true, userInitiated: false, location: .needsAdmin)
        XCTAssertEqual(reason(admin), .needsAdmin); XCTAssertEqual(canInstall(admin), true)

        let asked = UpdatePolicy.decide(currentVersion: "0.2.7", release: r, autoInstall: true, userInitiated: true, location: .writable)
        XCTAssertEqual(reason(asked), .userAsked)

        let here = UpdatePolicy.decide(currentVersion: "0.2.7", release: r, autoInstall: true, userInitiated: false, location: .unsupported("translocated"))
        XCTAssertEqual(reason(here), .cannotInstallHere); XCTAssertEqual(canInstall(here), false)

        let none = UpdatePolicy.decide(currentVersion: "0.2.7", release: release(assets: []), autoInstall: true, userInitiated: false, location: .writable)
        XCTAssertEqual(reason(none), .noAsset); XCTAssertEqual(canInstall(none), false)
        XCTAssertEqual(none.newVersion, SemVer("0.2.8"))
    }

    func testNotifyOncePerVersionUnlessAsked() {
        let d = UpdateDecision.offer(version: SemVer("0.2.8")!, asset: nil, canInstall: false, reason: .autoInstallOff)
        XCTAssertTrue(UpdatePolicy.shouldNotify(d, userInitiated: false, alreadyNotified: nil))
        XCTAssertTrue(UpdatePolicy.shouldNotify(d, userInitiated: false, alreadyNotified: "0.2.7"))
        XCTAssertFalse(UpdatePolicy.shouldNotify(d, userInitiated: false, alreadyNotified: "0.2.8"))
        XCTAssertTrue(UpdatePolicy.shouldNotify(d, userInitiated: true, alreadyNotified: "0.2.8"))
        XCTAssertFalse(UpdatePolicy.shouldNotify(.upToDate, userInitiated: true, alreadyNotified: nil))
    }

    func testInstallLocation() {
        XCTAssertEqual(InstallLocation.assess(bundlePath: "/Applications/Swoop.app", parentWritable: true, bundleWritable: true,
                                              onReadOnlyVolume: false, signedByTeam: true), .writable)
        XCTAssertEqual(InstallLocation.assess(bundlePath: "/Applications/Swoop.app", parentWritable: false, bundleWritable: true,
                                              onReadOnlyVolume: false, signedByTeam: true), .needsAdmin)
        if case .unsupported = InstallLocation.assess(bundlePath: "/private/var/folders/x/AppTranslocation/ABC/d/Swoop.app", parentWritable: true,
                                                      bundleWritable: true, onReadOnlyVolume: false, signedByTeam: true) {} else { XCTFail("translocated") }
        if case .unsupported = InstallLocation.assess(bundlePath: "/Volumes/Swoop 0.2.7/Swoop.app", parentWritable: false,
                                                      bundleWritable: false, onReadOnlyVolume: true, signedByTeam: true) {} else { XCTFail("dmg") }
        if case .unsupported = InstallLocation.assess(bundlePath: "/Users/me/swoop/.build/debug/Swoop", parentWritable: true,
                                                      bundleWritable: true, onReadOnlyVolume: false, signedByTeam: true) {} else { XCTFail("dev") }
        if case .unsupported = InstallLocation.assess(bundlePath: "/Applications/Swoop.app", parentWritable: true,
                                                      bundleWritable: true, onReadOnlyVolume: false, signedByTeam: false) {} else { XCTFail("ad-hoc") }
    }

    func testVerification() {
        let v = SemVer("0.2.8")!
        func check(_ version: String? = "0.2.8", id: String? = "com.swoopkey.swoop", running: String? = "TEAM123456",
                   candidate: String? = "TEAM123456", codesign: Bool = true, gatekeeper: Bool = true) -> String? {
            UpdatePolicy.verify(expectedVersion: v, bundleVersion: version, expectedBundleID: "com.swoopkey.swoop", bundleID: id,
                                runningTeamID: running, candidateTeamID: candidate, codesignOK: codesign, gatekeeperOK: gatekeeper)
        }
        XCTAssertNil(check())
        XCTAssertNotNil(check(version: "0.2.7"))
        XCTAssertNotNil(check(version: nil))
        XCTAssertNotNil(check(id: "com.paxpeace.pax"))
        XCTAssertNotNil(check(running: nil))
        XCTAssertNotNil(check(candidate: "OTHERTEAM1"))
        XCTAssertNotNil(check(candidate: nil))
        XCTAssertNotNil(check(codesign: false))
        XCTAssertNotNil(check(gatekeeper: false))
    }

    func testSchedule() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(UpdateSchedule.isDue(autoCheck: true, lastCheck: nil, now: now))
        XCTAssertFalse(UpdateSchedule.isDue(autoCheck: false, lastCheck: nil, now: now))
        XCTAssertFalse(UpdateSchedule.isDue(autoCheck: true, lastCheck: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(UpdateSchedule.isDue(autoCheck: true, lastCheck: now.addingTimeInterval(-86_400), now: now))
        XCTAssertTrue(UpdateSchedule.isDue(autoCheck: true, lastCheck: now.addingTimeInterval(3600), now: now))   // clock went back
        XCTAssertTrue(UpdateSchedule.canInstallNow(windowsVisible: false, busy: false))
        XCTAssertFalse(UpdateSchedule.canInstallNow(windowsVisible: true, busy: false))
        XCTAssertFalse(UpdateSchedule.canInstallNow(windowsVisible: false, busy: true))
    }

    func testCheckRequestIsAnonymous() {
        let r = AppUpdate.makeCheckRequest()
        XCTAssertEqual(r.httpMethod, "GET")
        XCTAssertEqual(r.url?.absoluteString, "https://api.github.com/repos/rubendenoronha/swoop/releases/latest")
        XCTAssertNil(r.url?.query)
        XCTAssertNil(r.httpBody)
        XCTAssertFalse(r.httpShouldHandleCookies)
        XCTAssertEqual(r.value(forHTTPHeaderField: "User-Agent"), "Swoop")
        XCTAssertEqual(AppUpdate.downloadURL.absoluteString, "https://github.com/rubendenoronha/swoop/releases/latest/download/Swoop.dmg")
    }
}

final class PostUpdateCheckTests: XCTestCase {
    private func facts(trigger: String? = "opt+space", valid: Bool = true, registered: Bool = true, error: String? = nil,
                       conflict: String? = nil, needsAX: Bool = false, wants: Bool = true, login: LoginItemState = .enabled,
                       nap: Bool = true, keeps: Bool = true) -> PostUpdateCheck.Facts {
        PostUpdateCheck.Facts(launcherTrigger: trigger, launcherTriggerValid: valid, launcherRegistered: registered, launcherError: error,
                              systemConflict: conflict, needsAccessibility: needsAX, wantsOpenAtLogin: wants, loginItem: login,
                              appNapBlocked: nap, keepsRunningWithoutWindows: keeps)
    }

    func testUpdateLaunchDetection() {
        // 0.2.6 never recorded lastRunVersion: finished setup + no record = update.
        XCTAssertTrue(PostUpdateCheck.isUpdateLaunch(currentVersion: "0.2.7", lastRunVersion: nil, onboardingDone: true))
        XCTAssertTrue(PostUpdateCheck.isUpdateLaunch(currentVersion: "0.2.8", lastRunVersion: "0.2.7", onboardingDone: true))
        XCTAssertFalse(PostUpdateCheck.isUpdateLaunch(currentVersion: "0.2.7", lastRunVersion: "0.2.7", onboardingDone: true))
        // Fresh install: the welcome screen handles it.
        XCTAssertFalse(PostUpdateCheck.isUpdateLaunch(currentVersion: "0.2.7", lastRunVersion: nil, onboardingDone: false))
    }

    func testHealthyNeedsOnlyReregistering() {
        let f = facts()
        XCTAssertEqual(PostUpdateCheck.actions(for: f), [.reregisterHotkeys])
        XCTAssertEqual(PostUpdateCheck.outcome(for: f), .ready)
        XCTAssertTrue(PostUpdateCheck.shouldConfirm(.ready, currentVersion: "0.2.7", confirmedVersion: nil))
        XCTAssertFalse(PostUpdateCheck.shouldConfirm(.ready, currentVersion: "0.2.7", confirmedVersion: "0.2.7"))
        XCTAssertFalse(PostUpdateCheck.shouldConfirm(.needsAttention([.hotkeyMissing]), currentVersion: "0.2.7", confirmedVersion: nil))
        XCTAssertEqual(PostUpdateCheck.readyMessage(hotkeyDisplay: "⌥Space"), "Swoop is updated and ready — press ⌥Space")
    }

    func testMissingHotkeyIsRestored() {
        XCTAssertEqual(PostUpdateCheck.actions(for: facts(trigger: nil, valid: false, registered: false)), [.restoreDefaultHotkey, .reregisterHotkeys])
        XCTAssertEqual(PostUpdateCheck.actions(for: facts(trigger: "", valid: false, registered: false)).first, .restoreDefaultHotkey)
        XCTAssertEqual(PostUpdateCheck.actions(for: facts(trigger: "nonsense", valid: false, registered: false)).first, .restoreDefaultHotkey)
        XCTAssertEqual(PostUpdateCheck.outcome(for: facts(trigger: nil, valid: false, registered: false)), .needsAttention([.hotkeyMissing]))
    }

    func testChosenHotkeyIsNeverOverridden() {
        let taken = facts(trigger: "cmd+space", registered: false, error: "⌘Space is already used by another app.")
        XCTAssertFalse(PostUpdateCheck.actions(for: taken).contains(.restoreDefaultHotkey))
        XCTAssertEqual(PostUpdateCheck.outcome(for: taken), .needsAttention([.hotkeyNotWorking("⌘Space is already used by another app.")]))
        let spotlight = facts(trigger: "cmd+space", registered: true, conflict: "Spotlight uses ⌘Space.")
        XCTAssertFalse(PostUpdateCheck.actions(for: spotlight).contains(.restoreDefaultHotkey))
        XCTAssertEqual(PostUpdateCheck.outcome(for: spotlight), .needsAttention([.hotkeyConflictsWithSystem("Spotlight uses ⌘Space.")]))
        XCTAssertEqual(PostUpdateCheck.outcome(for: facts(trigger: "double:opt", registered: false, needsAX: true)),
                       .needsAttention([.hotkeyNeedsAccessibility]))
        XCTAssertEqual(PostUpdateCheck.outcome(for: facts(registered: false)), .needsAttention([.hotkeyNotWorking("macOS didn't register it.")]))
    }

    func testLoginItemAndBackground() {
        XCTAssertTrue(PostUpdateCheck.actions(for: facts(login: .notRegistered)).contains(.registerLoginItem))
        XCTAssertTrue(PostUpdateCheck.actions(for: facts(login: .notFound)).contains(.registerLoginItem))
        XCTAssertFalse(PostUpdateCheck.actions(for: facts(login: .requiresApproval)).contains(.registerLoginItem))
        XCTAssertFalse(PostUpdateCheck.actions(for: facts(wants: false, login: .notRegistered)).contains(.registerLoginItem))
        XCTAssertEqual(PostUpdateCheck.outcome(for: facts(login: .requiresApproval)), .needsAttention([.loginItemNeedsApproval]))
        XCTAssertEqual(PostUpdateCheck.outcome(for: facts(login: .notFound)), .needsAttention([.loginItemUnavailable]))
        // The user turned Open at login off: not an issue.
        XCTAssertEqual(PostUpdateCheck.outcome(for: facts(wants: false, login: .notRegistered)), .ready)
        XCTAssertTrue(PostUpdateCheck.actions(for: facts(nap: false)).contains(.blockAppNap))
        XCTAssertEqual(PostUpdateCheck.outcome(for: facts(nap: false)), .needsAttention([.backgroundNotKeptAlive]))
        XCTAssertEqual(PostUpdateCheck.outcome(for: facts(registered: false, login: .requiresApproval)),
                       .needsAttention([.hotkeyNotWorking("macOS didn't register it."), .loginItemNeedsApproval]))
    }
}
