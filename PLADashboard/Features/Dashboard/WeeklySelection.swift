struct WeeklySelection: Equatable {
    var week: String?
    var category = ["Total", "Total"]
    var countryCode: String?

    static func trendSegments(for weeks: [String]) -> [Int] {
        var segment = 0
        return weeks.indices.map { i in
            if i > 0, WeekCalendar.previousPLAWeekKey(for: weeks[i]) != weeks[i - 1] { segment += 1 }
            return segment
        }
    }

    mutating func select(_ key: CategoryWeeklyBubbleData.Key) {
        switch key {
        case let .country(code):
            countryCode = countryCode == code ? nil : code
        case let .category(parent, child):
            if category == [parent, child] {
                category = [child == "Total" ? "Total" : parent, "Total"]
            } else {
                category = [parent, child]
            }
        }
    }

    mutating func reconcile(with index: WeeklyCountryIndex) {
        let global = index.snapshot(for: nil)
        if let week, !global.rowsByWeek.keys.sorted().suffix(4).contains(week) {
            self.week = nil
        }
        if let countryCode, !index.countryCodes.contains(countryCode) {
            self.countryCode = nil
        }
        // A path may only occur in a different market or week of this batch.
        guard category != ["Total", "Total"] else { return }
        let path = category
        let markets = [global] + index.countryCodes.map { index.snapshot(for: $0) }
        guard !markets.contains(where: { $0.seriesByCategory[path] != nil }) else { return }
        let parentExists = markets.contains { snapshot in
            snapshot.seriesByCategory.keys.contains { $0.first == path.first }
        }
        category = [parentExists ? path[0] : "Total", "Total"]
    }
}

extension WeeklyCountryIndex {
    /// Keeps the same week slots when the selected market has gaps.
    func trend(for selection: WeeklySelection) -> [CategoryWeek] {
        let values = snapshot(for: selection.countryCode).seriesByCategory[selection.category, default: []]
        let rows = Dictionary(values.map { ($0.week, $0) }, uniquingKeysWith: { first, _ in first })
        return snapshot(for: nil).rowsByWeek.keys.sorted().map { week in
            rows[week] ?? CategoryWeek(
                week: week, parent: selection.category[0], child: selection.category[1], spend: nil,
                dailySpend: nil, roi: nil, sales: nil, orders: nil, contribution: nil)
        }
    }
}
