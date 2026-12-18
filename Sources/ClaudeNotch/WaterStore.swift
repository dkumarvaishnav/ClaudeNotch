import Foundation
import Combine

/// Water you drink today, a daily goal, and a gentle reminder to drink.
///
/// Reminders count from your last drink (logging one resets the clock), only come during waking hours,
/// and wait while you're away from the Mac, so they never pile up. Like the timer, nothing ticks in the
/// background: one one-shot timer fires when the next reminder is due.
final class WaterStore: ObservableObject {
    struct Drink: Codable, Equatable {
        var at: Date
        var ml: Int
    }

    static let intervals = [15, 30, 45, 60]   // minutes between reminders
    static let sizes = [150, 250, 500]        // quick-log buttons, in ml
    static let glass = 250                    // what the reminder's button logs
    static let keepDays = 90

    @Published private(set) var drinks: [Drink] = []
    @Published private(set) var nextReminder: Date?
    @Published var remindersOn = true { didSet { changed() } }
    @Published var interval = 30 {
        didSet {
            if !Self.intervals.contains(interval) { interval = 30 } else { changed() }
        }
    }
    @Published var goal = 2500 {
        didSet {
            let clamped = min(max(goal, 500), 6000)
            if clamped != goal { goal = clamped } else { save() }
        }
    }
    /// Reminders only between these hours (local time).
    var startHour = 8
    var endHour = 22

    let reminders = PassthroughSubject<Void, Never>()

    private var lastReminder: Date?
    private var snoozedUntil: Date?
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

    // MARK: - Reading

    var today: [Drink] { drinks.filter { calendar.isDate($0.at, inSameDayAs: now()) } }
    var todayTotal: Int { today.reduce(0) { $0 + $1.ml } }
    var progress: Double { goal > 0 ? min(1, Double(todayTotal) / Double(goal)) : 0 }

    /// Totals for the last `days` days, oldest first, today last.
    func history(days: Int = 7) -> [(day: Date, ml: Int)] {
        let start = calendar.startOfDay(for: now())
        return (0..<days).reversed().map { back in
            let day = calendar.date(byAdding: .day, value: -back, to: start)!
            let total = drinks.filter { calendar.isDate($0.at, inSameDayAs: day) }.reduce(0) { $0 + $1.ml }
            return (day, total)
        }
    }

    /// "2.5 L", "750 ml"
    static func amount(_ ml: Int) -> String {
        if ml >= 1000 {
            let litres = Double(ml) / 1000
            return litres == litres.rounded() ? "\(Int(litres)) L" : String(format: "%.1f L", litres).replacingOccurrences(of: ".0 L", with: " L")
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
        guard let last = drinks.last, calendar.isDate(last.at, inSameDayAs: now()) else { return }
        drinks.removeLast()
        changed()
    }

    func snooze(minutes: Int = 10) {
        lastReminder = now()
        snoozedUntil = now().addingTimeInterval(TimeInterval(minutes * 60))
        changed()
    }

    // MARK: - Reminders

    /// When the next reminder is due: `interval` after your last drink or reminder (or launch), moved into
    /// waking hours, never before a snooze ends.
    func computeNext() -> Date? {
        guard remindersOn else { return nil }
        let base = [drinks.last?.at, lastReminder, launched].compactMap { $0 }.max() ?? now()
        var due = base.addingTimeInterval(TimeInterval(interval * 60))
        if let snoozedUntil, snoozedUntil > due { due = snoozedUntil }
        return intoWakingHours(due)
    }

    private func intoWakingHours(_ date: Date) -> Date {
        let day = calendar.startOfDay(for: date)
        let opens = calendar.date(bySettingHour: startHour, minute: 0, second: 0, of: day)!
        let closes = calendar.date(bySettingHour: endHour, minute: 0, second: 0, of: day)!
        let gap = TimeInterval(interval * 60)
        if date < opens { return opens.addingTimeInterval(gap) }             // first reminder once the day is under way
        if date >= closes {
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: opens)!
            return tomorrow.addingTimeInterval(gap)
        }
        return date
    }

    /// Called when the reminder is due. Public for the debug hooks and tests.
    func fire() {
        guard remindersOn else { return }
        if isAway() {
            // You're not at the Mac: ask again in a minute, and only once you're back.
            nextReminder = now().addingTimeInterval(60)
            arm(nextReminder!)
            return
        }
        lastReminder = now()
        snoozedUntil = nil
        save()
        schedule()
        reminders.send()
    }

    private func schedule() {
        nextReminder = computeNext()
        if let nextReminder { arm(nextReminder) } else { alarm?.invalidate() }
    }

    private func arm(_ date: Date) {
        alarm?.invalidate()
        let timer = Timer(fire: max(date, now().addingTimeInterval(1)), interval: 0, repeats: false) { [weak self] _ in self?.fire() }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        alarm = timer
    }

    private func changed() {
        save()
        schedule()
    }

    private func prune() {
        let cutoff = calendar.date(byAdding: .day, value: -Self.keepDays, to: calendar.startOfDay(for: now()))!
        drinks.removeAll { $0.at < cutoff }
    }

    // MARK: - Persistence

    private struct Saved: Codable {
        var drinks: [Drink], remindersOn: Bool, interval: Int, goal: Int, lastReminder: Date?, snoozedUntil: Date?
    }

    private func save() {
        guard !restoring else { return }
        let state = Saved(drinks: drinks, remindersOn: remindersOn, interval: interval, goal: goal,
                          lastReminder: lastReminder, snoozedUntil: snoozedUntil)
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: "water") }
    }

    private func restore() {
        guard let data = defaults.data(forKey: "water"), let s = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        restoring = true
        defer { restoring = false }
        drinks = s.drinks
        remindersOn = s.remindersOn
        interval = s.interval
        goal = s.goal
        lastReminder = s.lastReminder
        snoozedUntil = s.snoozedUntil
        prune()
    }
}
