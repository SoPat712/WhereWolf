import CoreLocation
import UIKit

enum ProfileKind: String, CaseIterable, Identifiable {
    case tracking, trip

    var id: Self { self }
    var title: String { self == .tracking ? "Everyday Tracking" : "Trips" }
}

// A named copy of recording settings. It holds only the settings its file or link had, and using it changes only those,
// so a profile made by another app or an older version leaves the rest alone.
struct TrackingProfile: Equatable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var kind: ProfileKind
    // By field key, as the numbers GLManager stores.
    var settings: [String: Double]

    static let nameLimit = 60

    static func cleanName(_ name: String) -> String {
        let plain = name.components(separatedBy: .controlCharacters).joined(separator: " ")
        return String(plain.trimmingCharacters(in: .whitespacesAndNewlines).prefix(nameLimit))
            .trimmingCharacters(in: .whitespaces)
    }

    var record: [String: Any] { ["id": id, "kind": kind.rawValue, "name": name, "settings": settings] }

    init(id: String = UUID().uuidString, name: String, kind: ProfileKind, settings: [String: Double]) {
        self.id = id; self.name = name; self.kind = kind; self.settings = settings
    }

    init?(record: Any) {
        guard let record = record as? [String: Any], let id = record["id"] as? String, !id.isEmpty, id.count <= 64,
              let kind = (record["kind"] as? String).flatMap(ProfileKind.init(rawValue:)),
              let name = (record["name"] as? String).map(Self.cleanName), !name.isEmpty,
              let numbers = record["settings"] as? [String: NSNumber] else { return nil }
        var settings: [String: Double] = [:]
        for (key, number) in numbers {
            guard let field = kind.fields.first(where: { $0.key == key }) else { continue }
            guard field.accepts(number.doubleValue) else { return nil }
            settings[key] = number.doubleValue
        }
        guard !settings.isEmpty else { return nil }
        self.init(id: id, name: name, kind: kind, settings: settings)
    }
}

// One setting a profile can hold. Keys and text values are the ones servers use in `set`; see docs/api.md.
struct ProfileField {
    enum Value {
        case flag
        case meters(off: Bool)
        case seconds
        case accuracy
        case choice([(token: String, number: Double, label: String)])
        case number(unit: String)
    }

    let key: String
    let label: String
    // A SettingsSchema key, or the name of an advanced tracking option.
    let setting: String
    var advanced = false
    let value: Value

    func accepts(_ number: Double) -> Bool {
        guard number.isFinite else { return false }
        let stored = stored(number)
        guard !advanced else {
            let checked = try? SettingsSchema.validate(["advancedTracking": [setting: stored]])
            return (checked?["advancedTracking"] as? [String: NSNumber])?[setting]?.doubleValue == number
        }
        return (try? SettingsSchema.validate([setting: stored]))?[setting] != nil
    }

    func stored(_ number: Double) -> NSNumber {
        if case .flag = value { return NSNumber(value: number != 0) }
        return NSNumber(value: number)
    }

    // Reads JSON values and the text a link carries. Nil leaves the setting out.
    func number(from external: Any) -> Double? {
        let text = (external as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
        let plain = (external as? NSNumber)?.doubleValue ?? text.flatMap(Double.init)
        let number: Double?
        switch value {
        case .flag:
            if let plain { number = plain == 0 || plain == 1 ? plain : nil }
            else { number = ["true": 1, "yes": 1, "on": 1, "false": 0, "no": 0, "off": 0][text ?? ""] }
        case .choice(let choices):
            number = choices.first { $0.token == text }?.number
        case .accuracy:
            number = text == "nav" ? kCLLocationAccuracyBestForNavigation : text == "best" ? kCLLocationAccuracyBest
                : plain ?? Self.amount(text, units: [("km", 1000), ("m", 1)])
        case .meters(let off):
            let meters = text == "off" ? -1 : plain ?? Self.amount(text, units: [("km", 1000), ("m", 1)])
            number = meters.map { off && $0 <= 0 ? -1 : $0 }
        case .seconds:
            number = plain ?? Self.amount(text, units: [("min", 60), ("m", 60), ("s", 1), ("h", 3600)])
        case .number:
            number = plain
        }
        return number.flatMap { accepts($0) ? $0 : nil }
    }

    func external(_ number: Double) -> Any {
        switch value {
        case .flag: return number != 0
        case .choice(let choices): return choices.first { $0.number == number }?.token ?? "off"
        case .accuracy where number == kCLLocationAccuracyBestForNavigation: return "nav"
        case .accuracy where number == kCLLocationAccuracyBest: return "best"
        case .meters where number <= 0: return "off"
        case _ where number != number.rounded(): return number
        case .accuracy, .meters: return Self.metersToken(number)
        case .seconds, .number: return Int(number)
        }
    }

    func text(_ number: Double) -> String {
        switch value {
        case .flag: return number != 0 ? "On" : "Off"
        case .choice(let choices): return choices.first { $0.number == number }?.label ?? "Off"
        case .accuracy:
            if number == kCLLocationAccuracyBestForNavigation { return "Navigation" }
            if number == kCLLocationAccuracyBest { return "Best" }
            return SettingFormat.meters(number)
        case .meters: return number <= 0 ? "Off" : SettingFormat.meters(number)
        case .seconds: return number <= 0 ? "Off" : SettingFormat.seconds(number)
        case .number(let unit): return "\(Int(number.rounded()))\(unit)"
        }
    }

    private static func amount(_ text: String?, units: [(suffix: String, scale: Double)]) -> Double? {
        guard let text else { return nil }
        for unit in units where text.hasSuffix(unit.suffix) {
            if let number = Double(text.dropLast(unit.suffix.count).trimmingCharacters(in: .whitespaces)) { return number * unit.scale }
        }
        return nil
    }

    private static func metersToken(_ meters: Double) -> String {
        meters >= 1000 && meters.truncatingRemainder(dividingBy: 1000) == 0 ? "\(Int(meters / 1000))km" : "\(Int(meters))m"
    }
}

extension ProfileKind {
    var fields: [ProfileField] { self == .tracking ? Self.trackingFields : Self.tripFields }

    private static var activities: ProfileField.Value {
        var choices: [(token: String, number: Double, label: String)] = [
            ("other", 1, "Other"), ("car", 2, "Automotive"), ("fitness", 3, "Fitness"), ("nav", 4, "Navigation"), ("air", 5, "Airborne")]
        if #available(iOS 27.0, *) { choices.append(("boat", 6, "Boat")) }
        return .choice(choices)
    }

    // Reliability, sending, history and server settings stay with the phone, so no profile holds them.
    private static let trackingFields: [ProfileField] = [
        .init(key: "tracking_mode", label: "Update Mode", setting: "trackingMode", value: .choice([
            ("off", 0, "Off"), ("standard", 1, "Standard"), ("significant", 2, "Significant"), ("both", 3, "Both")])),
        .init(key: "visit_tracking", label: "Visit Tracking", setting: "visitTrackingEnabled", value: .flag),
        .init(key: "desired_accuracy", label: "Requested Accuracy", setting: "desiredAccuracy", value: .accuracy),
        .init(key: "activity_type", label: "Activity Type", setting: "activityType", value: activities),
        .init(key: "background_indicator", label: "Location Indicator", setting: "showBackgroundLocationIndicator", value: .flag),
        .init(key: "discard_no_gps", label: "Discard Points Without GPS", setting: "discardPointsWithoutGPS", value: .flag),
        .init(key: "discard_stationary", label: "Discard Points While Stationary", setting: "discardPointsWhileStationary", value: .flag),
        .init(key: "min_distance", label: "Min Distance Between Points", setting: "discardPointsWithinDistance", value: .meters(off: true)),
        .init(key: "min_time", label: "Min Time Between Points", setting: "discardPointsWithinSeconds", value: .seconds),
        .init(key: "max_accuracy", label: "Max Saved-Point Error", setting: "discardPointsOutsideAccuracy", value: .meters(off: true)),
        .init(key: "any_threshold", label: "Save When Any Limit Is Met", setting: "any_threshold", advanced: true, value: .flag),
        .init(key: "turn_degrees", label: "Turn Trigger", setting: "turn_degrees", advanced: true, value: .number(unit: "°")),
        .init(key: "reject_jumps", label: "Reject Implausible Jumps", setting: "reject_jumps", advanced: true, value: .flag),
        .init(key: "maximum_speed", label: "Maximum Speed", setting: "maximum_speed", advanced: true, value: .number(unit: " m/s")),
        .init(key: "stop_radius", label: "Stop Within Radius", setting: "stopsAutomaticallyRadius", value: .meters(off: true)),
        .init(key: "stop_time", label: "Stop After", setting: "stopsAutomaticallyAfterSeconds", value: .seconds),
        .init(key: "pause_automatically", label: "Pause Updates Automatically", setting: "pausesAutomatically", value: .flag),
        .init(key: "resume_with_geofence", label: "Resume After Moving", setting: "resumesAfterDistance", value: .meters(off: true)),
        .init(key: "new_location_engine", label: "New Location Engine", setting: "useNewLocationEngine", value: .flag),
        .init(key: "motion_assist", label: "Motion-Assisted Tracking", setting: "motion_assist", advanced: true, value: .flag),
        .init(key: "motion_resume_radius", label: "Resume Radius Pause on Movement", setting: "motion_resume_radius", advanced: true, value: .flag),
        .init(key: "motion_confidence", label: "Motion Confidence", setting: "motion_confidence", advanced: true,
              value: .choice([("medium", 1, "Medium"), ("high", 2, "High")])),
        .init(key: "adaptive", label: "Adaptive Tracking", setting: "adaptive", advanced: true, value: .flag),
        .init(key: "adaptive_in_trips", label: "Adaptive During Trips", setting: "adaptive_in_trips", advanced: true, value: .flag),
        .init(key: "adaptive_require_motion", label: "Require Motion Confirmation", setting: "adaptive_require_motion", advanced: true, value: .flag),
        .init(key: "adaptive_dwell", label: "Confirmed Stop Dwell", setting: "adaptive_dwell", advanced: true, value: .seconds),
        .init(key: "adaptive_radius", label: "Adaptive Stop Radius", setting: "adaptive_radius", advanced: true, value: .meters(off: false)),
        .init(key: "adaptive_resume_radius", label: "Adaptive Resume Radius", setting: "adaptive_resume_radius", advanced: true, value: .meters(off: false)),
        .init(key: "adaptive_max_error", label: "Adaptive Max Error", setting: "adaptive_max_error", advanced: true, value: .meters(off: false)),
        .init(key: "adaptive_idle_accuracy", label: "Adaptive Idle Accuracy", setting: "adaptive_idle_accuracy", advanced: true, value: .meters(off: false)),
    ]

    private static let tripFields: [ProfileField] = [
        .init(key: "desired_accuracy", label: "Requested Accuracy", setting: "desiredAccuracyDuringTrip", value: .accuracy),
        .init(key: "activity_type", label: "Activity Type", setting: "activityTypeDuringTrip", value: activities),
        .init(key: "discard_no_gps", label: "Discard Points Without GPS", setting: "discardPointsWithoutGPSDuringTrip", value: .flag),
        .init(key: "discard_stationary", label: "Discard Points While Stationary", setting: "discardPointsWhileStationaryDuringTrip", value: .flag),
        .init(key: "min_distance", label: "Min Distance Between Points", setting: "discardPointsWithinDistanceDuringTrip", value: .meters(off: true)),
        .init(key: "min_time", label: "Min Time Between Points", setting: "discardPointsWithinSecondsDuringTrip", value: .seconds),
        .init(key: "background_indicator", label: "Location Indicator", setting: "showBackgroundLocationIndicatorDuringTrip", value: .flag),
        .init(key: "pause_automatically", label: "Pause Updates Automatically", setting: "pausesAutomaticallyDuringTrip", value: .flag),
        .init(key: "prevent_screen_lock", label: "Prevent Screen Lock", setting: "screenLock", value: .flag),
    ]
}

// MARK: - Files and links

enum ProfileTransfer {
    static let fileExtension = "wherewolfprofile"
    static let sizeLimit = 100_000
    private static let versionKeys = ["wherewolf_profile", "overland_profile"]

    static func data(for profile: TrackingProfile) throws -> Data {
        var settings: [String: Any] = [:]
        for field in profile.kind.fields { settings[field.key] = profile.settings[field.key].map(field.external) }
        return try JSONSerialization.data(withJSONObject: ["wherewolf_profile": 1, "kind": profile.kind.rawValue,
            "name": profile.name, "settings": settings], options: [.prettyPrinted, .sortedKeys])
    }

    // A file named after the profile, for the share sheet.
    static func file(for profile: TrackingProfile) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Profiles", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = profile.name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: " ")
        let url = folder.appendingPathComponent(name.hasPrefix(".") ? "Profile" + name : name).appendingPathExtension(fileExtension)
        try data(for: profile).write(to: url, options: .atomic)
        return url
    }

    static func isLink(_ url: URL) -> Bool {
        ["wherewolf", "overland"].contains(url.scheme?.lowercased() ?? "") && url.host?.lowercased() == "profile"
    }

    static func read(_ url: URL) -> TrackingProfile? {
        guard url.isFileURL else { return profile(link: url) }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= sizeLimit,
              let data = try? Data(contentsOf: url) else { return nil }
        return profile(data: data)
    }

    static func profile(data: Data) -> TrackingProfile? {
        guard data.count <= sizeLimit, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              versionKeys.contains(where: { object[$0] != nil }) else { return nil }
        return profile(kind: object["kind"], name: object["name"], settings: object["settings"] as? [String: Any] ?? [:])
    }

    static func profile(link url: URL) -> TrackingProfile? {
        guard isLink(url), url.absoluteString.utf8.count <= sizeLimit,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let values = Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
        return profile(kind: values["kind"], name: values["name"], settings: values)
    }

    private static func profile(kind: Any?, name: Any?, settings: [String: Any]) -> TrackingProfile? {
        guard let kind = (kind as? String).flatMap({ ProfileKind(rawValue: $0.lowercased()) }) else { return nil }
        var values: [String: Double] = [:]
        for field in kind.fields { values[field.key] = settings[field.key].flatMap(field.number(from:)) }
        guard !values.isEmpty else { return nil }
        let name = TrackingProfile.cleanName(name as? String ?? "")
        return TrackingProfile(name: name.isEmpty ? "Imported Profile" : name, kind: kind, settings: values)
    }
}

// MARK: - Saved profiles

// Screens read the profiles on every update, and checking each setting takes longer than comparing the saved list.
private enum ProfileCache {
    static var records = NSArray()
    static var profiles: [TrackingProfile] = []
}

extension GLManagerBridge {
    static let profilesKey = "WhereWolfTrackingProfiles"
    static let profileLimit = 50
    private static let usedProfilesKey = "WhereWolfUsedProfiles"

    static func validProfiles(_ records: [Any]) -> [TrackingProfile]? {
        let profiles = records.compactMap(TrackingProfile.init(record:))
        guard profiles.count == records.count, profiles.count <= profileLimit,
              Set(profiles.map(\.id)).count == profiles.count else { return nil }
        return profiles
    }

    var profiles: [TrackingProfile] {
        get {
            _ = tick
            let records = (UserDefaults.standard.array(forKey: Self.profilesKey) ?? []) as NSArray
            if !records.isEqual(ProfileCache.records) {
                ProfileCache.records = records
                ProfileCache.profiles = records.compactMap(TrackingProfile.init(record:))
            }
            return ProfileCache.profiles
        }
        set {
            UserDefaults.standard.set(newValue.map(\.record), forKey: Self.profilesKey)
            NotificationCenter.default.post(name: Notification.Name(GLSettingsChangedNotification), object: GLManager.shared())
            refresh()
        }
    }

    func liveSettings(_ kind: ProfileKind) -> [String: Double] {
        _ = tick
        guard let gl = GLManager.shared() else { return [:] }
        let options: [String: NSNumber] = gl.advancedTrackingOptions ?? [:]
        var result: [String: Double] = [:]
        for field in kind.fields {
            if field.advanced { result[field.key] = options[field.setting]?.doubleValue }
            else if let preference = SettingsSchema.preferences[field.setting] {
                result[field.key] = UserDefaults.standard.bool(forKey: preference) ? 1 : 0
            } else { result[field.key] = (gl.value(forKey: field.setting) as? NSNumber)?.doubleValue }
            // The slider stores its off position as 0 or -1.
            if case .meters(off: true) = field.value, let meters = result[field.key], meters <= 0 { result[field.key] = -1 }
        }
        return result
    }

    // The profile whose settings are the live ones. The last one chosen wins when two hold the same settings.
    func profileInUse(_ kind: ProfileKind) -> TrackingProfile? {
        let live = liveSettings(kind)
        let matching = profiles.filter { $0.kind == kind && $0.settings.allSatisfy { live[$0.key] == $0.value } }
        let used = UserDefaults.standard.dictionary(forKey: Self.usedProfilesKey)?[kind.rawValue] as? String
        return matching.first { $0.id == used } ?? matching.first
    }

    // A preset wins over a saved profile with the same settings unless the profile was the one chosen.
    var trackingChoice: String {
        get {
            let saved = profileInUse(.tracking)
            let used = UserDefaults.standard.dictionary(forKey: Self.usedProfilesKey)?[ProfileKind.tracking.rawValue] as? String
            if let saved, saved.id == used { return saved.id }
            let preset = usageProfile
            return preset != 0 ? "preset-\(preset)" : saved?.id ?? "preset-0"
        }
        set {
            if newValue.hasPrefix("preset-") {
                markUsed(nil, kind: .tracking)
                usageProfile = Int(newValue.dropFirst("preset-".count)) ?? 0
            } else if let profile = profiles.first(where: { $0.id == newValue }) {
                useProfile(profile)
            }
        }
    }

    var tripChoice: String {
        get { profileInUse(.trip)?.id ?? "" }
        set { if let profile = profiles.first(where: { $0.id == newValue }) { useProfile(profile) } }
    }

    private func markUsed(_ id: String?, kind: ProfileKind) {
        var used = UserDefaults.standard.dictionary(forKey: Self.usedProfilesKey) ?? [:]
        used[kind.rawValue] = id
        UserDefaults.standard.set(used, forKey: Self.usedProfilesKey)
    }

    // Everyday settings wait for a trip to end, as presets do. A trip's own can change while it runs.
    func canUse(_ profile: TrackingProfile) -> Bool { profile.kind == .trip || !tripInProgress }

    func useProfile(_ profile: TrackingProfile) {
        guard canUse(profile), let gl = GLManager.shared() else { return }
        gl.performSettingsBatch {
            var options: [String: NSNumber] = gl.advancedTrackingOptions ?? [:]
            for field in profile.kind.fields {
                guard let number = profile.settings[field.key], field.accepts(number) else { continue }
                if field.advanced { options[field.setting] = field.stored(number) }
                else if let preference = SettingsSchema.preferences[field.setting] {
                    UserDefaults.standard.set(number != 0, forKey: preference)
                } else { gl.setValue(field.stored(number), forKey: field.setting) }
            }
            gl.advancedTrackingOptions = options
        }
        UIApplication.shared.isIdleTimerDisabled = screenLock && tripInProgress
        markUsed(profile.id, kind: profile.kind)
        refresh()
    }

    func uniqueProfileName(_ name: String, kind: ProfileKind, except id: String? = nil) -> String {
        let taken = Set(profiles.filter { $0.kind == kind && $0.id != id }.map { $0.name.lowercased() })
        var candidate = name
        var number = 2
        while taken.contains(candidate.lowercased()) {
            candidate = String(name.prefix(TrackingProfile.nameLimit - 4)) + " \(number)"
            number += 1
        }
        return candidate
    }

    @discardableResult func addProfile(_ profile: TrackingProfile) -> TrackingProfile? {
        guard profiles.count < Self.profileLimit else { return nil }
        var added = profile
        added.id = UUID().uuidString
        added.name = uniqueProfileName(profile.name, kind: profile.kind)
        profiles.append(added)
        return added
    }

    func saveCurrentSettings(as name: String, kind: ProfileKind) {
        let name = TrackingProfile.cleanName(name)
        guard !name.isEmpty, let added = addProfile(TrackingProfile(name: name, kind: kind, settings: liveSettings(kind))) else { return }
        markUsed(added.id, kind: kind)
        refresh()
    }

    func updateProfile(_ id: String, _ change: (inout TrackingProfile) -> Void) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        var updated = profiles
        change(&updated[index])
        profiles = updated
    }
}

// Opening a profile file or link asks first, wherever the app is, and never switches to the profile.
@MainActor @objc(GLProfileImporter) final class ProfileImporter: NSObject {
    @objc static func canOpen(_ url: URL) -> Bool { url.isFileURL || ProfileTransfer.isLink(url) }

    @objc static func open(_ url: URL) {
        let profile = ProfileTransfer.read(url)
        // At launch the window is not ready to present yet.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { offer(profile) }
    }

    static func offer(_ profile: TrackingProfile?) {
        guard let presenter = topController() else { return }
        let bridge = GLManagerBridge.shared
        let alert: UIAlertController
        if profile != nil, bridge.profiles.count >= GLManagerBridge.profileLimit {
            alert = UIAlertController(title: "Can’t Add Profile", message: "WhereWolf keeps up to \(GLManagerBridge.profileLimit) profiles. "
                + "Delete one in Settings → Saved Profiles first.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        } else if let profile {
            let name = bridge.uniqueProfileName(profile.name, kind: profile.kind)
            alert = UIAlertController(title: "Add “\(name)”?", message: profile.kind == .tracking
                ? "A profile for everyday tracking. Your settings stay as they are until you choose it in Settings."
                : "A profile for trips. Your settings stay as they are until you choose it in Trip Settings.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Add", style: .default) { _ in bridge.addProfile(profile) })
        } else {
            alert = UIAlertController(title: "Can’t Add Profile", message: "WhereWolf couldn’t read a profile in it.",
                                      preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        }
        presenter.present(alert, animated: true)
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = (scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first)?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
