import Foundation

/// Thread-safe, privacy-preserving store for aggregate typing and mouse counters.
///
/// Only aggregate counts, WPM values, timestamps, and pack IDs are stored—never typed characters or keycodes.
public final class TypingStatsStore: @unchecked Sendable {
    private enum Keys {
        static let dayKey = "ks.stats.dayKey"
        static let todayKeystrokes = "ks.stats.todayKeystrokes"
        static let allTimeKeystrokes = "ks.stats.allTimeKeystrokes"
        static let todayMouseClicks = "ks.stats.todayMouseClicks"
        static let allTimeMouseClicks = "ks.stats.allTimeMouseClicks"
        static let peakWPM = "ks.stats.peakWPM"
        static let switchUsageCounts = "ks.stats.switchUsageCounts"
    }

    private struct State {
        var dayKey: String
        var sessionKeystrokes: Int = 0
        var todayKeystrokes: Int
        var allTimeKeystrokes: Int
        var sessionMouseClicks: Int = 0
        var todayMouseClicks: Int
        var allTimeMouseClicks: Int
        var currentWPM: Double = 0
        var peakWPM: Double
        var switchUsageCounts: [String: Int]
        var lastEventTimestamp: Date?
    }

    private let defaults: UserDefaults
    private let calendar: Calendar
    private let dateProvider: @Sendable () -> Date
    private let lock = NSLock()
    private var state: State

    public convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, calendar: .current, dateProvider: { Date() })
    }

    internal init(
        defaults: UserDefaults,
        calendar: Calendar,
        dateProvider: @escaping @Sendable () -> Date
    ) {
        self.defaults = defaults
        self.calendar = calendar
        self.dateProvider = dateProvider

        let now = dateProvider()
        let todayKey = Self.makeDayKey(from: now, calendar: calendar)
        let storedDayKey = defaults.string(forKey: Keys.dayKey)

        let rawUsage = defaults.dictionary(forKey: Keys.switchUsageCounts) ?? [:]
        var usageCounts: [String: Int] = [:]
        for (packID, value) in rawUsage {
            if let intVal = value as? Int {
                usageCounts[packID] = max(0, intVal)
            } else if let number = value as? NSNumber {
                usageCounts[packID] = max(0, number.intValue)
            }
        }

        let storedPeak = max(0, defaults.double(forKey: Keys.peakWPM))

        self.state = State(
            dayKey: storedDayKey ?? todayKey,
            todayKeystrokes: max(0, defaults.integer(forKey: Keys.todayKeystrokes)),
            allTimeKeystrokes: max(0, defaults.integer(forKey: Keys.allTimeKeystrokes)),
            todayMouseClicks: max(0, defaults.integer(forKey: Keys.todayMouseClicks)),
            allTimeMouseClicks: max(0, defaults.integer(forKey: Keys.allTimeMouseClicks)),
            peakWPM: storedPeak.isFinite ? storedPeak : 0,
            switchUsageCounts: usageCounts
        )

        if storedDayKey == nil {
            defaults.set(todayKey, forKey: Keys.dayKey)
        } else {
            rolloverIfNeededLocked(at: now)
        }
    }

    public var todayKeystrokes: Int { snapshot().todayKeystrokes }
    public var allTimeKeystrokes: Int { snapshot().totalKeystrokes }
    public var todayMouseClicks: Int { snapshot().todayMouseClicks }
    public var allTimeMouseClicks: Int { snapshot().totalMouseClicks }
    public var peakWPM: Double { snapshot().peakWPM }
    public var currentWPM: Double { snapshot().currentWPM }
    public var switchUsageCounts: [String: Int] { switchUsage() }

    public func recordKeystroke(packID: String) {
        let now = dateProvider()
        lock.lock()
        defer { lock.unlock() }

        rolloverIfNeededLocked(at: now)

        state.sessionKeystrokes += 1
        state.todayKeystrokes += 1
        state.allTimeKeystrokes += 1
        state.lastEventTimestamp = now

        if !packID.isEmpty {
            state.switchUsageCounts[packID, default: 0] += 1
            defaults.set(state.switchUsageCounts, forKey: Keys.switchUsageCounts)
        }

        defaults.set(state.todayKeystrokes, forKey: Keys.todayKeystrokes)
        defaults.set(state.allTimeKeystrokes, forKey: Keys.allTimeKeystrokes)
    }

    public func recordMouseClick() {
        let now = dateProvider()
        lock.lock()
        defer { lock.unlock() }

        rolloverIfNeededLocked(at: now)

        state.sessionMouseClicks += 1
        state.todayMouseClicks += 1
        state.allTimeMouseClicks += 1
        state.lastEventTimestamp = now

        defaults.set(state.todayMouseClicks, forKey: Keys.todayMouseClicks)
        defaults.set(state.allTimeMouseClicks, forKey: Keys.allTimeMouseClicks)
    }

    public func updateWPM(current: Double, peak: Double) {
        let now = dateProvider()
        let safeCurrent = current.isFinite ? max(0, current) : 0
        let safePeak = peak.isFinite ? max(0, peak) : 0

        lock.lock()
        defer { lock.unlock() }

        rolloverIfNeededLocked(at: now)

        state.currentWPM = safeCurrent
        let updatedPeak = max(state.peakWPM, max(safeCurrent, safePeak))
        if updatedPeak > state.peakWPM {
            state.peakWPM = updatedPeak
            defaults.set(updatedPeak, forKey: Keys.peakWPM)
        }
    }

    public func snapshot() -> TypingStatsSnapshot {
        let now = dateProvider()
        lock.lock()
        defer { lock.unlock() }

        rolloverIfNeededLocked(at: now)

        return TypingStatsSnapshot(
            currentWPM: state.currentWPM,
            peakWPM: state.peakWPM,
            sessionKeystrokes: state.sessionKeystrokes,
            todayKeystrokes: state.todayKeystrokes,
            totalKeystrokes: state.allTimeKeystrokes,
            sessionMouseClicks: state.sessionMouseClicks,
            todayMouseClicks: state.todayMouseClicks,
            totalMouseClicks: state.allTimeMouseClicks,
            lastEventTimestamp: state.lastEventTimestamp
        )
    }

    public func switchUsage() -> [String: Int] {
        let now = dateProvider()
        lock.lock()
        defer { lock.unlock() }

        rolloverIfNeededLocked(at: now)
        return state.switchUsageCounts
    }

    public func resetAll() {
        let now = dateProvider()
        let todayKey = Self.makeDayKey(from: now, calendar: calendar)

        lock.lock()
        defer { lock.unlock() }

        state = State(
            dayKey: todayKey,
            todayKeystrokes: 0,
            allTimeKeystrokes: 0,
            todayMouseClicks: 0,
            allTimeMouseClicks: 0,
            peakWPM: 0,
            switchUsageCounts: [:],
            lastEventTimestamp: nil
        )

        defaults.set(todayKey, forKey: Keys.dayKey)
        defaults.removeObject(forKey: Keys.todayKeystrokes)
        defaults.removeObject(forKey: Keys.allTimeKeystrokes)
        defaults.removeObject(forKey: Keys.todayMouseClicks)
        defaults.removeObject(forKey: Keys.allTimeMouseClicks)
        defaults.removeObject(forKey: Keys.peakWPM)
        defaults.removeObject(forKey: Keys.switchUsageCounts)
    }

    private func rolloverIfNeededLocked(at date: Date) {
        let currentDayKey = Self.makeDayKey(from: date, calendar: calendar)
        guard currentDayKey != state.dayKey else { return }

        state.dayKey = currentDayKey
        state.todayKeystrokes = 0
        state.todayMouseClicks = 0

        defaults.set(currentDayKey, forKey: Keys.dayKey)
        defaults.set(0, forKey: Keys.todayKeystrokes)
        defaults.set(0, forKey: Keys.todayMouseClicks)
    }

    private static func makeDayKey(from date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 0
        let month = components.month ?? 0
        let day = components.day ?? 0
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}
