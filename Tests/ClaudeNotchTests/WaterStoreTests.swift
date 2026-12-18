import Foundation
import Combine
import Testing
@testable import ClaudeNotch

@Suite struct WaterStoreTests {
    /// A clock the test moves by hand, starting at 10:00 today (inside waking hours).
    private final class Clock {
        var now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date())!
    }

    private func make(_ clock: Clock, suite: String = UUID().uuidString, away: @escaping () -> Bool = { false }) -> WaterStore {
        WaterStore(defaults: UserDefaults(suiteName: suite)!, now: { clock.now }, isAway: away)
    }

    @Test func logsAddUpTowardTheGoal() {
        let clock = Clock()
        let water = make(clock)
        water.goal = 2000
        water.log(250)
        water.log(500)
        #expect(water.todayTotal == 750)
        #expect(abs(water.progress - 0.375) < 0.0001)
        water.undo()
        #expect(water.todayTotal == 250)
    }

    @Test func yesterdayDoesNotCountToday() {
        let clock = Clock()
        let water = make(clock)
        water.log(1000)
        clock.now += 24 * 3600
        water.log(250)
        #expect(water.todayTotal == 250)
        let week = water.history(days: 7)
        #expect(week.count == 7)
        #expect(week.last?.ml == 250)
        #expect(week[5].ml == 1000)
        water.undo()
        water.undo() // only today's drinks can be taken back
        #expect(water.history(days: 2).map(\.ml) == [1000, 0])
    }

    @Test func reminderComesAnIntervalAfterTheLastDrink() {
        let clock = Clock()
        let water = make(clock)
        water.interval = 30
        #expect(water.nextReminder == clock.now.addingTimeInterval(30 * 60))
        clock.now += 20 * 60
        water.log(250) // drinking resets the clock
        #expect(water.nextReminder == clock.now.addingTimeInterval(30 * 60))
    }

    @Test func firingRemindsAndSchedulesTheNextOne() {
        let clock = Clock()
        let water = make(clock)
        water.interval = 15
        var count = 0
        let sub = water.reminders.sink { count += 1 }
        clock.now += 15 * 60
        water.fire()
        #expect(count == 1)
        #expect(water.nextReminder == clock.now.addingTimeInterval(15 * 60))
        sub.cancel()
    }

    @Test func snoozeWaitsLongerThanTheInterval() {
        let clock = Clock()
        let water = make(clock)
        water.interval = 15
        water.snooze(minutes: 40)
        #expect(water.nextReminder == clock.now.addingTimeInterval(40 * 60))
    }

    @Test func nightRemindersMoveToTheMorning() {
        let clock = Clock()
        clock.now = Calendar.current.date(bySettingHour: 21, minute: 50, second: 0, of: clock.now)!
        let water = make(clock)
        water.interval = 30
        let morning = Calendar.current.date(byAdding: .day, value: 1,
                                            to: Calendar.current.date(bySettingHour: 8, minute: 30, second: 0, of: clock.now)!)!
        #expect(water.nextReminder == morning)
    }

    @Test func turnedOffMeansNoReminder() {
        let clock = Clock()
        let water = make(clock)
        water.remindersOn = false
        #expect(water.nextReminder == nil)
        var count = 0
        let sub = water.reminders.sink { count += 1 }
        water.fire()
        #expect(count == 0)
        sub.cancel()
    }

    @Test func awayDelaysTheReminder() {
        let clock = Clock()
        var away = true
        let water = make(clock, away: { away })
        var count = 0
        let sub = water.reminders.sink { count += 1 }
        clock.now += 30 * 60
        water.fire()
        #expect(count == 0)
        #expect(water.nextReminder == clock.now.addingTimeInterval(60))
        away = false
        water.fire()
        #expect(count == 1)
        sub.cancel()
    }

    @Test func survivesARestart() {
        let clock = Clock()
        let suite = UUID().uuidString
        let first = make(clock, suite: suite)
        first.goal = 3000
        first.interval = 45
        first.log(500)
        let second = make(clock, suite: suite)
        #expect(second.todayTotal == 500)
        #expect(second.goal == 3000)
        #expect(second.interval == 45)
    }

    @Test func amounts() {
        #expect(WaterStore.amount(750) == "750 ml")
        #expect(WaterStore.amount(2000) == "2 L")
        #expect(WaterStore.amount(2500) == "2.5 L")
    }
}
