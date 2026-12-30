import Foundation

// Whether the Lock Screen cards are asking "End trip?". Nothing is saved: an unanswered question goes away after ten
// seconds, and the date in the cards' state clears it even if iOS suspended the app meanwhile.
@MainActor
final class TripEndQuestion {
    static let shared = TripEndQuestion()
    static let duration: TimeInterval = 10

    private var deadline: Date?
    private var expiry: Task<Void, Never>?
    var onExpire: @MainActor () -> Void = {
        TripLiveActivityController.shared.tripEndQuestionChanged()
        WhereWolfBackgroundRuntime.shared.tripEndQuestionChanged()
    }

    func until(now: Date = Date()) -> Date? { deadline.flatMap { $0 > now ? $0 : nil } }

    func ask(now: Date = Date()) {
        deadline = now.addingTimeInterval(Self.duration)
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.duration)) } catch { return }
            guard let self else { return }
            clear()
            onExpire()
        }
    }

    func clear() {
        expiry?.cancel()
        expiry = nil
        deadline = nil
    }
}
