import Foundation

/// A TAK protocol v0 streaming frame from a generated sighting.
public struct TAKEvent {
    public enum Kind { case marker, chat }
    public let kind: Kind
    public let bytes: Data
    public let expires: Date

    public init?(_ sighting: Sighting) {
        guard sighting.issue == nil, let xml = sighting.cot_xml,
              xml.hasPrefix("<event "), xml.hasSuffix("</event>"),
              let start = xml.range(of: " stale=\""),
              let end = xml[start.upperBound...].firstIndex(of: "\"") else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let expires = formatter.date(from: String(xml[start.upperBound..<end])) else { return nil }
        self.expires = expires
        kind = .marker
        bytes = Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + xml).utf8)
    }

    private init(xml: String, expires: Date) {
        kind = .chat
        self.expires = expires
        bytes = Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + xml).utf8)
    }

    /// GeoChat broadcast, following ATAK GeoChatService's __chat/chatgrp contract.
    /// It expires with the marker; historical imagery is never made current here.
    public static func chat(for sighting: Sighting, senderUID: String, callsign: String,
                            now: Date = Date()) -> TAKEvent? {
        guard let marker = TAKEvent(sighting), marker.expires > now,
              !sighting.id.isEmpty, !senderUID.isEmpty, !callsign.isEmpty,
              let lat = sighting.latitude, let lon = sighting.longitude,
              lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon),
              sighting.confidence.isFinite, (0...1).contains(sighting.confidence) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let time = formatter.string(from: now)
        let room = "All Chat Rooms"
        let messageID = sighting.id + "-alert"
        let coordinates = String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), lat, lon)
        let confidence = String(format: "%.0f%%", locale: Locale(identifier: "en_US_POSIX"), sighting.confidence * 100)
        let capture = sighting.captured_at.map { formatter.string(from: $0) } ?? "unknown"
        let text = "Possible person detected. Estimated GPS: \(coordinates). Detector confidence: \(confidence). Human review required. Image: \(sighting.image_id). Captured: \(capture). Marker: \(sighting.id)."
        let xml = """
        <event version="2.0" uid="\(escape("GeoChat.\(senderUID).\(room).\(messageID)"))" type="b-t-f" time="\(time)" start="\(time)" stale="\(formatter.string(from: marker.expires))" how="h-g-i-g-o"><point lat="0" lon="0" hae="9999999" ce="9999999" le="9999999"/><detail><__chat parent="RootContactGroup" groupOwner="false" messageId="\(escape(messageID))" chatroom="\(room)" id="\(room)" senderCallsign="\(escape(callsign))"><chatgrp uid0="\(escape(senderUID))" uid1="\(room)" id="\(room)"/></__chat><link uid="\(escape(senderUID))" type="a-f-G-U-C" relation="p-p"/><remarks source="\(escape("BAO.F.RescueSwarm." + senderUID))" sourceID="\(escape(senderUID))" to="\(room)" time="\(time)">\(escape(text))</remarks></detail></event>
        """
        return TAKEvent(xml: xml, expires: marker.expires)
    }

    private static func escape(_ value: String) -> String {
        // XML 1.0 excludes most control characters, even inside escaped text.
        let valid = value.unicodeScalars.filter {
            $0.value == 9 || $0.value == 10 || $0.value == 13 ||
            (0x20...0xD7FF).contains($0.value) || (0xE000...0xFFFD).contains($0.value) ||
            (0x10000...0x10FFFF).contains($0.value)
        }
        return String(String.UnicodeScalarView(valid)).replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;")
    }
}

/// One bounded stream queue shared by markers and chat. Retries reuse exact bytes.
public struct TAKOutbox {
    public enum EnqueueResult { case queued, duplicate, rejected }
    private var pending: [TAKEvent] = []
    private var seen: [String: Date] = [:]
    public private(set) var inFlight: TAKEvent?
    public private(set) var expired = 0
    public let capacity: Int
    public var count: Int { pending.count + (inFlight == nil ? 0 : 1) }
    public init(capacity: Int = 256) { self.capacity = max(1, capacity) }

    public mutating func enqueue(_ sighting: Sighting, chatEnabled: Bool, senderUID: String,
                                 callsign: String, now: Date = Date()) -> EnqueueResult {
        seen = seen.filter { $0.value > now }
        guard seen[sighting.id] == nil else { return .duplicate }
        guard let marker = TAKEvent(sighting), marker.expires > now else { return .rejected }
        var events = [marker]
        if chatEnabled {
            guard let chat = TAKEvent.chat(for: sighting, senderUID: senderUID, callsign: callsign, now: now)
            else { return .rejected }
            events.append(chat)
        }
        guard count + events.count <= capacity else { return .rejected }
        pending.append(contentsOf: events)
        seen[sighting.id] = marker.expires
        return .queued
    }

    public mutating func next(now: Date = Date()) -> TAKEvent? {
        guard inFlight == nil else { return nil }
        while !pending.isEmpty {
            let event = pending.removeFirst()
            guard event.expires > now else { expired += 1; continue }
            inFlight = event
            return event
        }
        return nil
    }
    public mutating func acknowledge() { inFlight = nil }
    public mutating func retry() {
        if let event = inFlight { pending.insert(event, at: 0); inFlight = nil }
    }
    public mutating func discard() -> Int {
        let discarded = count
        pending.removeAll()
        inFlight = nil
        return discarded
    }
}
