import Foundation

/// 看板默认报告周期。
enum AnalyticsConfiguration: Sendable {
    static let reportingWeekCount = 6
}

enum WeekCalendar {
    private static var sundayCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 1
        return calendar
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = sundayCalendar
        formatter.timeZone = TimeZone(secondsFromGMT: 0)!
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func parseDay(_ value: String) -> Date? {
        dayFormatter.date(from: value)
    }

    static func formatDay(_ date: Date) -> String {
        dayFormatter.string(from: date)
    }

    /// 含该日在内所在周的周日（周起始日）。
    static func weekStartSunday(for date: Date) -> Date {
        let calendar = sundayCalendar
        let weekday = calendar.component(.weekday, from: date)
        let daysFromSunday = weekday - 1
        return calendar.date(byAdding: .day, value: -daysFromSunday, to: date) ?? date
    }

    static func weekStartSunday(forDay day: String) -> String? {
        guard let date = parseDay(day) else { return nil }
        return formatDay(weekStartSunday(for: date))
    }

    /// 趋势图使用的周：保留完整报告周，并在最新数据位于下一周时追加当前不完整周。
    static func trendWeekStarts(reportingWeekStarts: [String], latestDay: String) -> [String] {
        guard let currentWeekStart = weekStartSunday(forDay: latestDay) else {
            return reportingWeekStarts
        }
        return reportingWeekStarts.contains(currentWeekStart)
            ? reportingWeekStarts
            : reportingWeekStarts + [currentWeekStart]
    }

    /// 从周日到数据截止日（含首尾）的覆盖天数，限制在 1...7。
    static func coveredDayCount(weekStart: String, through latestDay: String) -> Int {
        guard let start = parseDay(weekStart), let end = parseDay(latestDay) else { return 7 }
        let days = sundayCalendar.dateComponents([.day], from: start, to: end).day ?? 6
        return min(7, max(1, days + 1))
    }

    /// 不晚于 `date` 的最近一个周六（该自然周已完整：周日–周六）。
    ///
    /// 看板报告周必须以完整周为锚点：若最新数据日落在周中（如周三），
    /// 直接以该日所在周为「最近一周」会纳入不完整周并挤掉更早的完整周，
    /// 导致消费等 6 周汇总系统性偏低。
    static func lastCompleteWeekEnd(onOrBefore date: Date) -> Date {
        let calendar = sundayCalendar
        let weekday = calendar.component(.weekday, from: date) // 1=Sun … 7=Sat
        let daysBack = weekday % 7
        return calendar.date(byAdding: .day, value: -daysBack, to: date) ?? date
    }

    /// 以不晚于 `endDate` 的最近一个**完整周**为最近一周，返回由旧到新的 `reportingWeekCount` 个 `week_start`。
    static func reportingWeekStarts(endingAt endDate: Date, count: Int = AnalyticsConfiguration.reportingWeekCount) -> [String] {
        let completeWeekEnd = lastCompleteWeekEnd(onOrBefore: endDate)
        let latestWeekStart = weekStartSunday(for: completeWeekEnd)
        let calendar = sundayCalendar
        return (0..<count).reversed().compactMap { offset in
            guard let week = calendar.date(byAdding: .day, value: -7 * offset, to: latestWeekStart) else {
                return nil
            }
            return formatDay(week)
        }
    }

    /// Returns the adjacent prior PLA week for a validated report key.
    static func previousPLAWeekKey(for week: String) -> String? {
        guard week.count == 6, let year = Int(week.prefix(4)),
              let number = Int(week.suffix(2)), (1...53).contains(number) else { return nil }
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = sundayCalendar.timeZone
        let components = DateComponents(weekday: 7, weekOfYear: number, yearForWeekOfYear: year)
        guard let saturday = iso.date(from: components),
              let label = plaWeekLabel(forWeekStartDay: formatDay(weekStartSunday(for: saturday))),
              label.replacingOccurrences(of: "-W", with: "") == week,
              let previousSaturday = iso.date(byAdding: .day, value: -7, to: saturday) else { return nil }
        return plaWeekLabel(forWeekStartDay: formatDay(weekStartSunday(for: previousSaturday)))?
            .replacingOccurrences(of: "-W", with: "")
    }

    /// PLA 周标签：周日–周六自然周，按该周**周六**的 ISO 周年/周次格式化为 `yyyy-Www`（如 `2026-W22`）。
    ///
    /// 与业务汇总表 `week_mapping` 一致：`2026-05-24`（周日）起的周对应 `2026-W22`。
    static func plaWeekLabel(forWeekStartDay weekStart: String) -> String? {
        guard let start = parseDay(weekStart),
              let saturday = sundayCalendar.date(byAdding: .day, value: 6, to: start) else {
            return nil
        }
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = TimeZone(secondsFromGMT: 0)!
        let year = iso.component(.yearForWeekOfYear, from: saturday)
        let week = iso.component(.weekOfYear, from: saturday)
        return String(format: "%d-W%02d", year, week)
    }

    /// 报告周期文案，例如 `当前报告周期：2026-W22 至 2026-W27`。
    static func reportingPeriodLabel(weekStarts: [String]) -> String? {
        guard let first = weekStarts.first.flatMap(plaWeekLabel(forWeekStartDay:)),
              let last = weekStarts.last.flatMap(plaWeekLabel(forWeekStartDay:)) else {
            return nil
        }
        let range = first == last ? first : "\(first) 至 \(last)"
        return "当前报告周期：\(range)"
    }

    /// 看板展示口径：6 个完整周，并在存在时追加当周实际截止日。
    static func dashboardDataPeriodLabel(weekStarts: [String], latestDay: String?) -> String? {
        guard let first = weekStarts.first.flatMap(plaWeekLabel(forWeekStartDay:)),
              let lastStart = weekStarts.last,
              let last = plaWeekLabel(forWeekStartDay: lastStart) else {
            return nil
        }
        let range = first == last ? first : "\(first) 至 \(last)"
        guard let latestDay else { return "数据周期：\(range)" }
        let coveredDays = coveredDayCount(weekStart: lastStart, through: latestDay)
        if coveredDays < 7 {
            return "数据周期：\(range) · 当周截至 \(latestDay)（\(coveredDays)/7 天）"
        }
        return "数据周期：\(range) · 均为完整周"
    }

    static func microsToCents(_ micros: Int) -> Int {
        micros / 10_000
    }
}
