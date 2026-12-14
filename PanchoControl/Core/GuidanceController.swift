import CoreLocation
import Foundation

// MARK: - Telemetry Sanity Filter

/// Rejects physically impossible GPS or barometric jumps between consecutive OSD frames
/// so transient multipath/glitch packets never inject violent stick spikes.
struct TelemetrySanityFilter: Sendable {
    /// Maximum physically plausible horizontal speed for an ultralight DJI Neo 2 (m/s).
    var maxPlausibleHorizSpeedMs: Double = 35.0
    /// Hard single-frame horizontal teleport threshold regardless of dt (m).
    var maxInstantJumpMeters: Double = 40.0
    /// Maximum physically plausible vertical speed (m/s).
    var maxPlausibleVertSpeedMs: Double = 15.0
    /// Hard single-frame altitude glitch threshold (m).
    var maxInstantAltJumpMeters: Double = 12.0

    private(set) var lastValid: DroneTelemetry?
    private(set) var rejectedGlitchCount: Int = 0
    private var consecutiveGlitches: Int = 0
    private var lastSeenTimestamp: Date?

    mutating func reset() {
        lastValid = nil
        rejectedGlitchCount = 0
        consecutiveGlitches = 0
        lastSeenTimestamp = nil
    }

    /// Validates an incoming telemetry frame. Returns `(sanitizedTelemetry, wasGlitch)`.
    mutating func filter(_ incoming: DroneTelemetry) -> (telemetry: DroneTelemetry, wasGlitch: Bool) {
        guard let prev = lastValid else {
            lastValid = incoming
            lastSeenTimestamp = incoming.timestamp
            return (incoming, false)
        }

        // Same OSD frame re-read on a faster 20 Hz control tick: keep previous sanitized state without false glitch.
        if let seen = lastSeenTimestamp, incoming.timestamp <= seen {
            return (prev, false)
        }
        lastSeenTimestamp = incoming.timestamp

        let rawDt = incoming.timestamp.timeIntervalSince(prev.timestamp)
        if rawDt <= 0.001 {
            return (prev, false)
        }

        let dt = max(0.05, rawDt)
        // If stream was paused for > 3 s, re-anchor instead of rejecting legitimate movement.
        if dt > 3.0 {
            lastValid = incoming
            consecutiveGlitches = 0
            return (incoming, false)
        }

        var isGlitch = false

        // 1. GPS teleport / velocity glitch check (only when both frames claim valid GPS)
        if prev.hasValidGPS && incoming.hasValidGPS {
            let jumpMeters = GeoMath.distanceMeters(
                fromLat: prev.latitude, fromLon: prev.longitude,
                toLat: incoming.latitude, toLon: incoming.longitude
            )
            let impliedSpeed = jumpMeters / dt
            if jumpMeters > maxInstantJumpMeters || (jumpMeters > 3.5 && impliedSpeed > maxPlausibleHorizSpeedMs) {
                isGlitch = true
            }
        }

        // 2. Barometric / altitude spike check
        let altJump = abs(incoming.relativeAltitude - prev.relativeAltitude)
        if altJump > maxInstantAltJumpMeters || (altJump > 2.0 && (altJump / dt) > maxPlausibleVertSpeedMs) {
            isGlitch = true
        }

        if isGlitch {
            rejectedGlitchCount += 1
            consecutiveGlitches += 1
            // After 5 consecutive "glitches", accept the new position (e.g. genuine GPS re-acquisition)
            if consecutiveGlitches >= 5 {
                lastValid = incoming
                consecutiveGlitches = 0
                return (incoming, false)
            }
            var sanitized = incoming
            sanitized.latitude = prev.latitude
            sanitized.longitude = prev.longitude
            sanitized.relativeAltitude = prev.relativeAltitude
            sanitized.vx = prev.vx
            sanitized.vy = prev.vy
            sanitized.vz = prev.vz
            return (sanitized, true)
        }

        consecutiveGlitches = 0
        lastValid = incoming
        return (incoming, false)
    }
}

// MARK: - Stateful Closed-Loop Flight Guidance Controller

struct AdvancedGuidanceOutput: Sendable, Equatable {
    let rawStick: StickInput
    let smoothedStick: StickInput
    let horizontalDistanceMeters: Double
    let crossTrackErrorMeters: Double
    let altitudeErrorMeters: Double
    let yawErrorDegrees: Double
    let inToleranceNow: Bool
    let dwellElapsedSeconds: Double
    let reached: Bool
}

/// Flight tuning profiles adapted to the 151 g DJI Neo 2 and wind conditions.
enum FlightProfile: String, Sendable, CaseIterable, Identifiable, Codable {
    case indoorSmooth = "Suave / Interior"
    case normal = "Normal"
    case windyOutdoor = "Brisa / Exterior"

    var id: String { rawValue }
}

/// Stateful 20 Hz flight guidance controller (no UIKit/SwiftUI/Vision dependencies).
///
/// Features over a plain P/PD point-to-point controller:
/// 1. Bounded Integral (I) wind compensation in NED frame with anti-windup clamping.
/// 2. Pure Pursuit / Cross-Track path following along `previousWaypoint -> targetWaypoint`.
/// 3. Per-axis slew-rate limiting to prevent sudden jerks on the 151 g DJI Neo 2.
/// 4. Arrival dwell hysteresis (default 0.35 s) so GPS jitter never triggers premature arrival.
struct FlightGuidanceController: Sendable {
    // Tuned gains for DJI Neo 2 (~151 g)
    var kpHoriz: Double = WaypointGuidance.kpHoriz
    var kiHoriz: Double = 0.025
    var kdHoriz: Double = WaypointGuidance.kdHoriz
    var kpVert: Double = 0.35
    var kiVert: Double = 0.04
    var kdVert: Double = WaypointGuidance.kdVert
    var kpYaw: Double = WaypointGuidance.kpYaw

    /// Anti-windup integral caps in normalized stick units.
    var maxHorizIntegralStick: Double = 0.18
    var maxVertIntegralStick: Double = 0.12

    /// Slew-rate limits (max stick delta per 50 ms tick).
    var maxHorizSlewPerTick: Double = 0.08
    var maxVertSlewPerTick: Double = 0.08
    var maxYawSlewPerTick: Double = 0.10

    /// Continuous time required inside arrival tolerances before declaring `reached == true`.
    var arrivalDwellSeconds: Double = 0.35

    // Internal controller state
    private var integralNorth: Double = 0
    private var integralEast: Double = 0
    private var integralAlt: Double = 0
    private var lastOutputStick: StickInput = .neutral
    private var inToleranceAccumulated: Double = 0
    private var activeWaypointID: UUID?

    mutating func applyProfile(_ profile: FlightProfile) {
        switch profile {
        case .indoorSmooth:
            kpHoriz = 0.11
            kiHoriz = 0.015
            kdHoriz = 0.09
            maxHorizIntegralStick = 0.10
            maxHorizSlewPerTick = 0.05
            maxVertSlewPerTick = 0.05
        case .normal:
            kpHoriz = WaypointGuidance.kpHoriz
            kiHoriz = 0.025
            kdHoriz = WaypointGuidance.kdHoriz
            maxHorizIntegralStick = 0.18
            maxHorizSlewPerTick = 0.08
            maxVertSlewPerTick = 0.08
        case .windyOutdoor:
            kpHoriz = 0.17
            kiHoriz = 0.040
            kdHoriz = 0.10
            maxHorizIntegralStick = 0.24
            maxHorizSlewPerTick = 0.10
            maxVertSlewPerTick = 0.09
        }
    }

    mutating func reset() {
        integralNorth = 0
        integralEast = 0
        integralAlt = 0
        lastOutputStick = .neutral
        inToleranceAccumulated = 0
        activeWaypointID = nil
    }

    mutating func resetForNewWaypoint(_ waypointID: UUID) {
        // Preserve horizontal wind integral partially (50%) across legs so wind estimate carries over smoothly.
        integralNorth *= 0.5
        integralEast *= 0.5
        integralAlt = 0
        inToleranceAccumulated = 0
        activeWaypointID = waypointID
    }

    mutating func step(
        telemetry: DroneTelemetry,
        target: MissionWaypoint,
        previous: MissionWaypoint? = nil,
        limits: SafetyLimits,
        dt: Double = 0.05
    ) -> AdvancedGuidanceOutput {
        if activeWaypointID != target.id {
            if activeWaypointID == nil {
                activeWaypointID = target.id
            } else {
                resetForNewWaypoint(target.id)
            }
        }

        let safeDt = max(0.01, min(0.25, dt))

        // 1. Direct vector to target waypoint (NED meters)
        let directDist = GeoMath.distanceMeters(
            fromLat: telemetry.latitude, fromLon: telemetry.longitude,
            toLat: target.latitude, toLon: target.longitude
        )
        let directBearing = GeoMath.bearingDegrees(
            fromLat: telemetry.latitude, fromLon: telemetry.longitude,
            toLat: target.latitude, toLon: target.longitude
        )

        // 2. Pure Pursuit / Cross-Track aim point when flying along a segment `previous -> target`
        var aimLat = target.latitude
        var aimLon = target.longitude
        var crossTrackMeters: Double = 0

        if let prev = previous {
            let segLen = GeoMath.distanceMeters(
                fromLat: prev.latitude, fromLon: prev.longitude,
                toLat: target.latitude, toLon: target.longitude
            )
            if segLen > 2.0 && directDist > max(limits.arrivalRadiusMeters * 1.5, 2.5) {
                let segBearingRad = GeoMath.bearingDegrees(
                    fromLat: prev.latitude, fromLon: prev.longitude,
                    toLat: target.latitude, toLon: target.longitude
                ) * .pi / 180.0
                let segDirN = cos(segBearingRad)
                let segDirE = sin(segBearingRad)

                let dFromPrev = GeoMath.distanceMeters(
                    fromLat: prev.latitude, fromLon: prev.longitude,
                    toLat: telemetry.latitude, toLon: telemetry.longitude
                )
                let bFromPrevRad = GeoMath.bearingDegrees(
                    fromLat: prev.latitude, fromLon: prev.longitude,
                    toLat: telemetry.latitude, toLon: telemetry.longitude
                ) * .pi / 180.0
                let relN = dFromPrev * cos(bFromPrevRad)
                let relE = dFromPrev * sin(bFromPrevRad)

                let alongTrack = relN * segDirN + relE * segDirE
                // Signed cross-track error (+ right of track, - left of track)
                crossTrackMeters = -relN * segDirE + relE * segDirN

                let refSpeed = (limits.speedMode == .fixed) ? limits.fixedSpeedMs : target.speedMs
                let lookahead = max(3.0, min(8.0, refSpeed * 2.0))
                let aimAlong = max(0.0, min(segLen, max(0.0, alongTrack) + lookahead))

                if aimAlong < segLen - 0.5 {
                    let aimCoord = GeoMath.offsetCoordinate(
                        lat: prev.latitude, lon: prev.longitude,
                        northMeters: aimAlong * segDirN,
                        eastMeters: aimAlong * segDirE
                    )
                    aimLat = aimCoord.lat
                    aimLon = aimCoord.lon
                }
            }
        }

        // 3. Position error to aim point in NED
        let aimDist = GeoMath.distanceMeters(
            fromLat: telemetry.latitude, fromLon: telemetry.longitude,
            toLat: aimLat, toLon: aimLon
        )
        let aimBearingRad = GeoMath.bearingDegrees(
            fromLat: telemetry.latitude, fromLon: telemetry.longitude,
            toLat: aimLat, toLon: aimLon
        ) * .pi / 180.0
        let northErr = aimDist * cos(aimBearingRad)
        let eastErr = aimDist * sin(aimBearingRad)

        // 4. Rotate NED errors, velocity & wind integral into drone body frame (Forward, Right)
        let yawRad = telemetry.heading360 * .pi / 180.0
        let cosYaw = cos(yawRad)
        let sinYaw = sin(yawRad)

        let forwardErr = northErr * cosYaw + eastErr * sinYaw
        let rightErr = -northErr * sinYaw + eastErr * cosYaw

        let vForward = telemetry.vx * cosYaw + telemetry.vy * sinYaw
        let vRight = -telemetry.vx * sinYaw + telemetry.vy * cosYaw
        let vUp = -telemetry.vz

        let rawTargetAlt = (limits.altitudeMode == .fixed) ? limits.fixedAltitudeMeters : target.altitudeMeters
        let targetAlt = max(1.5, min(rawTargetAlt, limits.maxAltitudeMeters))
        let altErr = targetAlt - telemetry.relativeAltitude

        // 5. Heading target
        let desiredHeading: Double
        let requiresYawMatch: Bool
        switch limits.yawMode {
        case .fromRoute:
            if let explicitYaw = target.targetYawDegrees {
                desiredHeading = explicitYaw
                requiresYawMatch = true
            } else if directDist > max(limits.arrivalRadiusMeters, 2.0) {
                desiredHeading = directBearing
                requiresYawMatch = false
            } else {
                desiredHeading = telemetry.heading360
                requiresYawMatch = false
            }
        case .facePath:
            desiredHeading = directDist > max(limits.arrivalRadiusMeters, 2.0) ? directBearing : telemetry.heading360
            requiresYawMatch = false
        case .lockCurrent:
            desiredHeading = limits.lockedYawDegrees ?? telemetry.heading360
            requiresYawMatch = false
        }
        let yawErr = GeoMath.wrapAngle180(desiredHeading - telemetry.heading360)

        let maxScale = max(0.1, min(1.0, limits.maxStickScale))
        let speedRatio: Double
        if limits.speedMode == .fixed {
            let refSpeed = max(limits.maxHorizontalSpeedMs, 4.0)
            speedRatio = min(1.0, limits.fixedSpeedMs / refSpeed)
        } else {
            speedRatio = min(1.0, target.speedMs / max(0.5, limits.maxHorizontalSpeedMs))
        }
        let horizCap = maxScale * max(0.25, speedRatio)

        // 6. Wind compensation integral (NED frame) with anti-windup
        let iForwardPrev = integralNorth * cosYaw + integralEast * sinYaw
        let iRightPrev = -integralNorth * sinYaw + integralEast * cosYaw

        let unsatPitch = forwardErr * kpHoriz + iForwardPrev - vForward * kdHoriz
        let unsatRoll = rightErr * kpHoriz + iRightPrev - vRight * kdHoriz
        let unsatHorizMag = (unsatPitch * unsatPitch + unsatRoll * unsatRoll).squareRoot()

        // Only integrate when not saturated (anti-windup) and within reasonable range (< 25 m)
        if unsatHorizMag < horizCap * 0.98 && directDist < 25.0 {
            integralNorth += northErr * kiHoriz * safeDt
            integralEast += eastErr * kiHoriz * safeDt
            let iMag = (integralNorth * integralNorth + integralEast * integralEast).squareRoot()
            if iMag > maxHorizIntegralStick {
                let s = maxHorizIntegralStick / iMag
                integralNorth *= s
                integralEast *= s
            }
        }

        let iForward = integralNorth * cosYaw + integralEast * sinYaw
        let iRight = -integralNorth * sinYaw + integralEast * cosYaw

        var pitchCmd = forwardErr * kpHoriz + iForward - vForward * kdHoriz
        var rollCmd = rightErr * kpHoriz + iRight - vRight * kdHoriz
        let horizMag = (pitchCmd * pitchCmd + rollCmd * rollCmd).squareRoot()
        if horizMag > horizCap {
            let scale = horizCap / horizMag
            pitchCmd *= scale
            rollCmd *= scale
        }

        // Vertical PID with anti-windup (allow slightly higher vertical cap to overcome Neo 2 stick deadband)
        let vertCap = min(0.65, max(maxScale, maxScale * 1.35))
        let unsatThrottle = altErr * kpVert + integralAlt - vUp * kdVert
        if abs(unsatThrottle) < vertCap * 0.98 && abs(altErr) < 10.0 {
            integralAlt = max(-maxVertIntegralStick, min(maxVertIntegralStick, integralAlt + altErr * kiVert * safeDt))
        }
        var throttleCmd = max(-vertCap, min(vertCap, altErr * kpVert + integralAlt - vUp * kdVert))
        // Gentle deadband compensation when vertical error > 1.2 m so the Neo 2 climbs briskly (~1.0-1.5 m/s)
        if abs(altErr) > 1.2 && abs(throttleCmd) < 0.22 {
            throttleCmd = altErr > 0 ? 0.22 : -0.22
        }
        let yawCmd = max(-maxScale, min(maxScale, yawErr * kpYaw))

        // 7. Arrival hysteresis (dwell timer)
        let horizontalOK = directDist <= limits.arrivalRadiusMeters
        let altitudeOK = abs(altErr) <= limits.altitudeToleranceMeters
        let yawOK = !requiresYawMatch || abs(yawErr) <= limits.yawToleranceDegrees
        let inToleranceNow = horizontalOK && altitudeOK && yawOK

        if inToleranceNow {
            inToleranceAccumulated += safeDt
        } else {
            inToleranceAccumulated = max(0, inToleranceAccumulated - safeDt * 0.5)
        }
        let reached = inToleranceAccumulated >= arrivalDwellSeconds

        let rawStick = StickInput(
            roll: rollCmd,
            pitch: pitchCmd,
            throttle: throttleCmd,
            yaw: yawCmd
        ).clamped

        // 8. Slew-rate limiting to smooth stick transitions
        let targetStick = reached ? .neutral : rawStick
        let smoothed = StickInput(
            roll: slewLimit(current: lastOutputStick.roll, target: targetStick.roll, maxDelta: maxHorizSlewPerTick),
            pitch: slewLimit(current: lastOutputStick.pitch, target: targetStick.pitch, maxDelta: maxHorizSlewPerTick),
            throttle: slewLimit(current: lastOutputStick.throttle, target: targetStick.throttle, maxDelta: maxVertSlewPerTick),
            yaw: slewLimit(current: lastOutputStick.yaw, target: targetStick.yaw, maxDelta: maxYawSlewPerTick)
        ).clamped
        lastOutputStick = smoothed

        return AdvancedGuidanceOutput(
            rawStick: rawStick,
            smoothedStick: smoothed,
            horizontalDistanceMeters: directDist,
            crossTrackErrorMeters: crossTrackMeters,
            altitudeErrorMeters: altErr,
            yawErrorDegrees: yawErr,
            inToleranceNow: inToleranceNow,
            dwellElapsedSeconds: inToleranceAccumulated,
            reached: reached
        )
    }

    private func slewLimit(current: Double, target: Double, maxDelta: Double) -> Double {
        let delta = target - current
        if abs(delta) <= maxDelta { return target }
        return current + (delta > 0 ? maxDelta : -maxDelta)
    }
}
