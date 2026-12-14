import Foundation

// MARK: - Concurrency Lock Wrapper

/// Lightweight lock-protected box for cross-thread state in Swift 6.
final class LockedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ initial: T) {
        self.storage = initial
    }

    var value: T {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}

// MARK: - DUML Frame & Response

/// A single DUML command frame before wire encoding.
struct DUMLFrame: Sendable, Equatable {
    var sender: UInt8
    var receiver: UInt8
    var cmdType: UInt8
    var cmdSet: UInt8
    var cmdId: UInt8
    var payload: [UInt8]

    init(
        sender: UInt8,
        receiver: UInt8,
        cmdType: UInt8,
        cmdSet: UInt8,
        cmdId: UInt8,
        payload: [UInt8] = []
    ) {
        self.sender = sender
        self.receiver = receiver
        self.cmdType = cmdType
        self.cmdSet = cmdSet
        self.cmdId = cmdId
        self.payload = payload
    }
}

/// A decoded inbound DUML frame from the RC-N3 / aircraft stream.
struct DUMLResponse: Sendable, Equatable {
    let sender: UInt8
    let receiver: UInt8
    let sequence: UInt16
    let cmdType: UInt8
    let cmdSet: UInt8
    let cmdId: UInt8
    let payload: [UInt8]

    init?(rawFrame: [UInt8]) {
        guard rawFrame.count >= 13, rawFrame[0] == 0x55 else { return nil }
        let length = Int(rawFrame[1]) | (Int(rawFrame[2] & 0x03) << 8)
        guard length == rawFrame.count else { return nil }
        guard DUMLCodec.crc8(rawFrame, from: 0, to: 3) == rawFrame[3] else { return nil }
        guard DUMLCodec.verifyCRC16(rawFrame) else { return nil }

        self.sender = rawFrame[4]
        self.receiver = rawFrame[5]
        self.sequence = UInt16(rawFrame[6]) | (UInt16(rawFrame[7]) << 8)
        self.cmdType = rawFrame[8]
        self.cmdSet = rawFrame[9]
        self.cmdId = rawFrame[10]
        self.payload = rawFrame.count > 13 ? Array(rawFrame[11..<(rawFrame.count - 2)]) : []
    }
}

// MARK: - Sequence Counter

final class SequenceGenerator: @unchecked Sendable {
    static let shared = SequenceGenerator(start: 200)
    private let state: LockedValue<UInt16>

    init(start: UInt16 = 1) {
        self.state = LockedValue(start)
    }

    func next() -> UInt16 {
        state.withLock { current in
            let value = current
            current = current &+ 1
            if current == 0 { current = 1 }
            return value
        }
    }
}

// MARK: - DUML Wire Codec

/// Wire-format DUML encoder and CRC verifier (version 1, 0x55 header).
enum DUMLCodec {
    static let maxFrameLength = 1023

    static func encode(_ frame: DUMLFrame, seq: UInt16 = SequenceGenerator.shared.next()) -> [UInt8] {
        let totalLength = frame.payload.count + 13
        precondition(totalLength <= maxFrameLength, "DUML frame exceeds 1023 bytes")

        var out = [UInt8](repeating: 0, count: totalLength)
        out[0] = 0x55
        out[1] = UInt8(totalLength & 0xFF)
        out[2] = UInt8(((totalLength >> 8) & 0x03) | 0x04)
        out[3] = crc8(out, from: 0, to: 3)

        out[4] = frame.sender
        out[5] = frame.receiver
        out[6] = UInt8(seq & 0xFF)
        out[7] = UInt8((seq >> 8) & 0xFF)

        out[8] = frame.cmdType
        out[9] = frame.cmdSet
        out[10] = frame.cmdId

        if !frame.payload.isEmpty {
            out.replaceSubrange(11..<(11 + frame.payload.count), with: frame.payload)
        }

        let crc = crc16(out, from: 0, to: 11 + frame.payload.count)
        out[totalLength - 2] = UInt8(crc & 0xFF)
        out[totalLength - 1] = UInt8((crc >> 8) & 0xFF)
        return out
    }

    /// CRC-8 (reflected polynomial 0x8C, init 0x77).
    static func crc8(_ data: [UInt8], from: Int, to: Int) -> UInt8 {
        var crc: UInt8 = 0x77
        for idx in from..<to {
            crc = crc8Table[Int(crc ^ data[idx])]
        }
        return crc
    }

    /// CRC-16 (reflected polynomial 0x8408 / 0x1021, init 0x3692).
    static func crc16(_ data: [UInt8], from: Int, to: Int) -> UInt16 {
        var crc: UInt16 = 0x3692
        for idx in from..<to {
            crc = crc16Table[Int((crc ^ UInt16(data[idx])) & 0xFF)] ^ (crc >> 8)
        }
        return crc
    }

    static func verifyCRC16(_ frame: [UInt8]) -> Bool {
        guard frame.count >= 13 else { return false }
        let expected = crc16(frame, from: 0, to: frame.count - 2)
        let stored = UInt16(frame[frame.count - 2]) | (UInt16(frame[frame.count - 1]) << 8)
        return expected == stored
    }

    static let crc8Table: [UInt8] = {
        (0..<256).map { entry in
            var c = UInt8(entry)
            for _ in 0..<8 {
                if (c & 0x01) != 0 {
                    c = (c >> 1) ^ 0x8C
                } else {
                    c >>= 1
                }
            }
            return c
        }
    }()

    static let crc16Table: [UInt16] = {
        (0..<256).map { entry in
            var c = UInt16(entry)
            for _ in 0..<8 {
                if (c & 0x0001) != 0 {
                    c = (c >> 1) ^ 0x8408
                } else {
                    c >>= 1
                }
            }
            return c
        }
    }()
}

// MARK: - RCLink Envelope & Incremental Parser

enum LinkFraming: String, Sendable, CaseIterable, Identifiable {
    case rclink
    case raw

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rclink: return "RCLink (55 CC)"
        case .raw: return "Raw DUML (55)"
        }
    }
}

enum RCLinkEnvelope {
    static let defaultRoute: [UInt8] = [0x49, 0x57] // "IW"
    static let headerLength = 8

    static func wrap(_ dumlBytes: [UInt8], route: [UInt8] = defaultRoute) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(headerLength + dumlBytes.count)
        out.append(0x55)
        out.append(0xCC)
        out.append(route.count > 0 ? route[0] : 0x49)
        out.append(route.count > 1 ? route[1] : 0x57)
        let length = UInt32(dumlBytes.count)
        out.append(UInt8(length & 0xFF))
        out.append(UInt8((length >> 8) & 0xFF))
        out.append(UInt8((length >> 16) & 0xFF))
        out.append(UInt8((length >> 24) & 0xFF))
        out.append(contentsOf: dumlBytes)
        return out
    }

    static func encode(_ dumlBytes: [UInt8], framing: LinkFraming, route: [UInt8] = defaultRoute) -> [UInt8] {
        switch framing {
        case .rclink: return wrap(dumlBytes, route: route)
        case .raw: return dumlBytes
        }
    }
}

/// Resynchronizing byte-stream parser that extracts valid DUML frames from MFi streams.
struct DUMLStreamParser: Sendable {
    private(set) var lastCommandRoute: [UInt8]?
    private(set) var envelopesSeen = 0
    private(set) var bareFramesSeen = 0
    private(set) var skippedBytes = 0
    private(set) var videoPacketsSeen = 0
    private(set) var videoBytesSeen = 0
    private(set) var videoAnnexBHits = 0
    private(set) var firstVideoSample: [UInt8]?
    private(set) var firstAnnexBSample: [UInt8]?

    private let maxEnvelopePayload = 8192
    private var buffer = [UInt8]()

    mutating func feed(_ bytes: [UInt8], onVideo: (([UInt8]) -> Void)? = nil) -> [DUMLResponse] {
        buffer.append(contentsOf: bytes)
        var responses = [DUMLResponse]()

        var index = 0
        scan: while index < buffer.count {
            let remaining = buffer.count - index
            guard buffer[index] == 0x55 else {
                index += 1
                skippedBytes += 1
                continue
            }

            // RCLink 55 CC envelope
            if remaining >= 2, buffer[index + 1] == 0xCC {
                guard remaining >= RCLinkEnvelope.headerLength else { break scan }
                let len = Int(buffer[index + 4])
                    | (Int(buffer[index + 5]) << 8)
                    | (Int(buffer[index + 6]) << 16)
                    | (Int(buffer[index + 7]) << 24)
                guard len > 0, len <= maxEnvelopePayload else {
                    index += 1
                    skippedBytes += 1
                    continue
                }
                guard remaining >= RCLinkEnvelope.headerLength + len else { break scan }
                let route = [buffer[index + 2], buffer[index + 3]]
                envelopesSeen += 1
                let inner = Array(buffer[(index + RCLinkEnvelope.headerLength)..<(index + RCLinkEnvelope.headerLength + len)])
                if route == [0x4A, 0x57] {
                    videoPacketsSeen += 1
                    videoBytesSeen += inner.count
                    if firstVideoSample == nil {
                        firstVideoSample = Array(inner.prefix(32))
                    }
                    if let hitOffset = Self.findAnnexBStartCode(in: inner) {
                        videoAnnexBHits += 1
                        if firstAnnexBSample == nil {
                            let end = min(inner.count, hitOffset + 24)
                            firstAnnexBSample = Array(inner[hitOffset..<end])
                        }
                    }
                    onVideo?(inner)
                } else {
                    let found = Self.extractDUMLFrames(from: inner)
                    if !found.isEmpty, inner.first == 0x55 {
                        lastCommandRoute = route
                    }
                    responses.append(contentsOf: found)
                }
                index += RCLinkEnvelope.headerLength + len
                continue
            }

            // Bare DUML frame
            guard remaining >= 4 else { break scan }
            let length = Int(buffer[index + 1]) | (Int(buffer[index + 2] & 0x03) << 8)
            guard length >= 13, length <= DUMLCodec.maxFrameLength else {
                index += 1
                skippedBytes += 1
                continue
            }
            let header = [buffer[index], buffer[index + 1], buffer[index + 2]]
            guard DUMLCodec.crc8(header, from: 0, to: 3) == buffer[index + 3] else {
                index += 1
                skippedBytes += 1
                continue
            }
            guard remaining >= length else { break scan }
            let raw = Array(buffer[index..<(index + length)])
            if let decoded = DUMLResponse(rawFrame: raw) {
                responses.append(decoded)
                bareFramesSeen += 1
                index += length
            } else {
                index += 1
                skippedBytes += 1
            }
        }

        if index > 0 {
            buffer.removeFirst(index)
        }
        if buffer.count > 64 * 1024 {
            buffer.removeFirst(buffer.count - 16 * 1024)
        }
        return responses
    }

    static func findAnnexBStartCode(in data: [UInt8]) -> Int? {
        guard data.count >= 5 else { return nil }
        for i in 0..<(data.count - 4) {
            if data[i] == 0x00, data[i + 1] == 0x00, data[i + 2] == 0x00, data[i + 3] == 0x01 {
                return i
            }
        }
        return nil
    }

    static func extractDUMLFrames(from data: [UInt8]) -> [DUMLResponse] {
        var out = [DUMLResponse]()
        var i = 0
        while i + 13 <= data.count {
            guard data[i] == 0x55 else { i += 1; continue }
            let length = Int(data[i + 1]) | (Int(data[i + 2] & 0x03) << 8)
            guard length >= 13, i + length <= data.count else { i += 1; continue }
            let slice = Array(data[i..<(i + length)])
            if let decoded = DUMLResponse(rawFrame: slice) {
                out.append(decoded)
                i += length
            } else {
                i += 1
            }
        }
        return out
    }
}

// MARK: - Keepalive

enum LinkKeepalive {
    static let intervalSeconds: TimeInterval = 0.5

    /// General version/ping request (cmdSet 0x00, cmdId 0x01) to RC (0x06) and FC (0x03).
    static func frames(framing: LinkFraming, route: [UInt8]) -> [[UInt8]] {
        let targets: [UInt8] = [0x06, 0x03]
        return targets.map { dst in
            let frame = DUMLFrame(sender: 0x02, receiver: dst, cmdType: 0x40, cmdSet: 0x00, cmdId: 0x01)
            return RCLinkEnvelope.encode(DUMLCodec.encode(frame), framing: framing, route: route)
        }
    }
}
