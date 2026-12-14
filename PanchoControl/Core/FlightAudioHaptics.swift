import AudioToolbox
import Foundation
import UIKit

enum FlightAlertEvent: Sendable {
    case waypointReached
    case missionCompleted
    case aiDetected
    case lowBattery
    case gpsWarning
    case emergencyStop
}

/// Provides distinct audible + tactile (haptic) alerts for outdoor flight
/// when bright sunlight makes staring at the HUD impractical.
@MainActor
final class FlightAudioHaptics {
    var enabled: Bool = true
    private var lastLowBatteryChime = Date.distantPast
    private var lastGPSWarningChime = Date.distantPast

    func play(_ event: FlightAlertEvent) {
        guard enabled else { return }
        let now = Date()

        switch event {
        case .waypointReached:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            AudioServicesPlaySystemSound(1104) // Subtle tick

        case .missionCompleted:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            AudioServicesPlaySystemSound(1025) // Pleasant completion chime

        case .aiDetected:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            AudioServicesPlaySystemSound(1057) // Crisp ping

        case .lowBattery:
            guard now.timeIntervalSince(lastLowBatteryChime) >= 8.0 else { return }
            lastLowBatteryChime = now
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            AudioServicesPlaySystemSound(1005) // Alert tone

        case .gpsWarning:
            guard now.timeIntervalSince(lastGPSWarningChime) >= 4.0 else { return }
            lastGPSWarningChime = now
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            AudioServicesPlaySystemSound(1053)

        case .emergencyStop:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            AudioServicesPlaySystemSound(1073) // Urgent double alert
        }
    }
}
