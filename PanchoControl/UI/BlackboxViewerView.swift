import Charts
import SwiftUI

struct BlackboxParsedRow: Identifiable, Sendable {
    let id: Int
    let monoSeconds: Double
    let altitudeMeters: Double
    let speedMs: Double
    let crossTrackMeters: Double
    let sentPitch: Double
    let sentRoll: Double
    let batteryPercent: Int?
    let glitchRejected: Bool
    let failsafe: String
}

/// On-device 20 Hz Blackbox CSV telemetry analyzer powered by Swift Charts.
struct BlackboxViewerView: View {
    @Bindable var controller: PanchoController
    @Environment(\.dismiss) private var dismiss

    @State private var sessions: [URL] = []
    @State private var selectedURL: URL?
    @State private var rows: [BlackboxParsedRow] = []
    @State private var selectedMetric: ChartMetric = .altitude

    enum ChartMetric: String, CaseIterable, Identifiable {
        case altitude = "Altura (m)"
        case crossTrack = "Cross-Track (m)"
        case sticks = "Sticks (P/R)"
        case battery = "Batería (%)"

        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            Group {
                if sessions.isEmpty {
                    ContentUnavailableView(
                        "Sin registros Blackbox 20 Hz",
                        systemImage: "waveform.path.ecg",
                        description: Text("Cuando ejecutes una misión, aquí verás las gráficas de altura, cross-track, sticks y batería a 20 Hz.")
                    )
                } else {
                    VStack(spacing: 12) {
                        // Session picker + metric selector
                        HStack(spacing: 10) {
                            Picker("Vuelo", selection: $selectedURL) {
                                ForEach(sessions, id: \.self) { url in
                                    Text(url.deletingPathExtension().lastPathComponent)
                                        .tag(Optional(url))
                                }
                            }
                            .pickerStyle(.menu)

                            Spacer()

                            Picker("Métrica", selection: $selectedMetric) {
                                ForEach(ChartMetric.allCases) { m in
                                    Text(m.rawValue).tag(m)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 420)
                        }
                        .padding(.horizontal, 14)

                        // KPI strip
                        kpiStrip
                            .padding(.horizontal, 14)

                        // Interactive Swift Chart
                        chartContent
                            .frame(maxHeight: .infinity)
                            .padding(14)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .padding(.horizontal, 14)
                            .padding(.bottom, 12)
                    }
                    .padding(.top, 8)
                }
            }
            .navigationTitle("Blackbox 20 Hz")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if let url = selectedURL {
                        ShareLink(item: url) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Button(role: .destructive) {
                            controller.flightCore.blackbox.deleteSession(at: url)
                            reloadSessions()
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                }
            }
            .onAppear { reloadSessions() }
            .onChange(of: selectedURL) { _, newURL in
                if let newURL { loadCSV(from: newURL) }
            }
        }
    }

    private var kpiStrip: some View {
        let duration = rows.last?.monoSeconds ?? 0
        let maxAlt = rows.map(\.altitudeMeters).max() ?? 0
        let maxXTrack = rows.map { abs($0.crossTrackMeters) }.max() ?? 0
        let glitches = rows.filter(\.glitchRejected).count

        return HStack(spacing: 10) {
            kpiCard(title: "Duración", value: String(format: "%.1f s", duration))
            kpiCard(title: "Muestras", value: "\(rows.count)")
            kpiCard(title: "Alt. Máx", value: String(format: "%.1f m", maxAlt))
            kpiCard(title: "Máx Cross-Track", value: String(format: "%.2f m", maxXTrack))
            kpiCard(title: "Glitches filt.", value: "\(glitches)")
        }
    }

    private func kpiCard(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var chartContent: some View {
        if rows.isEmpty {
            ContentUnavailableView("Archivo vacío", systemImage: "chart.xyaxis.line")
        } else {
            switch selectedMetric {
            case .altitude:
                Chart(rows) { row in
                    LineMark(
                        x: .value("Tiempo (s)", row.monoSeconds),
                        y: .value("Altura (m)", row.altitudeMeters)
                    )
                    .foregroundStyle(.cyan)
                }
                .chartXAxisLabel("Tiempo (s)")
                .chartYAxisLabel("Altura (m)")

            case .crossTrack:
                Chart(rows) { row in
                    LineMark(
                        x: .value("Tiempo (s)", row.monoSeconds),
                        y: .value("Error Lateral (m)", row.crossTrackMeters)
                    )
                    .foregroundStyle(.orange)
                }
                .chartXAxisLabel("Tiempo (s)")
                .chartYAxisLabel("Cross-Track (m)")

            case .sticks:
                Chart(rows) { row in
                    LineMark(
                        x: .value("Tiempo (s)", row.monoSeconds),
                        y: .value("Pitch", row.sentPitch),
                        series: .value("Eje", "Pitch")
                    )
                    .foregroundStyle(.blue)
                    LineMark(
                        x: .value("Tiempo (s)", row.monoSeconds),
                        y: .value("Roll", row.sentRoll),
                        series: .value("Eje", "Roll")
                    )
                    .foregroundStyle(.green)
                }
                .chartYScale(domain: -1...1)
                .chartXAxisLabel("Tiempo (s)")
                .chartYAxisLabel("Stick [-1, +1]")

            case .battery:
                let batRows = rows.compactMap { r -> (Double, Int)? in
                    guard let b = r.batteryPercent else { return nil }
                    return (r.monoSeconds, b)
                }
                Chart(batRows, id: \.0) { item in
                    LineMark(
                        x: .value("Tiempo (s)", item.0),
                        y: .value("Batería (%)", item.1)
                    )
                    .foregroundStyle(.green)
                }
                .chartYScale(domain: 0...100)
                .chartXAxisLabel("Tiempo (s)")
                .chartYAxisLabel("Batería (%)")
            }
        }
    }

    private func reloadSessions() {
        sessions = controller.flightCore.blackbox.listSessionURLs()
        selectedURL = sessions.first
        if let first = selectedURL {
            loadCSV(from: first)
        } else {
            rows = []
        }
    }

    private func loadCSV(from url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            rows = []
            return
        }
        let lines = text.split(separator: "\n").dropFirst()
        // Downsample lightly if > 1200 rows so Swift Charts stays 60 fps
        let step = max(1, lines.count / 1200)
        var parsed = [BlackboxParsedRow]()
        parsed.reserveCapacity(min(lines.count, 1200))

        for (idx, line) in lines.enumerated() where idx % step == 0 {
            let cols = line.split(separator: ",", omittingEmptySubsequences: false)
            guard cols.count >= 28 else { continue }
            let mono = Double(cols[0]) ?? 0
            let alt = Double(cols[3]) ?? 0
            let vx = Double(cols[4]) ?? 0
            let vy = Double(cols[5]) ?? 0
            let bat = Int(cols[11])
            let xtrack = Double(cols[15]) ?? 0
            let sentR = Double(cols[21]) ?? 0
            let sentP = Double(cols[22]) ?? 0
            let fs = String(cols[25])
            let glitch = (cols[27] == "1")
            parsed.append(BlackboxParsedRow(
                id: idx,
                monoSeconds: mono,
                altitudeMeters: alt,
                speedMs: (vx * vx + vy * vy).squareRoot(),
                crossTrackMeters: xtrack,
                sentPitch: sentP,
                sentRoll: sentR,
                batteryPercent: bat,
                glitchRejected: glitch,
                failsafe: fs
            ))
        }
        rows = parsed
    }
}
