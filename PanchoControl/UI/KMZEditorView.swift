import MapKit
import SwiftUI
import UIKit

/// Visual lossless KMZ/KML/WPML editor.
/// Only fields explicitly modified by the user are patched in the XML; every untouched
/// waypoint, WPML actionGroup, gimbal/turn parameter, ExtendedData, and ZIP resource
/// is preserved byte-for-byte.
struct KMZEditorView: View {
    @Bindable var controller: PanchoController
    @State var document: KMZEditableDocument
    var onLoadAndFly: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var selectedWaypointID: UUID?
    @State private var mapTool: MapEditTool = .select
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var showBulkAltAlert = false
    @State private var bulkAltText = "15"
    @State private var exportedURL: URL?
    @State private var showShareSheet = false
    @State private var errorAlertMessage: String?

    enum MapEditTool: String, CaseIterable, Identifiable {
        case select = "Seleccionar"
        case move = "Mover WP"
        case add = "Agregar WP"

        var id: String { rawValue }
    }

    private var selectedIndex: Int? {
        guard let id = selectedWaypointID else { return nil }
        return document.waypoints.firstIndex(where: { $0.id == id })
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let isLandscape = geo.size.width > geo.size.height
                Group {
                    if isLandscape {
                        HStack(spacing: 0) {
                            mapEditorPane
                                .frame(width: geo.size.width * 0.56)
                            Divider()
                            inspectorPane
                                .frame(width: geo.size.width * 0.44)
                        }
                    } else {
                        VStack(spacing: 0) {
                            mapEditorPane
                                .frame(height: geo.size.height * 0.45)
                            Divider()
                            inspectorPane
                        }
                    }
                }
            }
            .navigationTitle("Editor KMZ · \(document.fileName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        bulkAltText = String(Int((document.waypoints.first?.altitudeMeters ?? 15).rounded()))
                        showBulkAltAlert = true
                    } label: {
                        Label("Altura global", systemImage: "arrow.up.arrow.down")
                    }

                    Button {
                        exportKMZ()
                    } label: {
                        Label("Exportar", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        loadIntoFlight()
                    } label: {
                        Label("Volar", systemImage: "paperplane.fill")
                            .bold()
                    }
                    .tint(.blue)
                }
            }
            .onAppear {
                selectedWaypointID = document.waypoints.first?.id
                fitCameraToWaypoints()
            }
            .alert("Aplicar altura a todos los WP", isPresented: $showBulkAltAlert) {
                TextField("Altura (m)", text: $bulkAltText)
                    .keyboardType(.decimalPad)
                Button("Aplicar") {
                    if let v = Double(bulkAltText.replacingOccurrences(of: ",", with: ".")) {
                        document.applyAltitudeToAll(max(2.0, min(120.0, v)))
                    }
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Solo se modificará el campo de altura; el resto de metadatos WPML/KML permanecerá intacto.")
            }
            .alert("Error", isPresented: Binding(
                get: { errorAlertMessage != nil },
                set: { if !$0 { errorAlertMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorAlertMessage ?? "")
            }
            .sheet(isPresented: $showShareSheet) {
                if let exportedURL {
                    KMZShareSheet(items: [exportedURL])
                }
            }
        }
    }

    // MARK: - Left Pane: Interactive Map

    private var mapEditorPane: some View {
        ZStack(alignment: .topLeading) {
            MapReader { proxy in
                Map(position: $cameraPosition) {
                    if document.waypoints.count >= 2 {
                        MapPolyline(coordinates: document.waypoints.map(\.coordinate))
                            .stroke(.cyan, lineWidth: 3)
                    }
                    ForEach(Array(document.waypoints.enumerated()), id: \.element.id) { idx, wp in
                        let isSelected = (wp.id == selectedWaypointID)
                        Annotation(wp.name, coordinate: wp.coordinate) {
                            Button {
                                selectedWaypointID = wp.id
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(wp.isModified ? Color.orange : Color.blue)
                                        .frame(width: isSelected ? 30 : 24, height: isSelected ? 30 : 24)
                                        .overlay(
                                            Circle()
                                                .stroke(isSelected ? Color.yellow : Color.white, lineWidth: isSelected ? 3 : 1.5)
                                        )
                                    Text("\(idx + 1)")
                                        .font(.system(size: isSelected ? 12 : 10, weight: .heavy, design: .rounded))
                                        .foregroundStyle(.white)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .mapStyle(.hybrid(elevation: .realistic))
                .onTapGesture { pt in
                    guard let coord = proxy.convert(pt, from: .local) else { return }
                    switch mapTool {
                    case .select:
                        break
                    case .move:
                        if let id = selectedWaypointID {
                            document.updateCoordinates(id: id, latitude: coord.latitude, longitude: coord.longitude)
                        }
                    case .add:
                        let newID = document.insertWaypoint(at: coord, afterIndex: selectedIndex)
                        selectedWaypointID = newID
                    }
                }
            }

            // Floating map edit tool picker
            VStack(alignment: .leading, spacing: 6) {
                Picker("Herramienta", selection: $mapTool) {
                    ForEach(MapEditTool.allCases) { tool in
                        Text(tool.rawValue).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 300)
                .padding(6)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if mapTool != .select {
                    Text(mapTool == .move ? "Toca el mapa para mover el WP seleccionado" : "Toca el mapa para insertar un nuevo WP (clonando metadatos WPML)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .padding(10)
        }
    }

    // MARK: - Right Pane: Lossless Status + Waypoint Inspector + List

    private var inspectorPane: some View {
        VStack(spacing: 0) {
            // Lossless preservation status bar
            HStack(spacing: 8) {
                Label("Sin pérdida", systemImage: "checkmark.shield.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.green)
                Text("·")
                    .foregroundStyle(.secondary)
                Text("\(document.originalEntries.count) archivo(s) en ZIP")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(document.hasAnyChanges ? "\(document.modifiedCount) mod." : "Original intacto")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(document.hasAnyChanges ? .orange : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((document.hasAnyChanges ? Color.orange : Color.secondary).opacity(0.14), in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemBackground))

            Divider()

            // Selected Waypoint Editor
            if let idx = selectedIndex {
                let wp = document.waypoints[idx]
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("WP \(idx + 1) · \(wp.name)")
                            .font(.subheadline.weight(.bold))
                        if wp.isModified {
                            Text("Modificado")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.16), in: Capsule())
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            Button {
                                document.moveWaypoint(at: idx, offset: -1)
                            } label: {
                                Image(systemName: "arrow.up")
                            }
                            .disabled(idx == 0)

                            Button {
                                document.moveWaypoint(at: idx, offset: 1)
                            } label: {
                                Image(systemName: "arrow.down")
                            }
                            .disabled(idx >= document.waypoints.count - 1)

                            Button(role: .destructive) {
                                document.deleteWaypoint(at: idx)
                                selectedWaypointID = document.waypoints.first?.id
                            } label: {
                                Image(systemName: "trash")
                            }
                            .disabled(document.waypoints.count <= 1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    Text(String(format: "GPS: %.6f, %.6f", wp.latitude, wp.longitude))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                    // Altitude slider (only marks dirtyAltitude when moved)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Altura")
                                .font(.caption.weight(.semibold))
                            Spacer()
                            Text(String(format: "%.1f m", wp.altitudeMeters))
                                .font(.caption.weight(.bold).monospacedDigit())
                        }
                        Slider(
                            value: Binding(
                                get: { document.waypoints[idx].altitudeMeters },
                                set: { document.updateAltitude(id: wp.id, meters: $0) }
                            ),
                            in: 2...120,
                            step: 0.5
                        )
                    }

                    // Speed slider (optional)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Velocidad")
                                .font(.caption.weight(.semibold))
                            Spacer()
                            Text(wp.speedMs.map { String(format: "%.1f m/s", $0) } ?? "Original del KMZ")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(wp.speedMs == nil ? .secondary : .primary)
                        }
                        Slider(
                            value: Binding(
                                get: { document.waypoints[idx].speedMs ?? 2.5 },
                                set: { document.updateSpeed(id: wp.id, speedMs: $0) }
                            ),
                            in: 0.5...8.0,
                            step: 0.5
                        )
                    }

                    // Gimbal Pitch (only shown if present in WPML)
                    if let pitch = wp.gimbalPitchDegrees {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Gimbal Pitch")
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Text(String(format: "%.0f°", pitch))
                                    .font(.caption.weight(.bold).monospacedDigit())
                            }
                            Slider(
                                value: Binding(
                                    get: { document.waypoints[idx].gimbalPitchDegrees ?? pitch },
                                    set: { document.updateGimbalPitch(id: wp.id, degrees: $0) }
                                ),
                                in: -90...30,
                                step: 5
                            )
                        }
                    }
                }
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground))

                Divider()
            }

            // Waypoints List
            List(Array(document.waypoints.enumerated()), id: \.element.id) { idx, wp in
                Button {
                    selectedWaypointID = wp.id
                } label: {
                    HStack(spacing: 10) {
                        Text("\(idx + 1)")
                            .font(.caption.weight(.heavy).monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(wp.isModified ? Color.orange : Color.blue, in: Circle())

                        VStack(alignment: .leading, spacing: 2) {
                            Text(wp.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(String(format: "%.1fm · %.5f, %.5f", wp.altitudeMeters, wp.latitude, wp.longitude))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if wp.id == selectedWaypointID {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.blue)
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    // MARK: - Actions

    private func fitCameraToWaypoints() {
        let coords = document.waypoints.map(\.coordinate)
        guard !coords.isEmpty else { return }
        let lats = coords.map(\.latitude)
        let lons = coords.map(\.longitude)
        let centerLat = ((lats.min() ?? 0) + (lats.max() ?? 0)) / 2
        let centerLon = ((lons.min() ?? 0) + (lons.max() ?? 0)) / 2
        let spanLat = max(0.0012, ((lats.max() ?? 0) - (lats.min() ?? 0)) * 1.6)
        let spanLon = max(0.0012, ((lons.max() ?? 0) - (lons.min() ?? 0)) * 1.6)
        cameraPosition = .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon),
            span: MKCoordinateSpan(latitudeDelta: spanLat, longitudeDelta: spanLon)
        ))
    }

    private func exportKMZ() {
        do {
            exportedURL = try document.writeExportTempFile()
            showShareSheet = true
            controller.log("📦 KMZ editado sin pérdida exportado: \(exportedURL?.lastPathComponent ?? "") (\(document.modifiedCount) mod.)", category: .route)
        } catch {
            errorAlertMessage = error.localizedDescription
        }
    }

    private func loadIntoFlight() {
        do {
            let plan = try document.toMissionPlan()
            controller.loadGeneratedMission(plan, saveToLibrary: false)
            onLoadAndFly()
            dismiss()
        } catch {
            errorAlertMessage = error.localizedDescription
        }
    }
}

private struct KMZShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
