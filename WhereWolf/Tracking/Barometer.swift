import CoreMotion
import Foundation

// Air pressure and the phone's own altitude reading for recorded points. The altimeter reports about once a second and
// only while the app runs, so each point takes the reading nearest its time, and none when iOS delivered it late.
@objc(GLBarometer) final class Barometer: NSObject {
    @objc static let shared = Barometer()

    private static let nearestReading: TimeInterval = 30
    private static let kept: TimeInterval = 600
    private static let spacing: TimeInterval = 5

    private struct Reading {
        let date: Date
        let values: [String: NSNumber]
    }

    private lazy var altimeter = CMAltimeter()
    private var pressures: [Reading] = []
    private var altitudes: [Reading] = []
    private var running = false

    // Never starts without Motion & Fitness access, since starting would ask for it at an unexpected time.
    @objc func setRunning(_ wanted: Bool) {
        let run = wanted && CMAltimeter.authorizationStatus() == .authorized
        guard run != running else { return }
        running = run
        guard run else {
            altimeter.stopRelativeAltitudeUpdates()
            altimeter.stopAbsoluteAltitudeUpdates()
            pressures = []
            altitudes = []
            return
        }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                if let data { self?.record(pressure: data.pressure.doubleValue, date: Date()) }
            }
        }
        if CMAltimeter.isAbsoluteAltitudeAvailable() {
            altimeter.startAbsoluteAltitudeUpdates(to: .main) { [weak self] data, _ in
                if let data { self?.record(altitude: data.altitude, accuracy: data.accuracy, date: Date()) }
            }
        }
    }

    func record(pressure: Double, date: Date) {
        guard pressure.isFinite, pressure > 0 else { return }
        Self.add(["pressure": NSNumber(value: (pressure * 1000).rounded() / 1000)], at: date, to: &pressures)
    }

    func record(altitude: Double, accuracy: Double, date: Date) {
        guard altitude.isFinite, accuracy.isFinite else { return }
        Self.add(["absolute_altitude": NSNumber(value: (altitude * 10).rounded() / 10),
                  "absolute_altitude_accuracy": NSNumber(value: (accuracy * 10).rounded() / 10)], at: date, to: &altitudes)
    }

    @objc(propertiesForDate:) func properties(for date: Date?) -> [String: NSNumber] {
        guard let date else { return [:] }
        return [pressures, altitudes].reduce(into: [:]) { result, readings in
            result.merge(Self.nearest(to: date, in: readings)) { current, _ in current }
        }
    }

    private static func add(_ values: [String: NSNumber], at date: Date, to readings: inout [Reading]) {
        if let last = readings.last, abs(date.timeIntervalSince(last.date)) < spacing { return }
        readings.removeAll { abs(date.timeIntervalSince($0.date)) > kept }
        readings.append(Reading(date: date, values: values))
    }

    private static func nearest(to date: Date, in readings: [Reading]) -> [String: NSNumber] {
        guard let reading = readings.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }),
              abs(reading.date.timeIntervalSince(date)) <= nearestReading else { return [:] }
        return reading.values
    }
}
