import SwiftUI
import UIKit

// MARK: - Scratch Interlocking Block Shapes

/// Classic Scratch "Hat" block (start of route): rounded dome on top, interlocking tab on bottom.
struct ScratchHatShape: Shape {
    var cornerRadius: CGFloat = 12
    var notchOffset: CGFloat = 24
    var notchWidth: CGFloat = 26
    var notchDepth: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = cornerRadius
        let nStart = notchOffset
        let nEnd = notchOffset + notchWidth
        let bottomY = rect.maxY - notchDepth

        // Dome curve on top-left to top-right
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + 12))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + 120, y: rect.minY + 6),
            control: CGPoint(x: rect.minX + 55, y: rect.minY - 6)
        )
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY + 6))
        p.addArc(
            center: CGPoint(x: rect.maxX - r, y: rect.minY + 6 + r),
            radius: r,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.maxX, y: bottomY - r))
        p.addArc(
            center: CGPoint(x: rect.maxX - r, y: bottomY - r),
            radius: r,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )
        // Bottom interlocking tab
        p.addLine(to: CGPoint(x: nEnd + 4, y: bottomY))
        p.addLine(to: CGPoint(x: nEnd, y: rect.maxY))
        p.addLine(to: CGPoint(x: nStart, y: rect.maxY))
        p.addLine(to: CGPoint(x: nStart - 4, y: bottomY))

        p.addLine(to: CGPoint(x: rect.minX + r, y: bottomY))
        p.addArc(
            center: CGPoint(x: rect.minX + r, y: bottomY - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        p.closeSubpath()
        return p
    }
}

/// Standard Scratch command block: top notch + bottom interlocking tab.
struct ScratchBlockShape: Shape {
    var cornerRadius: CGFloat = 11
    var notchOffset: CGFloat = 24
    var notchWidth: CGFloat = 26
    var notchDepth: CGFloat = 6
    var hasBottomTab: Bool = true

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = cornerRadius
        let nStart = notchOffset
        let nEnd = notchOffset + notchWidth
        let bottomY = hasBottomTab ? rect.maxY - notchDepth : rect.maxY

        // Top-left corner
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(
            center: CGPoint(x: rect.minX + r, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )

        // Top notch (indented inward)
        p.addLine(to: CGPoint(x: nStart - 4, y: rect.minY))
        p.addLine(to: CGPoint(x: nStart, y: rect.minY + notchDepth))
        p.addLine(to: CGPoint(x: nEnd, y: rect.minY + notchDepth))
        p.addLine(to: CGPoint(x: nEnd + 4, y: rect.minY))

        // Top-right corner
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(
            center: CGPoint(x: rect.maxX - r, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )

        // Right edge & bottom-right corner
        p.addLine(to: CGPoint(x: rect.maxX, y: bottomY - r))
        p.addArc(
            center: CGPoint(x: rect.maxX - r, y: bottomY - r),
            radius: r,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )

        // Bottom tab (protruding outward)
        if hasBottomTab {
            p.addLine(to: CGPoint(x: nEnd + 4, y: bottomY))
            p.addLine(to: CGPoint(x: nEnd, y: rect.maxY))
            p.addLine(to: CGPoint(x: nStart, y: rect.maxY))
            p.addLine(to: CGPoint(x: nStart - 4, y: bottomY))
        }

        // Bottom-left corner
        p.addLine(to: CGPoint(x: rect.minX + r, y: bottomY))
        p.addArc(
            center: CGPoint(x: rect.minX + r, y: bottomY - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        p.closeSubpath()
        return p
    }
}

// MARK: - Live 2D Trajectory Preview Canvas

struct RoutePreviewCanvas: View {
    let simulation: RouteSimulation
    let selectedBlockID: UUID?
    let maxSafetyAltitude: Double

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                let pad: CGFloat = 26
                let drawW = max(1, size.width - pad * 2)
                let drawH = max(1, size.height - pad * 2)

                // Subtle tactical grid
                let gridStep: CGFloat = 24
                var gridPath = Path()
                var gx: CGFloat = gridStep
                while gx < size.width {
                    gridPath.move(to: CGPoint(x: gx, y: 0))
                    gridPath.addLine(to: CGPoint(x: gx, y: size.height))
                    gx += gridStep
                }
                var gy: CGFloat = gridStep
                while gy < size.height {
                    gridPath.move(to: CGPoint(x: 0, y: gy))
                    gridPath.addLine(to: CGPoint(x: size.width, y: gy))
                    gy += gridStep
                }
                ctx.stroke(gridPath, with: .color(.white.opacity(0.06)), lineWidth: 1)

                let pts = simulation.points
                guard !pts.isEmpty else { return }

                // Compute bounding box
                var minX = pts.map(\.x).min() ?? 0
                var maxX = pts.map(\.x).max() ?? 0
                var minY = pts.map(\.y).min() ?? 0
                var maxY = pts.map(\.y).max() ?? 0

                // Ensure minimum span of 10m so pure vertical/turn routes still center nicely
                let spanX = max(10.0, maxX - minX)
                let spanY = max(10.0, maxY - minY)
                if maxX - minX < 10.0 {
                    let mid = (maxX + minX) / 2
                    minX = mid - 5; maxX = mid + 5
                }
                if maxY - minY < 10.0 {
                    let mid = (maxY + minY) / 2
                    minY = mid - 5; maxY = mid + 5
                }

                let scale = min(drawW / spanX, drawH / spanY)
                let contentW = (maxX - minX) * scale
                let contentH = (maxY - minY) * scale
                let offsetX = (size.width - contentW) / 2
                let offsetY = (size.height - contentH) / 2

                func toScreen(_ pt: SimulatedPoint) -> CGPoint {
                    CGPoint(
                        x: offsetX + (pt.x - minX) * scale,
                        y: size.height - (offsetY + (pt.y - minY) * scale)
                    )
                }

                let screenPts = pts.map(toScreen)

                // Draw route segments
                if screenPts.count >= 2 {
                    for i in 1..<screenPts.count {
                        let a = screenPts[i - 1]
                        let b = screenPts[i]
                        let isSelected = (pts[i].blockID != nil && pts[i].blockID == selectedBlockID)

                        var seg = Path()
                        seg.move(to: a)
                        seg.addLine(to: b)

                        if isSelected {
                            ctx.stroke(
                                seg,
                                with: .color(.yellow),
                                style: StrokeStyle(lineWidth: 4.5, lineCap: .round)
                            )
                        } else {
                            ctx.stroke(
                                seg,
                                with: .color(Color(red: 0.30, green: 0.72, blue: 1.0)),
                                style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                            )
                        }
                    }
                }

                // Draw intermediate waypoint markers (photos, hovers, selected)
                for i in 1..<screenPts.count {
                    let sp = screenPts[i]
                    let pt = pts[i]
                    let isSelected = (pt.blockID != nil && pt.blockID == selectedBlockID)

                    if pt.isPhoto {
                        let r: CGFloat = isSelected ? 6.5 : 5
                        ctx.fill(Path(ellipseIn: CGRect(x: sp.x - r, y: sp.y - r, width: r * 2, height: r * 2)),
                                 with: .color(Color(red: 0.95, green: 0.30, blue: 0.58)))
                        ctx.stroke(Path(ellipseIn: CGRect(x: sp.x - r, y: sp.y - r, width: r * 2, height: r * 2)),
                                   with: .color(.white), lineWidth: 1.5)
                    } else if pt.isHover {
                        let r: CGFloat = isSelected ? 6.5 : 4.5
                        ctx.stroke(Path(ellipseIn: CGRect(x: sp.x - r, y: sp.y - r, width: r * 2, height: r * 2)),
                                   with: .color(.orange), lineWidth: 2)
                    } else if isSelected {
                        let r: CGFloat = 6
                        ctx.fill(Path(ellipseIn: CGRect(x: sp.x - r, y: sp.y - r, width: r * 2, height: r * 2)),
                                 with: .color(.yellow))
                    } else {
                        let r: CGFloat = 2.5
                        ctx.fill(Path(ellipseIn: CGRect(x: sp.x - r, y: sp.y - r, width: r * 2, height: r * 2)),
                                 with: .color(.white.opacity(0.85)))
                    }
                }

                // Draw Origin Marker (Green Home Ring)
                if let origin = screenPts.first {
                    let outer = CGRect(x: origin.x - 8, y: origin.y - 8, width: 16, height: 16)
                    let inner = CGRect(x: origin.x - 4, y: origin.y - 4, width: 8, height: 8)
                    ctx.fill(Path(ellipseIn: outer), with: .color(.green.opacity(0.28)))
                    ctx.fill(Path(ellipseIn: inner), with: .color(.green))
                    ctx.stroke(Path(ellipseIn: inner), with: .color(.white), lineWidth: 1.5)
                }

                // Draw Final Drone Heading Arrow
                if let lastPt = pts.last, let lastScreen = screenPts.last {
                    let rad = lastPt.headingDeg * .pi / 180.0
                    let tip = CGPoint(
                        x: lastScreen.x + CGFloat(sin(rad)) * 11,
                        y: lastScreen.y - CGFloat(cos(rad)) * 11
                    )
                    let leftWing = CGPoint(
                        x: lastScreen.x + CGFloat(sin(rad - 2.4)) * 8,
                        y: lastScreen.y - CGFloat(cos(rad - 2.4)) * 8
                    )
                    let rightWing = CGPoint(
                        x: lastScreen.x + CGFloat(sin(rad + 2.4)) * 8,
                        y: lastScreen.y - CGFloat(cos(rad + 2.4)) * 8
                    )
                    var arrow = Path()
                    arrow.move(to: tip)
                    arrow.addLine(to: leftWing)
                    arrow.addLine(to: lastScreen)
                    arrow.addLine(to: rightWing)
                    arrow.closeSubpath()
                    ctx.fill(arrow, with: .color(.white))
                    ctx.stroke(arrow, with: .color(.blue), lineWidth: 1.2)
                }
            }

            // Orientation badge (top-left)
            HStack(spacing: 4) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 9, weight: .bold))
                Text("FRENTE")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
            }
            .foregroundStyle(.white.opacity(0.65))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.white.opacity(0.08), in: Capsule())
            .padding(8)
        }
        .background(
            LinearGradient(
                colors: [Color(red: 0.08, green: 0.11, blue: 0.17), Color(red: 0.05, green: 0.07, blue: 0.12)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.12), lineWidth: 1)
        )
    }
}

// MARK: - Main Scratch-Style Visual Block Route Editor

struct BlockRouteEditorView: View {
    @Bindable var controller: PanchoController
    @Binding var scriptText: String
    var onCompiled: () -> Void = {}

    @Environment(\.dismiss) private var dismiss

    enum EditorMode: String, CaseIterable {
        case blocks = "Bloques"
        case code = "Script"
    }

    @State private var mode: EditorMode = .blocks
    @State private var routeName: String = "Ruta Bloques"
    @State private var blocks: [RouteBlock] = []
    @State private var undoStack: [[RouteBlock]] = []
    @State private var selectedBlockID: UUID?
    @State private var selectedCategory: RouteBlockCategory = .movement
    @State private var showPreview = false
    @State private var scrollTargetID: UUID?

    private var startAltitude: Double {
        max(5.0, controller.telemetry.relativeAltitude)
    }

    private var simulation: RouteSimulation {
        RouteBlockSimulator.simulate(blocks, startAltitude: startAltitude)
    }

    private var exceedsAltitudeLimit: Bool {
        simulation.maxAltitudeMeters > controller.safety.maxAltitudeMeters
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Top Header Bar: Route Name + Mode Switch
                topControlBar
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .padding(.bottom, 8)

                // Compact live metrics strip (always visible) + optional 2D Map preview
                metricsStrip
                    .padding(.horizontal, 14)
                    .padding(.bottom, showPreview ? 6 : 8)

                if showPreview {
                    RoutePreviewCanvas(
                        simulation: simulation,
                        selectedBlockID: selectedBlockID,
                        maxSafetyAltitude: controller.safety.maxAltitudeMeters
                    )
                    .frame(height: 132)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                Divider()

                // Main Content Area
                if mode == .blocks {
                    blocksWorkspace
                } else {
                    scriptWorkspace
                }

                // Sticky Bottom Scratch Block Palette (in Blocks mode)
                if mode == .blocks {
                    bottomBlockDock
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Editor de Ruta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if mode == .blocks && !undoStack.isEmpty {
                        Button {
                            performUndo()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .accessibilityLabel("Deshacer")
                    }

                    Menu {
                        Section("Plantillas rápidas") {
                            ForEach(RouteBlockTemplate.all) { tpl in
                                Button {
                                    applyTemplate(tpl)
                                } label: {
                                    Label(tpl.name, systemImage: tpl.icon)
                                }
                            }
                        }
                        Divider()
                        Button(role: .destructive) {
                            pushUndo()
                            withAnimation(.snappy) {
                                blocks.removeAll()
                                selectedBlockID = nil
                            }
                        } label: {
                            Label("Limpiar bloques", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "sparkles.rectangle.stack")
                    }
                    .accessibilityLabel("Plantillas")

                    Button("Compilar") {
                        compileAndClose()
                    }
                    .bold()
                    .disabled(mode == .blocks ? blocks.isEmpty : scriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                OrientationLock.setAllowPortrait(true)
                if blocks.isEmpty {
                    let parsed = RouteBlockCodec.fromScript(scriptText)
                    blocks = parsed.isEmpty ? RouteBlockTemplate.all.last?.blocks ?? [] : parsed
                }
            }
            .onDisappear {
                OrientationLock.setAllowPortrait(false)
            }
        }
    }

    // MARK: - Top Control Bar

    private var topControlBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "pencil.line")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Nombre de ruta", text: $routeName)
                    .font(.subheadline.weight(.semibold))
                    .submitLabel(.done)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Picker("Modo", selection: Binding(
                get: { mode },
                set: { newMode in
                    switchMode(to: newMode)
                }
            )) {
                ForEach(EditorMode.allCases, id: \.self) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 152)

            Button {
                withAnimation(.snappy) { showPreview.toggle() }
            } label: {
                Image(systemName: showPreview ? "map.fill" : "map")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(showPreview ? .blue : .secondary)
                    .frame(width: 34, height: 32)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .accessibilityLabel(showPreview ? "Ocultar vista previa" : "Mostrar vista previa")
        }
    }

    // MARK: - Compact Live Metrics Strip

    private var metricsStrip: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                metricPill(
                    icon: "point.topleft.down.to.point.bottomright.curvepath",
                    value: String(format: "%.0f m", simulation.totalDistanceMeters),
                    tint: .blue
                )
                metricPill(
                    icon: "arrow.up.to.line",
                    value: String(format: "Máx %.0fm", simulation.maxAltitudeMeters),
                    tint: exceedsAltitudeLimit ? .red : .teal
                )
                metricPill(
                    icon: "clock",
                    value: formatDuration(simulation.estimatedSeconds),
                    tint: .orange
                )
                if simulation.photoCount > 0 {
                    metricPill(
                        icon: "camera.fill",
                        value: "\(simulation.photoCount)",
                        tint: .pink
                    )
                }
                Spacer(minLength: 0)
                Text("\(blocks.count) bloq.")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if exceedsAltitudeLimit {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(String(format: "Supera tu límite de altura (%.0f m)", controller.safety.maxAltitudeMeters))
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
            }
        }
    }

    private func metricPill(icon: String, value: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(tint)
            Text(value)
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
    }

    // MARK: - Blocks Workspace (Scratch Stack)

    private var blocksWorkspace: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    // Start Hat Block
                    startHatBlock
                        .zIndex(Double(blocks.count + 2))

                    if blocks.isEmpty {
                        emptyBlocksHint
                            .padding(.top, 12)
                    } else {
                        ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                            let isSelected = (selectedBlockID == block.id)

                            VStack(spacing: 0) {
                                scratchBlockRow(block: block, index: index, isSelected: isSelected)
                                    .id(block.id)
                                    .onTapGesture {
                                        haptic(.light)
                                        withAnimation(.snappy(duration: 0.25)) {
                                            selectedBlockID = isSelected ? nil : block.id
                                        }
                                    }

                                if isSelected {
                                    inlineBlockTuner(for: block, index: index)
                                        .padding(.top, 2)
                                        .padding(.bottom, 10)
                                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                                }
                            }
                            .padding(.top, index == 0 ? -6 : (blocks[index - 1].id == selectedBlockID ? 0 : -6))
                            .zIndex(Double(blocks.count - index + 1))
                        }
                    }

                    // End Cap Block
                    endCapBlock
                        .padding(.top, blocks.isEmpty ? 12 : (blocks.last?.id == selectedBlockID ? 0 : -6))
                        .zIndex(0)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }
            .onChange(of: scrollTargetID) { _, target in
                if let target {
                    withAnimation(.snappy) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                    scrollTargetID = nil
                }
            }
        }
    }

    private var startHatBlock: some View {
        HStack(spacing: 8) {
            Image(systemName: "flag.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.yellow)
            Text("Al iniciar ruta")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
            Spacer()
            Text(String(format: "Alt. base %.0fm", startAltitude))
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.black.opacity(0.18), in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .background(
            ScratchHatShape()
                .fill(Color(red: 0.90, green: 0.62, blue: 0.08).gradient)
                .shadow(color: .black.opacity(0.14), radius: 3, y: 2)
        )
        .overlay(
            ScratchHatShape()
                .stroke(.white.opacity(0.25), lineWidth: 1)
        )
    }

    private var endCapBlock: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
            Text("Al terminar:")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.85))
            Text(controller.safety.finishAction.rawValue)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.white.opacity(0.18), in: Capsule())
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 11)
        .background(
            ScratchBlockShape(hasBottomTab: false)
                .fill(Color(.systemGray).gradient)
                .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
        )
        .overlay(
            ScratchBlockShape(hasBottomTab: false)
                .stroke(.white.opacity(0.20), lineWidth: 1)
        )
    }

    private var emptyBlocksHint: some View {
        VStack(spacing: 8) {
            Image(systemName: "hand.tap.fill")
                .font(.title2)
                .foregroundStyle(.blue)
            Text("Toca los bloques de abajo para armar tu ruta")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func scratchBlockRow(block: RouteBlock, index: Int, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            // Step number badge
            Text("\(index + 1)")
                .font(.caption2.weight(.heavy).monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 22, height: 22)
                .background(.black.opacity(0.18), in: Circle())

            // Command icon
            Image(systemName: block.type.icon)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22)

            // Command title
            Text(block.type.title)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)

            Spacer()

            // Scratch-style white parameter pill
            Text(block.formattedValue)
                .font(.subheadline.weight(.heavy).monospacedDigit())
                .foregroundStyle(block.type.color)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(.white, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 1, y: 1)

            // Expand chevron indicator
            Image(systemName: isSelected ? "chevron.up" : "chevron.down")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white.opacity(0.8))
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background(
            ScratchBlockShape(hasBottomTab: !isSelected)
                .fill(block.type.color.gradient)
                .shadow(color: isSelected ? block.type.color.opacity(0.45) : .black.opacity(0.14), radius: isSelected ? 6 : 2, y: 2)
        )
        .overlay(
            ScratchBlockShape(hasBottomTab: !isSelected)
                .stroke(isSelected ? Color.yellow : Color.white.opacity(0.25), lineWidth: isSelected ? 2.5 : 1)
        )
        .contentShape(Rectangle())
    }

    // MARK: - Inline Quick Tuner Drawer (Zero-Keyboard Editing)

    private func inlineBlockTuner(for block: RouteBlock, index: Int) -> some View {
        let isCmMode = block.type.isDistanceBlock && block.distanceUnit == .centimeters
        let activePresets = isCmMode ? block.type.centimeterPresetsMeters : block.type.presets
        let activeRange: ClosedRange<Double> = isCmMode ? 0.2...5.0 : block.type.range
        let activeStep: Double = isCmMode ? 0.1 : block.type.step

        return VStack(spacing: 12) {
            if block.type.isDistanceBlock {
                HStack {
                    Text("Unidad de medida")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("Unidad", selection: Binding(
                        get: { blocks.first(where: { $0.id == block.id })?.distanceUnit ?? block.distanceUnit },
                        set: { updateBlockDistanceUnit(id: block.id, unit: $0) }
                    )) {
                        Text("cm (precisión)").tag(DistanceUnit.centimeters)
                        Text("metros (m)").tag(DistanceUnit.meters)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                }
            }

            if block.type == .ifDetectAI {
                VStack(spacing: 8) {
                    HStack {
                        Label("Detectar (Apple Vision)", systemImage: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("Objetivo", selection: Binding(
                            get: { blocks.first(where: { $0.id == block.id })?.aiTarget ?? block.aiTarget },
                            set: { updateBlockAI(id: block.id, target: $0, action: nil) }
                        )) {
                            ForEach(AIDetectTarget.allCases) { target in
                                Text(target.rawValue).tag(target)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    HStack {
                        Label("Acción al detectar", systemImage: "bolt.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("Acción", selection: Binding(
                            get: { blocks.first(where: { $0.id == block.id })?.aiAction ?? block.aiAction },
                            set: { updateBlockAI(id: block.id, target: nil, action: $0) }
                        )) {
                            ForEach(AIDetectAction.allCases) { act in
                                Text(act.rawValue).tag(act)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                }
            }

            if block.type.hasNumericParameter {
                // One-tap preset pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(activePresets, id: \.self) { preset in
                            let active = abs(block.value - preset) < 0.04
                            Button {
                                haptic(.light)
                                updateBlockValue(id: block.id, newValue: preset)
                            } label: {
                                Text(block.type.formatValue(preset, distanceUnit: block.distanceUnit))
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(active ? .white : .primary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(
                                        active ? block.type.color : Color(.tertiarySystemFill),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Minus / Slider / Plus row
                HStack(spacing: 10) {
                    Button {
                        haptic(.light)
                        stepBlockValue(id: block.id, delta: -activeStep)
                    } label: {
                        Image(systemName: "minus")
                            .font(.subheadline.weight(.bold))
                            .frame(width: 36, height: 36)
                            .background(Color(.tertiarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)

                    Slider(
                        value: Binding(
                            get: {
                                let v = blocks.first(where: { $0.id == block.id })?.value ?? block.value
                                return min(max(v, activeRange.lowerBound), activeRange.upperBound)
                            },
                            set: { updateBlockValue(id: block.id, newValue: $0, recordUndo: false) }
                        ),
                        in: activeRange,
                        step: activeStep
                    )
                    .tint(block.type.color)

                    Button {
                        haptic(.light)
                        stepBlockValue(id: block.id, delta: activeStep)
                    } label: {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.bold))
                            .frame(width: 36, height: 36)
                            .background(Color(.tertiarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Text("Captura una foto 1080p automáticamente en este punto de la ruta.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Quick Block Actions: Move Up, Move Down, Duplicate, Delete
            HStack(spacing: 8) {
                tunerActionButton(icon: "arrow.up", label: "Subir", disabled: index == 0) {
                    moveBlock(at: index, offset: -1)
                }
                tunerActionButton(icon: "arrow.down", label: "Bajar", disabled: index >= blocks.count - 1) {
                    moveBlock(at: index, offset: 1)
                }
                tunerActionButton(icon: "doc.on.doc", label: "Duplicar", disabled: false) {
                    duplicateBlock(at: index)
                }
                Spacer()
                Button(role: .destructive) {
                    deleteBlock(at: index)
                } label: {
                    Label("Borrar", systemImage: "trash")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.red.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(block.type.color.opacity(0.35), lineWidth: 1.5)
        )
    }

    private func tunerActionButton(icon: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            haptic(.light)
            action()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2.weight(.bold))
                Text(label)
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(disabled ? .tertiary : .primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    // MARK: - Sticky Bottom Scratch Block Dock

    private var bottomBlockDock: some View {
        VStack(spacing: 10) {
            // Category selector strip
            HStack(spacing: 6) {
                ForEach(RouteBlockCategory.allCases) { cat in
                    let active = (selectedCategory == cat)
                    Button {
                        haptic(.light)
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedCategory = cat
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(cat.color)
                                .frame(width: 8, height: 8)
                            Text(cat.rawValue)
                                .font(.caption.weight(.bold))
                        }
                        .foregroundStyle(active ? .white : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            active ? cat.color : Color(.tertiarySystemFill),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)

            // One-tap colored Scratch blocks for the active category
            HStack(spacing: 8) {
                ForEach(selectedCategory.types) { type in
                    Button {
                        addBlock(type: type)
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: type.icon)
                                .font(.system(size: 16, weight: .bold))
                            Text(type.shortPaletteLabel)
                                .font(.caption2.weight(.bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 4)
                        .background(
                            type.color.gradient,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .shadow(color: type.color.opacity(0.32), radius: 3, y: 2)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    // MARK: - Code / Script Fallback View

    private var scriptWorkspace: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Comandos: SUBIR, BAJAR, ADELANTE, ATRAS, DERECHA, IZQUIERDA (admite cm ej. 50CM), GIRAR, ESPERAR, VELOCIDAD, FOTO, GRABAR <seg>, SI_IA <PERSONA|ANIMAL|CUALQUIERA> <FOTO|GRABAR|PIN_FOTO|PAUSAR> <seg>.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextEditor(text: $scriptText)
                .font(.system(.body, design: .monospaced))
                .padding(8)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(14)
    }

    // MARK: - Block Editing Operations

    private func pushUndo() {
        undoStack.append(blocks)
        if undoStack.count > 25 {
            undoStack.removeFirst()
        }
    }

    private func performUndo() {
        guard let prev = undoStack.popLast() else { return }
        haptic(.medium)
        withAnimation(.snappy) {
            blocks = prev
            if let sel = selectedBlockID, !blocks.contains(where: { $0.id == sel }) {
                selectedBlockID = nil
            }
        }
    }

    private func addBlock(type: RouteBlockType) {
        pushUndo()
        haptic(.medium)
        let newBlock = RouteBlock(type: type)
        withAnimation(.snappy(duration: 0.25)) {
            if let sel = selectedBlockID, let idx = blocks.firstIndex(where: { $0.id == sel }) {
                blocks.insert(newBlock, at: idx + 1)
            } else {
                blocks.append(newBlock)
            }
            selectedBlockID = newBlock.id
            scrollTargetID = newBlock.id
        }
    }

    private func updateBlockValue(id: UUID, newValue: Double, recordUndo: Bool = true) {
        guard let idx = blocks.firstIndex(where: { $0.id == id }) else { return }
        if recordUndo { pushUndo() }
        let clamped = min(max(newValue, blocks[idx].type.range.lowerBound), blocks[idx].type.range.upperBound)
        blocks[idx].value = clamped
    }

    private func stepBlockValue(id: UUID, delta: Double) {
        guard let idx = blocks.firstIndex(where: { $0.id == id }) else { return }
        updateBlockValue(id: id, newValue: blocks[idx].value + delta)
    }

    private func updateBlockDistanceUnit(id: UUID, unit: DistanceUnit) {
        guard let idx = blocks.firstIndex(where: { $0.id == id }) else { return }
        pushUndo()
        blocks[idx].distanceUnit = unit
        if unit == .centimeters && blocks[idx].value > 5.0 {
            blocks[idx].value = 0.5
        } else if unit == .meters && blocks[idx].value < 0.5 {
            blocks[idx].value = 1.0
        }
    }

    private func updateBlockAI(id: UUID, target: AIDetectTarget?, action: AIDetectAction?) {
        guard let idx = blocks.firstIndex(where: { $0.id == id }) else { return }
        pushUndo()
        if let target { blocks[idx].aiTarget = target }
        if let action { blocks[idx].aiAction = action }
    }

    private func moveBlock(at index: Int, offset: Int) {
        let dest = index + offset
        guard blocks.indices.contains(index), blocks.indices.contains(dest) else { return }
        pushUndo()
        withAnimation(.snappy(duration: 0.22)) {
            let item = blocks.remove(at: index)
            blocks.insert(item, at: dest)
        }
    }

    private func duplicateBlock(at index: Int) {
        guard blocks.indices.contains(index) else { return }
        pushUndo()
        let src = blocks[index]
        let copy = RouteBlock(
            type: src.type,
            value: src.value,
            distanceUnit: src.distanceUnit,
            aiTarget: src.aiTarget,
            aiAction: src.aiAction
        )
        withAnimation(.snappy(duration: 0.22)) {
            blocks.insert(copy, at: index + 1)
            selectedBlockID = copy.id
            scrollTargetID = copy.id
        }
    }

    private func deleteBlock(at index: Int) {
        guard blocks.indices.contains(index) else { return }
        pushUndo()
        haptic(.medium)
        let removedID = blocks[index].id
        withAnimation(.snappy(duration: 0.22)) {
            blocks.remove(at: index)
            if selectedBlockID == removedID {
                selectedBlockID = nil
            }
        }
    }

    private func applyTemplate(_ template: RouteBlockTemplate) {
        pushUndo()
        haptic(.medium)
        withAnimation(.snappy) {
            blocks = template.blocks.map { RouteBlock(type: $0.type, value: $0.value) }
            routeName = template.name
            selectedBlockID = nil
            mode = .blocks
        }
    }

    private func switchMode(to newMode: EditorMode) {
        guard newMode != mode else { return }
        if newMode == .code {
            scriptText = RouteBlockCodec.toScript(blocks)
        } else {
            blocks = RouteBlockCodec.fromScript(scriptText)
            selectedBlockID = nil
        }
        withAnimation(.snappy(duration: 0.2)) {
            mode = newMode
        }
    }

    private func compileAndClose() {
        let finalScript = (mode == .blocks) ? RouteBlockCodec.toScript(blocks) : scriptText
        scriptText = finalScript
        let cleanName = routeName.trimmingCharacters(in: .whitespacesAndNewlines)
        controller.loadRelativeScript(finalScript, name: cleanName.isEmpty ? "Ruta Bloques" : cleanName)
        haptic(.heavy)
        onCompiled()
        dismiss()
    }

    private func formatDuration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s)s" }
        return "\(s / 60)m \(s % 60)s"
    }

    private func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
}
