import Foundation

enum TripLiveActivityRequestPolicy {
    static let intentTimeout: TimeInterval = 2
    // GLManager bounds its pedometer query at five seconds before committing the trip summary.
    static let intentEndTimeout: TimeInterval = 5 + intentTimeout
    static let relevanceScore: Double = 100
    static let silentSoundName = "TripStartSilence.wav"
    // Leaving the app long after starting a trip is no longer its start.
    static let startAnnouncementWindow: TimeInterval = 120
    static let announcementHold: TimeInterval = 8

    static func announcesStart(tripStart: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(tripStart)
        return age >= 0 && age < startAnnouncementWindow
    }

    struct IntentAllowance {
        let tripStart: Date
        let deadline: TimeInterval

        init(tripStart: Date, now: TimeInterval, timeout: TimeInterval = TripLiveActivityRequestPolicy.intentTimeout) {
            self.tripStart = tripStart
            deadline = now + timeout
        }
    }

    enum Decision { case deferRequest, request, requestAndAlert }

    static func decision(tripStart: Date, enabled: Bool, authorized: Bool, requestPending: Bool,
                         isActive: Bool, audioAction: LiveActivityAudioPolicy.Action,
                         intentStart: IntentAllowance?, now: TimeInterval) -> Decision {
        guard enabled, authorized, audioAction != .hide, audioAction != .waitForForeground else { return .deferRequest }
        guard requestPending || audioAction == .restore else { return .deferRequest }
        let fromIntent = intentStart.map { $0.tripStart == tripStart && now < $0.deadline } ?? false
        guard isActive || audioAction == .restore || fromIntent else { return .deferRequest }
        return fromIntent && !isActive ? .requestAndAlert : .request
    }
}
