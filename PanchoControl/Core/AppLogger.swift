import Foundation
import UIKit

enum LogCategory: String, Sendable, CaseIterable, Identifiable {
    case mfi = "MFI"
    case rx = "RX"
    case tx = "TX"
    case osd = "OSD"
    case flight = "FLIGHT"
    case mission = "MISSION"
    case route = "ROUTE"
    case safety = "SAFETY"
    case info = "INFO"

    var id: String { rawValue }
}

struct LogEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let category: LogCategory
    let text: String

    func formattedLine(with formatter: DateFormatter) -> String {
        "\(formatter.string(from: timestamp)) [\(category.rawValue)] \(text)"
    }
}

/// Formats byte arrays as uppercase space-separated hex (truncated if long).
func formatHex(_ bytes: [UInt8], limit: Int = 32) -> String {
    let slice = bytes.prefix(limit)
    let hex = slice.map { String(format: "%02X", $0) }.joined(separator: " ")
    if bytes.count > limit {
        return "\(hex) ... (\(bytes.count)B)"
    }
    return hex
}

/// Persists session logs under `Documents/PanchoLogs/` and creates shareable `.log` files.
final class LogExporter: Sendable {
    private let logsDirectory: URL
    private let autoSaveURL: URL
    private let fileLock = NSLock()

    init(directoryURL: URL? = nil) {
        if let directoryURL {
            self.logsDirectory = directoryURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.logsDirectory = docs.appendingPathComponent("PanchoLogs", isDirectory: true)
        }
        self.autoSaveURL = self.logsDirectory.appendingPathComponent("session_latest.log")
        try? FileManager.default.createDirectory(at: self.logsDirectory, withIntermediateDirectories: true)
        try? Data("=== PanchoControl New Session (\(ISO8601DateFormatter().string(from: Date()))) ===\n".utf8)
            .write(to: self.autoSaveURL, options: .atomic)
    }

    /// Crash-safe incremental append to `Documents/PanchoLogs/session_latest.log`.
    func appendLine(_ entry: LogEntry) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let line = entry.formattedLine(with: f) + "\n"
        guard let data = line.data(using: .utf8) else { return }

        fileLock.lock()
        defer { fileLock.unlock() }
        if FileManager.default.fileExists(atPath: autoSaveURL.path),
           let handle = try? FileHandle(forWritingTo: autoSaveURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: autoSaveURL, options: .atomic)
        }
    }

    @MainActor
    func writeExportFile(
        entries: [LogEntry],
        transportName: String,
        framing: LinkFraming,
        stats: TransportStats,
        telemetry: DroneTelemetry,
        seenCommands: [String: Int]
    ) throws -> URL {
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        let fileFormatter = DateFormatter()
        fileFormatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let filename = "PanchoControl_\(fileFormatter.string(from: Date())).log"
        let url = logsDirectory.appendingPathComponent(filename)

        let lineFormatter = DateFormatter()
        lineFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"

        let device = UIDevice.current
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"

        var lines = [String]()
        lines.append("============================================================")
        lines.append("PanchoControl Diagnostic Log")
        lines.append("Generated: \(lineFormatter.string(from: Date()))")
        lines.append("App Version: \(version) | Device: \(device.model) (\(device.systemName) \(device.systemVersion))")
        lines.append("Transport: \(transportName) | Framing: \(framing.label)")
        lines.append("Stats: RX=\(stats.bytesRead)B (\(stats.framesDecoded) frames, \(stats.osdFramesDecoded) OSD) | TX=\(stats.bytesWritten)/\(stats.bytesQueued)B")
        lines.append(String(format: "Last Telemetry: GPS=%.6f,%.6f (valid=%@) Alt=%.1fm Yaw=%.1f° Mode=%@ (0x%02X)",
                            telemetry.latitude, telemetry.longitude,
                            telemetry.hasValidGPS ? "YES" : "NO",
                            telemetry.relativeAltitude, telemetry.heading360,
                            telemetry.flightModeName, telemetry.flightStateCode))

        if !seenCommands.isEmpty {
            lines.append("Discovered DUML (cmdSet/cmdId) counts:")
            for key in seenCommands.keys.sorted() {
                lines.append("  \(key): \(seenCommands[key] ?? 0)")
            }
        }
        lines.append("============================================================")
        lines.append("")

        for entry in entries {
            lines.append(entry.formattedLine(with: lineFormatter))
        }

        let content = lines.joined(separator: "\n") + "\n"
        try Data(content.utf8).write(to: url, options: .atomic)
        return url
    }
}
