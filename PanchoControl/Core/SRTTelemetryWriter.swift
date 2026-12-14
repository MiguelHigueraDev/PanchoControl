import Foundation

/// Writes a DJI-style `.srt` telemetry subtitle sidecar alongside each recorded `.mp4` video,
/// logging live GPS, altitude, speed, home distance, satellites, battery, and flight mode at 2 Hz.
final class SRTTelemetryWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var srtURL: URL?
    private var startUptime: TimeInterval = 0
    private var lastSampleUptime: TimeInterval = 0
    private var cueIndex: Int = 0
    private var content: String = ""

    var activeURL: URL? {
        lock.lock(); defer { lock.unlock() }
        return srtURL
    }

    func start(forVideoURL videoURL: URL) {
        lock.lock()
        defer { lock.unlock() }
        srtURL = videoURL.deletingPathExtension().appendingPathExtension("srt")
        startUptime = ProcessInfo.processInfo.systemUptime
        lastSampleUptime = 0
        cueIndex = 0
        content = ""
    }

    /// Samples telemetry at ~2 Hz (every 0.5 s) while recording.
    func append(telemetry: DroneTelemetry, distanceToHomeMeters: Double?) {
        lock.lock()
        defer { lock.unlock() }
        guard srtURL != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if lastSampleUptime > 0 && (now - lastSampleUptime) < 0.48 {
            return
        }
        let elapsedStart = max(0, now - startUptime)
        let elapsedEnd = elapsedStart + 0.5
        lastSampleUptime = now
        cueIndex += 1

        let homeStr = distanceToHomeMeters.map { String(format: "%.0fm", $0) } ?? "--"
        let satsStr = telemetry.gpsSatellites.map(String.init) ?? "--"
        let batStr = telemetry.batteryPercent.map { "\($0)%" } ?? "--"
        let gpsStr = telemetry.hasValidGPS
            ? String(format: "%.6f, %.6f", telemetry.latitude, telemetry.longitude)
            : "NO_GPS"

        let block = """
        \(cueIndex)
        \(Self.formatSRTTime(elapsedStart)) --> \(Self.formatSRTTime(elapsedEnd))
        GPS: \(gpsStr) | ALT: \(String(format: "%.1fm", telemetry.relativeAltitude)) | VEL: \(String(format: "%.1fm/s", telemetry.horizontalSpeedMs))
        HOME: \(homeStr) | SAT: \(satsStr) | BAT: \(batStr) | MODE: \(telemetry.flightModeName)

        """
        content.append(block)
        content.append("\n")
    }

    @discardableResult
    func finish() -> URL? {
        lock.lock()
        let url = srtURL
        let finalText = content
        srtURL = nil
        content = ""
        lock.unlock()

        guard let url, !finalText.isEmpty else { return nil }
        do {
            try finalText.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    static func formatSRTTime(_ seconds: Double) -> String {
        let totalMs = max(0, Int((seconds * 1000.0).rounded()))
        let ms = totalMs % 1000
        let totalSec = totalMs / 1000
        let s = totalSec % 60
        let m = (totalSec / 60) % 60
        let h = totalSec / 3600
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }
}
