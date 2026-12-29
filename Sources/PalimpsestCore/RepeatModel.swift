// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// How often a repeating to-do comes back.
public enum RepeatUnit: String, Codable, CaseIterable, Sendable {
    case day = "day"
    case week = "week"
    case month = "month"
    case year = "year"
}

/// Repeating rule stored in TLV tag 0x17 (format-spec.md §6.3).
public struct Repeat: Codable, Equatable, Hashable, Sendable {
    public var unit: RepeatUnit
    public var every: UInt32
    /// Weeks only: bit 0 = Monday ... bit 6 = Sunday; 0 = due date's weekday.
    public var weekdays: UInt8
    /// Months and years: day of month 1..=31; 0 = due date's day.
    public var day: UInt8

    public static let maxEvery: UInt32 = 999

    public init(unit: RepeatUnit, every: UInt32, weekdays: UInt8 = 0, day: UInt8 = 0) {
        self.unit = unit
        self.every = every
        self.weekdays = weekdays
        self.day = day
    }

    /// Encodes as 5 bytes: unit u8 (1..4) || every u16 LE || weekdays u8 || day u8.
    public func encode() -> [UInt8] {
        let unitCode: UInt8
        switch unit {
        case .day: unitCode = 1
        case .week: unitCode = 2
        case .month: unitCode = 3
        case .year: unitCode = 4
        }
        let clampedEvery = UInt16(min(max(every, 1), Repeat.maxEvery))
        let e = LE.u16(clampedEvery)
        return [unitCode, e[0], e[1], weekdays & 0x7F, min(day, 31)]
    }

    /// Decodes 5 bytes; returns nil for malformed or later-version rules.
    public static func decode(_ b: [UInt8]) -> Repeat? {
        guard b.count == 5 else { return nil }
        let unit: RepeatUnit
        switch b[0] {
        case 1: unit = .day
        case 2: unit = .week
        case 3: unit = .month
        case 4: unit = .year
        default: return nil
        }
        let every = UInt32(LE.readU16(b, 1))
        if every < 1 || every > maxEvery || b[3] > 0x7F || b[4] > 31 {
            return nil
        }
        return Repeat(unit: unit, every: every, weekdays: b[3], day: b[4])
    }

    /// Anchors empty weekday set or day-of-month from `due`.
    public func anchored(due: UInt32) -> Repeat {
        var r = self
        r.every = min(max(r.every, 1), Repeat.maxEvery)
        switch r.unit {
        case .week where r.weekdays == 0:
            r.weekdays = UInt8(1 << CalendarMath.weekday(due))
        case .month, .year where r.day == 0:
            r.day = UInt8(CalendarMath.civil(due).day)
        default:
            break
        }
        return r
    }

    private func occurs(anchor: UInt32, d: UInt32) -> Bool {
        switch unit {
        case .day:
            return (d &- anchor) % every == 0
        case .week:
            let weeks = CalendarMath.week(d) &- CalendarMath.week(anchor)
            return weeks % every == 0 && (weekdays & (1 << CalendarMath.weekday(d))) != 0
        case .month, .year:
            let a = CalendarMath.civil(anchor)
            let c = CalendarMath.civil(d)
            let months = Int64(c.year - a.year) * 12 + Int64(c.month) - Int64(a.month)
            let step: Int64 = (unit == .year) ? 12 * Int64(every) : Int64(every)
            let targetDay = min(max(UInt32(day), 1), CalendarMath.daysInMonth(year: c.year, month: c.month))
            return months % step == 0 && c.day == targetDay
        }
    }

    /// First day after `due` and after `today` on which the to-do comes back.
    public func next(due: UInt32, today: UInt32) -> UInt32 {
        let r = anchored(due: due)
        let after = max(due, today)
        var d: UInt32
        switch r.unit {
        case .day:
            d = due + ((after &- due) / r.every) * r.every
        case .week:
            let span = 7 * r.every
            d = due + ((after &- due) / span) * span
        case .month, .year:
            d = due
        }
        let limit = 400 * 12 * UInt32(max(r.every, 1))
        while true {
            d = d &+ 1
            if d > after && r.occurs(anchor: due, d: d) {
                return d
            }
            if d &- after > limit {
                return after &+ 1
            }
        }
    }

    /// First day from `today` on which a to-do with this rule and no due date falls.
    public func first(today: UInt32) -> UInt32 {
        switch unit {
        case .week where weekdays != 0:
            for d in today..<(today + 7) {
                if (weekdays & (1 << CalendarMath.weekday(d))) != 0 {
                    return d
                }
            }
            return today
        case .month, .year where day != 0:
            let (y, m, dd) = CalendarMath.civil(today)
            let here = min(max(UInt32(day), 1), CalendarMath.daysInMonth(year: y, month: m))
            if dd <= here {
                return CalendarMath.days(year: y, month: m, day: here)
            } else {
                let nextY = (m == 12) ? (y + 1) : y
                let nextM = (m == 12) ? 1 : (m + 1)
                let nextD = min(max(UInt32(day), 1), CalendarMath.daysInMonth(year: nextY, month: nextM))
                return CalendarMath.days(year: nextY, month: nextM, day: nextD)
            }
        default:
            return today
        }
    }
}

/// Civil calendar math on days since 1970-01-01 (H. Hinnant's algorithm).
public enum CalendarMath {
    /// 0 = Monday ... 6 = Sunday (1970-01-01 was Thursday).
    public static func weekday(_ d: UInt32) -> UInt32 {
        (d + 3) % 7
    }

    /// Weeks since the Monday before 1970-01-01.
    public static func week(_ d: UInt32) -> UInt32 {
        (d + 3) / 7
    }

    public static func isLeap(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
    }

    public static func daysInMonth(year: Int, month: UInt32) -> UInt32 {
        switch month {
        case 2: return isLeap(year) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// Converts day number since 1970-01-01 to (year, month, day).
    public static func civil(_ d: UInt32) -> (year: Int, month: UInt32, day: UInt32) {
        let z = Int64(d) + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = UInt32(doy - (153 * mp + 2) / 5 + 1)
        let month = UInt32(mp < 10 ? mp + 3 : mp - 9)
        let year = Int(y + (month <= 2 ? 1 : 0))
        return (year, month, day)
    }

    /// Day number since 1970-01-01 for (year, month, day).
    public static func days(year: Int, month: UInt32, day: UInt32) -> UInt32 {
        let y = Int64(month <= 2 ? year - 1 : year)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (Int64(month) + 9) % 12
        let doy = (153 * mp + 2) / 5 + Int64(day) - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return UInt32(era * 146_097 + doe - 719_468)
    }
}
