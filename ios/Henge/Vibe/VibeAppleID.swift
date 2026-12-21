import Foundation
import UIKit

/// Apple ID sign-in help (2.0.0). The Apple ID and password stay in this phone's keychain and are
/// typed into the focused Mac field as keyboard input. They are never shown, logged or put in chat.
enum VibeAppleID {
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
}
