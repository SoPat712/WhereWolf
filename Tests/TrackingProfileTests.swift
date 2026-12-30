import CoreLocation
import XCTest
@testable import WhereWolf

@MainActor
final class TrackingProfileTests: XCTestCase {
    private var bridge: GLManagerBridge { GLManagerBridge.shared }
    private var saved: [String: Any] = [:]
    private var domain: String { Bundle.main.bundleIdentifier! }

    override func setUp() async throws {
        saved = UserDefaults.standard.persistentDomain(forName: domain) ?? [:]
        UserDefaults.standard.removeObject(forKey: GLTripStartTimeDefaultsName)
        UserDefaults.standard.removeObject(forKey: GLManagerBridge.profilesKey)
        bridge.refresh()
    }

    override func tearDown() async throws {
        UserDefaults.standard.setPersistentDomain(saved, forName: domain)
        bridge.refresh()
    }

    func testEveryFieldReadsAndWritesItsOwnSetting() throws {
        for kind in ProfileKind.allCases {
            XCTAssertEqual(Set(kind.fields.map(\.key)).count, kind.fields.count)
            XCTAssertEqual(Set(kind.fields.map(\.setting)).count, kind.fields.count)
            let live = bridge.liveSettings(kind)
            XCTAssertEqual(Set(live.keys), Set(kind.fields.map(\.key)))
            for field in kind.fields {
                let number = try XCTUnwrap(live[field.key], field.key)
                XCTAssertTrue(field.accepts(number), "\(kind) \(field.key) \(number)")
                XCTAssertEqual(field.number(from: field.external(number)), number, "\(kind) \(field.key)")
                XCTAssertFalse(field.accepts(.nan))
            }
        }
    }

    func testUsingAProfileRestoresEveryTrackingSettingItSaved() {
        GLManager.shared().applyUsageProfile(5)
        bridge.discardStationary = true
        bridge.useNewLocationEngine = true
        bridge.discardAccuracyMeters = 75
        bridge.setAdvancedBool(true, forKey: "any_threshold")
        bridge.setAdvancedValue(35, forKey: "turn_degrees")
        bridge.saveCurrentSettings(as: "  Long drives ", kind: .tracking)
        let profile = bridge.profiles[0]
        XCTAssertEqual(profile.name, "Long drives")
        XCTAssertEqual(bridge.trackingChoice, profile.id)
        let wanted = bridge.settingsSnapshot()

        GLManager.shared().applyUsageProfile(2)
        bridge.discardStationary = false
        bridge.useNewLocationEngine = false
        bridge.setAdvancedBool(false, forKey: "any_threshold")
        bridge.sendIntervalValue = 77
        XCTAssertNil(bridge.profileInUse(.tracking))
        XCTAssertEqual(bridge.trackingChoice, "preset-2")
        bridge.trackingChoice = profile.id
        let after = bridge.settingsSnapshot()
        let changed = after.keys.filter { !SettingsSchema.equal(wanted[$0], after[$0]) }
        XCTAssertEqual(changed, ["sendingInterval"])  // Not part of a profile, so it stays as it is.
        XCTAssertEqual(bridge.profileInUse(.tracking)?.id, profile.id)
        bridge.discardStationary = false
        XCTAssertEqual(bridge.trackingChoice, "preset-0" == bridge.trackingChoice ? "preset-0" : "preset-5")
        XCTAssertNil(bridge.profileInUse(.tracking))
    }

    func testTrackingProfilesWaitForATripAndTripProfilesDoNot() {
        bridge.tripDiscardStationary = true
        bridge.screenLock = true
        bridge.saveCurrentSettings(as: "Ride", kind: .trip)
        GLManager.shared().applyUsageProfile(1)
        bridge.saveCurrentSettings(as: "Detailed", kind: .tracking)
        let trip = bridge.profiles[0], tracking = bridge.profiles[1]
        GLManager.shared().applyUsageProfile(2)
        bridge.tripDiscardStationary = false
        bridge.screenLock = false
        UserDefaults.standard.set(Date(), forKey: GLTripStartTimeDefaultsName)
        bridge.refresh()
        XCTAssertFalse(bridge.canUse(tracking))
        bridge.useProfile(tracking)
        XCTAssertEqual(bridge.usageProfile, 2)
        bridge.tripChoice = trip.id
        XCTAssertTrue(bridge.tripDiscardStationary)
        XCTAssertTrue(bridge.screenLock)
        XCTAssertEqual(bridge.tripChoice, trip.id)
        UserDefaults.standard.removeObject(forKey: GLTripStartTimeDefaultsName)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func testFilesAndLinksRoundTripAndKeepOnlyWhatTheyHold() throws {
        let kind = ProfileKind.tracking
        let profile = TrackingProfile(name: "Hike / slow", kind: kind, settings: [
            "tracking_mode": 1, "desired_accuracy": 40, "min_distance": -1, "min_time": 10, "resume_with_geofence": 2000,
            "background_indicator": 1, "motion_confidence": 1, "turn_degrees": 20])
        let read = try XCTUnwrap(ProfileTransfer.profile(data: ProfileTransfer.data(for: profile)))
        XCTAssertEqual(read.name, profile.name)
        XCTAssertEqual(read.settings, profile.settings)
        XCTAssertEqual(kind.fields.first { $0.key == "min_distance" }.map { $0.external(12.5) as? Double }, 12.5)
        let file = try ProfileTransfer.file(for: profile)
        XCTAssertEqual(file.lastPathComponent, "Hike   slow.wherewolfprofile")
        XCTAssertEqual(ProfileTransfer.read(file)?.settings, profile.settings)

        let link = try XCTUnwrap(URL(string: "wherewolf://profile?kind=trip&name=Bike%20Ride&desired_accuracy=nav&min_time=5m&min_distance=1km&prevent_screen_lock=yes&activity_type=fitness&unknown=1"))
        let linked = try XCTUnwrap(ProfileTransfer.read(link))
        XCTAssertEqual(linked.kind, .trip)
        XCTAssertEqual(linked.name, "Bike Ride")
        XCTAssertEqual(linked.settings, ["desired_accuracy": -2, "min_time": 300, "min_distance": 1000,
                                         "prevent_screen_lock": 1, "activity_type": 3])
        GLManager.shared().desiredAccuracyDuringTrip = 10
        bridge.tripDiscardWithoutGPS = true
        XCTAssertNotNil(bridge.addProfile(linked))
        XCTAssertEqual(GLManager.shared().desiredAccuracyDuringTrip, 10)  // Adding never switches to it.
        bridge.useProfile(bridge.profiles[0])
        XCTAssertEqual(GLManager.shared().desiredAccuracyDuringTrip, kCLLocationAccuracyBestForNavigation)
        XCTAssertTrue(bridge.tripDiscardWithoutGPS)
    }

    func testOverlandFilesOpenAndOtherFilesDoNot() throws {
        let overland = Data(#"{"overland_profile":1,"kind":"tracking","name":"Walks","settings":{"tracking_mode":"both","pause_automatically":false,"desired_accuracy":"100m","stop_radius":50,"stop_time":180,"batch_size":200,"max_accuracy":"off"}}"#.utf8)
        let profile = try XCTUnwrap(ProfileTransfer.profile(data: overland))
        XCTAssertEqual(profile.settings, ["tracking_mode": 3, "pause_automatically": 0, "desired_accuracy": 100,
                                          "stop_radius": 50, "stop_time": 180, "max_accuracy": -1])
        for text in ["", "[]", #"{"kind":"trip","settings":{"min_time":5}}"#, #"{"wherewolf_profile":1,"kind":"other","settings":{"min_time":5}}"#,
                     #"{"wherewolf_profile":1,"kind":"trip","settings":{"min_time":-4,"nothing":1}}"#] {
            XCTAssertNil(ProfileTransfer.profile(data: Data(text.utf8)), text)
        }
        XCTAssertNil(ProfileTransfer.read(URL(string: "wherewolf://setup?kind=trip&min_time=5")!))
        XCTAssertFalse(ProfileTransfer.isLink(URL(string: "https://example.com/profile?kind=trip")!))
    }

    func testNamesStayUniqueWithinAKindAndTheListIsLimited() {
        bridge.saveCurrentSettings(as: "Commute", kind: .tracking)
        bridge.saveCurrentSettings(as: "commute", kind: .tracking)
        bridge.saveCurrentSettings(as: "Commute", kind: .trip)
        bridge.saveCurrentSettings(as: "   ", kind: .trip)
        XCTAssertEqual(bridge.profiles.map(\.name), ["Commute", "commute 2", "Commute"])
        XCTAssertEqual(TrackingProfile.cleanName(String(repeating: "a", count: 90)).count, TrackingProfile.nameLimit)
        let one = bridge.profiles[0]
        for _ in bridge.profiles.count..<GLManagerBridge.profileLimit { bridge.addProfile(one) }
        XCTAssertEqual(bridge.profiles.count, GLManagerBridge.profileLimit)
        XCTAssertNil(bridge.addProfile(one))
    }

    func testBackupCarriesProfilesAndRefusesBrokenOnes() throws {
        bridge.saveCurrentSettings(as: "Commute", kind: .tracking)
        let backup = try SettingsBackup.encode(bridge.settingsSnapshot(), credentials: false, appVersion: "test")
        let before = bridge.profiles
        bridge.profiles = []
        let restored = try SettingsBackup.preview(backup, current: bridge.settingsSnapshot())
        XCTAssertEqual(restored.changes.map(\.title), ["Saved Profiles"])
        try bridge.applySettings(restored.values)
        XCTAssertEqual(bridge.profiles, before)
        var broken = try XCTUnwrap(before[0].record["settings"] as? [String: Double])
        broken["min_time"] = -9
        var record = before[0].record
        record["settings"] = broken
        XCTAssertThrowsError(try SettingsSchema.validate(["profiles": [record]]))
        XCTAssertThrowsError(try SettingsSchema.validate(["profiles": [before[0].record, before[0].record]]))
    }
}
