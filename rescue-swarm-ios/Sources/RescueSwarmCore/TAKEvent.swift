import Foundation

/// A TAK protocol v0 streaming frame from a generated sighting.
public struct TAKEvent {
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
        bytes = Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + xml).utf8)
    }
}
