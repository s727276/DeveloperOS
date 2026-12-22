import Foundation
import UIKit

/// Proximity lid lock (2.0.0): covering the iPhone proximity sensor locks the Mac, like closing a
/// MacBook lid. It sends Control-Command-Q to the running Mac, then releases the keys.
final class VibeLidLock: NSObject, ObservableObject {
    static let shared = VibeLidLock()
    private var started = false
    private var covered = false
    private var locking = false
    private weak var session: VibeSession?

    func start(session: VibeSession) {
        self.session = session
        guard !started else { return }
        started = true
        UIDevice.current.isProximityMonitoringEnabled = true
        NotificationCenter.default.addObserver(self, selector: #selector(stateChanged),
                                               name: UIDevice.proximityStateDidChangeNotification,
                                               object: nil)
    }

    @objc private func stateChanged() {
        let now = UIDevice.current.proximityState
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let was = self.covered
            self.covered = now
            // Lock once when the sensor becomes covered. Uncovering does not unlock the Mac.
            guard now, !was else { return }
            self.lockIfNeeded()
        }
    }

    private func lockIfNeeded() {
        guard VibeSettings.proximityLockOn, !locking else { return }
        locking = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.locking = false }
            guard let session = self.session,
                  session.vmState == 1 || session.vmState == 3 || session.vmState == 4 else { return }
            // Control-Command-Q is the macOS lock screen shortcut.
            henge_vm_key(Keys.control, 1)
            henge_vm_key(Keys.command, 1)
            try? await Task.sleep(nanoseconds: 20_000_000)
            henge_vm_key(16, 1) // Q
            try? await Task.sleep(nanoseconds: 20_000_000)
            henge_vm_key(16, 0)
            henge_vm_key(Keys.command, 0)
            henge_vm_key(Keys.control, 0)
            UIAccessibility.post(notification: .announcement, argument: "Lid closed. Mac locked.")
        }
    }
}
