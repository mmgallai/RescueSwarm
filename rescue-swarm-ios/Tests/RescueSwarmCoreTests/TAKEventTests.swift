import XCTest
@testable import RescueSwarmCore

final class TAKEventTests: XCTestCase {
    func testStreamingFramesKeepStableUIDAndHaveNoTrailingDelimiter() throws {
        let expiry = "2026-11-25T19:53:39.000Z"
        let xml = "<event version=\"2.0\" uid=\"test-sighting\" stale=\"\(expiry)\"><point lat=\"42\" lon=\"-76\"/></event>"
        let event = try XCTUnwrap(TAKEvent(makeSighting(xml: xml)))
        let frame = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + xml
        XCTAssertEqual(event.bytes, Data(frame.utf8))
        XCTAssertTrue(String(decoding: event.bytes + event.bytes, as: UTF8.self).contains("</event><?xml"))
        XCTAssertEqual(event.expires, Date(timeIntervalSince1970: 1_795_636_419))
    }

    func testSightingsWithoutUsableCoTAreExcluded() {
        XCTAssertNil(TAKEvent(makeSighting(xml: nil)))
        XCTAssertNil(TAKEvent(makeSighting(xml: "<event stale=\"invalid\"></event>")))
        XCTAssertNil(TAKEvent(makeSighting(xml: "<event stale=\"2026-11-25T19:53:39.000Z\"></event>",
                                            issue: "Missing telemetry")))
    }

    private func makeSighting(xml: String?, issue: String? = nil) -> Sighting {
        Sighting(id: "test-sighting", image_id: "fixture.jpg", detection_index: 0,
                 confidence: 0.9, latitude: 42, longitude: -76, cot_xml: xml, issue: issue, captured_at: nil)
    }
}
