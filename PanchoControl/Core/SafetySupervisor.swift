import CoreLocation
import Foundation

// MARK: - Explicit Flight State Machine

/// Enforces legal state transitions for mission execution (no UIKit/SwiftUI dependencies).
struct FlightStateMachine: Sendable {
    private(set) var state: MissionState = .idle

    @discardableResult
    mutating func transition(to next: MissionState) -> Bool {
        guard Self.isAllowed(from: state, to: next) else {
            return false
        }
        state = next
        return true
    }

    mutating func forceReset() {
        state = .idle
    }

    static func isAllowed(from current: MissionState, to next: MissionState) -> Bool {
        if current == next { return true }
        switch (current, next) {
        case (_, .emergencyStopped):
            // Emergency stop is ALWAYS allowed from any state.
            return true
        case (_, .idle):
            // Loading a new mission resets to idle (after stopping if needed).
            return true
        case (.idle, .running), (.paused, .running), (.completed, .running), (.emergencyStopped, .running):
            return true
        case (.running, .hovering), (.hovering, .hovering), (.hovering, .running):
            return true
        case (.running, .paused), (.hovering, .paused):
            return true
        case (.running, .completed), (.hovering, .completed):
            return true
        default:
            return false
        }
    }
}

// MARK: - Pre-Flight Validator

struct PreFlightResult: Sendable, Equatable {
    let ok: Bool
    let useRelativeNoGPS: Bool
    let failureReason: String?
    let failureCategory: LogCategory
}

enum PreFlightValidator {
    static let validMissionFlightStates: Set<UInt8> = [0x06, 0x11, 0x1F, 0x2B]
    static let minimumAirborneAltitudeMeters: Double = 0.5
    static let minimumGPSSatellites: Int = 8
    /// Conservative energy budget for DJI Neo 2 (~151 g): ~1% battery per 18 m of horizontal flight.
    static let metersPerBatteryPercent: Double = 18.0

    /// Estimates minimum battery percentage required to fly `mission` from `startIndex` and return to `origin`.
    static func estimatedRequiredBatteryPercent(
        mission: MissionPlan,
        startIndex: Int,
        originLat: Double,
        originLon: Double,
        reservePercent: Int
    ) -> Int {
        guard mission.waypoints.indices.contains(startIndex) else { return reservePercent }
        let slice = Array(mission.waypoints[startIndex...])
        var totalMeters = GeoMath.distanceMeters(
            fromLat: originLat, fromLon: originLon,
            toLat: slice[0].latitude, toLon: slice[0].longitude
        )
        for i in 1..<slice.count {
            totalMeters += GeoMath.distanceMeters(
                fromLat: slice[i - 1].latitude, fromLon: slice[i - 1].longitude,
                toLat: slice[i].latitude, toLon: slice[i].longitude
            )
        }
        if let last = slice.last {
            totalMeters += GeoMath.distanceMeters(
                fromLat: last.latitude, fromLon: last.longitude,
                toLat: originLat, toLon: originLon
            )
        }
        let flightPercent = Int(ceil(totalMeters / metersPerBatteryPercent))
        return min(95, max(reservePercent, reservePercent + flightPercent))
    }

    static func validate(
        mission: MissionPlan?,
        startIndex: Int,
        isConnected: Bool,
        telemetry: DroneTelemetry,
        safety: SafetyLimits,
        physicalStickDeflected: Bool,
        now: Date = Date()
    ) -> PreFlightResult {
        guard let mission, !mission.waypoints.isEmpty else {
            return PreFlightResult(ok: false, useRelativeNoGPS: false, failureReason: "No hay misión cargada.", failureCategory: .mission)
        }

        // 1. Altitude safety & AMSL guard
        if safety.altitudeMode == .fromRoute {
            if mission.hasAbsoluteAltitudeWarning {
                return PreFlightResult(
                    ok: false,
                    useRelativeNoGPS: false,
                    failureReason: mission.altitudeWarningMessage ?? "Bloqueado: la misión contiene altitudes absolutas (AMSL). Fija una altura relativa al iniciar o corrígela en Misiones.",
                    failureCategory: .safety
                )
            }
            if let maxWpAlt = mission.waypoints.map(\.altitudeMeters).max(), maxWpAlt > safety.maxAltitudeMeters {
                return PreFlightResult(
                    ok: false,
                    useRelativeNoGPS: false,
                    failureReason: String(format: "Bloqueado: la misión pide %.0f m y tu límite de seguridad es %.0f m.", maxWpAlt, safety.maxAltitudeMeters),
                    failureCategory: .safety
                )
            }
        } else if safety.fixedAltitudeMeters > safety.maxAltitudeMeters {
            return PreFlightResult(
                ok: false,
                useRelativeNoGPS: false,
                failureReason: String(format: "Bloqueado: la altura fija (%.0f m) supera tu límite máximo (%.0f m).", safety.fixedAltitudeMeters, safety.maxAltitudeMeters),
                failureCategory: .safety
            )
        }

        // 2. Link & OSD freshness
        guard isConnected else {
            return PreFlightResult(ok: false, useRelativeNoGPS: false, failureReason: "Conecta el RC-N3 primero.", failureCategory: .mfi)
        }
        let age = now.timeIntervalSince(telemetry.timestamp)
        guard age < safety.osdTimeoutSeconds else {
            return PreFlightResult(ok: false, useRelativeNoGPS: false, failureReason: "Bloqueado: telemetría OSD desactualizada.", failureCategory: .safety)
        }

        // 3. Physical sticks centered
        if physicalStickDeflected {
            return PreFlightResult(ok: false, useRelativeNoGPS: false, failureReason: "Bloqueado: suelta y centra los sticks físicos del RC-N3 antes de iniciar.", failureCategory: .safety)
        }

        // 4. Airborne & valid flight state
        guard telemetry.relativeAltitude >= minimumAirborneAltitudeMeters else {
            return PreFlightResult(ok: false, useRelativeNoGPS: false, failureReason: "El dron debe estar en vuelo (>= 0.5 m) antes de iniciar la misión.", failureCategory: .safety)
        }
        guard validMissionFlightStates.contains(telemetry.flightStateCode) else {
            return PreFlightResult(ok: false, useRelativeNoGPS: false, failureReason: "Modo de vuelo no válido para misión (\(telemetry.flightModeName)).", failureCategory: .safety)
        }

        // 5. GPS / Satellites vs Relative No-GPS blocks
        let hasAdequateGPS: Bool = {
            guard telemetry.hasValidGPS else { return false }
            if let sats = telemetry.gpsSatellites, sats < minimumGPSSatellites { return false }
            return true
        }()

        let useRelativeNoGPS = !hasAdequateGPS && mission.supportsNoGPSExecution
        if !hasAdequateGPS && !useRelativeNoGPS {
            if !telemetry.hasValidGPS {
                return PreFlightResult(
                    ok: false,
                    useRelativeNoGPS: false,
                    failureReason: "Bloqueado: sin señal GPS válida en OSD (0x03/0x43). Las rutas GPS requieren satélite; usa bloques relativos para volar sin GPS.",
                    failureCategory: .safety
                )
            } else {
                return PreFlightResult(
                    ok: false,
                    useRelativeNoGPS: false,
                    failureReason: "Bloqueado: señal GPS insuficiente (\(telemetry.gpsSatellites ?? 0) satélites, mínimo \(minimumGPSSatellites)).",
                    failureCategory: .safety
                )
            }
        }

        // 6. Full-mission geofence validation (all waypoints from startIndex onward must lie within geofence)
        let safeStart = mission.waypoints.indices.contains(startIndex) ? startIndex : 0
        if !useRelativeNoGPS {
            let entryWP = mission.waypoints[safeStart]
            let distToEntry = GeoMath.distanceMeters(
                fromLat: telemetry.latitude, fromLon: telemetry.longitude,
                toLat: entryWP.latitude, toLon: entryWP.longitude
            )
            if distToEntry > safety.maxDistanceFromHomeMeters {
                return PreFlightResult(
                    ok: false,
                    useRelativeNoGPS: false,
                    failureReason: String(
                        format: "Bloqueado: %@ está a %.0f m y supera tu geovalla (%.0f m). Traslada la ruta a tu posición o elige un WP más cercano.",
                        entryWP.label, distToEntry, safety.maxDistanceFromHomeMeters
                    ),
                    failureCategory: .safety
                )
            }

            // Also verify remaining waypoints in the route are inside geofence
            for wp in mission.waypoints[safeStart...] {
                let d = GeoMath.distanceMeters(
                    fromLat: telemetry.latitude, fromLon: telemetry.longitude,
                    toLat: wp.latitude, toLon: wp.longitude
                )
                if d > safety.maxDistanceFromHomeMeters {
                    return PreFlightResult(
                        ok: false,
                        useRelativeNoGPS: false,
                        failureReason: String(
                            format: "Bloqueado: %@ queda a %.0f m y excede tu geovalla (%.0f m). Aumenta el límite o acorta la ruta.",
                            wp.label, d, safety.maxDistanceFromHomeMeters
                        ),
                        failureCategory: .safety
                    )
                }
            }
        }

        // 7. Battery sufficiency check (when battery telemetry is available)
        if let bat = telemetry.batteryPercent {
            let required = useRelativeNoGPS
                ? max(safety.lowBatteryWarningPercent, 20)
                : estimatedRequiredBatteryPercent(
                    mission: mission,
                    startIndex: safeStart,
                    originLat: telemetry.latitude,
                    originLon: telemetry.longitude,
                    reservePercent: safety.lowBatteryWarningPercent
                )
            if bat < required {
                return PreFlightResult(
                    ok: false,
                    useRelativeNoGPS: false,
                    failureReason: "Bloqueado: batería insuficiente (\(bat)%, se estima ≥ \(required)% incluyendo margen de retorno).",
                    failureCategory: .safety
                )
            }
        }

        return PreFlightResult(ok: true, useRelativeNoGPS: useRelativeNoGPS, failureReason: nil, failureCategory: .mission)
    }
}

// MARK: - Tiered Runtime Safety Supervisor

enum SafetyDecision: Sendable, Equatable {
    case allow
    /// Hold neutral sticks temporarily without aborting the mission (e.g. brief GPS dropout).
    case pauseHover(String)
    /// Trigger DJI Flight Controller native RTH (`0x03/0x2A [0x05]`) and release sticks.
    case nativeRTH(String)
    /// Immediate neutral stick burst + stop mission.
    case emergencyStop(String)

    var codeLabel: String {
        switch self {
        case .allow: return "OK"
        case .pauseHover: return "PAUSE_HOVER"
        case .nativeRTH: return "NATIVE_RTH"
        case .emergencyStop: return "ESTOP"
        }
    }
}

/// Independent runtime failsafe supervisor with veto power over every stick command.
struct SafetySupervisor: Sendable {
    /// Brief GPS dropout duration tolerated in hover before aborting (seconds).
    var maxTransientGPSLossSeconds: TimeInterval = 2.5
    /// Critical battery percentage threshold.
    var criticalBatteryPercent: Int = 15
    /// Distance from Home beyond which critical battery triggers native FC RTH instead of hover stop.
    var nativeRTHDistanceThresholdMeters: Double = 15.0

    private var gpsLossStartDate: Date?

    mutating func reset() {
        gpsLossStartDate = nil
    }

    mutating func evaluate(
        telemetry: DroneTelemetry,
        safety: SafetyLimits,
        homeCoordinate: CLLocationCoordinate2D?,
        isRunningRelativeNoGPS: Bool,
        physicalStickDeflected: Bool,
        initialFlightStateCode: UInt8?,
        linkDisconnectedReason: String?,
        now: Date = Date()
    ) -> SafetyDecision {
        // 1. Immediate MFi stream drop callback
        if let reason = linkDisconnectedReason {
            return .emergencyStop(reason)
        }

        // 2. Physical RC-N3 stick override (always highest priority)
        if physicalStickDeflected {
            return .emergencyStop("Stick físico movido en el RC-N3")
        }

        // 3. OSD telemetry timeout
        let osdAge = now.timeIntervalSince(telemetry.timestamp)
        if osdAge > safety.osdTimeoutSeconds {
            return .emergencyStop("Timeout de telemetría OSD (\(String(format: "%.1fs", osdAge)))")
        }

        // 4. Manual / RTH / Landing flight mode override on RC-N3
        let code = telemetry.flightStateCode
        if code == 0x0F || code == 0x0C || code == 0x00 {
            return .emergencyStop("Modo manual/RTH detectado (\(telemetry.flightModeName))")
        }
        let normalMissionModes: Set<UInt8> = PreFlightValidator.validMissionFlightStates
        if let initial = initialFlightStateCode, code != initial && !normalMissionModes.contains(code) {
            return .emergencyStop("Cambio de modo en RC-N3 (\(telemetry.flightModeName))")
        }

        // 5. Tiered GPS dropout handling (pause/hover briefly, then abort if sustained)
        if !isRunningRelativeNoGPS {
            let gpsOK = telemetry.hasValidGPS && (telemetry.gpsSatellites.map { $0 >= 6 } ?? true)
            if !gpsOK {
                if gpsLossStartDate == nil {
                    gpsLossStartDate = now
                }
                let lostFor = now.timeIntervalSince(gpsLossStartDate ?? now)
                if lostFor < maxTransientGPSLossSeconds {
                    return .pauseHover(String(format: "Pérdida breve de GPS (%.1fs) — manteniendo hover", lostFor))
                } else {
                    return .emergencyStop("Pérdida sostenida de señal GPS (\(String(format: "%.1fs", lostFor)))")
                }
            } else {
                gpsLossStartDate = nil
            }
        }

        // 6. Tiered critical battery handling: native FC RTH if far from Home with GPS, else emergencyStop
        if let bat = telemetry.batteryPercent, bat <= criticalBatteryPercent {
            if !isRunningRelativeNoGPS, telemetry.hasValidGPS, let home = homeCoordinate {
                let distHome = GeoMath.distanceMeters(
                    fromLat: home.latitude, fromLon: home.longitude,
                    toLat: telemetry.latitude, toLon: telemetry.longitude
                )
                if distHome > nativeRTHDistanceThresholdMeters {
                    return .nativeRTH("Batería crítica (\(bat)%) a \(Int(distHome)) m de Home — activando RTH nativo")
                }
            }
            return .emergencyStop("Batería crítica (\(bat)%)")
        }

        // 7. Altitude ceiling
        if telemetry.relativeAltitude > safety.maxAltitudeMeters + 2.0 {
            return .emergencyStop(String(format: "Límite de altura excedido (%.1fm)", telemetry.relativeAltitude))
        }

        // 8. Geofence
        if !isRunningRelativeNoGPS, let home = homeCoordinate {
            let distHome = GeoMath.distanceMeters(
                fromLat: home.latitude, fromLon: home.longitude,
                toLat: telemetry.latitude, toLon: telemetry.longitude
            )
            if distHome > safety.maxDistanceFromHomeMeters {
                return .emergencyStop(String(format: "Geovalla excedida (%.0fm desde Home)", distHome))
            }
        }

        return .allow
    }
}
