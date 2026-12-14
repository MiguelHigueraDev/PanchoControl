import SwiftUI

struct LogView: View {
    @Bindable var controller: PanchoController
    @State private var selectedCategory: LogCategory? = nil
    @State private var searchText = ""
    @State private var exportedURL: URL?
    @State private var showShareSheet = false
    @State private var showBlackboxViewer = false

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private var filteredLogs: [LogEntry] {
        controller.logs.reversed().filter { entry in
            let catOK = selectedCategory == nil || entry.category == selectedCategory
            let textOK = searchText.isEmpty || entry.text.localizedCaseInsensitiveContains(searchText)
            return catOK && textOK
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if filteredLogs.isEmpty {
                    ContentUnavailableView(
                        "Sin registros",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("No hay eventos que coincidan con el filtro actual.")
                    )
                } else {
                    List(filteredLogs) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.category.rawValue)
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(badgeColor(for: entry.category).opacity(0.2), in: Capsule())
                                    .foregroundStyle(badgeColor(for: entry.category))
                                Text(Self.timeFormatter.string(from: entry.timestamp))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.text)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Log")
            .searchable(text: $searchText, prompt: "Buscar en registros")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            selectedCategory = nil
                        } label: {
                            Label("Todos (\(controller.logs.count))", systemImage: selectedCategory == nil ? "checkmark" : "")
                        }
                        Divider()
                        ForEach(LogCategory.allCases) { cat in
                            Button {
                                selectedCategory = cat
                            } label: {
                                Label(cat.rawValue, systemImage: selectedCategory == cat ? "checkmark" : "")
                            }
                        }
                    } label: {
                        Image(systemName: selectedCategory == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }

                    Button {
                        showBlackboxViewer = true
                    } label: {
                        Image(systemName: "chart.xyaxis.line")
                    }

                    Menu {
                        Button {
                            if let url = controller.exportLogFile() {
                                exportedURL = url
                                showShareSheet = true
                            }
                        } label: {
                            Label("Exportar Log de texto", systemImage: "doc.text")
                        }
                        Button {
                            if let url = controller.exportBlackboxFile() {
                                exportedURL = url
                                showShareSheet = true
                            }
                        } label: {
                            Label("Exportar Blackbox 20 Hz (CSV)", systemImage: "waveform.path.ecg")
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }

                    Menu {
                        Button {
                            copyLogsToClipboard()
                        } label: {
                            Label("Copiar todo", systemImage: "doc.on.doc")
                        }
                        Button(role: .destructive) {
                            controller.clearLogs()
                        } label: {
                            Label("Limpiar registro", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                if let exportedURL {
                    ActivityShareSheet(items: [exportedURL])
                }
            }
            .fullScreenCover(isPresented: $showBlackboxViewer) {
                BlackboxViewerView(controller: controller)
            }
        }
    }

    private func badgeColor(for category: LogCategory) -> Color {
        switch category {
        case .mfi: return .blue
        case .rx: return .cyan
        case .tx: return .indigo
        case .osd: return .green
        case .flight: return .orange
        case .mission: return .yellow
        case .route: return .pink
        case .safety: return .red
        case .info: return .secondary
        }
    }

    private func copyLogsToClipboard() {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let text = controller.logs.map { $0.formattedLine(with: f) }.joined(separator: "\n")
        UIPasteboard.general.string = text
        controller.log("📋 \(controller.logs.count) líneas copiadas al portapapeles.", category: .info)
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
