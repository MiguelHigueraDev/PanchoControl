import SwiftUI

struct ConnectionView: View {
    @Bindable var controller: PanchoController
    @State private var pendingAction: DiscreteFlightAction?

    private let protocolChoices = ["", "com.dji.logiclink", "com.dji.protocol", "com.dji.common", "com.dji.fly"]

    var body: some View {
        NavigationStack {
            List {
                // Hero Status Card
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: controller.isConnected ? "antenna.radiowaves.left.and.right" : "cable.connector")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .background(controller.isConnected ? Color.green : Color.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        VStack(alignment: .leading, spacing: 3) {
                            Text(controller.isConnected ? "RC-N3 Conectado" : "RC-N3 Desconectado")
                                .font(.headline)
                            Text(controller.transportName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 4)

                    if controller.isConnected {
                        Button(role: .destructive) {
                            controller.disconnectRC()
                        } label: {
                            Label("Desconectar RC-N3", systemImage: "xmark.circle.fill")
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        Button {
                            controller.connectRC()
                        } label: {
                            Label("Conectar RC-N3 por USB", systemImage: "bolt.horizontal.circle.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                        }
                    }
                } footer: {
                    Text("Orden requerido: 1) Conectar el iPhone al puerto USB superior del RC-N3. 2) Abrir DJI Fly hasta ver imagen en vivo. 3) Cerrar DJI Fly. 4) Tocar Conectar RC-N3.")
                }

                // Protocol & Live Link Diagnostics
                Section("Enlace DUML / MFi") {
                    Picker("Protocolo MFi", selection: $controller.preferredProtocol) {
                        ForEach(protocolChoices, id: \.self) { proto in
                            Text(proto.isEmpty ? "Automático (logiclink primero)" : proto).tag(proto)
                        }
                    }
                    Picker("Framing", selection: $controller.framing) {
                        ForEach(LinkFraming.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    Picker("Sender DUML", selection: $controller.senderByte) {
                        Text("0x02 (App / Net0)").tag(UInt8(0x02))
                        Text("0x82 (Capture / Dev2)").tag(UInt8(0x82))
                    }
                    Toggle("Túnel 0x51/0x01 en Takeoff/Land", isOn: $controller.useTunnelForDiscreteCommands)

                    LabeledContent("Salud OSD (0x43)") {
                        Text(controller.isOsdFresh ? "Recibiendo en vivo" : "Sin señal OSD")
                            .foregroundStyle(controller.isOsdFresh ? .green : .red)
                    }
                    LabeledContent("Bytes RX / TX") {
                        Text("\(controller.transportStats.bytesRead) / \(controller.transportStats.bytesWritten)")
                            .monospacedDigit()
                    }
                    LabeledContent("Tramas DUML / OSD (0x43)") {
                        Text("\(controller.transportStats.framesDecoded) / \(controller.transportStats.osdFramesDecoded)")
                            .monospacedDigit()
                            .foregroundStyle(controller.transportStats.osdFramesDecoded > 0 ? .green : .secondary)
                    }
                }

                // Controlled Hardware Tests
                Section("Pruebas de hardware (Neo 2)") {
                    Button {
                        controller.runLinkDiagnostics()
                    } label: {
                        Label("Diagnóstico de Enlace (Ping RC + Dron)", systemImage: "waveform.path.ecg")
                    }
                    .disabled(!controller.isConnected)

                    Button {
                        controller.sendSafeStickTestPulse(yaw: 0.15)
                    } label: {
                        Label("Pulso suave de Yaw (0.35 s)", systemImage: "dial.medium")
                    }

                    Button {
                        pendingAction = .takeoff
                    } label: {
                        Label("Enviar Takeoff (0x01)", systemImage: "airplane.departure")
                    }

                    Button {
                        pendingAction = .land
                    } label: {
                        Label("Enviar Land (0x02)", systemImage: "airplane.arrival")
                    }

                    Button(role: .destructive) {
                        controller.emergencyStop(reason: "STOP desde pestaña RC-N3")
                    } label: {
                        Label("STOP / Sticks en Neutro", systemImage: "stop.circle.fill")
                    }
                }

                // MFi Accessories detected by iOS
                Section("Accesorios MFi detectados") {
                    if controller.accessories.isEmpty {
                        Text("Ningún accesorio MFi conectado.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(controller.accessories) { acc in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(acc.manufacturer) — \(acc.name)")
                                    .font(.subheadline.weight(.medium))
                                Text("Modelo: \(acc.modelNumber) · FW: \(acc.firmwareRevision)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(acc.protocolStrings.joined(separator: ", "))
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("RC-N3")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        controller.refreshAccessories()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .alert(
                "Confirmar \(pendingAction?.label ?? "comando") en dron real",
                isPresented: Binding(
                    get: { pendingAction != nil },
                    set: { if !$0 { pendingAction = nil } }
                )
            ) {
                Button("Enviar comando", role: .destructive) {
                    if let action = pendingAction {
                        controller.sendDiscreteAction(action)
                    }
                    pendingAction = nil
                }
                Button("Cancelar", role: .cancel) {
                    pendingAction = nil
                }
            } message: {
                Text("Asegúrate de estar en un espacio abierto y con el RC-N3 listo en tus manos.")
            }
        }
    }
}
