import Foundation

// MARK: - Saved Route Model

struct SavedRoute: Sendable, Identifiable, Equatable, Codable {
    let id: UUID
    var name: String
    var createdAt: Date
    var sourceFormat: String
    var waypoints: [MissionWaypoint]
    var relativeSteps: [RelativeStep]?

    var totalDistanceMeters: Double {
        MissionPlan(name: name, sourceFormat: sourceFormat, waypoints: waypoints).totalDistanceMeters
    }

    func toMissionPlan() -> MissionPlan {
        MissionPlan(
            name: name,
            sourceFormat: sourceFormat,
            waypoints: waypoints,
            relativeSteps: relativeSteps ?? []
        )
    }

    init(
        id: UUID,
        name: String,
        createdAt: Date,
        sourceFormat: String,
        waypoints: [MissionWaypoint],
        relativeSteps: [RelativeStep]? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.sourceFormat = sourceFormat
        self.waypoints = waypoints
        self.relativeSteps = relativeSteps
    }
}

// MARK: - Route Recorder (Smart GPS + Altitude Sampling)

struct RouteRecorder: Sendable {
    var minHorizontalStepMeters: Double = 2.5
    var minAltitudeDeltaMeters: Double = 1.5
    private(set) var isRecording = false
    private(set) var waypoints: [MissionWaypoint] = []

    var totalDistanceMeters: Double {
        MissionPlan(name: "", sourceFormat: "", waypoints: waypoints).totalDistanceMeters
    }

    mutating func start(initialTelemetry: DroneTelemetry?) {
        waypoints.removeAll()
        isRecording = true
        if let t = initialTelemetry, t.hasValidGPS {
            appendPoint(from: t, label: "Inicio")
        }
    }

    /// Samples current telemetry and appends a waypoint if the drone moved beyond thresholds.
    @discardableResult
    mutating func sample(_ telemetry: DroneTelemetry, force: Bool = false) -> Bool {
        guard isRecording, telemetry.hasValidGPS else { return false }

        if let last = waypoints.last {
            if !force {
                let horiz = GeoMath.distanceMeters(
                    fromLat: last.latitude, fromLon: last.longitude,
                    toLat: telemetry.latitude, toLon: telemetry.longitude
                )
                let altDelta = abs(telemetry.relativeAltitude - last.altitudeMeters)
                guard horiz >= minHorizontalStepMeters || altDelta >= minAltitudeDeltaMeters else {
                    return false
                }
            }
        }
        appendPoint(
            from: telemetry,
            label: force ? "Foto \(waypoints.count + 1)" : "WP \(waypoints.count + 1)",
            capturePhoto: force
        )
        return true
    }

    mutating func stop(finalTelemetry: DroneTelemetry?) -> [MissionWaypoint] {
        if isRecording, let t = finalTelemetry, t.hasValidGPS {
            if let last = waypoints.last {
                let dist = GeoMath.distanceMeters(
                    fromLat: last.latitude, fromLon: last.longitude,
                    toLat: t.latitude, toLon: t.longitude
                )
                if dist >= 0.5 || abs(t.relativeAltitude - last.altitudeMeters) >= 0.5 {
                    appendPoint(from: t, label: "Fin", capturePhoto: false)
                }
            } else {
                appendPoint(from: t, label: "Fin", capturePhoto: false)
            }
        }
        isRecording = false
        return waypoints
    }

    mutating func cancel() {
        isRecording = false
        waypoints.removeAll()
    }

    private mutating func appendPoint(from telemetry: DroneTelemetry, label: String, capturePhoto: Bool = false) {
        let speed = max(1.0, min(6.0, telemetry.horizontalSpeedMs > 0.4 ? telemetry.horizontalSpeedMs : 2.0))
        waypoints.append(MissionWaypoint(
            index: waypoints.count,
            latitude: telemetry.latitude,
            longitude: telemetry.longitude,
            altitudeMeters: max(1.5, telemetry.relativeAltitude),
            speedMs: speed,
            hoverSeconds: capturePhoto ? 1.0 : 0.0,
            targetYawDegrees: telemetry.heading360,
            capturePhoto: capturePhoto,
            label: label
        ))
    }
}

// MARK: - KML Exporter

enum KMLExporter {
    static func generateKML(for route: SavedRoute) -> String {
        let escapedName = xmlEscape(route.name)
        var placemarks = ""
        var lineCoords = [String]()

        for wp in route.waypoints {
            let coordStr = String(format: "%.7f,%.7f,%.2f", wp.longitude, wp.latitude, wp.altitudeMeters)
            lineCoords.append(coordStr)
            placemarks += """
                <Placemark>
                  <name>\(xmlEscape(wp.label))</name>
                  <Point>
                    <altitudeMode>relativeToGround</altitudeMode>
                    <coordinates>\(coordStr)</coordinates>
                  </Point>
                </Placemark>

            """
        }

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <kml xmlns="http://www.opengis.net/kml/2.2">
          <Document>
            <name>\(escapedName)</name>
            <Placemark>
              <name>Trayectoria - \(escapedName)</name>
              <LineString>
                <altitudeMode>relativeToGround</altitudeMode>
                <coordinates>\(lineCoords.joined(separator: " "))</coordinates>
              </LineString>
            </Placemark>
        \(placemarks)  </Document>
        </kml>
        """
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - Persistent Route Store (Documents/PanchoRoutes)

final class RouteStore: Sendable {
    private let directoryURL: URL

    init(directoryURL: URL? = nil) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.directoryURL = docs.appendingPathComponent("PanchoRoutes", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
    }

    func loadAll() -> [SavedRoute] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files
            .filter { $0.pathExtension.lowercased() == "json" }
            .compactMap { url -> SavedRoute? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(SavedRoute.self, from: data)
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    func save(_ route: SavedRoute) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(route)
        let fileURL = directoryURL.appendingPathComponent("\(route.id.uuidString).json")
        try data.write(to: fileURL, options: .atomic)
    }

    func delete(id: UUID) throws {
        let fileURL = directoryURL.appendingPathComponent("\(id.uuidString).json")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }

    func exportKML(_ route: SavedRoute) throws -> URL {
        let exportsDir = directoryURL.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exportsDir, withIntermediateDirectories: true)
        let safeName = route.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let filename = (safeName.isEmpty ? "ruta" : safeName) + ".kml"
        let outURL = exportsDir.appendingPathComponent(filename)
        let kml = KMLExporter.generateKML(for: route)
        try Data(kml.utf8).write(to: outURL, options: .atomic)
        return outURL
    }
}
