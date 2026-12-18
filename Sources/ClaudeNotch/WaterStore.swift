import Foundation
import Combine

/// Water you drink each day, a goal that grows on gym days, and gentle reminders to drink.
///
/// Built around a late schedule: reminders run from waking (10:30) until an hour or two before sleep (1:00,
/// past midnight), and a "day" runs from 5:00 to 5:00, so a glass at 1:30 still counts toward the day you're
/// living. Reminders count from your last drink or reminder, and wait while you're away from the Mac. On gym
/// days you also get one nudge before the gym to fill your bottle. Nothing ticks in the background: one
/// one-shot timer fires when the next thing is due.
final class WaterStore: ObservableObject {
    struct Drink: Codable, Equatable {
        var at: Date
        var ml: Int
    }

    struct Preset: Equatable, Hashable {
        var title: String
        var ml: Int
        var help: String
    }

    enum Event: Equatable {
        case drink     // time for a few sips
        case gym       // the gym is coming up: fill the bottle
    }

    static let intervals = [15, 30, 45, 60]     // minutes between reminders
    static let presets = [
        Preset(title: "+150", ml: 150, help: "A small cup"),
        Preset(title: "+250", ml: 250, help: "A glass, or about a quarter of your bottle"),
        Preset(title: "+500", ml: 500, help: "Half your bottle"),
        Preset(title: "Bottle 1 L", ml: 1000, help: "You finished (and refilled) your 1 L bottle"),
    ]
    static let keepDays = 90

    @Published private(set) var drinks: [Drink] = []
    /// The Custom picker: whether it's showing, and the amount it logs (remembered).
    @Published var customOpen = false
    @Published var customAmount = 150 {
        didSet {
            let clamped = min(max(customAmount, 50), 2000)
            if clamped != customAmount { customAmount = clamped } else { save() }
        }
    }
    @Published private(set) var nextReminder: Date?
    @Published var remindersOn = true { didSet { changed() } }
    @Published var interval = 45 {
        didSet {
            if !Self.intervals.contains(interval) { interval = 45 } else { changed() }
        }
    }
    /// The rest-day goal; gym days add `gymBonus`.
    @Published var goal = 3500 {
        didSet {
            let clamped = min(max(goal, 500), 6000)
            if clamped != goal { goal = clamped } else { save() }
        }
    }
    @Published var gymBonus = 1000 { didSet { save() } }
    /// Weekdays you train (Calendar numbering: 1 = Sunday … 7 = Saturday).
    @Published var gymWeekdays: Set<Int> = [2, 3, 4, 5, 6, 7] { didSet { changed() } }
    @Published private(set) var gymOverrides: [String: Bool] = [:]   // "2026-12-18": true/false for one day

    // Your day, in minutes after midnight. The waking window may run past midnight.
    var wakeMinute = 10 * 60 + 30 { didSet { schedule() } }      // first reminder an interval after this
    var quietMinute = 1 * 60 { didSet { schedule() } }           // no reminders from here until waking
    var gymMinute = 20 * 60 { didSet { schedule() } }            // when training starts
    var gymCueLead = 45                                           // minutes before it, the "fill your bottle" nudge
    /// A day's log runs from this hour to the same hour the next morning.
    var dayStartHour = 5

    /// Each reminder, as it happens.
    let reminders = PassthroughSubject<Event, Never>()

    private var lastReminder: Date?
    private var snoozedUntil: Date?
    private var lastGymCueDay: String?
    private let launched: Date
    private var alarm: Timer?
    private var restoring = false
    private let defaults: UserDefaults
    private let now: () -> Date
    private let isAway: () -> Bool
    private let calendar = Calendar.current

    /// `isAway` says whether you've stepped away (no keyboard or mouse for a while): reminders wait for you.
    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init, isAway: @escaping () -> Bool = { false }) {
        self.defaults = defaults
        self.now = now
        self.isAway = isAway
        launched = now()
        restore()
        schedule()
    }

    // MARK: - Days

    /// The day a moment belongs to: before `dayStartHour` it still counts as yesterday.
    func day(of date: Date) -> Date {
        calendar.startOfDay(for: date.addingTimeInterval(-TimeInterval(dayStartHour * 3600)))
    }

    private func key(_ day: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    func isGymDay(_ day: Date) -> Bool {
        gymOverrides[key(day)] ?? gymWeekdays.contains(calendar.component(.weekday, from: day))
    }

    var isGymToday: Bool { isGymDay(day(of: now())) }

    /// Train today or not, just for today (the weekly pattern stays).
    func setGymToday(_ on: Bool) {
        let today = day(of: now())
        let k = key(today)
        if on == gymWeekdays.contains(calendar.component(.weekday, from: today)) { gymOverrides[k] = nil } else { gymOverrides[k] = on }
        changed()
    }

    func goal(for day: Date) -> Int { goal + (isGymDay(day) ? gymBonus : 0) }
    var todayGoal: Int { goal(for: day(of: now())) }

    // MARK: - Reading

    var today: [Drink] {
        let d = day(of: now())
        return drinks.filter { day(of: $0.at) == d }
    }
    var todayTotal: Int { today.reduce(0) { $0 + $1.ml } }
    var progress: Double { todayGoal > 0 ? min(1, Double(todayTotal) / Double(todayGoal)) : 0 }

    /// Totals for the last `days` days, oldest first, today last, with each day's own goal.
    func history(days: Int = 7) -> [(day: Date, ml: Int, goal: Int)] {
        let start = day(of: now())
        return (0..<days).reversed().map { back in
            let d = calendar.date(byAdding: .day, value: -back, to: start)!
            let total = drinks.filter { day(of: $0.at) == d }.reduce(0) { $0 + $1.ml }
            return (d, total, goal(for: d))
        }
    }

    /// "2.5 L", "750 ml"
    static func amount(_ ml: Int) -> String {
        if ml >= 1000 {
            let litres = Double(ml) / 1000
            return litres == litres.rounded() ? "\(Int(litres)) L" : String(format: "%.1f L", litres)
        }
        return "\(ml) ml"
    }

    // MARK: - Doing

    func log(_ ml: Int) {
        guard ml > 0 else { return }
        drinks.append(Drink(at: now(), ml: ml))
        snoozedUntil = nil
        prune()
        changed()
    }

    /// Takes back today's last drink (a mis-tap).
    func undo() {
        guard let last = drinks.last, day(of: last.at) == day(of: now()) else { return }
        drinks.removeLast()
        changed()
    }

    /// Steps of 50 ml up to 500, then 100 ml (a 150 ml cup and a 1.5 L bottle both stay a few taps away).
    func nudgeCustom(up: Bool) {
        let step = (up ? customAmount >= 500 : customAmount > 500) ? 100 : 50
        customAmount += up ? step : -step
    }

    func logCustom() {
        log(customAmount)
        customOpen = false
    }

    func snooze(minutes: Int = 10) {
        lastReminder = now()
        snoozedUntil = now().addingTimeInterval(TimeInterval(minutes * 60))
        changed()
    }

    // MARK: - Reminders

    /// When the next drink reminder is due: `interval` after your last drink or reminder (or launch), moved
    /// into waking hours, never before a snooze ends.
    func computeNext() -> Date? {
        guard remindersOn else { return nil }
        let base = [drinks.last?.at, lastReminder, launched].compactMap { $0 }.max() ?? now()
        var due = base.addingTimeInterval(TimeInterval(interval * 60))
        if let snoozedUntil, snoozedUntil > due { due = snoozedUntil }
        return intoWakingHours(due)
    }

    /// Today's (or the next gym day's) "fill your bottle" nudge, if it hasn't been given yet.
    func nextGymCue() -> Date? {
        guard remindersOn else { return nil }
        var d = day(of: now())
        for _ in 0..<8 {
            if isGymDay(d), key(d) != lastGymCueDay {
                let cue = calendar.date(byAdding: .minute, value: gymMinute - gymCueLead, to: d)!
                if cue > now().addingTimeInterval(-15 * 60) { return cue }  // a few minutes late is still useful
            }
            d = calendar.date(byAdding: .day, value: 1, to: d)!
        }
        return nil
    }

    func isAwake(_ date: Date) -> Bool {
        let m = minuteOfDay(date)
        return wakeMinute < quietMinute ? (m >= wakeMinute && m < quietMinute) : (m >= wakeMinute || m < quietMinute)
    }

    private func minuteOfDay(_ date: Date) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return c.hour! * 60 + c.minute!
    }

    private func intoWakingHours(_ date: Date) -> Date {
        guard !isAwake(date) else { return date }
        // Asleep: the first reminder comes an interval after you wake up.
        var wake = calendar.date(byAdding: .minute, value: wakeMinute, to: calendar.startOfDay(for: date))!
        if wake <= date { wake = calendar.date(byAdding: .day, value: 1, to: wake)! }
        return wake.addingTimeInterval(TimeInterval(interval * 60))
    }

    /// Called when something is due. Public for the debug hooks and tests.
    func fire() {
        guard remindersOn else { return }
        if isAway() {
            // You're not at the Mac: ask again in a minute, and only once you're back.
            nextReminder = computeNext()
            arm(now().addingTimeInterval(60))
            return
        }
        if let cue = nextGymCue(), cue <= now().addingTimeInterval(30) {
            lastGymCueDay = key(day(of: now()))
            save()
            schedule()
            reminders.send(.gym)
            return
        }
        lastReminder = now()
        snoozedUntil = nil
        save()
        schedule()
        reminders.send(.drink)
    }

    private func schedule() {
        let drink = computeNext()
        nextReminder = drink
        guard let soonest = [drink, nextGymCue()].compactMap({ $0 }).min() else { alarm?.invalidate(); return }
        arm(soonest)
    }

    private func arm(_ date: Date) {
        alarm?.invalidate()
        // Wait "this long from now" on the wall clock, so an injected clock (tests) never fires early.
        let delay = max(1, date.timeIntervalSince(now()))
        let timer = Timer(fire: Date().addingTimeInterval(delay), interval: 0, repeats: false) { [weak self] _ in self?.fire() }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        alarm = timer
    }

    private func changed() {
        save()
        schedule()
    }

    private func prune() {
        let cutoff = calendar.date(byAdding: .day, value: -Self.keepDays, to: day(of: now()))!
        drinks.removeAll { $0.at < cutoff }
        gymOverrides = gymOverrides.filter { $0.key >= key(cutoff) }
    }

    // MARK: - Persistence

    private struct Saved: Codable {
        var drinks: [Drink], remindersOn: Bool, interval: Int, goal: Int
        var lastReminder: Date?, snoozedUntil: Date?
        var gymBonus: Int?, gymWeekdays: [Int]?, gymOverrides: [String: Bool]?, lastGymCueDay: String?
        var version: Int?
        var customAmount: Int?
    }

    /// Settings saved before this version used the first draft's defaults (2.5 L, 30 min): move to the new ones.
    private static let version = 2

    private func save() {
        guard !restoring else { return }
        let state = Saved(drinks: drinks, remindersOn: remindersOn, interval: interval, goal: goal,
                          lastReminder: lastReminder, snoozedUntil: snoozedUntil, gymBonus: gymBonus,
                          gymWeekdays: gymWeekdays.sorted(), gymOverrides: gymOverrides, lastGymCueDay: lastGymCueDay,
                          version: Self.version, customAmount: customAmount)
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: "water") }
    }

    private func restore() {
        guard let data = defaults.data(forKey: "water"), let s = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        restoring = true
        defer { restoring = false; save() }
        drinks = s.drinks
        remindersOn = s.remindersOn
        lastReminder = s.lastReminder
        customAmount = s.customAmount ?? customAmount
        snoozedUntil = s.snoozedUntil
        if (s.version ?? 1) >= Self.version {
            interval = s.interval
            goal = s.goal
            gymBonus = s.gymBonus ?? gymBonus
            gymWeekdays = Set(s.gymWeekdays ?? Array(gymWeekdays))
            gymOverrides = s.gymOverrides ?? [:]
            lastGymCueDay = s.lastGymCueDay
        }
        prune()
    }
}
