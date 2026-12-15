import Foundation
import XCTest
@testable import PLADashboard

final class CategoryWeeklyBaselineTests: XCTestCase {
    func testBaselineIsAccountScopedAndCanReturnToAutomatic() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertNil(AppSettings.categoryWeeklyROIBaseline(accountID: "A", userDefaults: defaults))
        AppSettings.setCategoryWeeklyROIBaseline(1.2, accountID: "A", userDefaults: defaults)
        XCTAssertEqual(AppSettings.categoryWeeklyROIBaseline(accountID: "A", userDefaults: defaults), 1.2)
        XCTAssertNil(AppSettings.categoryWeeklyROIBaseline(accountID: "B", userDefaults: defaults))
        AppSettings.setCategoryWeeklyROIBaseline(0, accountID: "A", userDefaults: defaults)
        AppSettings.setCategoryWeeklyROIBaseline(-1, accountID: "A", userDefaults: defaults)
        AppSettings.setCategoryWeeklyROIBaseline(.infinity, accountID: "A", userDefaults: defaults)
        XCTAssertEqual(AppSettings.categoryWeeklyROIBaseline(accountID: "A", userDefaults: defaults), 0)
        AppSettings.setCategoryWeeklyROIBaseline(nil, accountID: "A", userDefaults: defaults)
        XCTAssertNil(AppSettings.categoryWeeklyROIBaseline(accountID: "A", userDefaults: defaults))
    }
}
