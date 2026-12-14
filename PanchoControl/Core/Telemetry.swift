import CoreLocation
import Foundation

/// Live telemetry snapshot decoded from the aircraft's FLYCONTROLLER OSD General push (0x03/0x43).
struct DroneTelemetry: Sendable, Equatable {
    var latitude: Double          // degrees
    var longitude: Double         // degrees
    var relativeAltitude: Double  // meters above takeoff
    var vx: Double                // North velocity (m/s)
    var vy: Double                // East velocity (m/s)
    var vz: Double                // Down velocity (m/s)
    var pitch: Double             // degrees
    var roll: Double              // degrees
    var yaw: Double               // heading in degrees (-180..180, 0 = North, +90 = East)
    var flightStateCode: UInt8
    var flightModeName: String
    var gpsSatellites: Int?       // from OSD General byte 36
    var batteryPercent: Int?      // 0..100 from 0x0D/0x02
    var batteryVoltageV: Double?  // Volts from 0x0D/0x02
    var timestamp: Date

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// True if GPS coordinates look like a real fix (non-zero and in valid WGS-84 bounds).
    var hasValidGPS: Bool {
        abs(latitude) > 0.0001 && abs(longitude) > 0.0001
            && abs(latitude) <= 90.0 && abs(longitude) <= 180.0
    }

    var horizontalSpeedMs: Double {
        (vx * vx + vy * vy).squareRoot()
    }

    var horizontalSpeedKmh: Double {
        horizontalSpeedMs * 3.6
    }

    /// Heading normalized to [0, 360) degrees clockwise from North.
    var heading360: Double {
        let h = yaw.truncatingRemainder(dividingBy: 360.0)
        return h < 0 ? h + 360.0 : h
    }

    static let empty = DroneTelemetry(
        latitude: 0,
        longitude: 0,
        relativeAltitude: 0,
        vx: 0,
        vy: 0,
        vz: 0,
        pitch: 0,
        roll: 0,
        yaw: 0,
        flightStateCode: 0,
        flightModeName: "Sin señal",
        gpsSatellites: nil,
        batteryPercent: nil,
        batteryVoltageV: nil,
        timestamp: .distantPast
    )
}

/// Decodes Smart Battery status (`0x0D/0x02`, verified on DJI Neo 2: 44 bytes).
/// - bytes 1..2  : voltage mV (uint16 LE)
/// - byte 20     : remaining percentage (0..100)
struct BatteryStatus: Sendable, Equatable {
    let percent: Int
    let voltageV: Double

    static func decode(_ payload: [UInt8]) -> BatteryStatus? {
        guard payload.count >= 21 else { return nil }
        let mv = UInt16(payload[1]) | (UInt16(payload[2]) << 8)
        let pct = Int(payload[20])
        guard pct >= 0, pct <= 100 else { return nil }
        return BatteryStatus(percent: pct, voltageV: Double(mv) / 1000.0)
    }
}

/// Decodes physical RC-N3 stick positions (`0x06/0x05`, 4x uint16 LE centered at 1024).
struct RCPhysicalSticks: Sendable, Equatable {
    let channels: [Int]

    static func decode(_ payload: [UInt8]) -> RCPhysicalSticks? {
        guard payload.count >= 8 else { return nil }
        var ch = [Int]()
        for i in 0..<4 {
            let v = Int(payload[i * 2]) | (Int(payload[i * 2 + 1]) << 8)
            ch.append(v)
        }
        return RCPhysicalSticks(channels: ch)
    }

    /// True if the pilot deflected any physical stick away from center (1024) by more than `deadband`.
    func isDeflected(deadband: Int = 80) -> Bool {
        channels.contains { abs($0 - 1024) > deadband }
    }
}

/// Decoder for FLYCONTROLLER OSD General (cmdSet 0x03, cmdId 0x43).
///
/// Binary layout (little-endian):
/// - 0..7   : longitude (IEEE 754 float64, radians)
/// - 8..15  : latitude  (IEEE 754 float64, radians)
/// - 16..17 : relative_height (int16, 0.1 m)
/// - 18..19 : vgx (int16, 0.1 m/s)
/// - 20..21 : vgy (int16, 0.1 m/s)
/// - 22..23 : vgz (int16, 0.1 m/s)
/// - 24..25 : pitch (int16, 0.1 deg)
/// - 26..27 : roll  (int16, 0.1 deg)
/// - 28..29 : yaw   (int16, 0.1 deg)
/// - 30     : flyc_state (low 7 bits)
enum OsdDecoder {
    static let flycSet: UInt8 = 0x03
    static let osdGeneralId: UInt8 = 0x43

    static func decodeGeneral(_ payload: [UInt8], now: Date = Date()) -> DroneTelemetry? {
        guard payload.count >= 31 else { return nil }
        guard
            let lonRad = readDoubleLE(payload, offset: 0),
            let latRad = readDoubleLE(payload, offset: 8),
            let hRaw = readInt16LE(payload, offset: 16),
            let vxRaw = readInt16LE(payload, offset: 18),
            let vyRaw = readInt16LE(payload, offset: 20),
            let vzRaw = readInt16LE(payload, offset: 22),
            let pitchRaw = readInt16LE(payload, offset: 24),
            let rollRaw = readInt16LE(payload, offset: 26),
            let yawRaw = readInt16LE(payload, offset: 28)
        else {
            return nil
        }

        let radToDeg = 180.0 / Double.pi
        let stateCode = payload[30] & 0x7F
        let sats: Int? = payload.count > 36 ? Int(payload[36]) : nil

        return DroneTelemetry(
            latitude: latRad * radToDeg,
            longitude: lonRad * radToDeg,
            relativeAltitude: Double(hRaw) * 0.1,
            vx: Double(vxRaw) * 0.1,
            vy: Double(vyRaw) * 0.1,
            vz: Double(vzRaw) * 0.1,
            pitch: Double(pitchRaw) * 0.1,
            roll: Double(rollRaw) * 0.1,
            yaw: Double(yawRaw) * 0.1,
            flightStateCode: stateCode,
            flightModeName: flightModeName(for: stateCode),
            gpsSatellites: sats,
            timestamp: now
        )
    }

    static func flightModeName(for state: UInt8) -> String {
        switch state {
        case 0x00: return "Manual"
        case 0x01: return "Atti"
        case 0x03: return "Atti Hover"
        case 0x04: return "Hover"
        case 0x06: return "GPS Normal"
        case 0x0A: return "Assisted Takeoff"
        case 0x0B: return "Auto Takeoff"
        case 0x0C: return "Auto Landing"
        case 0x0F: return "Go Home (RTH)"
        case 0x11: return "Joystick"
        case 0x17: return "Atti Limited"
        case 0x18: return "GPS Limited"
        case 0x1F: return "Hover / Visión"
        case 0x26: return "Posición / Óptico"
        case 0x29: return "Armando / Pre-Despegue"
        case 0x2B: return "Vuelo Normal (Neo 2)"
        default: return String(format: "Mode 0x%02X", state)
        }
    }

    private static func readInt16LE(_ b: [UInt8], offset: Int) -> Int16? {
        guard b.count >= offset + 2 else { return nil }
        let u = UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
        return Int16(bitPattern: u)
    }

    private static func readDoubleLE(_ b: [UInt8], offset: Int) -> Double? {
        guard b.count >= offset + 8 else { return nil }
        var bits: UInt64 = 0
        for i in 0..<8 {
            bits |= UInt64(b[offset + i]) << UInt64(i * 8)
        }
        let val = Double(bitPattern: bits)
        return val.isFinite ? val : nil
    }
}

// MARK: - Geodesic Math

enum GeoMath {
    static let earthRadiusMeters = 6_371_000.0

    /// Great-circle horizontal distance in meters between two WGS-84 coordinates.
    static func distanceMeters(
        fromLat lat1: Double, fromLon lon1: Double,
        toLat lat2: Double, toLon lon2: Double
    ) -> Double {
        let dLat = (lat2 - lat1) * .pi / 180.0
        let dLon = (lon2 - lon1) * .pi / 180.0
        let rLat1 = lat1 * .pi / 180.0
        let rLat2 = lat2 * .pi / 180.0
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(rLat1) * cos(rLat2) * sin(dLon / 2) * sin(dLon / 2)
        let c = 2.0 * atan2(sqrt(a), sqrt(max(0, 1.0 - a)))
        return earthRadiusMeters * c
    }

    /// Initial bearing in degrees [0, 360) clockwise from true North.
    static func bearingDegrees(
        fromLat lat1: Double, fromLon lon1: Double,
        toLat lat2: Double, toLon lon2: Double
    ) -> Double {
        let rLat1 = lat1 * .pi / 180.0
        let rLat2 = lat2 * .pi / 180.0
        let dLon = (lon2 - lon1) * .pi / 180.0
        let y = sin(dLon) * cos(rLat2)
        let x = cos(rLat1) * sin(rLat2) - sin(rLat1) * cos(rLat2) * cos(dLon)
        let deg = atan2(y, x) * 180.0 / .pi
        return deg < 0 ? deg + 360.0 : deg
    }

    /// Wraps an angular difference into [-180, +180] degrees.
    static func wrapAngle180(_ deg: Double) -> Double {
        var a = deg.truncatingRemainder(dividingBy: 360.0)
        if a > 180.0 { a -= 360.0 }
        if a < -180.0 { a += 360.0 }
        return a
    }

    /// Computes a new coordinate offset by `northMeters` and `eastMeters` from an origin.
    static func offsetCoordinate(
        lat: Double, lon: Double,
        northMeters: Double, eastMeters: Double
    ) -> (lat: Double, lon: Double) {
        let dLat = (northMeters / earthRadiusMeters) * (180.0 / .pi)
        let cosLat = max(0.01, cos(lat * .pi / 180.0))
        let dLon = (eastMeters / (earthRadiusMeters * cosLat)) * (180.0 / .pi)
        return (lat + dLat, lon + dLon)
    }
}
