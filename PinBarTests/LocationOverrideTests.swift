import XCTest
@testable import PinBar

final class LocationOverrideTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var original: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "PinBarTests.Location.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        original = SpaceContext.defaults
        SpaceContext.configureForTesting(
            spaceID: "default",
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            defaults: defaults)
    }

    override func tearDown() {
        Preferences.set(false, for: .locationOverride)
        SpaceContext.restoreDefaultsForTesting(original)
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testCoordinateValidationBoundariesAndFiniteValues() throws {
        XCTAssertNoThrow(try SiteLocationOverride(latitude: 90, longitude: -180))
        XCTAssertNoThrow(try SiteLocationOverride(latitude: -90, longitude: 180))
        XCTAssertThrowsError(try SiteLocationOverride(latitude: 90.01, longitude: 0))
        XCTAssertThrowsError(try SiteLocationOverride(latitude: 0, longitude: 180.01))
        XCTAssertThrowsError(try SiteLocationOverride(latitude: .nan, longitude: 0))
        XCTAssertThrowsError(try SiteLocationOverride(latitude: 0, longitude: .infinity))
    }

    func testHostNormalizationAcceptsURLAndRejectsPathsOrCredentials() {
        XCTAssertEqual(LocationOverrideStore.normalizeHost("https://Example.COM/path"), "example.com")
        XCTAssertEqual(LocationOverrideStore.normalizeHost("example.com:443"), "example.com")
        XCTAssertEqual(LocationOverrideStore.normalizeHost("https://user:pass@example.com/path"), "example.com")
        XCTAssertNil(LocationOverrideStore.normalizeHost("../example.com"))
        XCTAssertNil(LocationOverrideStore.normalizeHost(""))
    }

    func testPerSitePersistenceEnableAndRemoval() throws {
        let value = try SiteLocationOverride(latitude: 31.2, longitude: 121.4, enabled: true)
        try LocationOverrideStore.set(value, for: "https://Example.com/path")
        XCTAssertEqual(LocationOverrideStore.override(for: "example.com"), value)
        XCTAssertFalse(LocationOverrideStore.isEnabled(for: "example.com"), "总开关默认关闭")
        Preferences.set(true, for: .locationOverride)
        XCTAssertTrue(LocationOverrideStore.isEnabled(for: "example.com"))
        XCTAssertFalse(LocationOverrideStore.isEnabled(for: "other.example"))

        var disabled = value
        disabled.enabled = false
        try LocationOverrideStore.set(disabled, for: "example.com")
        XCTAssertFalse(LocationOverrideStore.isEnabled(for: "example.com"))
        try LocationOverrideStore.remove(for: "example.com")
        XCTAssertNil(LocationOverrideStore.override(for: "example.com"))
        XCTAssertThrowsError(try LocationOverrideStore.remove(for: "example.com"))
    }

    func testInjectionContainsOnlyValidCoordinateJSON() throws {
        let value = try SiteLocationOverride(latitude: 1.25, longitude: -2.5)
        let script = try XCTUnwrap(TweakJS.customLocationOverride(value))
        XCTAssertTrue(script.contains("\"latitude\":1.25"))
        XCTAssertTrue(script.contains("\"longitude\":-2.5"))
        XCTAssertFalse(script.contains("__pinbarLocationInstalled = false"))
    }

    func testDefaultLocationPersistsPerSpaceAndRejectsInvalidCoordinates() throws {
        let value = try SiteLocationOverride(latitude: 35.6812, longitude: 139.7671)
        try LocationOverrideStore.setDefaultLocation(value)
        XCTAssertEqual(LocationOverrideStore.defaultLocation.latitude, 35.6812, accuracy: 0.0001)
        XCTAssertEqual(LocationOverrideStore.defaultLocation.longitude, 139.7671, accuracy: 0.0001)
        XCTAssertThrowsError(try SiteLocationOverride(latitude: 91, longitude: 0))
        XCTAssertThrowsError(try SiteLocationOverride(latitude: 0, longitude: 181))
        XCTAssertThrowsError(try SiteLocationOverride(latitude: .nan, longitude: 0))
    }
}
