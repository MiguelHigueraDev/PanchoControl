# PanchoControl

iOS ground control and autonomous mission flight controller built with **SwiftUI** and **Swift 6** for DJI drones using direct **MFi External Accessory** transport and the **DUML** protocol.

## Features

- **Direct MFi / DUML Transport** (`MFiTransport`, `DUML`): Communicates directly with compatible DJI controllers over iOS `ExternalAccessory` protocols without third-party SDK dependencies.
- **20 Hz Flight Core Engine** (`FlightCoreEngine`, `GuidanceController`, `FlightControl`): Dedicated flight loop publishing telemetry snapshots, cross-track guidance, and virtual stick outputs.
- **Safety Supervisor** (`SafetySupervisor`): Real-time battery, OSD freshness, GPS glitch rejection, and failsafe monitoring.
- **Mission Planning & Execution** (`MissionEngine`, `MissionGenerators`, `KMZParser`, `KMZEditor`, `RouteBlock`, `RouteStore`):
  - Waypoint missions with configurable entry modes and finish actions (hover, return to home, land).
  - KMZ route import/export and in-app editing.
  - Block-based route editor.
- **Live Video & On-Device Vision AI** (`VideoStreamDecoder`, `VisionAIEngine`): Hardware-accelerated video decoding with Apple Vision person/animal detection and object tracking overlays.
- **Telemetry & Blackbox Recording** (`Telemetry`, `BlackboxRecorder`, `SRTTelemetryWriter`, `BlackboxViewerView`): Records flight sessions, exports SRT telemetry subtitles, and includes an in-app blackbox viewer.
- **Audio & Haptic Feedback** (`FlightAudioHaptics`): Flight state and alert feedback.

## Project Structure

```text
PanchoControl/
├── PanchoControl/
│   ├── Core/               # Flight core, DUML, MFi transport, guidance, mission engine, Vision AI, blackbox
│   ├── UI/                 # SwiftUI views (Flight map, missions, KMZ & block editors, connection, logs, blackbox)
│   ├── Assets.xcassets/
│   ├── Info.plist
│   └── PanchoControlApp.swift
├── PanchoControlTests/     # Unit tests
└── PanchoControl.xcodeproj
```

## Requirements

- **Xcode 16+**
- **iOS 17.0+**
- **Swift 6.0** (strict concurrency enabled)
- An Apple Developer account to sign and deploy to a physical iPhone/iPad (required for MFi External Accessory testing)

## Getting Started

1. Clone the repository:
   ```bash
   git clone https://github.com/luisbarrasandoval/PanchoControl.git
   cd PanchoControl
   ```
2. Open `PanchoControl.xcodeproj` in Xcode.
3. Select the **PanchoControl** target, go to **Signing & Capabilities**, choose your **Team**, and update the **Bundle Identifier** if needed.
4. Build and run on a physical iOS device or run the unit tests (`Cmd + U`).

## Safety Disclaimer

This software is provided for educational and experimental purposes. Always fly responsibly, maintain visual line of sight, keep the physical remote controller ready to take manual override at all times, and comply with all local aviation laws and regulations.

## Author

**Luis Francisco Barra Sandoval**

## License

This project is licensed under the MIT License — see the [LICENSE](LICENSE) file for details.
