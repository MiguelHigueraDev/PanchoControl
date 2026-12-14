import ExternalAccessory
import Foundation

// MARK: - Transport Abstraction

struct MFiAccessorySummary: Sendable, Identifiable, Equatable {
    let id: Int
    let name: String
    let manufacturer: String
    let modelNumber: String
    let serialNumber: String
    let firmwareRevision: String
    let protocolStrings: [String]

    init(accessory: EAAccessory) {
        self.id = Int(accessory.connectionID)
        self.name = accessory.name
        self.manufacturer = accessory.manufacturer
        self.modelNumber = accessory.modelNumber
        self.serialNumber = accessory.serialNumber
        self.firmwareRevision = accessory.firmwareRevision
        self.protocolStrings = accessory.protocolStrings
    }
}

struct TransportStats: Sendable, Equatable {
    var bytesRead = 0
    var framesDecoded = 0
    var osdFramesDecoded = 0
    var videoPackets = 0
    var videoBytes = 0
    var videoAnnexBHits = 0
    var bytesQueued = 0
    var bytesWritten = 0
    var droppedStickFrames = 0
}

enum MFiTransportError: LocalizedError {
    case noControllerConnected
    case noMatchingProtocol([String])
    case sessionRefused(String)

    var errorDescription: String? {
        switch self {
        case .noControllerConnected:
            return "No se detectó el control RC-N3. Conecta el iPhone al puerto USB superior del control."
        case .noMatchingProtocol(let advertised):
            return "El control no anuncia ningún protocolo declarado en Info.plist (\(advertised.joined(separator: ", ")))."
        case .sessionRefused(let proto):
            return "iOS rechazó la sesión MFi para \(proto). Cierra DJI Fly por completo e inténtalo de nuevo."
        }
    }
}

protocol DroneTransport: AnyObject, Sendable {
    var name: String { get }
    var isOpen: Bool { get }
    var currentRoute: [UInt8] { get }
    var stats: TransportStats { get }
    var framing: LinkFraming { get set }

    func setFrameListener(_ listener: (@Sendable (DUMLResponse) -> Void)?)
    func setDisconnectListener(_ listener: (@Sendable (String) -> Void)?)
    func start()
    @discardableResult func write(_ bytes: [UInt8]) -> Bool
    @discardableResult func writeLatestStick(_ bytes: [UInt8]) -> Bool
    func close()
}

extension DroneTransport {
    func setDisconnectListener(_ listener: (@Sendable (String) -> Void)?) {}
    @discardableResult func writeLatestStick(_ bytes: [UInt8]) -> Bool {
        write(bytes)
    }
}

// MARK: - Native MFi Transport (RC-N3)

/// Native ExternalAccessory transport for DJI controllers (RC-N3 / RC-N2 / RC-N1).
/// Uses dedicated RX and TX RunLoop threads so high-rate telemetry/video traffic
/// on `com.dji.logiclink` never blocks outbound 20 Hz flight-control packets.
final class MFiTransport: NSObject, DroneTransport, StreamDelegate, @unchecked Sendable {
    static let preferredProtocolOrder = [
        "com.dji.logiclink",
        "com.dji.protocol",
        "com.dji.common",
        "com.dji.fly",
        "com.dji.video",
    ]

    static var declaredProtocols: [String] {
        Bundle.main.object(forInfoDictionaryKey: "UISupportedExternalAccessoryProtocols") as? [String] ?? []
    }

    @MainActor
    static func connectedAccessories() -> [MFiAccessorySummary] {
        EAAccessoryManager.shared().connectedAccessories.map(MFiAccessorySummary.init(accessory:))
    }

    @MainActor
    static func findDJIController() -> EAAccessory? {
        let all = EAAccessoryManager.shared().connectedAccessories
        if let dji = all.first(where: { $0.manufacturer.uppercased().contains("DJI") }) {
            return dji
        }
        return all.first { acc in
            acc.protocolStrings.contains { $0.lowercased().hasPrefix("com.dji") }
        }
    }

    static func rankedProtocols(for accessory: EAAccessory) -> [String] {
        let declared = Set(declaredProtocols)
        let openable = accessory.protocolStrings.filter { declared.contains($0) }
        return openable.sorted { lhs, rhs in
            let lIdx = preferredProtocolOrder.firstIndex(of: lhs) ?? preferredProtocolOrder.count
            let rIdx = preferredProtocolOrder.firstIndex(of: rhs) ?? preferredProtocolOrder.count
            return lIdx < rIdx
        }
    }

    let name: String
    let protocolString: String
    let summary: MFiAccessorySummary

    private let session: EASession
    private let running = LockedValue(false)
    /// Bounded FIFO for discrete commands & keepalives.
    private let outBuffer = LockedValue([UInt8]())
    /// Single-slot latest-wins buffer for 20 Hz virtual stick frames (stale sticks are overwritten, never queued).
    private let latestStickFrame = LockedValue<[UInt8]?>(nil)
    private let maxOutBufferBytes = 16_384
    private let routeBox = LockedValue(RCLinkEnvelope.defaultRoute)
    private let framingBox = LockedValue(LinkFraming.rclink)
    private let statsBox = LockedValue(TransportStats())
    private let listenerBox = LockedValue<(@Sendable (DUMLResponse) -> Void)?>(nil)
    private let videoListenerBox = LockedValue<(@Sendable ([UInt8]) -> Void)?>(nil)
    private let disconnectListenerBox = LockedValue<(@Sendable (String) -> Void)?>(nil)
    private let logBox = LockedValue<(@Sendable (LogCategory, String) -> Void)?>(nil)

    private var parser = DUMLStreamParser()
    private var loggedVideoHeader = false
    private var loggedAnnexBHeader = false
    private var keepaliveCount = 0
    private var rxThread: Thread?
    private var txThread: Thread?
    private var keepaliveTimer: Timer?

    var isOpen: Bool { running.value }
    var currentRoute: [UInt8] { routeBox.value }
    var stats: TransportStats { statsBox.value }
    var framing: LinkFraming {
        get { framingBox.value }
        set { framingBox.value = newValue }
    }

    init(accessory: EAAccessory, preferredProtocol: String? = nil) throws {
        let candidates: [String]
        if let preferredProtocol, !preferredProtocol.isEmpty, accessory.protocolStrings.contains(preferredProtocol) {
            candidates = [preferredProtocol]
        } else {
            candidates = Self.rankedProtocols(for: accessory)
        }
        guard !candidates.isEmpty else {
            throw MFiTransportError.noMatchingProtocol(accessory.protocolStrings)
        }

        var opened: (EASession, String)?
        for proto in candidates {
            if let s = EASession(accessory: accessory, forProtocol: proto),
               s.inputStream != nil, s.outputStream != nil {
                opened = (s, proto)
                break
            }
        }
        guard let (session, proto) = opened else {
            throw MFiTransportError.sessionRefused(candidates.joined(separator: ", "))
        }

        self.session = session
        self.protocolString = proto
        self.summary = MFiAccessorySummary(accessory: accessory)
        let model = accessory.modelNumber.isEmpty ? accessory.name : accessory.modelNumber
        self.name = "\(accessory.manufacturer) \(model) [\(proto)]"
        super.init()
    }

    func setFrameListener(_ listener: (@Sendable (DUMLResponse) -> Void)?) {
        listenerBox.value = listener
    }

    func setVideoListener(_ listener: (@Sendable ([UInt8]) -> Void)?) {
        videoListenerBox.value = listener
    }

    func setDisconnectListener(_ listener: (@Sendable (String) -> Void)?) {
        disconnectListenerBox.value = listener
    }

    func setLogHandler(_ handler: (@Sendable (LogCategory, String) -> Void)?) {
        logBox.value = handler
    }

    private func emitLog(_ category: LogCategory, _ message: String) {
        logBox.value?(category, message)
    }

    func start() {
        guard !running.value else { return }
        running.value = true

        let rx = Thread(target: self, selector: #selector(rxMain), object: nil)
        rx.name = "PanchoControl-MFi-RX"
        rx.qualityOfService = .userInitiated
        rxThread = rx

        let tx = Thread(target: self, selector: #selector(txMain), object: nil)
        tx.name = "PanchoControl-MFi-TX"
        tx.qualityOfService = .userInitiated
        txThread = tx

        rx.start()
        tx.start()
    }

    @discardableResult
    func write(_ bytes: [UInt8]) -> Bool {
        guard running.value, !bytes.isEmpty else { return false }
        outBuffer.withLock { buf in
            if buf.count + bytes.count > maxOutBufferBytes {
                let overflow = (buf.count + bytes.count) - maxOutBufferBytes
                buf.removeFirst(min(overflow, buf.count))
            }
            buf.append(contentsOf: bytes)
        }
        statsBox.withLock { $0.bytesQueued += bytes.count }
        if let txThread, !txThread.isFinished {
            perform(#selector(pumpOutput), on: txThread, with: nil, waitUntilDone: false)
        }
        return true
    }

    /// Latest-wins TX path for high-rate stick frames: overwrites any unsent stick frame
    /// instead of queueing stale commands when MFi TX experiences backpressure.
    @discardableResult
    func writeLatestStick(_ bytes: [UInt8]) -> Bool {
        guard running.value, !bytes.isEmpty else { return false }
        let replaced = latestStickFrame.withLock { slot -> Bool in
            let hadPending = (slot != nil)
            slot = bytes
            return hadPending
        }
        statsBox.withLock {
            $0.bytesQueued += bytes.count
            if replaced { $0.droppedStickFrames += 1 }
        }
        if let txThread, !txThread.isFinished {
            perform(#selector(pumpOutput), on: txThread, with: nil, waitUntilDone: false)
        }
        return true
    }

    func close() {
        running.value = false
        latestStickFrame.value = nil
    }

    // MARK: - RX / TX Threads

    @objc private func rxMain() {
        let loop = RunLoop.current
        loop.add(Port(), forMode: .default)
        guard let input = session.inputStream else {
            running.value = false
            return
        }
        input.delegate = self
        input.schedule(in: loop, forMode: .default)
        input.open()

        while running.value && !Thread.current.isCancelled {
            loop.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1))
        }

        input.delegate = nil
        input.close()
        input.remove(from: loop, forMode: .default)
    }

    @objc private func txMain() {
        let loop = RunLoop.current
        loop.add(Port(), forMode: .default)
        guard let output = session.outputStream else {
            running.value = false
            return
        }
        output.delegate = self
        output.schedule(in: loop, forMode: .default)
        output.open()

        let timer = Timer(
            fireAt: Date(timeIntervalSinceNow: LinkKeepalive.intervalSeconds),
            interval: LinkKeepalive.intervalSeconds,
            target: self,
            selector: #selector(sendKeepalive),
            userInfo: nil,
            repeats: true
        )
        loop.add(timer, forMode: .default)
        keepaliveTimer = timer

        while running.value && !Thread.current.isCancelled {
            loop.run(mode: .default, before: Date(timeIntervalSinceNow: 0.025))
            pumpOutput()
        }

        timer.invalidate()
        keepaliveTimer = nil
        output.delegate = nil
        output.close()
        output.remove(from: loop, forMode: .default)
        outBuffer.value = []
        latestStickFrame.value = nil
    }

    @objc private func sendKeepalive() {
        guard running.value else { return }
        let frames = LinkKeepalive.frames(framing: framingBox.value, route: routeBox.value)
        for f in frames {
            outBuffer.withLock { $0.append(contentsOf: f) }
            statsBox.withLock { $0.bytesQueued += f.count }
        }
        keepaliveCount += 1
        if keepaliveCount == 1 || keepaliveCount % 20 == 0 {
            emitLog(.tx, "Keepalive #\(keepaliveCount) activo (0.5s, route=\(formatHex(routeBox.value)), framing=\(framingBox.value.label))")
        }
        pumpOutput()
    }

    @objc private func pumpOutput() {
        guard running.value, let output = session.outputStream else { return }
        while output.hasSpaceAvailable {
            // Prioritize the latest stick frame (latest-wins) so control latency stays minimal.
            if let stickBytes = latestStickFrame.withLock({ slot -> [UInt8]? in
                let val = slot
                slot = nil
                return val
            }) {
                let written = stickBytes.withUnsafeBufferPointer { ptr -> Int in
                    guard let base = ptr.baseAddress else { return -1 }
                    return output.write(base, maxLength: stickBytes.count)
                }
                if written <= 0 {
                    // Put back only if no newer stick arrived while attempting write
                    latestStickFrame.withLock { if $0 == nil { $0 = stickBytes } }
                    break
                }
                statsBox.withLock { $0.bytesWritten += written }
                if written < stickBytes.count {
                    // Remainder must be sent to avoid corrupting RCLink framing
                    let remainder = Array(stickBytes.dropFirst(written))
                    outBuffer.withLock { $0.insert(contentsOf: remainder, at: 0) }
                    break
                }
                continue
            }

            let chunk = outBuffer.withLock { buf -> [UInt8] in
                buf.isEmpty ? [] : Array(buf.prefix(4096))
            }
            if chunk.isEmpty { break }
            let written = chunk.withUnsafeBufferPointer { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return output.write(base, maxLength: chunk.count)
            }
            if written <= 0 { break }
            outBuffer.withLock { $0.removeFirst(written) }
            statsBox.withLock { $0.bytesWritten += written }
            if written < chunk.count { break }
        }
    }

    // MARK: - StreamDelegate

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        let dir = (aStream is InputStream) ? "RX" : "TX"
        switch eventCode {
        case .openCompleted:
            emitLog(.mfi, "Stream \(dir) abierto correctamente.")
        case .hasBytesAvailable:
            guard let input = aStream as? InputStream else { return }
            readAvailable(from: input)
        case .hasSpaceAvailable:
            pumpOutput()
        case .errorOccurred:
            let errText = aStream.streamError?.localizedDescription ?? "desconocido"
            emitLog(.mfi, "Error en stream \(dir): \(errText)")
            let wasOpen = running.withLock { val -> Bool in
                let prev = val
                val = false
                return prev
            }
            if wasOpen {
                disconnectListenerBox.value?("Error en stream MFi \(dir): \(errText)")
            }
        case .endEncountered:
            emitLog(.mfi, "Stream \(dir) cerrado por el accesorio (endEncountered).")
            let wasOpen = running.withLock { val -> Bool in
                let prev = val
                val = false
                return prev
            }
            if wasOpen {
                disconnectListenerBox.value?("Stream MFi \(dir) cerrado por el control RC-N3")
            }
        default:
            break
        }
    }

    private func readAvailable(from input: InputStream) {
        var scratch = [UInt8](repeating: 0, count: 4096)
        while input.hasBytesAvailable {
            let count = input.read(&scratch, maxLength: scratch.count)
            guard count > 0 else { break }
            let slice = Array(scratch[0..<count])
            let videoCallback = videoListenerBox.value
            let decoded = parser.feed(slice) { videoChunk in
                videoCallback?(videoChunk)
            }
            if !loggedVideoHeader, let sample = parser.firstVideoSample {
                loggedVideoHeader = true
                emitLog(.rx, "🎬 Video (4A 57) detectado! primeros 32B: [\(formatHex(sample, limit: 32))]")
            }
            if !loggedAnnexBHeader, let annexSample = parser.firstAnnexBSample {
                loggedAnnexBHeader = true
                let nalByte = annexSample.count > 4 ? annexSample[4] : 0
                emitLog(.rx, String(format: "🎬 Annex-B (00 00 00 01) encontrado en 4A 57! NAL=0x%02X hex=[%@]",
                                    nalByte, formatHex(annexSample, limit: 24)))
            }
            if let learned = parser.lastCommandRoute, learned != routeBox.value {
                routeBox.value = learned
                emitLog(.rx, "Ruta RCLink aprendida del RC: \(formatHex(learned))")
            }
            let osdCount = decoded.filter {
                $0.cmdSet == OsdDecoder.flycSet && $0.cmdId == OsdDecoder.osdGeneralId
            }.count
            statsBox.withLock {
                $0.bytesRead += count
                $0.framesDecoded += decoded.count
                $0.osdFramesDecoded += osdCount
                $0.videoPackets = parser.videoPacketsSeen
                $0.videoBytes = parser.videoBytesSeen
                $0.videoAnnexBHits = parser.videoAnnexBHits
            }
            if let listener = listenerBox.value {
                for response in decoded {
                    listener(response)
                }
            }
        }
    }
}
