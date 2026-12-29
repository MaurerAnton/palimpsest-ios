// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Monday to Friday bitmask (0b0011111).
public let WORKDAYS: UInt8 = 0b0011111

/// Today's epoch day (days since 1970-01-01) in local calendar.
public func todayEpochDay(date: Date = Date()) -> Int {
    let cal = Calendar.current
    let start = DateComponents(year: 1970, month: 1, day: 1)
    let epochStart = cal.date(from: start) ?? Date(timeIntervalSince1970: 0)
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: epochStart), to: cal.startOfDay(for: date)).day ?? 0
    return days
}

/// Converts epoch day (days since 1970-01-01) to a local Date at noon (for stable calendar formatting).
public func dateFromEpochDay(_ epochDay: Int) -> Date {
    let cal = Calendar.current
    let start = DateComponents(year: 1970, month: 1, day: 1, hour: 12)
    let epochStart = cal.date(from: start) ?? Date(timeIntervalSince1970: 0)
    return cal.date(byAdding: .day, value: epochDay, to: epochStart) ?? Date()
}

/// Converts local Date to epoch day (days since 1970-01-01).
public func epochDayFromDate(_ date: Date) -> Int {
    todayEpochDay(date: date)
}

/// First day from `today` a new rule falls on.
public func firstDay(rule: Repeat, today: Int) -> Int {
    let t = UInt32(max(0, today))
    if rule.unit == .week && rule.weekdays != 0 {
        for d in t..<(t + 7) {
            if (rule.weekdays & (1 << CalendarMath.weekday(d))) != 0 {
                return Int(d)
            }
        }
    }
    return today
}

/// Due before today and still open.
public func isOverdue(due: Int?, done: Bool, today: Int) -> Bool {
    guard let due = due, !done else { return false }
    return due < today
}

/// Forgets what `r` took from old due date `old`, so it follows a new one.
public func reanchorRepeat(_ r: Repeat, old: Int?) -> Repeat {
    guard let old = old else { return r }
    let oldU = UInt32(max(0, old))
    let a = Repeat(unit: r.unit, every: r.every, weekdays: 0, day: 0).anchored(due: oldU)
    return Repeat(
        unit: r.unit,
        every: r.every,
        weekdays: r.weekdays == a.weekdays ? 0 : r.weekdays,
        day: r.day == a.day ? 0 : r.day
    )
}

/// Repeat dialog presets (ported from Tasks.kt).
public enum RepeatPreset: String, CaseIterable, Equatable, Sendable {
    case never, daily, workdays, weekly, monthly, yearly, custom

    public var label: String {
        switch self {
        case .never: return "Never"
        case .daily: return "Every day"
        case .workdays: return "Weekdays"
        case .weekly: return "Every week"
        case .monthly: return "Every month"
        case .yearly: return "Every year"
        case .custom: return "Custom"
        }
    }

    public static func of(_ r: Repeat?) -> RepeatPreset {
        guard let r = r else { return .never }
        if r.every != 1 { return .custom }
        switch r.unit {
        case .day:
            return .daily
        case .week:
            if r.weekdays == WORKDAYS { return .workdays }
            if r.weekdays.nonzeroBitCount <= 1 { return .weekly }
            return .custom
        case .month:
            return .monthly
        case .year:
            return .yearly
        }
    }

    public func makeRule(unit: RepeatUnit, every: Int, weekdays: Int) -> Repeat? {
        switch self {
        case .never: return nil
        case .daily: return Repeat(unit: .day, every: 1, weekdays: 0, day: 0)
        case .workdays: return Repeat(unit: .week, every: 1, weekdays: WORKDAYS, day: 0)
        case .weekly: return Repeat(unit: .week, every: 1, weekdays: 0, day: 0)
        case .monthly: return Repeat(unit: .month, every: 1, weekdays: 0, day: 0)
        case .yearly: return Repeat(unit: .year, every: 1, weekdays: 0, day: 0)
        case .custom:
            let e = UInt32(min(max(every, 1), 999))
            let wd: UInt8 = unit == .week ? UInt8(weekdays & 0x7F) : 0
            return Repeat(unit: unit, every: e, weekdays: wd, day: 0)
        }
    }
}

/// Whether a to-do due on `due` with rule `r` falls on day `d`.
public func repeatOccurs(rule: Repeat, due: Int, d: Int) -> Bool {
    if d < due { return false }
    let dueU = UInt32(max(0, due))
    let dU = UInt32(max(0, d))
    let a = rule.anchored(due: dueU)
    let every = a.every
    switch a.unit {
    case .day:
        return (dU - dueU) % every == 0
    case .week:
        let weeks = CalendarMath.week(dU) &- CalendarMath.week(dueU)
        return weeks % every == 0 && (a.weekdays & (1 << CalendarMath.weekday(dU))) != 0
    case .month, .year:
        let from = CalendarMath.civil(dueU)
        let on = CalendarMath.civil(dU)
        let months = Int64(on.year - from.year) * 12 + Int64(on.month) - Int64(from.month)
        let step: Int64 = a.unit == .year ? 12 * Int64(every) : Int64(every)
        let targetDay = min(max(UInt32(a.day), 1), CalendarMath.daysInMonth(year: on.year, month: on.month))
        return months % step == 0 && on.day == targetDay
    }
}

/// First `n` days from `due` on which the rule falls.
public func upcomingOccurrences(rule: Repeat, due: Int, count: Int) -> [Int] {
    var out: [Int] = []
    var d = due
    while out.count < count && d - due < 40_000 {
        if repeatOccurs(rule: rule, due: due, d: d) {
            out.append(d)
        }
        d += 1
    }
    return out
}

/// First day on or after `start` on which the rule falls.
public func firstOccurrence(rule: Repeat, start: Int) -> Int {
    for d in start..<(start + 7 * 999) {
        if repeatOccurs(rule: rule, due: start, d: d) {
            return d
        }
    }
    return start
}

public func dueLabelText(_ day: Int, today: Int) -> String {
    switch day - today {
    case 0: return "Today"
    case 1: return "Tomorrow"
    case -1: return "Yesterday"
    default:
        let date = dateFromEpochDay(day)
        let todayDate = dateFromEpochDay(today)
        let cal = Calendar.current
        let sameYear = cal.component(.year, from: date) == cal.component(.year, from: todayDate)
        let fmt = DateFormatter()
        fmt.dateFormat = sameYear ? "EEE, d MMM" : "d MMM yyyy"
        return fmt.string(from: date)
    }
}

public func repeatLabelText(_ r: Repeat) -> String {
    let n = Int(r.every)
    let days = r.weekdays
    switch r.unit {
    case .day:
        return n == 1 ? "Every day" : "Every \(n) days"
    case .week:
        if n == 1 && r.weekdays == WORKDAYS { return "Weekdays" }
        let base = n == 1 ? "Every week" : "Every \(n) weeks"
        let names = weekdayShortNames.filterIndexed { i, _ in (days & (1 << i)) != 0 }.joined(separator: ", ")
        if days.nonzeroBitCount > 1 && !names.isEmpty {
            return "\(base): \(names)"
        }
        return base
    case .month:
        return n == 1 ? "Every month" : "Every \(n) months"
    case .year:
        return n == 1 ? "Every year" : "Every \(n) years"
    }
}

private let weekdayShortNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

extension Array {
    fileprivate func filterIndexed(_ predicate: (Int, Element) -> Bool) -> [Element] {
        var out: [Element] = []
        for (i, e) in enumerated() where predicate(i, e) {
            out.append(e)
        }
        return out
    }
}

/// Board columns for to-dos (Tasks / TaskViews).
public enum TaskColumn: String, CaseIterable, Equatable, Sendable {
    case todo = "To do"
    case doing = "Doing"
    case done = "Done"

    public static func of(_ e: EntrySummary) -> TaskColumn {
        if e.done { return .done }
        if e.doing { return .doing }
        return .todo
    }
}

public struct NextDue: Equatable, Sendable {
    public let title: String
    public let day: Int

    public init(title: String, day: Int) {
        self.title = title
        self.day = day
    }
}

/// Calendar month cell helper for diary calendar and repeat dialog grids.
public struct MonthCalendarHelper {
    public struct DayCell: Equatable, Sendable {
        public let dayOfMonth: Int?
        public let epochDay: Int?
        public let isToday: Bool
    }

    public static func monthWeeks(year: Int, month: UInt32, todayEpochDay: Int) -> [DayCell] {
        let firstDayEpoch = Int(CalendarMath.days(year: year, month: month, day: 1))
        let firstWeekday = Int(CalendarMath.weekday(UInt32(firstDayEpoch))) // 0 = Monday
        let totalDays = Int(CalendarMath.daysInMonth(year: year, month: month))
        let cells = firstWeekday + totalDays
        let weeks = (cells + 6) / 7
        var out: [DayCell] = []
        out.reserveCapacity(weeks * 7)
        for idx in 0..<(weeks * 7) {
            let n = idx - firstWeekday + 1
            if n >= 1 && n <= totalDays {
                let epoch = firstDayEpoch + (n - 1)
                out.append(DayCell(dayOfMonth: n, epochDay: epoch, isToday: epoch == todayEpochDay))
            } else {
                out.append(DayCell(dayOfMonth: nil, epochDay: nil, isToday: false))
            }
        }
        return out
    }

    public static func addMonths(year: Int, month: UInt32, delta: Int) -> (year: Int, month: UInt32) {
        let total = year * 12 + Int(month) - 1 + delta
        let newYear = total >= 0 ? total / 12 : (total - 11) / 12
        let newMonth = ((total % 12) + 12) % 12 + 1
        return (newYear, UInt32(newMonth))
    }
}

/// Diary calendar grouping ("on this day" and selected-day entries).
public enum DiaryCalendarHelper {
    public static func entryEpochDay(_ e: EntrySummary) -> Int {
        if let d = e.diaryDate {
            return Int(d)
        }
        return todayEpochDay(date: Date(timeIntervalSince1970: Double(e.createdMs) / 1000.0))
    }

    public static func entriesByDay(_ items: [EntrySummary]) -> [Int: [EntrySummary]] {
        var map: [Int: [EntrySummary]] = [:]
        for item in items {
            let day = entryEpochDay(item)
            map[day, default: []].append(item)
        }
        return map
    }

    public static func chosenEntries(items: [EntrySummary], day: Int) -> [EntrySummary] {
        entriesByDay(items)[day]?.sorted { $0.createdMs > $1.createdMs } ?? []
    }

    public static func onThisDay(items: [EntrySummary], day: Int) -> [(year: Int, entry: EntrySummary)] {
        let target = CalendarMath.civil(UInt32(max(0, day)))
        var matches: [(year: Int, entry: EntrySummary)] = []
        for item in items {
            let d = entryEpochDay(item)
            let c = CalendarMath.civil(UInt32(max(0, d)))
            if c.year < target.year && c.month == target.month && c.day == target.day {
                matches.append((c.year, item))
            }
        }
        return matches.sorted { a, b in
            if a.year != b.year { return a.year > b.year }
            return a.entry.createdMs > b.entry.createdMs
        }
    }
}
