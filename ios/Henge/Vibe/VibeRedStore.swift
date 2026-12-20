import Foundation
import UIKit

/// Hands a finished unsigned IPA to Red Store, if Red Store is installed. Developer OS never signs
/// the IPA and never touches an Apple ID, a password or a certificate. All of that stays in Red Store.
enum VibeRedStore {
    private static let schemes = ["redstore", "red-store", "scarlet"]

    static var isInstalled: Bool {
        schemes.contains { scheme in
            guard let url = URL(string: "\(scheme)://") else { return false }
            return UIApplication.shared.canOpenURL(url)
        }
    }

    @MainActor private static var activeController: UIDocumentInteractionController?

    @MainActor private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.windows.first(where: \.isKeyWindow)?.rootViewController
            ?? scene?.windows.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    /// Shows the system "Open in" menu for the IPA. Returns a short plain sentence to speak.
    @MainActor
    static func handOff(ipa: URL) -> String {
        guard FileManager.default.fileExists(atPath: ipa.path) else {
            return "I could not find the IPA file. Wait for the build to finish, then try again."
        }
        guard isInstalled else {
            return "Red Store is not installed on this iPhone. Install Red Store, or use Share in the Projects tab to send the IPA to another signing app."
        }
        guard let presenter = topViewController() else {
            return "Red Store is installed, but I could not open the menu. Use Share in the Projects tab."
        }
        let controller = UIDocumentInteractionController(url: ipa)
        controller.name = ipa.lastPathComponent
        activeController = controller
        let shown = controller.presentOpenInMenu(from: presenter.view.bounds, in: presenter.view, animated: true)
        if !shown {
            return "Red Store is installed, but the open-in menu did not appear. Use Share in the Projects tab."
        }
        return "Choose Red Store in the menu. Red Store signs and installs the unsigned IPA."
    }
}
