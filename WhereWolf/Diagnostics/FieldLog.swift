import Foundation
import UIKit

enum MemoryUse {
    /// In megabytes. The map's textures and buffers count as graphics; the app's own data and MapKit's parsed tiles do not.
    static func current() -> (total: Int, graphics: Int) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (Int(info.phys_footprint / 1_048_576), Int(info.ledger_tag_graphics_footprint / 1_048_576))
    }
}

/// A rolling log on the device for test builds: main-thread stalls with what was on screen, memory, CPU, uploads,
/// location engine and Live Activity failures, trips and app lifecycle, one JSON object a line in
/// Application Support/FieldLog, a file per UTC day, kept 14 days and at most 20 MB. It never records coordinates,
/// server addresses, credentials, network names or response bodies. App Store builds compile every call to nothing.
@objc final class FieldLog: NSObject {
#if WHEREWOLF_TESTFLIGHT_DIAGNOSTICS
    private static let queue = DispatchQueue(label: "me.joshpatra.WhereWolf.fieldlog", qos: .utility)
    private static var started = false
    private static var flags = Set<String>()
    private static var tab = ""
    private static let monitor = StallMonitor()
    private static var heartbeat: DispatchSourceTimer?
    private static var lastCPU: Double = processCPUSeconds()
    private static var lastBeat = Date()
    private static var handle: FileHandle?
    private static var handleDay = ""
    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
#endif

    @objc static func start() {
#if WHEREWOLF_TESTFLIGHT_DIAGNOSTICS
        guard !started else { return }
        started = true
        let info = Bundle.main.infoDictionary ?? [:]
        let state = UIApplication.shared.applicationState
        event("launch", [
            "version": info["CFBundleShortVersionString"] as? String ?? "",
            "build": info["CFBundleVersion"] as? String ?? "",
            "os": UIDevice.current.systemVersion,
            "model": modelIdentifier(),
            "state": name(state),
            "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "thermal": name(ProcessInfo.processInfo.thermalState),
            "memoryMB": MemoryUse.current().total,
        ])
        let center = NotificationCenter.default
        let lifecycle: [(Notification.Name, String)] = [
            (UIApplication.didBecomeActiveNotification, "active"),
            (UIApplication.willResignActiveNotification, "inactive"),
            (UIApplication.didEnterBackgroundNotification, "background"),
            (UIApplication.willEnterForegroundNotification, "foreground"),
            (UIApplication.willTerminateNotification, "terminate"),
        ]
        for (notification, label) in lifecycle {
            center.addObserver(forName: notification, object: nil, queue: .main) { _ in
                if label == "active" { monitor.setActive(true) }
                if label == "inactive" || label == "background" || label == "terminate" { monitor.setActive(false) }
                event("app.\(label)", memoryFields())
            }
        }
        center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            event("memory.warning", memoryFields().merging(["context": context()]) { $1 })
        }
        center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { _ in
            event("thermal", ["state": name(ProcessInfo.processInfo.thermalState)])
        }
        center.addObserver(forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { _ in
            event("lowPower", ["on": ProcessInfo.processInfo.isLowPowerModeEnabled])
        }
        if #available(iOS 27.0, *) {
            center.addObserver(forName: UIApplication.systemPrefersReducedResourceUsageDidChangeNotification,
                               object: nil, queue: .main) { _ in
                event("reducedResources", ["on": UIApplication.shared.systemPrefersReducedResourceUsage])
            }
        }
        monitor.install()
        monitor.setActive(state == .active)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 900, repeating: 900, leeway: .seconds(60))
        timer.setEventHandler { beat() }
        timer.resume()
        heartbeat = timer
        queue.async { prune() }
#endif
    }

    /// Records one event. Values must be numbers, strings or booleans, never coordinates, addresses or credentials.
    @objc(event:fields:) static func event(_ kind: String, _ fields: [String: Any] = [:]) {
#if WHEREWOLF_TESTFLIGHT_DIAGNOSTICS
        guard started else { return }
        let date = Date()
        queue.async { write(kind, fields, at: date) }
#endif
    }

    /// Names the tab on screen for stalls' context. Main thread only.
    @objc static func setTab(_ name: String) {
#if WHEREWOLF_TESTFLIGHT_DIAGNOSTICS
        tab = name
#endif
    }

    /// Marks something under way (a ruler drag, playback) so stalls during it name it. Main thread only.
    @objc static func setFlag(_ flag: String, on: Bool) {
#if WHEREWOLF_TESTFLIGHT_DIAGNOSTICS
        if on { flags.insert(flag) } else { flags.remove(flag) }
#endif
    }

    @objc static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FieldLog", isDirectory: true)
    }

    /// The day files, newest first.
    static func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

#if WHEREWOLF_TESTFLIGHT_DIAGNOSTICS
    /// What was on screen: the tab, any presented screen and the flags set. Main thread only.
    fileprivate static func context() -> String {
        var parts = tab.isEmpty ? [] : ["tab:\(tab)"]
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
        var controller = window?.rootViewController
        var presented: [String] = []
        while let next = controller?.presentedViewController {
            presented.append(String(describing: type(of: next)))
            controller = next
        }
        if !presented.isEmpty { parts.append("presented:" + presented.joined(separator: ">")) }
        parts.append(contentsOf: flags.sorted())
        return parts.joined(separator: " ")
    }

    private static func beat() {
        let cpu = processCPUSeconds()
        let now = Date()
        let interval = now.timeIntervalSince(lastBeat)
        let fields: [String: Any] = [
            "memoryMB": MemoryUse.current().total,
            "graphicsMB": MemoryUse.current().graphics,
            "cpuSeconds": round((cpu - lastCPU) * 10) / 10,
            "overSeconds": Int(interval),
            "thermal": name(ProcessInfo.processInfo.thermalState),
        ]
        lastCPU = cpu
        lastBeat = now
        DispatchQueue.main.async {
            var fields = fields
            fields["state"] = name(UIApplication.shared.applicationState)
            fields["engine"] = WhereWolfLocationEngine.shared.usingLiveUpdates ? "new" : "original"
            fields["queue"] = GLManager.shared().currentPointsInQueue
            event("heartbeat", fields)
            monitor.flushSummary()
        }
    }

    private static func write(_ kind: String, _ fields: [String: Any], at date: Date) {
        // Fractions print in full through JSONSerialization (0.7 as 0.69999999999999996): write them to three places.
        var line = fields.mapValues { value -> Any in
            guard let number = value as? NSNumber, CFNumberIsFloatType(number) else { return value }
            return NSDecimalNumber(string: String(format: "%.3f", number.doubleValue))
        }
        line["k"] = kind
        line["t"] = NSDecimalNumber(string: String(format: "%.3f", date.timeIntervalSince1970))
        guard JSONSerialization.isValidJSONObject(line),
              var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        let day = dayFormat.string(from: date)
        if day != handleDay || handle == nil {
            try? handle?.close()
            handle = nil
            handleDay = day
            prune()
            let file = directory.appendingPathComponent("\(day).jsonl")
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            }
            handle = try? FileHandle(forWritingTo: file)
            _ = try? handle?.seekToEnd()
        }
        try? handle?.write(contentsOf: data)
    }

    private static func prune() {
        let manager = FileManager.default
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        let cutoff = dayFormat.string(from: Date().addingTimeInterval(-14 * 86_400))
        var total = 0
        for file in files() {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += size
            if file.deletingPathExtension().lastPathComponent < cutoff || total > 20_000_000 {
                try? manager.removeItem(at: file)
            }
        }
    }

    fileprivate static func memoryFields() -> [String: Any] {
        let now = MemoryUse.current()
        return ["memoryMB": now.total, "graphicsMB": now.graphics]
    }

    private static func processCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private static func modelIdentifier() -> String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func name(_ state: UIApplication.State) -> String {
        switch state {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }

    private static func name(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
#endif
}

#if WHEREWOLF_TESTFLIGHT_DIAGNOSTICS
/// Times each main run loop pass from waking to sleeping while the app is active. A pass over 8.3 ms misses a
/// 120 Hz frame if anything is moving; one over 33 ms is logged with what was on screen, and every pass is counted
/// in a histogram of ranges written with each heartbeat and when the app leaves the foreground. It sees only main-thread
/// work: a frame the render server drops for GPU work needs an Animation Hitches trace.
private final class StallMonitor {
    private var active = false
    private var wake: UInt64 = 0
    private var activeSince: UInt64 = 0
    private var buckets = [0, 0, 0, 0, 0, 0]
    private static let limits: [Double] = [8.3, 16.7, 33, 100, 250, 1000]
    private var longest: Double = 0
    private var peakMB = 0
    private var logged = 0
    private var hourStart = Date()
    private var memoryCheck: UInt64 = 0
    private let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000
    }()

    func install() {
        let first = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, Int.min) { [weak self] _, _ in
            self?.wake = mach_absolute_time()
        }
        let last = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, Int.max) { [weak self] _, _ in
            self?.sleeping()
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), first, .commonModes)
        CFRunLoopAddObserver(CFRunLoopGetMain(), last, .commonModes)
    }

    func setActive(_ value: Bool) {
        guard value != active else { return }
        if !value { flushSummary() }
        active = value
        wake = 0
        activeSince = mach_absolute_time()
    }

    private func sleeping() {
        let now = mach_absolute_time()
        defer { wake = 0 }
        guard active, wake != 0 else { return }
        let ms = Double(now - wake) * timebase
        if ms > longest { longest = ms }
        for (index, limit) in Self.limits.enumerated().reversed() where ms > limit {
            buckets[index] += 1
            break
        }
        if Double(now - memoryCheck) * timebase > 10_000 {
            memoryCheck = now
            let now = MemoryUse.current(), mb = now.total
            if mb > 256, mb >= peakMB + 64 {
                peakMB = mb
                FieldLog.event("memory.high", ["memoryMB": mb, "graphicsMB": now.graphics, "context": FieldLog.context()])
            }
        }
        guard ms > 33 else { return }
        if Date().timeIntervalSince(hourStart) > 3600 { hourStart = Date(); logged = 0 }
        guard logged < 200 else { return }
        logged += 1
        let sinceActive = Double(now - activeSince) * timebase / 1000
        FieldLog.event("stall", ["ms": Int(ms.rounded()), "context": FieldLog.context(),
                                 "afterActiveSeconds": round(sinceActive * 10) / 10])
    }

    func flushSummary() {
        guard active || buckets.contains(where: { $0 > 0 }) else { return }
        let seconds = Double(mach_absolute_time() - activeSince) * timebase / 1000
        if buckets.contains(where: { $0 > 0 }) {
            FieldLog.event("stalls.summary", [
                "8to17ms": buckets[0], "17to33ms": buckets[1], "33to100ms": buckets[2],
                "100to250ms": buckets[3], "250msTo1s": buckets[4], "over1s": buckets[5],
                "longestMs": Int(longest.rounded()), "activeSeconds": Int(seconds), "peakMB": peakMB,
            ])
        }
        buckets = [0, 0, 0, 0, 0, 0]
        longest = 0
        activeSince = mach_absolute_time()
    }
}
#endif
