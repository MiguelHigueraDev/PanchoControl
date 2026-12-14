import SwiftUI
import UIKit

@MainActor
enum OrientationLock {
    static var mask: UIInterfaceOrientationMask = .landscape

    static func setAllowPortrait(_ allow: Bool) {
        mask = allow ? .allButUpsideDown : .landscape

        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else { return }

        for window in scene.windows {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            window.rootViewController?.presentedViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }

        if !allow && scene.interfaceOrientation.isPortrait {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { _ in }
        }
    }
}

final class PanchoAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}

@main
struct PanchoControlApp: App {
    @UIApplicationDelegateAdaptor(PanchoAppDelegate.self) private var appDelegate
    @State private var controller = PanchoController()

    var body: some Scene {
        WindowGroup {
            RootView(controller: controller)
                .preferredColorScheme(.dark)
        }
    }
}
