import Foundation
import UIKit

/// Fills the Setup Assistant Mac account screen from the saved keychain account. The app reads
/// the saved full name, account name and password and types them through the existing app-to-Mac
/// keyboard path, the same way it types the Mac password and the saved Apple ID. No agent turn
/// starts, no chat message is added and the agent stays idle. The password never appears in a
/// status line or a log.
///
/// With the Mac helper ready, the app reads the frontmost app and the focused control through
/// the read-only `ax` job. Before the helper is ready (a fresh Mac at Setup Assistant), the app
/// reads the Mac screen with the Setup Assistant screen reader (VibeSetup.readScreen). Then it
/// types only when the screen shows the account screen and the field for the current step.
@MainActor
enum VibeAccountFill {
    /// How many fields are already filled on this Setup Assistant screen.
    private static var step = 0
    private static var running = false

    /// Starts again from the name field. Called when the saved Mac account changes.
    static func reset() {
        step = 0
    }

    /// Runs one press of **Fill Mac account in Setup Assistant** and returns the short spoken
    /// line for VoiceOver and the status row.
    static func run(session: VibeSession) async -> String {
        guard !running else { return "The Mac account fill is already running." }
        running = true
        defer { running = false }

        let account = VibeSavedAccount(fullName: VibeSettings.setupFullName,
                                       accountName: VibeSettings.setupAccountName,
                                       password: VibeSettings.setupPassword)
        if let problem = VibeAccountFillPolicy.accountProblem(account) {
            step = 0
            return problem
        }
        guard session.vmState == 1 else { return VibeAccountFillPolicy.macNotRunningLine }
        guard !session.busy, session.activeJobId == nil else {
            return "The Mac is busy with another task. Wait for it to finish, then try again."
        }

        var latest = ""
        for _ in 0..<4 {
            let snapshot = await readSnapshot(session: session)
            let action = VibeAccountFillPolicy.action(step: step, snapshot: snapshot, account: account, macRunning: session.vmState == 1)
            switch action {
            case .stop(let line):
                if latest.isEmpty { return line }
                // After a filled field the line already says which field it waits for.
                return line.hasPrefix("Waiting for the ") ? latest + " Nothing typed." : latest + " " + line
            case .type(let field, let text, let line, let nextStep):
                await Keys.typeSlowly(text)
                try? await Task.sleep(nanoseconds: 250_000_000)
                step = nextStep
                latest = line
                let fields = VibeAccountFillPolicy.sequence(confirmExists: snapshot?.hasConfirmPasswordField ?? false)
                guard let index = fields.firstIndex(of: field), index + 1 < fields.count else {
                    return line
                }
                // Move focus to the next field, then check focus again before any typing.
                Keys.press(Keys.tab)
                try? await Task.sleep(nanoseconds: 450_000_000)
            }
        }
        return latest
    }

    /// Reads the account screen. With the helper ready it reads the frontmost app and the
    /// focused control through the existing 2.2.0 `ax` job. Without the helper, or when the
    /// tree cannot be read, it reads the Mac screen with the Setup Assistant screen reader.
    private static func readSnapshot(session: VibeSession) async -> VibeAccountFocusSnapshot? {
        if session.agentReady, let answer = await session.readSetupAssistantFocus(), let view = answer.view {
            let controls = (view.lines + view.options).map { VibeAccountFocusControl(role: $0.role, label: $0.label) }
            return VibeAccountFocusSnapshot(app: answer.appName, focusedRole: view.focusedRole, focusedLabel: view.focusedLabel, controls: controls)
        }
        return await readScreenSnapshot(session: session)
    }

    /// Reads the Mac screen without the helper (framebuffer capture plus VibeSetup.readScreen,
    /// the same reader the screen chat and web remote use) and turns it into a focus snapshot.
    /// Only the Setup Assistant account screen with the next field label can be typed into.
    private static func readScreenSnapshot(session: VibeSession) async -> VibeAccountFocusSnapshot? {
        let width = session.setupDisplayWidth
        let height = session.setupDisplayHeight
        guard width > 0, height > 0 else { return nil }
        let screen = await Task.detached(priority: .utility) {
            VibeSetup.readScreen(displayWidth: width, displayHeight: height)
        }.value
        guard let screen else { return nil }
        return VibeAccountFillPolicy.screenSnapshot(kind: screen.kind.rawValue,
                                                    fieldLabels: screen.fields.map(\.label),
                                                    step: step)
    }
}
