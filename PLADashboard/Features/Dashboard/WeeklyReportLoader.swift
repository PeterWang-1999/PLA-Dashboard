import Foundation

struct WeeklyAdvertising {
    typealias Totals = [[String]: CategoryAdTotals]
    private var all: Totals = [:]
    private var markets: [String: Totals] = [:]
    private var complete = true

    static func readyRuns(for channel: BIDownloadRun, in runs: [BIDownloadRun]) -> [BIDownloadRun] {
        let matches = runs.filter {
            $0.reportKind == .productDetail && $0.submittedAt == channel.submittedAt && $0.origin == channel.origin
        }
        return matches.allSatisfy { $0.status == .completed } ? matches : []
    }

    func totals(for countryCode: String?) -> Totals {
        guard let countryCode else { return all }
        return markets[countryCode] ?? [:]
    }

    mutating func merge(_ report: WeeklyReportArchive<Totals>) {
        func add(_ lhs: CategoryAdTotals, _ rhs: CategoryAdTotals) -> CategoryAdTotals {
            CategoryAdTotals(cost: lhs.cost + rhs.cost, clicks: lhs.clicks + rhs.clicks,
                             conversions: lhs.conversions + rhs.conversions, value: lhs.value + rhs.value)
        }
        all.merge(report.all, uniquingKeysWith: add)
        // A legacy shard would make every country subtotal potentially incomplete.
        if !report.all.isEmpty && report.byCountry.isEmpty {
            complete = false
            markets.removeAll()
        }
        guard complete else { return }
        for (code, rows) in report.byCountry {
            markets[code, default: [:]].merge(rows, uniquingKeysWith: add)
        }
    }
}

actor WeeklyReportLoader {
    func index(from url: URL, countrySummary summaryURL: URL? = nil) async throws -> WeeklyCountryIndex {
        let channel = try await channelReport(from: url, countrySummary: false)
        let summary = if let summaryURL {
            try await channelReport(from: summaryURL, countrySummary: true)
        } else {
            nil as WeeklyReportArchive<[CategoryWeek]>?
        }
        try Task.checkCancellation()
        return try WeeklyCountryIndex(channel: channel, countrySummary: summary?.byCountry ?? [:])
    }

    private func channelReport(from url: URL, countrySummary: Bool) async throws -> WeeklyReportArchive<[CategoryWeek]> {
        if let cached = try CategoryReportArchive.readArchive([CategoryWeek].self, for: url) {
            return cached
        }
        return try await CategoryReportReader(countrySummary: countrySummary).readArchive(url)
    }

    func advertising(from files: [URL], sheet: Int) async throws -> WeeklyAdvertising {
        var result = WeeklyAdvertising()
        for file in files {
            try Task.checkCancellation()
            if let cached = try CategoryReportArchive.readArchive(WeeklyAdvertising.Totals.self, for: file) {
                result.merge(cached)
            } else {
                result.merge(try await CategoryAdReader().readArchive(file, sheet: sheet))
            }
        }
        return result
    }
}
