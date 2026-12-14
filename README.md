# PanchoControl

**iOS Ground Control Station & Autonomous Mission Flight Controller** built with **SwiftUI** and **Swift 6** for DJI drones (tuned for **DJI Neo 2** + **RC-N3**) over native **MFi External Accessory** transport and the **DUML** protocol — with zero third-party SDK dependencies.

---

## Features

### Direct MFi & DUML Protocol Stack
- **Native MFi External Accessory Transport (`MFiTransport`)**: Connects directly to DJI controllers (such as **RC-N3**) over `com.dji.logiclink`, `com.dji.protocol`, `com.dji.common`, `com.dji.fly`, and `com.dji.video`.
- **DUML & RCLink Framing (`DUML`)**: Full incremental DUML stream parser, CRC/wire codec, RCLink envelope handling, tunnel wrapping, and link keepalive.
- **Virtual Sticks & Discrete Flight Commands (`FlightControl`)**: Bit-packed virtual stick control packets, gimbal pitch control, and discrete flight actions (**Takeoff**, **Land**, **Native FC Return-to-Home**, **Force Land**).
- **Physical RC Override Detection (`Telemetry`)**: Monitors physical RC sticks (`RCPhysicalSticks`) alongside live OSD telemetry (GPS coordinates, relative altitude, attitude, velocity, battery status, satellite count).

### 20 Hz Flight Core & Closed-Loop Guidance
- **Dedicated 20 Hz Flight Core (`FlightCoreEngine`)**: Runs the real-time flight control loop off the main thread and publishes immutable `FlightCoreSnapshot` updates to `@MainActor` UI at ~10 Hz (and immediately on state transitions, failsafes, or waypoint events).
- **Stateful Closed-Loop Guidance (`GuidanceController`)**: Computes cross-track error, smooth approach/arrival control, and geodesic math (`GeoMath`).
- **Tunable Flight Profiles (`FlightProfile`)**:
  - **Indoor / Smooth (`Suave / Interior`)**
  - **Normal (`Normal`)**
  - **Windy Outdoor (`Brisa / Exterior`)**
- **Telemetry Sanity Filter (`TelemetrySanityFilter`)**: Rejects GPS glitches and noisy OSD spikes before they affect guidance.
- **No-GPS Relative Flight Mode**: Supports executing relative movement scripts even without a GPS lock.

### Mission Planning, Generators & Editors
- **KMZ / KML / DJI WPML Support (`KMZParser`, `ZipReader`, `ZipWriter`)**: Native ZIP reader/writer and XML parser for importing and exporting standard KML and DJI WPML `.kmz` waypoint missions.
- **Lossless KMZ/KML/WPML Editor (`KMZEditor`, `KMZEditorView`)**: Inspect and edit waypoints, altitudes, speeds, headings, and actions while preserving the underlying document structure.
- **Scratch-Style Visual Block Route Editor (`BlockRouteEditorView`, `RouteBlock`)**:
  - Interlocking visual blocks grouped into **Movement** (forward/back/left/right in `m` or `cm`), **Altitude** (up/down), **Rotation** (turn left/right), **Camera & Flow** (wait, speed, photo, record video), and **AI** (`ifDetectAI`).
  - **Live 2D + Altitude Trajectory Preview (`RoutePreviewCanvas`, `RouteBlockSimulator`)** to visualize the path before takeoff.
  - **Bidirectional Script Codec (`RouteBlockCodec`)** and built-in **Starter Templates**.
- **Built-In Mission Generators (`MissionGenerators`)**:
  - **Mapping Grid** (automated lawnmower survey grid)
  - **Orbit / POI** (circular orbit around a target)
  - **Cable Cam** (smooth A-to-B multi-pass rail)
- **Smart Route Recorder & Persistent Library (`RouteRecorder`, `RouteStore`, `KMLExporter`)**: Record flights using smart GPS + altitude sampling, save/manage routes locally (`Documents/PanchoRoutes`), and export to KML.
- **Flexible Mission Launch & Resume (`MissionLaunchOptions`, `MissionResumeCheckpoint`)**:
  - Entry modes: **WP 1 (Start)**, **Nearest Waypoint**, or **Custom Waypoint**.
  - **Safe Climb First**: Inserts a pure vertical climb before heading to a distant higher waypoint.
  - Runtime overrides for **Altitude** (follow route vs. fixed), **Speed** (follow route vs. fixed), **Yaw** (follow route, face path, or lock current heading), and **Capture Photo at Every Waypoint** (timelapse / ghost mode).
  - Configurable finish actions: **Hover**, **Return to Home**, or **Land**.
  - Checkpoint-based mission pause & resume.

### Tiered Safety Supervisor & Pre-Flight Checks
- **Explicit Flight State Machine (`FlightStateMachine`)**: Enforces safe state transitions (`idle`, `running`, `hovering`, `paused`, `completed`, `emergencyStopped`).
- **Pre-Flight Validator (`PreFlightValidator`)**: Validates telemetry freshness, battery level, GPS lock, geofence bounds, and mission integrity before launch.
- **Tiered Runtime Safety Supervisor (`SafetySupervisor`)**: Evaluates live flight conditions and triggers graduated responses (`allow`, `pauseHover`, `nativeRTH`, `emergencyStop`) on:
  - OSD telemetry timeout or USB/MFi disconnect
  - Low battery threshold
  - Maximum altitude & maximum distance-from-home geofences
  - Physical RC stick takeover
- **Audio & Haptic Flight Alerts (`FlightAudioHaptics`)**: Distinct audible and haptic cues for waypoint reached, mission completed, AI detection, low battery, GPS warning, and emergency stop.

### Live Video & On-Device Vision AI
- **Hardware-Accelerated Video Decoder (`VideoStreamDecoder`, `LiveVideoSurfaceView`)**: Decodes live drone video streams in **HEVC (H.265)**, **H.264**, or **Auto** mode with real-time stream statistics, photo capture, and video recording saved to the iOS Photos library.
- **On-Device Apple Vision AI (`VisionAIEngine`)**:
  - Real-time **Person** and **Animal** detection plus **Object Tracking** rendered as normalized bounding-box overlays directly on the live video feed (`FlightMapView`).
  - **AI-Triggered Autonomous Actions** inside block routes: when a target (`Persona`, `Animal`, or `Cualquiera`) is detected, automatically **Take Photo**, **Record 5s Video**, **Drop GPS Pin + Photo**, or **Hover, Pause & Alert**.

### Telemetry, Blackbox & Diagnostics
- **Blackbox Flight Recorder (`BlackboxRecorder`)**: Logs high-rate flight telemetry, guidance outputs, cross-track error, and stick commands to disk.
- **In-App Blackbox Viewer (`BlackboxViewerView`)**: Inspect and analyze recorded flight sessions directly on the device.
- **SRT Telemetry Subtitles (`SRTTelemetryWriter`)**: Generates synchronized `.srt` telemetry subtitle files alongside recorded videos.
- **Structured App Logger & Exporter (`AppLogger`, `LogView`, `LogExporter`)**: Categorized live logs with in-app filtering and export for post-flight debugging.

---

## Project Structure

```text
PanchoControl/
├── PanchoControl/
│   ├── Core/
│   │   ├── AppLogger.swift            # Categorized logger & log exporter
│   │   ├── BlackboxRecorder.swift     # Flight telemetry blackbox recorder
│   │   ├── DUML.swift                 # DUML codec, RCLink envelope, stream parser & keepalive
│   │   ├── FlightAudioHaptics.swift   # Audible & haptic flight event alerts
│   │   ├── FlightControl.swift        # Virtual stick packets, gimbal pitch & discrete commands
│   │   ├── FlightCoreEngine.swift     # Dedicated 20 Hz flight control engine
│   │   ├── GuidanceController.swift   # Closed-loop guidance, flight profiles & sanity filter
│   │   ├── KMZEditor.swift            # Lossless KMZ/KML/WPML document editor
│   │   ├── KMZParser.swift            # KMZ/KML/WPML & relative script parser
│   │   ├── MFiTransport.swift         # Native iOS ExternalAccessory (MFi) transport
│   │   ├── MissionEngine.swift        # Mission execution, launch options, overrides & controller
│   │   ├── MissionGenerators.swift    # Mapping Grid, Orbit & Cable Cam generators
│   │   ├── RouteBlock.swift           # Visual block model, script codec, simulator & templates
│   │   ├── RouteStore.swift           # Smart route recorder, KML exporter & persistence
│   │   ├── SRTTelemetryWriter.swift   # Synchronized SRT telemetry subtitle writer
│   │   ├── SafetySupervisor.swift     # Flight state machine, pre-flight validator & failsafes
│   │   ├── Telemetry.swift            # OSD decoder, battery, RC sticks & geodesic math
│   │   ├── VideoStreamDecoder.swift   # Hardware HEVC/H.264 decoder & SwiftUI video surface
│   │   ├── VisionAIEngine.swift       # On-device Apple Vision detection & object tracking
│   │   └── ZipReader.swift            # Native ZIP reader/writer for KMZ archives
│   ├── UI/
│   │   ├── BlackboxViewerView.swift   # Recorded flight blackbox inspector
│   │   ├── BlockRouteEditorView.swift # Scratch-style visual block editor & 2D route canvas
│   │   ├── ConnectionView.swift       # MFi accessory discovery, link status & diagnostics
│   │   ├── FlightMapView.swift        # Live map, FPV video, Vision AI overlay & launch sheet
│   │   ├── KMZEditorView.swift        # Waypoint & KMZ route editor UI
│   │   ├── LogView.swift              # Live categorized log viewer & exporter
│   │   ├── MissionsView.swift         # Mission library, generators & route management
│   │   └── RootView.swift             # Main tab navigation
│   ├── Assets.xcassets/
│   ├── Info.plist
│   └── PanchoControlApp.swift
├── PanchoControlTests/
│   └── PanchoControlTests.swift       # 34 unit tests covering protocol, guidance, KMZ & safety
└── PanchoControl.xcodeproj
```

---

## Requirements

- **Xcode 16+**
- **iOS 17.0+**
- **Swift 6.0** (`SWIFT_STRICT_CONCURRENCY = complete`)
- An **Apple Developer account** to sign and deploy to a physical iPhone/iPad (required for MFi External Accessory communication)

## Getting Started

1. Clone the repository:
   ```bash
   git clone https://github.com/luisbarrasandoval/PanchoControl.git
   cd PanchoControl
   ```
2. Open `PanchoControl.xcodeproj` in Xcode.
3. Select the **PanchoControl** target → **Signing & Capabilities**, choose your **Team**, and update the **Bundle Identifier** if needed.
4. Build and run on a physical iOS device, or run the test suite (`Cmd + U`).

---

## Safety Disclaimer

This software is provided for **educational and experimental purposes**. Always fly responsibly, maintain visual line of sight (VLOS), keep the physical remote controller ready to take manual override at all times, test new missions in open areas, and comply with all local aviation laws and regulations.

## Author

**Luis Francisco Barra Sandoval**

## License

This project is licensed under the **MIT License** — see the [LICENSE](LICENSE) file for details.
