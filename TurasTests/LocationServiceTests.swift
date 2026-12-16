import CoreLocation
import XCTest
@testable import Turas

final class LocationServiceTests: XCTestCase {
    func testOnlyARecentValidFixOpensTheMap() {
        let now = Date(timeIntervalSince1970: 1_791_630_000)
        func fix(age: TimeInterval, accuracy: CLLocationAccuracy = 100) -> CLLocation {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: 53.3441, longitude: -6.2595), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: now.addingTimeInterval(-age))
        }
        XCTAssertTrue(LocationService.isRecent(fix(age: 60), now: now))
        XCTAssertFalse(LocationService.isRecent(fix(age: 3600), now: now), "an hour later the user is elsewhere")
        XCTAssertFalse(LocationService.isRecent(fix(age: 60, accuracy: -1), now: now), "a negative accuracy means no valid fix")
    }
}
