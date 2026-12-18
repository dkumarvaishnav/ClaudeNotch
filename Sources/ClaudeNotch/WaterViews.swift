import SwiftUI

extension Palette {
    static let water = Color(red: 0.32, green: 0.78, blue: 1.0)
}

/// The Water tab: today against your goal, quick logging, reminders, and the last 7 days.
struct WaterPage: View {
    @ObservedObject var water: WaterStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            today
            reminderRow
            week
        }
        .padding(.horizontal, 22)
        .padding(.top, 6)
        .padding(.bottom, 14)
    }

    // MARK: Today

    private var today: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(water.todayTotal.formatted())
                    .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(water.todayTotal >= water.todayGoal ? Palette.green : .white)
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.25), value: water.todayTotal)
                Text("/ \(water.todayGoal.formatted()) ml")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                if water.customOpen {
                    // Pick any amount with clicks (no typing needed in the notch).
                    RoundIcon(symbol: "minus") { water.nudgeCustom(up: false) }
                    Text("\(water.customAmount) ml")
                        .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(minWidth: 72)
                        .contentTransition(.numericText())
                        .animation(.smooth(duration: 0.2), value: water.customAmount)
                    RoundIcon(symbol: "plus") { water.nudgeCustom(up: true) }
                    PillButton(title: "Log", style: .primary(Palette.water)) { water.logCustom() }
                    RoundIcon(symbol: "xmark") { water.customOpen = false }
                        .help("Back to the quick buttons")
                } else {
                    ForEach(WaterStore.presets, id: \.self) { preset in
                        PillButton(title: preset.title, style: preset.ml == 1000 ? .primary(Palette.water) : .secondary) { water.log(preset.ml) }
                            .help(preset.help)
                    }
                    PillButton(title: "Custom") { water.customOpen = true }
                        .help("Log any amount, like 150 ml or 330 ml")
                    RoundIcon(symbol: "arrow.uturn.backward") { water.undo() }
                        .disabled(water.today.isEmpty)
                        .opacity(water.today.isEmpty ? 0.35 : 1)
                        .help("Undo the last drink")
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(water.todayTotal >= water.todayGoal ? Palette.green : Palette.water)
                        .frame(width: max(water.todayTotal > 0 ? 6 : 0, geo.size.width * water.progress))
                        .animation(.smooth(duration: 0.35), value: water.progress)
                }
            }
            .frame(height: 6)
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(summary(at: context.date))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    private func summary(at date: Date) -> String {
        let drinks = water.today
        guard let last = drinks.last else { return "Nothing logged yet today" }
        let left = max(0, water.todayGoal - water.todayTotal)
        let ago = Self.relative(date.timeIntervalSince(last.at))
        let goalText = left == 0 ? "goal reached" : "\(WaterStore.amount(left)) to go"
        return "\(drinks.count) drink\(drinks.count == 1 ? "" : "s") · last \(ago) · \(goalText)"
    }

    // MARK: Reminders

    private var reminderRow: some View {
        HStack(spacing: 6) {
            Button { water.remindersOn.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: water.remindersOn ? "bell.fill" : "bell.slash")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(water.remindersOn ? "Remind me every" : "Reminders off")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(water.remindersOn ? Palette.water : .white.opacity(0.55))
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(water.remindersOn ? "Turn water reminders off" : "Turn water reminders on")

            if water.remindersOn {
                ForEach(WaterStore.intervals, id: \.self) { m in
                    Button { water.interval = m } label: {
                        Text(m == 60 ? "1h" : "\(m)m")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(water.interval == m ? 0.95 : 0.6))
                            .frame(width: 36, height: 22)
                            .background(Capsule().fill(Color.white.opacity(water.interval == m ? 0.16 : 0.06)))
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer()
            Button { water.setGymToday(!water.isGymToday) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "dumbbell.fill").font(.system(size: 10, weight: .semibold))
                    Text(water.isGymToday ? "Gym day · +\(WaterStore.amount(water.gymBonus))" : "Rest day")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(water.isGymToday ? Palette.water : .white.opacity(0.55))
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Training today raises today's goal. Set your usual gym days in the notch menu.")
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(nextText(at: context.date))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    private func nextText(at date: Date) -> String {
        guard water.remindersOn, let next = water.nextReminder else { return "" }
        let seconds = next.timeIntervalSince(date)
        if seconds > 6 * 3600 || !Calendar.current.isDate(next, inSameDayAs: date) {
            return "Next at " + next.formatted(date: .omitted, time: .shortened)
        }
        return seconds < 60 ? "Next soon" : "Next in " + Self.relative(seconds, ago: false)
    }

    // MARK: Week

    private var week: some View {
        let days = water.history(days: 7)
        let top = max(days.map(\.goal).max() ?? 1, days.map(\.ml).max() ?? 0, 1)
        return HStack(alignment: .bottom, spacing: 14) {
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(Array(days.enumerated()), id: \.offset) { i, day in
                    let isToday = i == days.count - 1
                    VStack(spacing: 4) {
                        ZStack(alignment: .bottom) {
                            Capsule().fill(Color.white.opacity(0.07)).frame(width: 14, height: 46)
                            Capsule()
                                .fill(day.ml >= day.goal ? Palette.green : Palette.water.opacity(isToday ? 1 : 0.6))
                                .frame(width: 14, height: day.ml == 0 ? 0 : max(5, 46 * CGFloat(day.ml) / CGFloat(top)))
                        }
                        Text(Self.dayLetter(day.day))
                            .font(.system(size: 9.5, weight: isToday ? .bold : .medium))
                            .foregroundStyle(.white.opacity(isToday ? 0.9 : 0.45))
                    }
                    .help("\(day.day.formatted(.dateTime.weekday(.wide))): \(WaterStore.amount(day.ml)) of \(WaterStore.amount(day.goal))")
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                let logged = days.filter { $0.ml > 0 }
                let average = logged.isEmpty ? 0 : logged.reduce(0) { $0 + $1.ml } / logged.count
                Text("7-day average").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.45))
                Text(WaterStore.amount(average)).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                Text("Goals met: \(days.filter { $0.ml >= $0.goal }.count) of 7")
                    .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.45))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("Rest-day goal").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.45))
                    .help("Gym days add \(WaterStore.amount(water.gymBonus)) on top")
                HStack(spacing: 8) {
                    RoundIcon(symbol: "minus") { water.goal -= 250 }
                    Text(WaterStore.amount(water.goal))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(minWidth: 44)
                    RoundIcon(symbol: "plus") { water.goal += 250 }
                }
            }
        }
    }

    // MARK: Formatting

    static func relative(_ seconds: TimeInterval, ago: Bool = true) -> String {
        let minutes = Int(seconds / 60)
        let text: String
        switch minutes {
        case ..<1: return ago ? "just now" : "under a minute"
        case ..<60: text = "\(minutes) min"
        default: text = minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
        }
        return ago ? text + " ago" : text
    }

    private static func dayLetter(_ date: Date) -> String {
        String(date.formatted(.dateTime.weekday(.narrow)))
    }
}

/// The water tab's icon: a drop that fills as you get closer to the goal.
struct WaterTabIcon: View {
    @ObservedObject var water: WaterStore

    var body: some View {
        Image(systemName: water.progress >= 1 ? "drop.fill" : water.progress > 0 ? "drop.halffull" : "drop")
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(water.progress > 0 ? Palette.water : .white.opacity(0.7))
    }
}

/// A reminder's 4-second pop-up.
struct WaterPeekCard: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var water: WaterStore

    var body: some View {
        let gym = model.waterEvent == .gym
        HStack(spacing: 12) {
            Image(systemName: gym ? "dumbbell.fill" : "drop.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Palette.water)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(gym ? "Gym soon: fill your bottle" : "Take a few sips")
                    .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                Text(gym ? "Take a full 1 L for training, with your creatine"
                         : "\(WaterStore.amount(water.todayTotal)) of \(WaterStore.amount(water.todayGoal)) today")
                    .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55))
            }
            Spacer()
            if gym {
                PillButton(title: "Got it", style: .primary(Palette.water)) { model.actions?.close() }
            } else {
                PillButton(title: "Snooze 10 min") { water.snooze(minutes: 10); model.actions?.close() }
                PillButton(title: "Bottle done +1 L") { water.log(1000); model.actions?.close() }
                PillButton(title: "Sipped", style: .primary(Palette.water)) { model.actions?.close() }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
    }
}
