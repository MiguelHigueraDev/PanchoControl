import Foundation

/// Normalized 4-axis stick input in [-1.0, +1.0].
/// - roll:     -1 = left, +1 = right
/// - pitch:    -1 = backward, +1 = forward
/// - throttle: -1 = descend, +1 = climb
/// - yaw:      -1 = rotate CCW (left), +1 = rotate CW (right)
struct StickInput: Sendable, Equatable {
    var roll: Double
    var pitch: Double
    var throttle: Double
    var yaw: Double

    static let neutral = StickInput(roll: 0, pitch: 0, throttle: 0, yaw: 0)

    var clamped: StickInput {
        StickInput(
            roll: max(-1.0, min(1.0, roll)),
            pitch: max(-1.0, min(1.0, pitch)),
            throttle: max(-1.0, min(1.0, throttle)),
            yaw: max(-1.0, min(1.0, yaw))
        )
    }
}

enum DiscreteFlightAction: UInt8, Sendable {
    case takeoff = 0x01
    case land = 0x02
    case returnHome = 0x05
    case forceLand = 0x1E

    var label: String {
        switch self {
        case .takeoff: return "Despegar"
        case .land: return "Aterrizar"
        case .returnHome: return "RTH Nativo (FC)"
        case .forceLand: return "Aterrizaje forzado"
        }
    }
}

/// Builds DJI Neo / RC-N3 flight control DUML packets.
///
/// Stick packet (`0x01/0x0a`):
/// 28-byte payload with 4x 11-bit little-endian channels starting at bit 24 (byte 3),
/// channel order: roll, pitch, throttle, yaw; range 364..1024..1684; bytes 20..22 = 24-bit counter.
///
/// Discrete flight commands (`0x03/0x2a`):
/// Takeoff (0x01), Land (0x02), Force-land (0x1E), wrapped in the `0x51/0x01`
/// transparent-transmission tunnel (or sent directly to FC 0x03).
enum FlightControlPackets {
    static let appSender: UInt8 = 0x02
    static let flightController: UInt8 = 0x03
    static let rcReceiver: UInt8 = 0xA9

    static let channelMin = 364
    static let channelCenter = 1024
    static let channelMax = 1684
    static let channelStartBit = 24
    static let channelBitWidth = 11

    /// Verified resting (centered) 0x01/0x0a stick template.
    static let neutralStickTemplate: [UInt8] = [
        0x01, 0x0D, 0x00, 0x00, 0x04, 0x20, 0x00, 0x01, 0x08, 0x40, 0x00, 0x02, 0x00, 0x00,
        0x06, 0x55, 0x01, 0x04, 0x56, 0x08, 0x46, 0xF8, 0x12, 0x00, 0x00, 0x00, 0x00, 0x00,
    ]

    static func clampChannel(_ value: Int) -> Int {
        max(channelMin, min(channelMax, value))
    }

    /// Maps a normalized axis in [-1.0, +1.0] to 364..1024..1684.
    static func axisToChannel(_ axis: Double) -> Int {
        let clamped = max(-1.0, min(1.0, axis))
        let span = Double(channelMax - channelCenter)
        return clampChannel(Int((Double(channelCenter) + clamped * span).rounded()))
    }

    /// Packs the 4 stick channels (roll, pitch, throttle, yaw) into the 28-byte payload.
    static func stickPayload(
        roll: Int = channelCenter,
        pitch: Int = channelCenter,
        throttle: Int = channelCenter,
        yaw: Int = channelCenter,
        counter: Int = 0
    ) -> [UInt8] {
        var buffer = neutralStickTemplate
        let channels = [clampChannel(roll), clampChannel(pitch), clampChannel(throttle), clampChannel(yaw)]
        for (idx, value) in channels.enumerated() {
            setBits(&buffer, startBit: channelStartBit + idx * channelBitWidth, width: channelBitWidth, value: value)
        }
        buffer[20] = UInt8(counter & 0xFF)
        buffer[21] = UInt8((counter >> 8) & 0xFF)
        buffer[22] = UInt8((counter >> 16) & 0xFF)
        return buffer
    }

    static func stickFrame(_ input: StickInput, counter: Int, sender: UInt8 = appSender) -> DUMLFrame {
        let c = input.clamped
        let payload = stickPayload(
            roll: axisToChannel(c.roll),
            pitch: axisToChannel(c.pitch),
            throttle: axisToChannel(c.throttle),
            yaw: axisToChannel(c.yaw),
            counter: counter
        )
        return DUMLFrame(
            sender: sender,
            receiver: rcReceiver,
            cmdType: 0x00,
            cmdSet: 0x01,
            cmdId: 0x0A,
            payload: payload
        )
    }

    /// Inner discrete flight command (0x03/0x2a).
    static func discreteCommandFrame(_ action: DiscreteFlightAction, sender: UInt8 = appSender) -> DUMLFrame {
        DUMLFrame(
            sender: sender,
            receiver: flightController,
            cmdType: 0x40,
            cmdSet: 0x03,
            cmdId: 0x2A,
            payload: [action.rawValue]
        )
    }

    /// Gimbal absolute pitch command (`0x04/0x01`, receiver `0x04` = Gimbal).
    /// `degrees` is clamped to [-90, +20] (negative = look down).
    static func gimbalPitchFrame(degrees: Double, durationTenths: UInt8 = 8, sender: UInt8 = appSender) -> DUMLFrame {
        let clamped = max(-90.0, min(20.0, degrees))
        let pitchTenths = Int16((clamped * 10.0).rounded())
        let uPitch = UInt16(bitPattern: pitchTenths)
        let payload: [UInt8] = [
            UInt8(uPitch & 0xFF), UInt8((uPitch >> 8) & 0xFF), // pitch (0.1 deg LE)
            0x00, 0x00,                                        // roll
            0x00, 0x00,                                        // yaw
            0x20,                                              // absolute angle mode (pitch enabled)
            durationTenths                                     // transition time (0.1 s units)
        ]
        return DUMLFrame(
            sender: sender,
            receiver: 0x04,
            cmdType: 0x40,
            cmdSet: 0x04,
            cmdId: 0x01,
            payload: payload
        )
    }

    /// Wraps an inner DUML frame in the 0x51/0x01 transparent-transmission tunnel.
    static func wrapTunnel(_ innerFrame: DUMLFrame, innerSeq: UInt16, outerSeq: UInt16) -> DUMLFrame {
        let encodedInner = DUMLCodec.encode(innerFrame, seq: innerSeq)
        let trailer: [UInt8] = [
            0xFE, 0x91, 0x02, 0x55, 0x02,
            UInt8(outerSeq & 0xFF), UInt8(outerSeq >> 8), 0x00, 0x00,
            0xFF, 0xFF, 0xFF, 0xFF, 0x01, 0x82,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ]
        return DUMLFrame(
            sender: 0x3B,
            receiver: 0xE9,
            cmdType: 0x00,
            cmdSet: 0x51,
            cmdId: 0x01,
            payload: encodedInner + trailer
        )
    }

    /// Extracts an n-bit little-endian integer (used for testing/verification).
    static func readBits(_ buffer: [UInt8], startBit: Int, width: Int) -> Int {
        var value = 0
        for i in 0..<width {
            let pos = startBit + i
            let bit = (buffer[pos / 8] >> (pos % 8)) & 1
            if bit == 1 {
                value |= (1 << i)
            }
        }
        return value
    }

    private static func setBits(_ buffer: inout [UInt8], startBit: Int, width: Int, value: Int) {
        for i in 0..<width {
            let bit = (value >> i) & 1
            let pos = startBit + i
            let byteIndex = pos / 8
            let bitOffset = pos % 8
            if bit == 1 {
                buffer[byteIndex] |= (1 << bitOffset)
            } else {
                buffer[byteIndex] &= ~(1 << bitOffset)
            }
        }
    }
}
