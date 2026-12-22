import Foundation
import UIKit

/// Apple ID sign-in help (2.0.0, extended in 2.1.0). The Apple ID and password stay in this
/// phone's keychain and are typed into the focused Mac field as keyboard input. They are never
/// shown, logged or put in a chat.
enum VibeAppleID {
    enum Place: String, CaseIterable, Identifiable {
        case appStore, xcode, icloud

        var id: String { rawValue }

        var title: String {
            switch self {
            case .appStore: return "Sign in to App Store"
            case .xcode: return "Sign in to Xcode"
            case .icloud: return "Sign in to iCloud"
            }
        }

        var placeName: String {
            switch self {
            case .appStore: return "App Store"
            case .xcode: return "Xcode"
            case .icloud: return "iCloud"
            }
        }

        /// Opens the sign-in screen on the Mac, clicks Sign In when it can, and reports whether a
        /// text field has focus. The app types the password only when READY=yes.
        var openCommand: String {
            let open: String
            let process: String
            switch self {
            case .appStore:
                open = "open -a \"App Store\"; sleep 5"
                process = "App Store"
            case .xcode:
                open = "open -a Xcode; sleep 5; osascript -e 'tell application \"Xcode\" to activate' -e 'tell application \"System Events\" to keystroke \",\" using command down' -e 'delay 2' >/dev/null 2>&1 || true"
                process = "Xcode"
            case .icloud:
                open = "open \"x-apple.systempreferences:com.apple.AppleAccount-Settings.extension\"; sleep 5"
                process = "System Settings"
            }
            return "\(open); osascript -e 'tell application \"System Events\" to tell process \"\(process)\" to click (first button of window 1 whose name contains \"Sign In\" or description contains \"Sign In\")' >/dev/null 2>&1 || true; sleep 2; role=$(osascript -e 'tell application \"System Events\" to tell process \"\(process)\" to get role of (value of attribute \"AXFocusedUIElement\")' 2>/dev/null || true); echo \"FOCUSED=$role\"; case \"$role\" in *TextField*) echo \"READY=yes\";; *) echo \"READY=no\";; esac"
        }
    }

    private static func cleanID() -> String {
        VibeSettings.appleID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @MainActor
    private static func macRunning() -> Bool {
        henge_vm_state() == 1
    }

    /// Types the saved Apple ID into the focused field on the Mac.
    @MainActor
    static func typeAppleID() async -> String {
        guard macRunning() else { return "The Mac is not running." }
        let id = cleanID()
        guard !id.isEmpty else { return "Save your Apple ID in Settings first." }
        await Keys.typeSlowly(id)
        return "Apple ID typed into the Mac."
    }

    /// Types the saved Apple ID password into the focused secure field on the Mac.
    @MainActor
    static func typePassword() async -> String {
        guard macRunning() else { return "The Mac is not running." }
        let password = VibeSettings.applePassword
        guard !password.isEmpty else { return "Save your Apple ID password in Settings first." }
        await Keys.typeSlowly(password)
        return "Apple ID password typed into the Mac."
    }

    /// Types the code into the focused field on the Mac, then clears the saved code.
    @MainActor
    static func typeTwoFactor(_ raw: String) async -> String {
        let code = raw.filter { $0.isNumber }
        guard !code.isEmpty else { return "Type the two-factor code first." }
        guard macRunning() else { return "The Mac is not running." }
        await Keys.typeSlowly(code)
        VibeKeychain.save("", account: VibeSettings.appleTwoFactorAccount)
        return "Two-factor code typed into the Mac."
    }

    /// Types the Apple ID, Tab, the password and Return into the focused Mac sign-in form.
    /// Works for the Xcode Accounts window, the App Store and an iCloud prompt.
    @MainActor
    static func fillSignInForm() async -> String {
        guard macRunning() else { return "The Mac is not running." }
        let id = cleanID()
        let password = VibeSettings.applePassword
        guard !id.isEmpty, !password.isEmpty else {
            return "Save your Apple ID and password in Settings first."
        }
        await Keys.typeSlowly(id)
        try? await Task.sleep(nanoseconds: 150_000_000)
        Keys.press(Keys.tab)
        try? await Task.sleep(nanoseconds: 150_000_000)
        await Keys.typeSlowly(password)
        try? await Task.sleep(nanoseconds: 150_000_000)
        Keys.press(Keys.returnKey)
        return "Apple ID and password typed into the Mac. If the Mac asks for a two-factor code, type it in Settings."
    }

    /// Types only a saved two-factor code, if one is waiting in Settings.
    @MainActor
    static func typeSavedTwoFactor() async -> String {
        await typeTwoFactor(VibeKeychain.read(account: VibeSettings.appleTwoFactorAccount))
    }

    /// One button per place: opens the sign-in screen in the Mac, checks that a text field has
    /// focus, types the saved Apple ID and password, and fills the saved two-factor code when
    /// the Mac has had time to ask for it. Never types the password into a field that is not a
    /// text field.
    @MainActor
    static func signIn(_ place: Place, session: VibeSession) async -> String {
        guard macRunning() else { return "The Mac is not running." }
        let id = cleanID()
        let password = VibeSettings.applePassword
        guard !id.isEmpty, !password.isEmpty else {
            return "Save your Apple ID and password in Settings first."
        }
        let opened = await session.runMacPlan(summary: "Open the \(place.placeName) sign-in on the Mac.", steps: [
            ("Opening the \(place.placeName) sign-in on the Mac.", place.openCommand)
        ])
        guard opened.ok else {
            return "The Mac could not open the \(place.placeName) sign-in. Make sure the Mac helper is running, then try again."
        }
        let ready = opened.output.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == "READY=yes" }
        guard ready else {
            return "The \(place.placeName) sign-in box on the Mac is not ready, so I did not type your password. Open the sign-in window in \(place.placeName) on the Mac, then tap this button again."
        }
        await Keys.typeSlowly(id)
        try? await Task.sleep(nanoseconds: 200_000_000)
        Keys.press(Keys.tab)
        try? await Task.sleep(nanoseconds: 200_000_000)
        await Keys.typeSlowly(password)
        try? await Task.sleep(nanoseconds: 200_000_000)
        Keys.press(Keys.returnKey)
        var note = "Sent the Apple ID and password to the \(place.placeName) sign-in on the Mac."
        let code = VibeKeychain.read(account: VibeSettings.appleTwoFactorAccount).filter { $0.isNumber }
        if !code.isEmpty {
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            await Keys.typeSlowly(code)
            try? await Task.sleep(nanoseconds: 200_000_000)
            Keys.press(Keys.returnKey)
            VibeKeychain.save("", account: VibeSettings.appleTwoFactorAccount)
            note += " The app also typed the saved two-factor code."
        } else {
            note += " If the Mac asks for a two-factor code, type it in Settings and tap Type two-factor code in the Mac."
        }
        return note
    }
}
