import Foundation
import UIKit

/// Fills the Setup Assistant Mac account screen from the saved keychain account. The app reads
/// the saved full name, account name and password and types them through the existing app-to-Mac
/// keyboard path, the same way it types the Mac password and the saved Apple ID. No agent turn
/// starts, no chat message is added and the agent stays idle. The password never appears in a
/// status line or a log.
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
        guard session.agentReady else {
            return "The Mac helper is not ready yet. Wait for the Mac to finish starting, then try again."
        }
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

    /// Reads the frontmost app and the focused control through the existing 2.2.0 `ax` job.
    private static func readSnapshot(session: VibeSession) async -> VibeAccountFocusSnapshot? {
        guard let answer = await session.readSetupAssistantFocus(), let view = answer.view else { return nil }
        let controls = (view.lines + view.options).map { VibeAccountFocusControl(role: $0.role, label: $0.label) }
        return VibeAccountFocusSnapshot(app: answer.appName, focusedRole: view.focusedRole, focusedLabel: view.focusedLabel, controls: controls)
    }
}
