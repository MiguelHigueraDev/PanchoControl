import CoreLocation
import Foundation

/// Procedural mission generators for features the DJI Neo 2 does not include natively:
/// - Photogrammetry Mapping Grid (lawnmower pattern with auto-photo capture)
/// - Cinematic Orbit / Ascending Spiral (POI-locked yaw)
/// - Custom Cable-Cam (smooth A -> B interpolation with optional POI lock)
enum MissionGenerators {

    // MARK: - 1. Photogrammetry Mapping Grid (Lawnmower)

    /// Generates a zigzag mapping grid centered at `(centerLat, centerLon)`.
    /// Spacing is computed from altitude and desired side-overlap percentage (assuming ~80° horizontal FOV).
    static func generateMappingGrid(
        name: String = "Grilla Mapeo",
        centerLat: Double,
        centerLon: Double,
        widthMeters: Double,
        heightMeters: Double,
        altitudeMeters: Double,
        overlapPercent: Double = 70.0,
        headingDegrees: Double = 0.0,
        speedMs: Double = 2.5,
        autoPhoto: Bool = true
    ) -> MissionPlan {
        let safeAlt = max(5.0, min(120.0, altitudeMeters))
        let safeW = max(10.0, min(400.0, widthMeters))
        let safeH = max(10.0, min(400.0, heightMeters))
        let overlap = max(0.2, min(0.9, overlapPercent / 100.0))

        // Ground footprint width for ~80 deg horizontal FOV: 2 * alt * tan(40 deg)
        let footprintWidth = 2.0 * safeAlt * tan(40.0 * .pi / 180.0)
        let laneSpacing = max(3.0, footprintWidth * (1.0 - overlap))
        let photoSpacing = max(3.0, laneSpacing)

        let numLanes = max(2, Int(ceil(safeW / laneSpacing)) + 1)
        let actualLaneStep = safeW / Double(max(1, numLanes - 1))
        let numAlong = max(2, Int(ceil(safeH / photoSpacing)) + 1)
        let actualAlongStep = safeH / Double(max(1, numAlong - 1))

        let rad = headingDegrees * .pi / 180.0
        let cosA = cos(rad)
        let sinA = sin(rad)

        var waypoints = [MissionWaypoint]()

        for lane in 0..<numLanes {
            let xLocal = -safeW / 2.0 + Double(lane) * actualLaneStep
            let reverse = (lane % 2 == 1)
            let steps = reverse ? Array((0..<numAlong).reversed()) : Array(0..<numAlong)

            for step in steps {
                let yLocal = -safeH / 2.0 + Double(step) * actualAlongStep
                // Rotate (xLocal = East, yLocal = North) by headingDegrees
                let north = yLocal * cosA - xLocal * sinA
                let east = yLocal * sinA + xLocal * cosA
                let coord = GeoMath.offsetCoordinate(lat: centerLat, lon: centerLon, northMeters: north, eastMeters: east)

                let laneHeading = reverse ? (headingDegrees + 180.0).truncatingRemainder(dividingBy: 360.0) : headingDegrees
                waypoints.append(MissionWaypoint(
                    index: waypoints.count,
                    latitude: coord.lat,
                    longitude: coord.lon,
                    altitudeMeters: safeAlt,
                    speedMs: speedMs,
                    hoverSeconds: autoPhoto ? 0.6 : 0.0,
                    targetYawDegrees: laneHeading < 0 ? laneHeading + 360.0 : laneHeading,
                    capturePhoto: autoPhoto,
                    label: "G\(lane + 1)-\(step + 1)"
                ))
            }
        }

        return MissionPlan(name: name, sourceFormat: "Grilla Mapeo", waypoints: waypoints)
    }

    // MARK: - 2. Cinematic Orbit / Ascending Spiral

    /// Generates a circular orbit or ascending/descending spiral around a Point of Interest (POI),
    /// locking `targetYawDegrees` directly toward the POI on every waypoint.
    static func generateOrbit(
        name: String = "Órbita POI",
        poiLat: Double,
        poiLon: Double,
        radiusMeters: Double,
        startAltitudeMeters: Double,
        endAltitudeMeters: Double,
        turns: Double = 1.0,
        clockwise: Bool = true,
        pointsPerTurn: Int = 12,
        speedMs: Double = 2.0,
        capturePhotos: Bool = false
    ) -> MissionPlan {
        let safeR = max(3.0, min(150.0, radiusMeters))
        let safeStartAlt = max(2.0, min(120.0, startAltitudeMeters))
        let safeEndAlt = max(2.0, min(120.0, endAltitudeMeters))
        let totalPoints = max(6, Int((Double(max(6, pointsPerTurn)) * max(0.25, min(3.0, turns))).rounded()))
        let dir = clockwise ? 1.0 : -1.0

        var waypoints = [MissionWaypoint]()
        for i in 0...totalPoints {
            let t = Double(i) / Double(totalPoints)
            let angleDeg = dir * t * turns * 360.0
            let angleRad = angleDeg * .pi / 180.0
            let north = safeR * cos(angleRad)
            let east = safeR * sin(angleRad)
            let coord = GeoMath.offsetCoordinate(lat: poiLat, lon: poiLon, northMeters: north, eastMeters: east)
            let alt = safeStartAlt + (safeEndAlt - safeStartAlt) * t

            // Point nose directly toward the POI center
            let yawToPOI = GeoMath.bearingDegrees(
                fromLat: coord.lat, fromLon: coord.lon,
                toLat: poiLat, toLon: poiLon
            )
            waypoints.append(MissionWaypoint(
                index: waypoints.count,
                latitude: coord.lat,
                longitude: coord.lon,
                altitudeMeters: alt,
                speedMs: speedMs,
                hoverSeconds: capturePhotos ? 0.5 : 0.0,
                targetYawDegrees: yawToPOI,
                capturePhoto: capturePhotos,
                label: "Orb \(i + 1)"
            ))
        }

        let isSpiral = abs(safeEndAlt - safeStartAlt) >= 1.0
        return MissionPlan(
            name: name,
            sourceFormat: isSpiral ? "Espiral POI" : "Órbita POI",
            waypoints: waypoints
        )
    }

    // MARK: - 3. Custom Cable-Cam (Point A -> Point B)

    /// Generates a smooth interpolated Cable-Cam rail between Point A and Point B,
    /// optionally locking camera heading onto a Point of Interest and returning back to A.
    static func generateCableCam(
        name: String = "Cable-Cam",
        startLat: Double,
        startLon: Double,
        startAlt: Double,
        endLat: Double,
        endLon: Double,
        endAlt: Double,
        poiLat: Double? = nil,
        poiLon: Double? = nil,
        segments: Int = 6,
        roundTrip: Bool = false,
        speedMs: Double = 2.0,
        capturePhotos: Bool = false
    ) -> MissionPlan {
        let count = max(2, min(30, segments))
        var waypoints = [MissionWaypoint]()

        func appendLeg(fromA: (Double, Double, Double), toB: (Double, Double, Double), prefix: String) {
            for i in 0...count {
                let t = Double(i) / Double(count)
                let lat = fromA.0 + (toB.0 - fromA.0) * t
                let lon = fromA.1 + (toB.1 - fromA.1) * t
                let alt = max(2.0, fromA.2 + (toB.2 - fromA.2) * t)
                let yaw: Double?
                if let pLat = poiLat, let pLon = poiLon {
                    yaw = GeoMath.bearingDegrees(fromLat: lat, fromLon: lon, toLat: pLat, toLon: pLon)
                } else {
                    yaw = GeoMath.bearingDegrees(fromLat: fromA.0, fromLon: fromA.1, toLat: toB.0, toLon: toB.1)
                }
                waypoints.append(MissionWaypoint(
                    index: waypoints.count,
                    latitude: lat,
                    longitude: lon,
                    altitudeMeters: alt,
                    speedMs: speedMs,
                    hoverSeconds: capturePhotos ? 0.8 : 0.0,
                    targetYawDegrees: yaw,
                    capturePhoto: capturePhotos,
                    label: "\(prefix)\(i + 1)"
                ))
            }
        }

        appendLeg(fromA: (startLat, startLon, startAlt), toB: (endLat, endLon, endAlt), prefix: "Cam ")
        if roundTrip {
            appendLeg(fromA: (endLat, endLon, endAlt), toB: (startLat, startLon, startAlt), prefix: "Ret ")
        }

        return MissionPlan(name: name, sourceFormat: "Cable-Cam", waypoints: waypoints)
    }
}
