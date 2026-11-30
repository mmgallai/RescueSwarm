import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif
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

    private let now = Date(timeIntervalSince1970: 1_795_636_400)
    private var current: Sighting {
        makeSighting(xml: "<event stale=\"2026-11-25T19:53:39.000Z\"></event>")
    }

    func testGeoChatRoutingTextEscapingAndStableIdentity() throws {
        let s = Sighting(id: "marker<&\"", image_id: "photo<&\"\u{1}.jpg", detection_index: 0,
                         confidence: 0.82, latitude: 42.123456, longitude: -76.123456,
                         cot_xml: current.cot_xml, issue: nil, captured_at: now)
        let event = try XCTUnwrap(TAKEvent.chat(for: s, senderUID: "sender<&\"", callsign: "SAR & Team", now: now))
        XCTAssertEqual(event.kind, .chat)
        let decoded = XMLCapture()
        let parser = XMLParser(data: event.bytes)
        parser.delegate = decoded
        XCTAssertTrue(parser.parse(), String(describing: parser.parserError))
        XCTAssertEqual(decoded.attributes["event"]?["type"], "b-t-f")
        XCTAssertEqual(decoded.attributes["event"]?["uid"], "GeoChat.sender<&\".All Chat Rooms.marker<&\"-alert")
        XCTAssertEqual(decoded.attributes["__chat"]?["messageId"], s.id + "-alert")
        XCTAssertEqual(decoded.attributes["__chat"]?["senderCallsign"], "SAR & Team")
        XCTAssertEqual(decoded.attributes["chatgrp"]?["uid0"], "sender<&\"")
        XCTAssertEqual(decoded.attributes["chatgrp"]?["uid1"], "All Chat Rooms")
        XCTAssertEqual(decoded.attributes["remarks"]?["to"], "All Chat Rooms")
        XCTAssertEqual(decoded.attributes["link"]?["uid"], "sender<&\"")
        XCTAssertTrue(decoded.text.contains("Possible person detected"))
        XCTAssertTrue(decoded.text.contains("42.123456, -76.123456"))
        XCTAssertTrue(decoded.text.contains("82%"))
        XCTAssertTrue(decoded.text.contains("photo<&\".jpg"))
        XCTAssertTrue(decoded.text.contains("Human review required"))
        XCTAssertEqual(event.bytes, TAKEvent.chat(for: s, senderUID: "sender<&\"", callsign: "SAR & Team", now: now)?.bytes)
        XCTAssertEqual(event.expires, TAKEvent(current)?.expires)
    }

    func testNoChatForExpiredMissingOrInvalidLocation() {
        XCTAssertNil(TAKEvent.chat(for: current, senderUID: "s", callsign: "c", now: now.addingTimeInterval(60)))
        XCTAssertNil(TAKEvent.chat(for: makeSighting(xml: nil), senderUID: "s", callsign: "c", now: now))
        for latitude in [Double.nan, Double.infinity, 91] {
            let s = Sighting(id: "bad", image_id: "x", detection_index: 0, confidence: 0.9,
                             latitude: latitude, longitude: -76, cot_xml: current.cot_xml, issue: nil, captured_at: now)
            XCTAssertNil(TAKEvent.chat(for: s, senderUID: "s", callsign: "c", now: now))
        }
        XCTAssertNil(TAKEvent.chat(for: current, senderUID: "", callsign: "c", now: now))
    }

    func testMarkerThenChatAndReconnectKeepsExactMessage() throws {
        var box = TAKOutbox()
        XCTAssertEqual(box.enqueue(current, chatEnabled: true, senderUID: "s", callsign: "c", now: now), .queued)
        XCTAssertEqual(box.count, 2)
        XCTAssertEqual(box.enqueue(current, chatEnabled: true, senderUID: "s", callsign: "c", now: now), .duplicate)
        XCTAssertEqual(box.next(now: now)?.kind, .marker)
        XCTAssertNil(box.next(now: now)) // Only one write in flight.
        box.acknowledge()
        let first = try XCTUnwrap(box.next(now: now))
        XCTAssertEqual(first.kind, .chat)
        box.retry()
        XCTAssertEqual(box.next(now: now)?.bytes, first.bytes)
        box.acknowledge()
        XCTAssertNil(box.next(now: now))
        XCTAssertEqual(box.count, 0)
        XCTAssertEqual(box.enqueue(current, chatEnabled: true, senderUID: "s", callsign: "c", now: now), .duplicate)
    }

    func testOptOutCapacityExpiryAndDisconnect() {
        var box = TAKOutbox(capacity: 1)
        XCTAssertEqual(box.enqueue(current, chatEnabled: true, senderUID: "s", callsign: "c", now: now), .rejected)
        XCTAssertEqual(box.count, 0) // Never enqueue half a marker/chat pair.
        XCTAssertEqual(box.enqueue(current, chatEnabled: false, senderUID: "s", callsign: "c", now: now), .queued)
        XCTAssertEqual(box.next(now: now)?.kind, .marker)
        XCTAssertEqual(box.discard(), 1)
        XCTAssertEqual(box.count, 0)
        box = TAKOutbox()
        XCTAssertEqual(box.enqueue(current, chatEnabled: true, senderUID: "s", callsign: "c", now: now), .queued)
        XCTAssertNil(box.next(now: now.addingTimeInterval(60)))
        XCTAssertEqual(box.expired, 2)
    }

    private func makeSighting(xml: String?, issue: String? = nil) -> Sighting {
        Sighting(id: "test-sighting", image_id: "fixture.jpg", detection_index: 0,
                 confidence: 0.9, latitude: 42, longitude: -76, cot_xml: xml, issue: issue, captured_at: nil)
    }
}

private final class XMLCapture: NSObject, XMLParserDelegate {
    var attributes: [String: [String: String]] = [:]
    var text = ""
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        attributes[elementName] = attributeDict
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
}
