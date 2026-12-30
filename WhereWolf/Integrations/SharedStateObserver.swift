//
//  SharedStateObserver.swift
//  WhereWolf
//
//  Keeps SharedTripState up to date for the widgets and controls. It only watches what GLManager
//  already broadcasts, its notifications and the settings it saves, so GLManager doesn't need to
//  know about widgets.
//

import UIKit
import WidgetKit

@objc final class SharedStateObserver: NSObject {
    @objc static let shared = SharedStateObserver()

    // The settings GLManager saves when tracking turns on or off, a trip starts or ends, the trip
    // mode changes, or data is sent
    private let watchedDefaults = [GLTrackingStateDefaultsName, GLTripStartTimeDefaultsName,
                                   GLTripModeDefaultsName, GLLastSentDateDefaultsName]
    // New points change the queue count and trip distance, but arrive often, so they only
    // refresh the snapshot this often
    private let newDataRefreshInterval: TimeInterval = 60
    // Widget reloads from the background count against a daily budget, so changes to only the
    // counts and dates reload widgets this often. Trip and tracking changes reload right away.
    private let minorReloadInterval: TimeInterval = 15 * 60

    private var refreshGeneration = 0
    private var started = false
    private var refreshScheduled = false
    private var lastRefresh = Date.distantPast
    private var lastMinorReload = Date.distantPast

    @objc func start() {
        guard !started, SharedTripState.isSharedStorageAvailable else { return }
        started = true

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(stateChanged),
                           name: Notification.Name(GLSendingFinishedNotification), object: nil)
        center.addObserver(self, selector: #selector(stateChanged),
                           name: Notification.Name(GLSettingsChangedNotification), object: nil)
        center.addObserver(self, selector: #selector(stateChanged),
                           name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(newData),
                           name: Notification.Name(GLNewDataNotification), object: nil)
        center.addObserver(self, selector: #selector(newData),
                           name: .recentLocationHistoryChanged, object: nil)
        for name in [UIApplication.didBecomeActiveNotification, .NSCalendarDayChanged,
                     .NSSystemTimeZoneDidChange, .recentLocationHistoryRetentionChanged] {
            center.addObserver(self, selector: #selector(stateChanged), name: name, object: nil)
        }
        for key in watchedDefaults {
            UserDefaults.standard.addObserver(self, forKeyPath: key, options: [], context: nil)
        }

        refresh()

        // Widgets keep what they last drew until something reloads them, and an unchanged snapshot
        // reloads nothing, so after an update they would show the old build's layout. Reloading
        // once per build, not per launch, keeps background relaunches off the reload budget.
        if Self.claimReload(forBuild: Self.currentBuild, defaults: .standard) {
            WidgetCenter.shared.reloadAllTimelines()
            if #available(iOS 18.0, *) {
                ControlCenter.shared.reloadAllControls()
            }
        }
    }

    static let reloadedBuildKey = "WhereWolfWidgetsReloadedBuild"

    static var currentBuild: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        let build = info["CFBundleVersion"] as? String ?? ""
        return version + "-" + build
    }

    // True once for each build, recording it so later launches of the same build skip the reload.
    static func claimReload(forBuild build: String, defaults: UserDefaults) -> Bool {
        guard defaults.string(forKey: reloadedBuildKey) != build else { return false }
        defaults.set(build, forKey: reloadedBuildKey)
        return true
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        stateChanged()
    }

    @objc private func newData() {
        if Date().timeIntervalSince(lastRefresh) >= newDataRefreshInterval {
            stateChanged()
        }
    }

    // Changes often arrive together, such as a trip ending and the send that follows it, so wait
    // a moment and refresh once
    @objc func stateChanged() {
        guard SharedTripState.isSharedStorageAvailable else { return }
        DispatchQueue.main.async { [self] in
            guard !refreshScheduled else { return }
            refreshScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
                refreshScheduled = false
                refresh()
            }
        }
    }

    // Called by the intents right after they start or end a trip. A widget or control reloads as
    // soon as its intent finishes, before the usual refresh, so this updates the snapshot now.
    // Ending a trip finishes in the background, so GLManager may still report the trip until then.
    func tripChanged(inProgress: Bool) {
        refresh()
        stateChanged()
    }

    @objc func refresh() {
        guard SharedTripState.isSharedStorageAvailable else { return }
        let manager: GLManager = GLManager.shared()
        refreshGeneration += 1
        let generation = refreshGeneration
        var state = SharedTripState()
        state.trackingEnabled = manager.trackingEnabled
        state.tripMode = manager.currentTripMode ?? state.tripMode
        state.previousTripMode = Self.previousMode(than: state.tripMode, trips: TripLog.trips)
        if manager.tripInProgress() {
            state.tripStart = manager.currentTripStart()
            let distance = manager.currentTripDistance()
            state.tripDistance = distance.isFinite ? max(0, distance) : 0
        }
        state.lastSentDate = manager.lastSentDate
        state.lastSendError = manager.lastSendErrorTitle

        manager.numberOfLocations(inQueue: { count in
            DispatchQueue.main.async { [self] in
                guard generation == refreshGeneration else { return }
                state.queueCount = count
                RecentLocationHistory.shared.loadTodaySummary { [self] summary in
                    guard generation == refreshGeneration else { return }
                    if let summary {
                        state.todayDistance = summary.distance
                        state.todayPoints = summary.points
                        state.todayStart = summary.start
                        state.lastFixDate = summary.lastFixDate
                    } else {
                        let previous = SharedTripState.read().forToday(at: Date())
                        state.todayDistance = previous.todayDistance
                        state.todayPoints = previous.todayPoints
                        state.todayStart = previous.todayStart
                        state.lastFixDate = previous.lastFixDate
                    }
                    save(state)
                }
            }
        })
    }

    // Trips are newest first. Before there is a trip in another mode, the first other mode in the list stands in.
    static func previousMode(than mode: String, trips: [TripSummary]) -> String? {
        trips.first { $0.mode != mode && TripModeStore.contains($0.mode) }?.mode
            ?? TripModeStore.modes.first { $0.id != mode }?.id
    }

    private func save(_ state: SharedTripState) {
        let old = SharedTripState.read()
        state.write()
        lastRefresh = Date()

        let tripOrTrackingChanged = old.trackingEnabled != state.trackingEnabled
            || old.tripStart != state.tripStart
            || old.tripMode != state.tripMode
            || old.previousTripMode != state.previousTripMode
            || old.lastSendError != state.lastSendError
        let countsChanged = old.queueCount != state.queueCount
            || old.lastSentDate != state.lastSentDate
            || old.tripDistance != state.tripDistance
            || old.todayDistance != state.todayDistance
            || old.todayPoints != state.todayPoints
            || old.todayStart != state.todayStart
            || old.lastFixDate != state.lastFixDate

        if tripOrTrackingChanged {
            WidgetCenter.shared.reloadAllTimelines()
            if #available(iOS 18.0, *) {
                ControlCenter.shared.reloadAllControls()
            }
        } else if countsChanged {
            // Reloads while the app is open don't count against the budget
            let appIsActive = UIApplication.shared.applicationState == .active
            if appIsActive || Date().timeIntervalSince(lastMinorReload) >= minorReloadInterval {
                lastMinorReload = Date()
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }
}
