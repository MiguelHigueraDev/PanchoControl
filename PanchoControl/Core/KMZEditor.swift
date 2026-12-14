import CoreLocation
import Foundation

// MARK: - Lossless Editable KMZ/KML/WPML Waypoint

struct KMZEditableWaypoint: Identifiable, Equatable, Sendable {
    let id: UUID
    /// Original untouched `<Placemark>...</Placemark>` XML snippet (nil only if synthesized from scratch).
    let originalRawXML: String
    let originalIndex: Int

    var name: String
    var latitude: Double
    var longitude: Double
    var altitudeMeters: Double
    var speedMs: Double?
    var gimbalPitchDegrees: Double?

    // Per-field dirty flags: untouched fields are NEVER rewritten in the XML.
    var dirtyName: Bool = false
    var dirtyCoordinates: Bool = false
    var dirtyAltitude: Bool = false
    var dirtySpeed: Bool = false
    var dirtyGimbalPitch: Bool = false
    var isNewlyInserted: Bool = false

    var isModified: Bool {
        dirtyName || dirtyCoordinates || dirtyAltitude || dirtySpeed || dirtyGimbalPitch || isNewlyInserted
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

enum KMZEditorError: LocalizedError {
    case unreadableText
    case noEditablePlacemarks

    var errorDescription: String? {
        switch self {
        case .unreadableText:
            return "No se pudo leer el contenido XML del archivo KMZ/KML."
        case .noEditablePlacemarks:
            return "No se encontraron waypoints (<Placemark> con <Point>) editables en el archivo."
        }
    }
}

// MARK: - Lossless KMZ/KML Document

/// Loads a `.kmz`, `.kml`, or `.wpml` file and edits ONLY the fields modified by the user,
/// preserving every untouched `<Placemark>`, WPML action group, gimbal/turn parameter,
/// `<ExtendedData>`, `<Style>`, comment, and auxiliary ZIP file byte-for-byte.
struct KMZEditableDocument: Sendable {
    let fileName: String
    let isKMZArchive: Bool
    /// All original ZIP entries (preserved intact except for the edited XML entry).
    let originalEntries: [ZipReader.Entry]
    /// Path inside the ZIP of the primary editable XML (e.g. `wpmz/waylines.wpml` or `doc.kml`).
    let primaryXMLPath: String
    /// Original XML text before edits.
    let originalXMLText: String
    /// Ordered slices around the editable `<Placemark>` blocks:
    /// `slices.count == originalWaypointCount + 1`.
    private let xmlInterstitialSlices: [String]
    private let originalWaypointIDs: [UUID]

    var waypoints: [KMZEditableWaypoint]

    var modifiedCount: Int {
        let fieldMods = waypoints.filter(\.isModified).count
        let orderChanged = waypoints.map(\.id) != originalWaypointIDs
        return orderChanged ? max(1, fieldMods) : fieldMods
    }

    var hasAnyChanges: Bool {
        waypoints.contains(where: \.isModified) || waypoints.map(\.id) != originalWaypointIDs
    }

    // MARK: - Loading

    static func load(from url: URL) throws -> KMZEditableDocument {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        return try load(data: data, fileName: url.lastPathComponent)
    }

    static func load(data: Data, fileName: String) throws -> KMZEditableDocument {
        let isZip = data.count >= 4 && data[0] == 0x50 && data[1] == 0x4B
        let entries: [ZipReader.Entry]
        let xmlEntryPath: String
        let xmlData: Data

        if isZip {
            entries = try ZipReader.extractAll(from: data)
            let xmlCandidates = entries
                .filter { $0.path.lowercased().hasSuffix(".wpml") || $0.path.lowercased().hasSuffix(".kml") }
                .sorted { priority(for: $0.path) < priority(for: $1.path) }
            guard let primary = xmlCandidates.first else {
                throw KMZEditorError.noEditablePlacemarks
            }
            xmlEntryPath = primary.path
            xmlData = primary.data
        } else {
            entries = [ZipReader.Entry(path: fileName, data: data)]
            xmlEntryPath = fileName
            xmlData = data
        }

        guard let xmlText = String(data: xmlData, encoding: .utf8) else {
            throw KMZEditorError.unreadableText
        }

        let (slices, parsedWPs) = extractEditablePlacemarks(from: xmlText)
        if parsedWPs.isEmpty {
            // Fallback for LineString-only KML/KMZ files (e.g. Google My Maps / Google Earth paths):
            // parse waypoints with MissionParser and synthesize an editable KML document.
            let baseName = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
            let fallbackPlan: MissionPlan?
            if isZip {
                fallbackPlan = try? MissionParser.parseKMZ(data: data, name: baseName)
            } else {
                fallbackPlan = try? MissionParser.parseKML(data: data, name: baseName, format: "KML")
            }
            if let plan = fallbackPlan, !plan.waypoints.isEmpty {
                let syntheticRoute = SavedRoute(
                    id: UUID(),
                    name: plan.name,
                    createdAt: Date(),
                    sourceFormat: plan.sourceFormat,
                    waypoints: plan.waypoints
                )
                let syntheticKML = KMLExporter.generateKML(for: syntheticRoute)
                let (fallbackSlices, fallbackWPs) = extractEditablePlacemarks(from: syntheticKML)
                if !fallbackWPs.isEmpty {
                    let kmlName = baseName.isEmpty ? "ruta.kml" : "\(baseName).kml"
                    return KMZEditableDocument(
                        fileName: kmlName,
                        isKMZArchive: false,
                        originalEntries: [ZipReader.Entry(path: kmlName, data: Data(syntheticKML.utf8))],
                        primaryXMLPath: kmlName,
                        originalXMLText: syntheticKML,
                        xmlInterstitialSlices: fallbackSlices,
                        originalWaypointIDs: fallbackWPs.map(\.id),
                        waypoints: fallbackWPs
                    )
                }
            }
            throw KMZEditorError.noEditablePlacemarks
        }

        return KMZEditableDocument(
            fileName: fileName,
            isKMZArchive: isZip,
            originalEntries: entries,
            primaryXMLPath: xmlEntryPath,
            originalXMLText: xmlText,
            xmlInterstitialSlices: slices,
            originalWaypointIDs: parsedWPs.map(\.id),
            waypoints: parsedWPs
        )
    }

    // MARK: - Mutations (Track Dirty Flags Per-Field)

    mutating func updateCoordinates(id: UUID, latitude: Double, longitude: Double) {
        guard let i = waypoints.firstIndex(where: { $0.id == id }) else { return }
        waypoints[i].latitude = latitude
        waypoints[i].longitude = longitude
        waypoints[i].dirtyCoordinates = true
    }

    mutating func updateAltitude(id: UUID, meters: Double) {
        guard let i = waypoints.firstIndex(where: { $0.id == id }) else { return }
        waypoints[i].altitudeMeters = meters
        waypoints[i].dirtyAltitude = true
    }

    mutating func updateSpeed(id: UUID, speedMs: Double) {
        guard let i = waypoints.firstIndex(where: { $0.id == id }) else { return }
        waypoints[i].speedMs = speedMs
        waypoints[i].dirtySpeed = true
    }

    mutating func updateGimbalPitch(id: UUID, degrees: Double) {
        guard let i = waypoints.firstIndex(where: { $0.id == id }) else { return }
        waypoints[i].gimbalPitchDegrees = degrees
        waypoints[i].dirtyGimbalPitch = true
    }

    mutating func updateName(id: UUID, name: String) {
        guard let i = waypoints.firstIndex(where: { $0.id == id }) else { return }
        waypoints[i].name = name
        waypoints[i].dirtyName = true
    }

    mutating func applyAltitudeToAll(_ meters: Double) {
        for i in waypoints.indices {
            waypoints[i].altitudeMeters = meters
            waypoints[i].dirtyAltitude = true
        }
    }

    mutating func moveWaypoint(at index: Int, offset: Int) {
        let dest = index + offset
        guard waypoints.indices.contains(index), waypoints.indices.contains(dest) else { return }
        let item = waypoints.remove(at: index)
        waypoints.insert(item, at: dest)
    }

    mutating func deleteWaypoint(at index: Int) {
        guard waypoints.indices.contains(index), waypoints.count > 1 else { return }
        waypoints.remove(at: index)
    }

    /// Inserts a new waypoint by cloning the XML template of a neighboring waypoint so
    /// all WPML/KML metadata, styles, and namespace prefixes remain 100% consistent.
    mutating func insertWaypoint(at coordinate: CLLocationCoordinate2D, afterIndex: Int? = nil) -> UUID {
        let templateIdx = min(max(0, afterIndex ?? (waypoints.count - 1)), waypoints.count - 1)
        let template = waypoints[templateIdx]
        let newID = UUID()
        let insertAt = afterIndex.map { min($0 + 1, waypoints.count) } ?? waypoints.count
        let wp = KMZEditableWaypoint(
            id: newID,
            originalRawXML: template.originalRawXML,
            originalIndex: insertAt,
            name: "WP \(waypoints.count + 1)",
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            altitudeMeters: template.altitudeMeters,
            speedMs: template.speedMs,
            gimbalPitchDegrees: template.gimbalPitchDegrees,
            dirtyName: true,
            dirtyCoordinates: true,
            dirtyAltitude: false,
            dirtySpeed: false,
            dirtyGimbalPitch: false,
            isNewlyInserted: true
        )
        waypoints.insert(wp, at: insertAt)
        return newID
    }

    // MARK: - Lossless Serialization

    /// Reconstructs the XML string, touching ONLY modified fields/waypoints.
    /// If nothing was modified, returns `originalXMLText` byte-for-byte.
    func serializePrimaryXML() -> String {
        if !hasAnyChanges {
            return originalXMLText
        }

        let orderOrCountChanged = (waypoints.map(\.id) != originalWaypointIDs)

        // Fast exact-structure path when waypoint count & order are unchanged:
        // preserve every single interstitial whitespace/comment slice verbatim.
        if !orderOrCountChanged, xmlInterstitialSlices.count == waypoints.count + 1 {
            var out = ""
            out.reserveCapacity(originalXMLText.count + 512)
            for i in waypoints.indices {
                out.append(xmlInterstitialSlices[i])
                let wp = waypoints[i]
                if wp.isModified {
                    out.append(Self.patchPlacemarkXML(wp, newIndex: nil))
                } else {
                    out.append(wp.originalRawXML)
                }
            }
            out.append(xmlInterstitialSlices.last ?? "")
            return out
        }

        // General path when waypoints were added, deleted, or reordered:
        // preserve header (first slice) and trailer (last slice), and use the original separator between placemarks.
        let header = xmlInterstitialSlices.first ?? ""
        let trailer = xmlInterstitialSlices.last ?? ""
        let separator = (xmlInterstitialSlices.count >= 3) ? xmlInterstitialSlices[1] : "\n      "

        var out = header
        for (i, wp) in waypoints.enumerated() {
            if i > 0 { out.append(separator) }
            let needsIndexUpdate = (wp.originalIndex != i) || wp.isNewlyInserted
            if wp.isModified || needsIndexUpdate {
                out.append(Self.patchPlacemarkXML(wp, newIndex: needsIndexUpdate ? i : nil))
            } else {
                out.append(wp.originalRawXML)
            }
        }
        out.append(trailer)
        return out
    }

    /// Exports the full `.kmz` (ZIP with all original auxiliary files intact) or `.kml` `Data`.
    /// When a DJI WPML archive contains both `waylines.wpml` and `template.kml`, both XMLs are
    /// surgically patched with the same user modifications while keeping all other files byte-for-byte intact.
    func exportData() -> Data {
        let patchedXML = Data(serializePrimaryXML().utf8)
        if !isKMZArchive {
            return patchedXML
        }
        let updatedEntries = originalEntries.map { entry -> ZipReader.Entry in
            if entry.path == primaryXMLPath {
                return ZipReader.Entry(path: entry.path, data: patchedXML)
            }
            // If archive also has a companion `template.kml` (when primary was `waylines.wpml`), sync modified fields losslessly.
            if hasAnyChanges,
               primaryXMLPath.lowercased().hasSuffix("waylines.wpml"),
               entry.path.lowercased().hasSuffix("template.kml"),
               let synced = syncCompanionXML(entry.data) {
                return ZipReader.Entry(path: entry.path, data: synced)
            }
            return entry
        }
        return ZipWriter.createArchive(entries: updatedEntries)
    }

    private func syncCompanionXML(_ companionData: Data) -> Data? {
        guard var companionDoc = try? KMZEditableDocument.load(data: companionData, fileName: "template.kml"),
              companionDoc.waypoints.count == waypoints.count else {
            return nil
        }
        for i in waypoints.indices {
            let src = waypoints[i]
            let dstID = companionDoc.waypoints[i].id
            if src.dirtyName { companionDoc.updateName(id: dstID, name: src.name) }
            if src.dirtyCoordinates { companionDoc.updateCoordinates(id: dstID, latitude: src.latitude, longitude: src.longitude) }
            if src.dirtyAltitude { companionDoc.updateAltitude(id: dstID, meters: src.altitudeMeters) }
            if src.dirtySpeed, let spd = src.speedMs { companionDoc.updateSpeed(id: dstID, speedMs: spd) }
            if src.dirtyGimbalPitch, let pitch = src.gimbalPitchDegrees { companionDoc.updateGimbalPitch(id: dstID, degrees: pitch) }
        }
        return Data(companionDoc.serializePrimaryXML().utf8)
    }

    /// Writes the edited `.kmz`/`.kml` to a temporary file URL ready for Share Sheet export.
    func writeExportTempFile() throws -> URL {
        let data = exportData()
        let ext = isKMZArchive ? "kmz" : (URL(fileURLWithPath: fileName).pathExtension.isEmpty ? "kml" : URL(fileURLWithPath: fileName).pathExtension)
        let base = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        let outName = "\(base)_editado.\(ext)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(outName)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Converts the current edited document into a `MissionPlan` ready to fly in PanchoControl.
    func toMissionPlan() throws -> MissionPlan {
        let data = exportData()
        let baseName = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        if isKMZArchive {
            return try MissionParser.parseKMZ(data: data, name: baseName)
        } else {
            return try MissionParser.parseKML(data: data, name: baseName, format: "KML")
        }
    }

    // MARK: - Surgical XML Parsing & Patching Helpers

    private static func priority(for path: String) -> Int {
        let lower = path.lowercased()
        if lower.hasSuffix("waylines.wpml") { return 0 }
        if lower.hasSuffix("template.kml") { return 1 }
        if lower.hasSuffix(".wpml") { return 2 }
        if lower.hasSuffix(".kml") { return 3 }
        return 4
    }

    private static func extractEditablePlacemarks(from xml: String) -> ([String], [KMZEditableWaypoint]) {
        guard let regex = try? NSRegularExpression(pattern: #"<Placemark\b[^>]*>[\s\S]*?</Placemark>"#, options: []) else {
            return ([xml], [])
        }
        let ns = xml as NSString
        let matches = regex.matches(in: xml, range: NSRange(location: 0, length: ns.length))

        var slices = [String]()
        var wps = [KMZEditableWaypoint]()
        var cursor = 0

        for match in matches {
            let raw = ns.substring(with: match.range)
            // Only treat `<Placemark>` containing `<Point>` as an editable waypoint;
            // keep pure `<LineString>` visualization placemarks untouched in interstitial slices.
            guard raw.contains("<Point"),
                  let coordsText = firstCapture(in: raw, pattern: #"<Point\b[^>]*>[\s\S]*?<coordinates\b[^>]*>([\s\S]*?)</coordinates>"#),
                  let parsedCoord = parseFirstCoordinate(coordsText) else {
                continue
            }

            let before = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            slices.append(before)
            cursor = match.range.location + match.range.length

            let name = firstCapture(in: raw, pattern: #"<name\b[^>]*>([\s\S]*?)</name>"#)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "WP \(wps.count + 1)"

            let wpmlHeight = firstDouble(in: raw, pattern: #"<wpml:executeHeight\b[^>]*>([^<]+)</wpml:executeHeight>"#)
                ?? firstDouble(in: raw, pattern: #"<wpml:height\b[^>]*>([^<]+)</wpml:height>"#)
                ?? firstDouble(in: raw, pattern: #"<wpml:ellipsoidHeight\b[^>]*>([^<]+)</wpml:ellipsoidHeight>"#)
                ?? firstDouble(in: raw, pattern: #"<executeHeight\b[^>]*>([^<]+)</executeHeight>"#)
                ?? firstDouble(in: raw, pattern: #"<height\b[^>]*>([^<]+)</height>"#)

            let alt = wpmlHeight ?? parsedCoord.alt ?? 15.0
            let speed = firstDouble(in: raw, pattern: #"<wpml:waypointSpeed\b[^>]*>([^<]+)</wpml:waypointSpeed>"#)
                ?? firstDouble(in: raw, pattern: #"<waypointSpeed\b[^>]*>([^<]+)</waypointSpeed>"#)
            let gimbal = firstDouble(in: raw, pattern: #"<wpml:gimbalPitchRotateAngle\b[^>]*>([^<]+)</wpml:gimbalPitchRotateAngle>"#)
                ?? firstDouble(in: raw, pattern: #"<wpml:gimbalPitchAngle\b[^>]*>([^<]+)</wpml:gimbalPitchAngle>"#)

            wps.append(KMZEditableWaypoint(
                id: UUID(),
                originalRawXML: raw,
                originalIndex: wps.count,
                name: name.isEmpty ? "WP \(wps.count + 1)" : name,
                latitude: parsedCoord.lat,
                longitude: parsedCoord.lon,
                altitudeMeters: alt,
                speedMs: speed,
                gimbalPitchDegrees: gimbal
            ))
        }

        let tail = ns.substring(from: cursor)
        slices.append(tail)
        return (slices, wps)
    }

    private static func patchPlacemarkXML(_ wp: KMZEditableWaypoint, newIndex: Int?) -> String {
        var xml = wp.originalRawXML

        if wp.dirtyName {
            let escaped = escapeXML(wp.name)
            if let replaced = replaceFirstTagValue(in: xml, tagPattern: #"(<name\b[^>]*>)([\s\S]*?)(</name>)"#, newValue: escaped) {
                xml = replaced
            } else if let openEnd = xml.range(of: ">") {
                xml.insert(contentsOf: "\n        <name>\(escaped)</name>", at: openEnd.upperBound)
            }
        }

        if wp.dirtyCoordinates || wp.dirtyAltitude {
            // Update `<coordinates>` inside `<Point>`
            if let pointCoordMatch = firstRangeAndInner(in: xml, pattern: #"(<Point\b[^>]*>[\s\S]*?<coordinates\b[^>]*>)([\s\S]*?)(</coordinates>)"#) {
                let oldInner = pointCoordMatch.inner.trimmingCharacters(in: .whitespacesAndNewlines)
                let parts = oldInner.split(separator: ",")
                let hadAlt = parts.count >= 3
                let lonStr = String(format: "%.7f", wp.longitude)
                let latStr = String(format: "%.7f", wp.latitude)
                let newCoords: String
                if hadAlt {
                    let altVal = wp.dirtyAltitude ? String(format: "%.2f", wp.altitudeMeters) : String(parts[2]).trimmingCharacters(in: .whitespaces)
                    newCoords = "\(lonStr),\(latStr),\(altVal)"
                } else {
                    newCoords = "\(lonStr),\(latStr)"
                }
                xml = xml.replacingCharacters(in: pointCoordMatch.innerRange, with: newCoords)
            }
        }

        if wp.dirtyAltitude {
            let altStr = String(format: "%.2f", wp.altitudeMeters)
            for tag in ["wpml:executeHeight", "wpml:height", "wpml:ellipsoidHeight", "executeHeight", "height"] {
                if let replaced = replaceFirstTagValue(in: xml, tagPattern: "(<\(tag)\\b[^>]*>)([^<]*)(</\(tag)>)", newValue: altStr) {
                    xml = replaced
                }
            }
        }

        if wp.dirtySpeed, let speed = wp.speedMs {
            let spdStr = String(format: "%.2f", speed)
            if let replaced = replaceFirstTagValue(in: xml, tagPattern: #"(<wpml:waypointSpeed\b[^>]*>)([^<]*)(</wpml:waypointSpeed>)"#, newValue: spdStr) {
                xml = replaced
            } else if let replaced = replaceFirstTagValue(in: xml, tagPattern: #"(<waypointSpeed\b[^>]*>)([^<]*)(</waypointSpeed>)"#, newValue: spdStr) {
                xml = replaced
            } else if xml.contains("wpml:"), let closeRange = xml.range(of: "</Placemark>", options: .backwards) {
                xml.insert(contentsOf: "  <wpml:waypointSpeed>\(spdStr)</wpml:waypointSpeed>\n      ", at: closeRange.lowerBound)
            }
        }

        if wp.dirtyGimbalPitch, let pitch = wp.gimbalPitchDegrees {
            let pitchStr = String(format: "%.1f", pitch)
            if let replaced = replaceFirstTagValue(in: xml, tagPattern: #"(<wpml:gimbalPitchRotateAngle\b[^>]*>)([^<]*)(</wpml:gimbalPitchRotateAngle>)"#, newValue: pitchStr) {
                xml = replaced
            } else if let replaced = replaceFirstTagValue(in: xml, tagPattern: #"(<wpml:gimbalPitchAngle\b[^>]*>)([^<]*)(</wpml:gimbalPitchAngle>)"#, newValue: pitchStr) {
                xml = replaced
            }
        }

        if let idx = newIndex {
            if let replaced = replaceFirstTagValue(in: xml, tagPattern: #"(<wpml:index\b[^>]*>)([^<]*)(</wpml:index>)"#, newValue: "\(idx)") {
                xml = replaced
            }
        }

        return xml
    }

    private static func parseFirstCoordinate(_ text: String) -> (lat: Double, lon: Double, alt: Double?)? {
        let tokens = text.split(whereSeparator: { $0.isWhitespace })
        guard let first = tokens.first else { return nil }
        let comps = first.split(separator: ",")
        guard comps.count >= 2,
              let lon = Double(comps[0]),
              let lat = Double(comps[1]) else {
            return nil
        }
        let alt = comps.count >= 3 ? Double(comps[2]) : nil
        return (lat, lon, alt)
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2,
              match.range(at: 1).location != NSNotFound else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }

    private static func firstDouble(in text: String, pattern: String) -> Double? {
        guard let s = firstCapture(in: text, pattern: pattern) else { return nil }
        return Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func firstRangeAndInner(in text: String, pattern: String) -> (inner: String, innerRange: Range<String.Index>)? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 4,
              let swiftRange = Range(match.range(at: 2), in: text) else {
            return nil
        }
        return (String(text[swiftRange]), swiftRange)
    }

    private static func replaceFirstTagValue(in text: String, tagPattern: String, newValue: String) -> String? {
        guard let match = firstRangeAndInner(in: text, pattern: tagPattern) else { return nil }
        return text.replacingCharacters(in: match.innerRange, with: newValue)
    }

    private static func escapeXML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
