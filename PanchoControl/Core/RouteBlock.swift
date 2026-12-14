import Foundation
import SwiftUI

// MARK: - Block Category & Type

enum DistanceUnit: String, CaseIterable, Identifiable, Codable, Sendable {
    case meters = "m"
    case centimeters = "cm"

    var id: String { rawValue }
}

enum AIDetectTarget: String, CaseIterable, Identifiable, Codable, Sendable {
    case person = "Persona"
    case animal = "Animal"
    case any = "Cualquiera"

    var id: String { rawValue }

    var scriptToken: String {
        switch self {
        case .person: return "PERSONA"
        case .animal: return "ANIMAL"
        case .any: return "CUALQUIERA"
        }
    }

    static func fromScript(_ token: String) -> AIDetectTarget {
        switch token.uppercased() {
        case "PERSONA", "PERSON", "HUMANO": return .person
        case "ANIMAL", "MASCOTA", "PET": return .animal
        default: return .any
        }
    }
}

enum AIDetectAction: String, CaseIterable, Identifiable, Codable, Sendable {
    case photo = "Tomar foto"
    case record5s = "Grabar 5s"
    case markPinAndPhoto = "Pin GPS + Foto"
    case hoverPause = "Pausar y avisar"

    var id: String { rawValue }

    var scriptToken: String {
        switch self {
        case .photo: return "FOTO"
        case .record5s: return "GRABAR"
        case .markPinAndPhoto: return "PIN_FOTO"
        case .hoverPause: return "PAUSAR"
        }
    }

    static func fromScript(_ token: String) -> AIDetectAction {
        switch token.uppercased() {
        case "GRABAR", "VIDEO", "RECORD": return .record5s
        case "PIN_FOTO", "PIN", "MARCAR": return .markPinAndPhoto
        case "PAUSAR", "PAUSE", "DETENER": return .hoverPause
        default: return .photo
        }
    }
}

enum RouteBlockCategory: String, CaseIterable, Identifiable, Sendable {
    case movement = "Mover"
    case altitude = "Altura"
    case rotation = "Giro"
    case action = "Cámara"
    case ai = "IA"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .movement: return "arrow.up.and.down.and.arrow.left.and.right"
        case .altitude: return "arrow.up.arrow.down"
        case .rotation: return "arrow.triangle.2.circlepath"
        case .action: return "camera.fill"
        case .ai: return "sparkles"
        }
    }

    var color: Color {
        switch self {
        case .movement: return Color(red: 0.16, green: 0.48, blue: 0.96)   // Scratch Motion Blue
        case .altitude: return Color(red: 0.05, green: 0.62, blue: 0.65)   // Aerial Teal
        case .rotation: return Color(red: 0.56, green: 0.30, blue: 0.92)   // Scratch Looks Purple
        case .action:   return Color(red: 0.93, green: 0.53, blue: 0.10)   // Scratch Control Orange
        case .ai:       return Color(red: 0.35, green: 0.28, blue: 0.88)   // Apple Intelligence Indigo
        }
    }

    var types: [RouteBlockType] {
        RouteBlockType.allCases.filter { $0.category == self }
    }
}

enum RouteBlockType: String, CaseIterable, Identifiable, Codable, Sendable {
    case forward
    case backward
    case right
    case left
    case up
    case down
    case turnRight
    case turnLeft
    case wait
    case speed
    case photo
    case recordVideo
    case ifDetectAI

    var id: String { rawValue }

    var category: RouteBlockCategory {
        switch self {
        case .forward, .backward, .right, .left: return .movement
        case .up, .down: return .altitude
        case .turnRight, .turnLeft: return .rotation
        case .wait, .speed, .photo, .recordVideo: return .action
        case .ifDetectAI: return .ai
        }
    }

    var isDistanceBlock: Bool {
        switch self {
        case .forward, .backward, .right, .left, .up, .down: return true
        default: return false
        }
    }

    var title: String {
        switch self {
        case .forward:     return "Adelante"
        case .backward:    return "Atrás"
        case .right:       return "Derecha"
        case .left:        return "Izquierda"
        case .up:          return "Subir"
        case .down:        return "Bajar"
        case .turnRight:   return "Girar der."
        case .turnLeft:    return "Girar izq."
        case .wait:        return "Esperar"
        case .speed:       return "Velocidad"
        case .photo:       return "Tomar foto"
        case .recordVideo: return "Grabar video"
        case .ifDetectAI:  return "Si detecta IA"
        }
    }

    var shortPaletteLabel: String {
        switch self {
        case .forward:     return "Adelante"
        case .backward:    return "Atrás"
        case .right:       return "Derecha"
        case .left:        return "Izquierda"
        case .up:          return "Subir"
        case .down:        return "Bajar"
        case .turnRight:   return "Girar ↻"
        case .turnLeft:    return "Girar ↺"
        case .wait:        return "Esperar"
        case .speed:       return "Velocidad"
        case .photo:       return "Foto"
        case .recordVideo: return "Grabar"
        case .ifDetectAI:  return "Si detecta"
        }
    }

    var icon: String {
        switch self {
        case .forward:     return "arrow.up"
        case .backward:    return "arrow.down"
        case .right:       return "arrow.right"
        case .left:        return "arrow.left"
        case .up:          return "arrow.up.to.line"
        case .down:        return "arrow.down.to.line"
        case .turnRight:   return "arrow.clockwise"
        case .turnLeft:    return "arrow.counterclockwise"
        case .wait:        return "timer"
        case .speed:       return "gauge.with.needle"
        case .photo:       return "camera.fill"
        case .recordVideo: return "video.fill"
        case .ifDetectAI:  return "sparkles"
        }
    }

    var color: Color {
        switch self {
        case .photo:
            return Color(red: 0.85, green: 0.25, blue: 0.52) // Distinct Camera Magenta
        case .recordVideo:
            return Color(red: 0.86, green: 0.18, blue: 0.22) // Cinema Red
        case .speed:
            return Color(red: 0.20, green: 0.65, blue: 0.38) // Speed Green
        case .ifDetectAI:
            return Color(red: 0.35, green: 0.28, blue: 0.88) // Apple Intelligence Indigo
        default:
            return category.color
        }
    }

    var hasNumericParameter: Bool {
        self != .photo
    }

    var unit: String {
        switch self {
        case .forward, .backward, .right, .left, .up, .down: return "m"
        case .turnRight, .turnLeft: return "°"
        case .wait, .recordVideo, .ifDetectAI: return "s"
        case .speed: return "m/s"
        case .photo: return ""
        }
    }

    var defaultValue: Double {
        switch self {
        case .forward, .backward, .right, .left: return 10
        case .up, .down: return 5
        case .turnRight, .turnLeft: return 90
        case .wait: return 2
        case .speed: return 2.0
        case .photo: return 0.5
        case .recordVideo: return 5
        case .ifDetectAI: return 5
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .forward, .backward, .right, .left: return 0.2...100
        case .up, .down: return 0.2...50
        case .turnRight, .turnLeft: return 15...360
        case .wait: return 0.5...30
        case .speed: return 0.5...6.0
        case .photo: return 0...5
        case .recordVideo: return 1...60
        case .ifDetectAI: return 2...30
        }
    }

    var step: Double {
        switch self {
        case .forward, .backward, .right, .left: return 0.5
        case .up, .down: return 0.5
        case .turnRight, .turnLeft: return 15
        case .wait: return 0.5
        case .speed: return 0.5
        case .photo: return 0.5
        case .recordVideo: return 1
        case .ifDetectAI: return 1
        }
    }

    var presets: [Double] {
        switch self {
        case .forward, .backward, .right, .left: return [0.5, 1, 2, 5, 10, 25]
        case .up, .down: return [0.5, 1, 2, 5, 10, 20]
        case .turnRight, .turnLeft: return [45, 90, 135, 180, 360]
        case .wait: return [1, 2, 3, 5, 10]
        case .speed: return [1.0, 2.0, 3.0, 4.0, 5.0]
        case .photo: return []
        case .recordVideo: return [3, 5, 10, 15, 30]
        case .ifDetectAI: return [3, 5, 10, 15]
        }
    }

    /// Presets in meters when the user switches a distance block to centimeters (`cm`).
    var centimeterPresetsMeters: [Double] {
        [0.2, 0.3, 0.5, 0.8, 1.0, 1.5, 2.0]
    }

    func formatValue(_ value: Double, distanceUnit: DistanceUnit = .meters) -> String {
        switch self {
        case .photo:
            return "1080p"
        case .recordVideo:
            return "\(Int(value.rounded())) s"
        case .ifDetectAI:
            return "\(Int(value.rounded())) s"
        case .speed:
            return String(format: "%.1f %@", value, unit)
        case .wait:
            let isWhole = abs(value.rounded() - value) < 0.05
            return isWhole ? "\(Int(value.rounded())) \(unit)" : String(format: "%.1f %@", value, unit)
        case .turnRight, .turnLeft:
            return "\(Int(value.rounded()))\(unit)"
        default:
            if isDistanceBlock && (distanceUnit == .centimeters || value < 0.995) {
                let cm = Int((value * 100.0).rounded())
                return "\(cm) cm"
            }
            let isWhole = abs(value.rounded() - value) < 0.05
            return isWhole ? "\(Int(value.rounded())) \(unit)" : String(format: "%.1f %@", value, unit)
        }
    }
}

// MARK: - Route Block Model

struct RouteBlock: Identifiable, Equatable, Codable, Sendable {
    var id: UUID = UUID()
    var type: RouteBlockType
    var value: Double
    var distanceUnit: DistanceUnit = .meters
    var aiTarget: AIDetectTarget = .person
    var aiAction: AIDetectAction = .photo

    init(
        id: UUID = UUID(),
        type: RouteBlockType,
        value: Double? = nil,
        distanceUnit: DistanceUnit? = nil,
        aiTarget: AIDetectTarget = .person,
        aiAction: AIDetectAction = .photo
    ) {
        self.id = id
        self.type = type
        let v = value ?? type.defaultValue
        self.value = v
        if let distanceUnit {
            self.distanceUnit = distanceUnit
        } else {
            self.distanceUnit = (type.isDistanceBlock && v < 1.0) ? .centimeters : .meters
        }
        self.aiTarget = aiTarget
        self.aiAction = aiAction
    }

    var formattedValue: String {
        if type == .ifDetectAI {
            return "\(aiTarget.rawValue) → \(aiAction.rawValue) (\(Int(value.rounded()))s)"
        }
        return type.formatValue(value, distanceUnit: distanceUnit)
    }

    var scriptLine: String {
        switch type {
        case .forward:     return "ADELANTE \(formatDistanceScript(value))"
        case .backward:    return "ATRAS \(formatDistanceScript(value))"
        case .right:       return "DERECHA \(formatDistanceScript(value))"
        case .left:        return "IZQUIERDA \(formatDistanceScript(value))"
        case .up:          return "SUBIR \(formatDistanceScript(value))"
        case .down:        return "BAJAR \(formatDistanceScript(value))"
        case .turnRight:   return "GIRAR \(cleanNumber(abs(value)))"
        case .turnLeft:    return "GIRAR -\(cleanNumber(abs(value)))"
        case .wait:        return "ESPERAR \(cleanNumber(value))"
        case .speed:       return "VELOCIDAD \(String(format: "%.1f", value))"
        case .photo:       return "FOTO"
        case .recordVideo: return "GRABAR \(cleanNumber(value))"
        case .ifDetectAI:  return "SI_IA \(aiTarget.scriptToken) \(aiAction.scriptToken) \(cleanNumber(value))"
        }
    }

    private func formatDistanceScript(_ meters: Double) -> String {
        if distanceUnit == .centimeters || meters < 0.995 {
            return "\(Int((meters * 100.0).rounded()))CM"
        }
        return cleanNumber(meters)
    }

    private func cleanNumber(_ v: Double) -> String {
        if abs(v.rounded() - v) < 0.01 {
            return String(Int(v.rounded()))
        }
        return String(format: "%.2f", v).replacingOccurrences(of: #"0$"#, with: "", options: .regularExpression)
    }
}

// MARK: - Bidirectional Script Codec

enum RouteBlockCodec {
    static func toScript(_ blocks: [RouteBlock]) -> String {
        blocks.map(\.scriptLine).joined(separator: "\n")
    }

    static func fromScript(_ script: String) -> [RouteBlock] {
        var result: [RouteBlock] = []
        let lines = script.components(separatedBy: .newlines)
        for rawLine in lines {
            let cleaned = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty || cleaned.hasPrefix("#") || cleaned.hasPrefix("//") { continue }
            let parts = cleaned.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first else { continue }
            let cmd = first.uppercased()

            if cmd == "FOTO" || cmd == "PHOTO" || cmd == "SNAP" {
                result.append(RouteBlock(type: .photo))
                continue
            }

            if cmd == "SI_IA" || cmd == "IF_AI" || cmd == "DETECTAR" {
                let target = parts.count >= 2 ? AIDetectTarget.fromScript(String(parts[1])) : .person
                let action = parts.count >= 3 ? AIDetectAction.fromScript(String(parts[2])) : .photo
                let secs = (parts.count >= 4 ? Double(parts[3].replacingOccurrences(of: ",", with: ".")) : nil) ?? 5.0
                result.append(RouteBlock(type: .ifDetectAI, value: max(2, min(30, secs)), aiTarget: target, aiAction: action))
                continue
            }

            guard parts.count >= 2 else { continue }
            let rawToken = String(parts[1]).uppercased().replacingOccurrences(of: ",", with: ".")
            let isCm = rawToken.hasSuffix("CM")
            let numericToken = rawToken
                .replacingOccurrences(of: "CM", with: "")
                .replacingOccurrences(of: "M", with: "")
                .replacingOccurrences(of: "S", with: "")
            guard let parsed = Double(numericToken) else { continue }
            let distMeters = isCm ? (parsed / 100.0) : parsed
            let unit: DistanceUnit = isCm ? .centimeters : (distMeters < 1.0 ? .centimeters : .meters)

            switch cmd {
            case "ADELANTE", "FORWARD":
                result.append(RouteBlock(type: .forward, value: max(0.2, distMeters), distanceUnit: unit))
            case "ATRAS", "ATRÁS", "BACK":
                result.append(RouteBlock(type: .backward, value: max(0.2, distMeters), distanceUnit: unit))
            case "DERECHA", "RIGHT":
                result.append(RouteBlock(type: .right, value: max(0.2, distMeters), distanceUnit: unit))
            case "IZQUIERDA", "LEFT":
                result.append(RouteBlock(type: .left, value: max(0.2, distMeters), distanceUnit: unit))
            case "SUBIR", "UP":
                result.append(RouteBlock(type: .up, value: max(0.2, distMeters), distanceUnit: unit))
            case "BAJAR", "DOWN":
                result.append(RouteBlock(type: .down, value: max(0.2, distMeters), distanceUnit: unit))
            case "GIRAR", "TURN", "ROTATE", "YAW":
                if parsed < 0 {
                    result.append(RouteBlock(type: .turnLeft, value: max(1, abs(parsed))))
                } else {
                    result.append(RouteBlock(type: .turnRight, value: max(1, parsed)))
                }
            case "ESPERAR", "HOVER", "WAIT":
                result.append(RouteBlock(type: .wait, value: max(0.5, parsed)))
            case "GRABAR", "VIDEO", "RECORD":
                result.append(RouteBlock(type: .recordVideo, value: max(1, min(60, parsed))))
            case "VELOCIDAD", "SPEED":
                result.append(RouteBlock(type: .speed, value: max(0.5, min(8.0, parsed))))
            default:
                continue
            }
        }
        return result
    }
}

// MARK: - Live 2D + Altitude Route Simulator (Preview)

struct SimulatedPoint: Equatable, Sendable {
    let blockID: UUID?
    let x: Double          // East / Right in local meters
    let y: Double          // North / Forward in local meters
    let altitude: Double   // Relative meters
    let headingDeg: Double // 0 = Forward (+Y), clockwise
    let isPhoto: Bool
    let isHover: Bool
}

struct RouteSimulation: Equatable, Sendable {
    let points: [SimulatedPoint]
    let totalDistanceMeters: Double
    let maxAltitudeMeters: Double
    let minAltitudeMeters: Double
    let estimatedSeconds: Double
    let photoCount: Int
    let waypointCount: Int
}

enum RouteBlockSimulator {
    static func simulate(_ blocks: [RouteBlock], startAltitude: Double = 5.0) -> RouteSimulation {
        let baseAlt = max(1.5, startAltitude)
        var x = 0.0
        var y = 0.0
        var alt = baseAlt
        var heading = 0.0 // 0 deg = +Y (Forward), 90 deg = +X (Right)
        var speed = 2.0

        var points: [SimulatedPoint] = [
            SimulatedPoint(blockID: nil, x: 0, y: 0, altitude: alt, headingDeg: 0, isPhoto: false, isHover: false)
        ]

        var totalDist = 0.0
        var estSec = 0.0
        var maxAlt = alt
        var minAlt = alt
        var photos = 0
        var waypoints = 0

        for block in blocks {
            switch block.type {
            case .speed:
                speed = max(0.5, min(8.0, block.value))
            case .turnRight:
                heading = (heading + abs(block.value)).truncatingRemainder(dividingBy: 360.0)
                estSec += abs(block.value) / 60.0 + 0.5
                waypoints += 1
                points.append(SimulatedPoint(blockID: block.id, x: x, y: y, altitude: alt, headingDeg: heading, isPhoto: false, isHover: false))
            case .turnLeft:
                heading = (heading - abs(block.value)).truncatingRemainder(dividingBy: 360.0)
                if heading < 0 { heading += 360.0 }
                estSec += abs(block.value) / 60.0 + 0.5
                waypoints += 1
                points.append(SimulatedPoint(blockID: block.id, x: x, y: y, altitude: alt, headingDeg: heading, isPhoto: false, isHover: false))
            case .wait:
                estSec += max(0, block.value)
                waypoints += 1
                points.append(SimulatedPoint(blockID: block.id, x: x, y: y, altitude: alt, headingDeg: heading, isPhoto: false, isHover: true))
            case .photo:
                photos += 1
                estSec += 0.8
                waypoints += 1
                points.append(SimulatedPoint(blockID: block.id, x: x, y: y, altitude: alt, headingDeg: heading, isPhoto: true, isHover: false))
            case .recordVideo:
                estSec += max(1.0, block.value)
                waypoints += 1
                points.append(SimulatedPoint(blockID: block.id, x: x, y: y, altitude: alt, headingDeg: heading, isPhoto: true, isHover: true))
            case .ifDetectAI:
                if block.aiAction == .photo || block.aiAction == .markPinAndPhoto {
                    photos += 1
                }
                estSec += max(2.0, block.value)
                waypoints += 1
                points.append(SimulatedPoint(blockID: block.id, x: x, y: y, altitude: alt, headingDeg: heading, isPhoto: false, isHover: true))
            case .up:
                let prev = alt
                alt = max(1.5, alt + block.value)
                let delta = abs(alt - prev)
                estSec += delta / 1.0
                maxAlt = max(maxAlt, alt)
                waypoints += 1
                points.append(SimulatedPoint(blockID: block.id, x: x, y: y, altitude: alt, headingDeg: heading, isPhoto: false, isHover: false))
            case .down:
                let prev = alt
                alt = max(1.5, alt - block.value)
                let delta = abs(alt - prev)
                estSec += delta / 1.0
                minAlt = min(minAlt, alt)
                waypoints += 1
                points.append(SimulatedPoint(blockID: block.id, x: x, y: y, altitude: alt, headingDeg: heading, isPhoto: false, isHover: false))
            case .forward:
                let rad = heading * .pi / 180.0
                x += block.value * sin(rad)
                y += block.value * cos(rad)
                totalDist += block.value
                estSec += block.value / speed
                waypoints += 1
                points.append(SimulatedPoint(blockID: block.id, x: x, y: y, altitude: alt, headingDeg: heading, isPhoto: false, isHover: false))
            case .backward:
                let rad = heading * .pi / 180.0
                x -= block.value * sin(rad)
                y -= block.value * cos(rad)
                totalDist += block.value
                estSec += block.value / speed
                waypoints += 1
                points.append(SimulatedPoint(blockID: block.id, x: x, y: y, altitude: alt, headingDeg: heading, isPhoto: false, isHover: false))
            case .right:
                let rad = (heading + 90.0) * .pi / 180.0
                x += block.value * sin(rad)
                y += block.value * cos(rad)
                totalDist += block.value
                estSec += block.value / speed
                waypoints += 1
                points.append(SimulatedPoint(blockID: block.id, x: x, y: y, altitude: alt, headingDeg: heading, isPhoto: false, isHover: false))
            case .left:
                let rad = (heading - 90.0) * .pi / 180.0
                x += block.value * sin(rad)
                y += block.value * cos(rad)
                totalDist += block.value
                estSec += block.value / speed
                waypoints += 1
                points.append(SimulatedPoint(blockID: block.id, x: x, y: y, altitude: alt, headingDeg: heading, isPhoto: false, isHover: false))
            }
        }

        return RouteSimulation(
            points: points,
            totalDistanceMeters: totalDist,
            maxAltitudeMeters: maxAlt,
            minAltitudeMeters: minAlt,
            estimatedSeconds: estSec,
            photoCount: photos,
            waypointCount: waypoints
        )
    }
}

// MARK: - Starter Templates

struct RouteBlockTemplate: Identifiable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let icon: String
    let blocks: [RouteBlock]

    static let all: [RouteBlockTemplate] = [
        RouteBlockTemplate(
            id: "square",
            name: "Cuadrado 15 m",
            subtitle: "Perímetro cerrado con foto en cada esquina",
            icon: "square",
            blocks: [
                RouteBlock(type: .speed, value: 2.0),
                RouteBlock(type: .up, value: 5),
                RouteBlock(type: .forward, value: 15),
                RouteBlock(type: .photo),
                RouteBlock(type: .turnRight, value: 90),
                RouteBlock(type: .forward, value: 15),
                RouteBlock(type: .photo),
                RouteBlock(type: .turnRight, value: 90),
                RouteBlock(type: .forward, value: 15),
                RouteBlock(type: .photo),
                RouteBlock(type: .turnRight, value: 90),
                RouteBlock(type: .forward, value: 15),
                RouteBlock(type: .turnRight, value: 90),
            ]
        ),
        RouteBlockTemplate(
            id: "roundtrip",
            name: "Ida y vuelta 20 m",
            subtitle: "Avanza, espera 2s y regresa",
            icon: "arrow.left.arrow.right",
            blocks: [
                RouteBlock(type: .speed, value: 2.5),
                RouteBlock(type: .up, value: 5),
                RouteBlock(type: .forward, value: 20),
                RouteBlock(type: .photo),
                RouteBlock(type: .wait, value: 2),
                RouteBlock(type: .backward, value: 20),
            ]
        ),
        RouteBlockTemplate(
            id: "pano360",
            name: "Panorama 360°",
            subtitle: "Sube 10m y toma 4 fotos cada 90°",
            icon: "camera.aperture",
            blocks: [
                RouteBlock(type: .up, value: 10),
                RouteBlock(type: .photo),
                RouteBlock(type: .turnRight, value: 90),
                RouteBlock(type: .photo),
                RouteBlock(type: .turnRight, value: 90),
                RouteBlock(type: .photo),
                RouteBlock(type: .turnRight, value: 90),
                RouteBlock(type: .photo),
                RouteBlock(type: .turnRight, value: 90),
            ]
        ),
        RouteBlockTemplate(
            id: "l_scan",
            name: "Recorrido en L",
            subtitle: "Derecha 20m, giro 90° y adelante 20m",
            icon: "arrow.turn.up.right",
            blocks: [
                RouteBlock(type: .speed, value: 2.0),
                RouteBlock(type: .up, value: 5),
                RouteBlock(type: .right, value: 20),
                RouteBlock(type: .turnRight, value: 90),
                RouteBlock(type: .forward, value: 20),
                RouteBlock(type: .wait, value: 2),
            ]
        ),
    ]
}
