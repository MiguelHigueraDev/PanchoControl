import Foundation

/// Single 20 Hz flight data frame written to the Blackbox CSV.
struct BlackboxSample: Sendable {
    let monotonicSeconds: Double
    let telemetry: DroneTelemetry
    let waypointIndex: Int
    let horizontalDistanceMeters: Double
    let crossTrackErrorMeters: Double
    let altitudeErrorMeters: Double
    let computedStick: StickInput
    let sentStick: StickInput
    let failsafeCode: String
    let stateLabel: String
    let glitchRejected: Bool
}

/// Asynchronous 20 Hz Flight Data Recorder (CSV) running on a dedicated I/O queue
/// so disk writes never block the real-time flight control loop.
final class BlackboxRecorder: @unchecked Sendable {
    static let csvHeader = "mono_s,lat,lon,alt_m,vx,vy,vz,pitch_deg,roll_deg,yaw_deg,sats,bat_pct,mode_hex,wp_idx,dist_m,xtrack_m,alt_err_m,raw_r,raw_p,raw_t,raw_y,sent_r,sent_p,sent_t,sent_y,failsafe,state,glitch\n"

    private let ioQueue = DispatchQueue(label: "com.panchocontrol.blackbox.io", qos: .utility)
    private let baseDirectory: URL
    private let maxRetainedFiles = 20
    private let startTimeBox = LockedValue<TimeInterval>(ProcessInfo.processInfo.systemUptime)
    private let activeURLBox = LockedValue<URL?>(nil)
    private let sampleCountBox = LockedValue<Int>(0)
    private var fileHandle: FileHandle?
    private var pendingBuffer = Data()
    private let flushThresholdBytes = 4096

    var currentFileURL: URL? { activeURLBox.value }
    var sampleCount: Int { sampleCountBox.value }

    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.baseDirectory = docs.appendingPathComponent("PanchoControlBlackbox", isDirectory: true)
        }
    }

    /// Starts a new Blackbox CSV session (safe to call from any thread).
    func startSession(missionName: String) {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        startTimeBox.value = nowUptime
        sampleCountBox.value = 0

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let stamp = formatter.string(from: Date())
        let safeName = missionName
            .replacingOccurrences(of: " ", with: "_")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-")).inverted)
            .joined()
        let prefix = safeName.isEmpty ? "flight" : String(safeName.prefix(24))
        let url = baseDirectory.appendingPathComponent("blackbox_\(prefix)_\(stamp).csv")
        activeURLBox.value = url

        ioQueue.async { [weak self] in
            guard let self else { return }
            self.closeHandleLocked()
            try? FileManager.default.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data(Self.csvHeader.utf8))
            self.fileHandle = try? FileHandle(forWritingTo: url)
            _ = try? self.fileHandle?.seekToEnd()
            self.pendingBuffer.removeAll(keepingCapacity: true)
            self.pruneOldFilesLocked()
        }
    }

    /// Appends a single 20 Hz sample asynchronously.
    func record(_ sample: BlackboxSample) {
        guard activeURLBox.value != nil else { return }
        let t = sample.telemetry
        let relTime = max(0, sample.monotonicSeconds - startTimeBox.value)
        let satsStr = t.gpsSatellites.map(String.init) ?? ""
        let batStr = t.batteryPercent.map(String.init) ?? ""
        let safeState = sample.stateLabel.replacingOccurrences(of: ",", with: ";")
        let line = String(
            format: "%.3f,%.7f,%.7f,%.2f,%.2f,%.2f,%.2f,%.1f,%.1f,%.1f,%@,%@,0x%02X,%d,%.2f,%.2f,%.2f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%@,%@,%d\n",
            relTime,
            t.latitude, t.longitude, t.relativeAltitude,
            t.vx, t.vy, t.vz,
            t.pitch, t.roll, t.heading360,
            satsStr, batStr, t.flightStateCode,
            sample.waypointIndex,
            sample.horizontalDistanceMeters, sample.crossTrackErrorMeters, sample.altitudeErrorMeters,
            sample.computedStick.roll, sample.computedStick.pitch, sample.computedStick.throttle, sample.computedStick.yaw,
            sample.sentStick.roll, sample.sentStick.pitch, sample.sentStick.throttle, sample.sentStick.yaw,
            sample.failsafeCode, safeState,
            sample.glitchRejected ? 1 : 0
        )
        sampleCountBox.withLock { $0 += 1 }
        let bytes = Data(line.utf8)
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.pendingBuffer.append(bytes)
            if self.pendingBuffer.count >= self.flushThresholdBytes {
                self.flushLocked()
            }
        }
    }

    /// Flushes any buffered CSV rows and closes the file handle.
    func stopSession(waitForFlush: Bool = false) {
        let block = { [weak self] in
            guard let self else { return }
            self.flushLocked()
            self.closeHandleLocked()
        }
        if waitForFlush {
            ioQueue.sync(execute: block)
        } else {
            ioQueue.async(execute: block)
        }
    }

    /// Returns all saved Blackbox CSV sessions sorted newest first.
    func listSessionURLs() -> [URL] {
        ioQueue.sync { flushLocked() }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        )) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "csv" }
            .sorted {
                let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d0 > d1
            }
    }

    func deleteSession(at url: URL) {
        ioQueue.sync {
            if activeURLBox.value == url {
                flushLocked()
                closeHandleLocked()
                activeURLBox.value = nil
            }
            try? FileManager.default.removeItem(at: url)
        }
    }

    func latestExportURL() -> URL? {
        ioQueue.sync {
            flushLocked()
        }
        if let active = activeURLBox.value, FileManager.default.fileExists(atPath: active.path) {
            return active
        }
        return listSessionURLs().first
    }

    private func pruneOldFilesLocked() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        )) ?? []
        let sorted = files
            .filter { $0.pathExtension.lowercased() == "csv" }
            .sorted {
                let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d0 > d1
            }
        if sorted.count > maxRetainedFiles {
            for old in sorted.dropFirst(maxRetainedFiles) {
                try? FileManager.default.removeItem(at: old)
            }
        }
    }

    private func flushLocked() {
        guard !pendingBuffer.isEmpty, let fh = fileHandle else { return }
        _ = try? fh.write(contentsOf: pendingBuffer)
        pendingBuffer.removeAll(keepingCapacity: true)
    }

    private func closeHandleLocked() {
        try? fileHandle?.close()
        fileHandle = nil
    }
}
