import Foundation
import Combine
import Testing
@testable import ClaudeNotch

@Suite struct WaterStoreTests {
    /// A clock the test moves by hand, starting at 10:00 today (inside waking hours).
    private final class Clock {
        var now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date())!
    }

    /// A plain 8:00–22:00 day with no gym days, so the basic rules are easy to read.
    private func make(_ clock: Clock, suite: String = UUID().uuidString, away: @escaping () -> Bool = { false }) -> WaterStore {
        let water = WaterStore(defaults: UserDefaults(suiteName: suite)!, now: { clock.now }, isAway: away)
        water.wakeMinute = 8 * 60
        water.quietMinute = 22 * 60
        water.gymWeekdays = []
        return water
    }

    /// The real defaults: awake 10:30–1:00, gym Mon–Sat at 20:00.
    private func makeDefault(_ clock: Clock) -> WaterStore {
        WaterStore(defaults: UserDefaults(suiteName: UUID().uuidString)!, now: { clock.now })
    }

    private func at(_ hour: Int, _ minute: Int = 0, daysLater: Int = 0, from base: Date) -> Date {
        let day = Calendar.current.date(byAdding: .day, value: daysLater, to: Calendar.current.startOfDay(for: base))!
        return Calendar.current.date(byAdding: .minute, value: hour * 60 + minute, to: day)!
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
        #expect(week.last?.goal == water.goal)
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
        let sub = water.reminders.sink { _ in count += 1 }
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
        #expect(water.nextReminder == at(8, 30, daysLater: 1, from: clock.now))
    }

    @Test func turnedOffMeansNoReminder() {
        let clock = Clock()
        let water = make(clock)
        water.remindersOn = false
        #expect(water.nextReminder == nil)
        var count = 0
        let sub = water.reminders.sink { _ in count += 1 }
        water.fire()
        #expect(count == 0)
        sub.cancel()
    }

    @Test func awayDelaysTheReminder() {
        let clock = Clock()
        var away = true
        let water = make(clock, away: { away })
        var count = 0
        let sub = water.reminders.sink { _ in count += 1 }
        clock.now += 30 * 60
        water.fire()
        #expect(count == 0)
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

    // MARK: - Your schedule

    @Test func lateNightDrinksCountTowardTheDayYoureLiving() {
        let clock = Clock()
        let water = makeDefault(clock)
        clock.now = at(23, 0, from: clock.now)
        water.log(500)
        clock.now = at(1, 30, daysLater: 1, from: clock.now) // past midnight, before 5:00
        water.log(250)
        #expect(water.todayTotal == 750)
        clock.now = at(11, 0, from: clock.now)               // the next morning starts a new day
        #expect(water.todayTotal == 0)
    }

    @Test func remindersRunUntilOneAndStartAfterWaking() {
        let clock = Clock()
        clock.now = at(0, 10, from: clock.now)
        let water = makeDefault(clock)
        water.interval = 45
        #expect(water.isAwake(clock.now))                       // 0:10 is still your evening
        #expect(water.nextReminder == at(0, 55, from: clock.now))  // still before quiet time at 1:00
        clock.now = at(0, 40, from: clock.now)
        water.log(250)                                          // next would be 1:25, after quiet time
        #expect(water.nextReminder == at(11, 15, from: clock.now))
        #expect(!water.isAwake(at(4, 0, from: clock.now)))
        #expect(water.isAwake(at(10, 30, from: clock.now)))
    }

    @Test func gymDaysRaiseTheGoal() {
        let clock = Clock()
        let water = makeDefault(clock)
        water.gymWeekdays = Set(1...7)
        #expect(water.todayGoal == water.goal + water.gymBonus)
        water.setGymToday(false)
        #expect(!water.isGymToday)
        #expect(water.todayGoal == water.goal)
        water.setGymToday(true)
        #expect(water.todayGoal == water.goal + water.gymBonus)
    }

    @Test func gymNudgeComesOnceBeforeTraining() {
        let clock = Clock()
        clock.now = at(18, 0, from: clock.now)
        let water = makeDefault(clock)
        water.gymWeekdays = Set(1...7)
        #expect(water.nextGymCue() == at(19, 15, from: clock.now))
        var events: [WaterStore.Event] = []
        let sub = water.reminders.sink { events.append($0) }
        clock.now = at(19, 15, from: clock.now)
        water.fire()
        #expect(events == [.gym])
        #expect(water.nextGymCue() == at(19, 15, daysLater: 1, from: clock.now)) // done for today
        sub.cancel()
    }

    @Test func customAmountLogsAnythingAndIsRemembered() {
        let clock = Clock()
        let suite = UUID().uuidString
        let water = make(clock, suite: suite)
        water.customOpen = true
        water.customAmount = 150
        water.logCustom()
        #expect(water.todayTotal == 150)
        #expect(!water.customOpen)
        water.nudgeCustom(up: true)                 // 150 → 200
        #expect(water.customAmount == 200)
        water.customAmount = 500
        water.nudgeCustom(up: true)                 // above 500 the steps are 100
        #expect(water.customAmount == 600)
        water.nudgeCustom(up: false)
        #expect(water.customAmount == 500)
        water.nudgeCustom(up: false)
        #expect(water.customAmount == 450)
        water.customAmount = 10
        #expect(water.customAmount == 50)           // never below 50 ml
        water.customAmount = 330
        #expect(make(clock, suite: suite).customAmount == 330)
    }

    @Test func amounts() {
        #expect(WaterStore.amount(750) == "750 ml")
        #expect(WaterStore.amount(2000) == "2 L")
        #expect(WaterStore.amount(4500) == "4.5 L")
        #expect(WaterStore.amount(2500) == "2.5 L")
    }
}
