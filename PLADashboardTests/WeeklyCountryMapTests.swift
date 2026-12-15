import XCTest
@testable import PLADashboard

final class WeeklyCountryMapTests: XCTestCase {
    func testAccountStyleAndMap() throws {
        let suite = UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let a = AppSettings.categoryWeeklyCountryStyleKey(accountID: "A")
        let b = AppSettings.categoryWeeklyCountryStyleKey(accountID: "B")
        let selection = WeeklySelection(week: "W50", category: ["Dance", "Skating"], countryCode: "US")
        let original = selection
        XCTAssertEqual(WeeklyCountryStyle(storedValue: "unknown"), .bubble)
        for style in [WeeklyCountryStyle.map, .bubble] {
            store.set(style.rawValue, forKey: a)
            XCTAssertEqual(WeeklyCountryStyle(storedValue: store.string(forKey: a)), style)
            XCTAssertEqual(WeeklyCountryStyle(storedValue: store.string(forKey: b)), .bubble)
            XCTAssertEqual(selection, original)
        }
    }

    func testRingsAndViewport() throws {
        let data = Data("""
        {"US":[[[0,0],[0.7,0],[0.7,0.7],[0,0.7]],
               [[0.2,0.2],[0.4,0.2],[0.4,0.4],[0.2,0.4]],
               [[0.8,0.8],[1,0.8],[1,1],[0.8,1]]]}
        """.utf8)
        let world = try XCTUnwrap(WeeklyWorldGeometry(data: data))
        XCTAssertNil(world.countryCode(at: CGPoint(x: 0.3, y: 0.3)))
        XCTAssertNil(world.countryCode(at: CGPoint(x: 0.8, y: 0.1)))
        XCTAssertEqual(world.countryCode(at: CGPoint(x: 0.9, y: 0.9)), "US")
        let viewport = WeeklyMapViewport(size: CGSize(width: 400, height: 240), zoom: 2,
                                         offset: CGSize(width: 40, height: -20))
        let point = CGPoint(x: 240, y: 100).applying(viewport.transform.inverted())
        XCTAssertEqual(world.countryCode(at: point), "US")
        XCTAssertNil(WeeklyWorldGeometry(data: Data("{}".utf8)))
        XCTAssertNil(WeeklyWorldGeometry(data: Data(#"{"US":[[[0,0]]]}"#.utf8)))
    }

    func testBundledGeometryAndThresholds() throws {
        let world = try XCTUnwrap(WeeklyWorldGeometry.bundled)
        XCTAssertEqual(world.countryCode(at: CGPoint(x: 80.0 / 360, y: 50.0 / 180)), "US")
        XCTAssertNil(world.paths["ZZ"])
        XCTAssertEqual(WeeklyMapBand(spend: 1, roi: 1, baseline: nil), .neutral)
        XCTAssertEqual(WeeklyMapBand(spend: 0, roi: 1, baseline: 1), .missing)
        XCTAssertEqual(WeeklyMapBand(spend: 1, roi: 1, baseline: 1), .met)
        XCTAssertEqual(WeeklyMapBand(spend: 1, roi: 0.9, baseline: 1), .below)
    }
}
