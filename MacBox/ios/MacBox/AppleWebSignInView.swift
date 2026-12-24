import SwiftUI
import WebKit
import UIKit

/// In-app Apple sign-in: Apple's own accessible sign-in page in a WKWebView.
/// The user types their Apple ID, password and two-factor code directly in
/// Apple's page. MacBox never reads or logs them.
///
/// When the page lands on the developer.apple.com account area (not the
/// sign-in page) and that page has finished loading, or when myacinfo and the
/// developer session cookies (dqsid, itctx, DES...) are present, MacBox loads
/// the developer portal identifiers page in the same web view. When that page
/// finishes, MacBox waits one second for Apple to set all cookies, reads the
/// apple.com cookies from the persistent cookie store again and hands them over.
struct AppleWebSignInView: View {
    let onCookies: ([String: String]) -> Void
    let onFailure: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Apple sign in")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
                    .font(.body.weight(.semibold))
                    .accessibilityLabel("Close Apple sign in page")
                    .accessibilityHint("Closes the Apple sign in page.")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color(uiColor: .secondarySystemBackground))

            Text("Sign in to Apple on this page. MacBox closes this window when you are signed in.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Sign in to Apple on this page. MacBox closes this window when you are signed in.")

            AppleWebContainerView(onCookies: { cookies in
                onCookies(cookies)
                dismiss()
            }, onFailure: { detail in
                onFailure(detail)
                dismiss()
            })
            .accessibilityLabel("Apple sign in page")
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                UIAccessibility.post(notification: .screenChanged, argument: nil)
                UIAccessibility.post(notification: .announcement,
                                     argument: "Apple sign in page. Sign in to Apple. MacBox closes this window when you are signed in.")
            }
        }
    }
}

private struct AppleWebContainerView: UIViewRepresentable {
    let onCookies: ([String: String]) -> Void
    let onFailure: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCookies: onCookies, onFailure: onFailure)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = true
        webView.accessibilityLabel = "Apple sign in page"
        context.coordinator.webView = webView
        if let url = URL(string: "https://developer.apple.com/account/") {
            webView.load(URLRequest(url: url))
        }
        context.coordinator.startPolling()
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPolling()
        coordinator.cancelWork()
        webView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private enum Phase {
            case account
            case portal
            case settling
            case done
        }

        let onCookies: ([String: String]) -> Void
        let onFailure: (String) -> Void
        weak var webView: WKWebView?
        private var phase: Phase = .account
        private var finished = false
        private var timer: Timer?
        private var portalTimeout: DispatchWorkItem?
        private var accountPageFinished = false
        private var portalPageFinished = false

        private static let identifiersURL = "https://developer.apple.com/account/resources/identifiers/list"
        private static let portalWaitSeconds: TimeInterval = 12
        private static let cookieWaitSeconds: TimeInterval = 1

        init(onCookies: @escaping ([String: String]) -> Void, onFailure: @escaping (String) -> Void) {
            self.onCookies = onCookies
            self.onFailure = onFailure
        }

        deinit {
            timer?.invalidate()
            portalTimeout?.cancel()
        }

        func startPolling() {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                guard let self = self, !self.finished, let webView = self.webView else { return }
                self.check(webView: webView, url: webView.url)
            }
        }

        func stopPolling() {
            timer?.invalidate()
            timer = nil
        }

        func cancelWork() {
            portalTimeout?.cancel()
            portalTimeout = nil
        }

        // MARK: Navigation

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let url = webView.url
            if !finished {
                if phase == .account && Self.isDeveloperAccountPage(url) { accountPageFinished = true }
                if phase == .portal && Self.isDeveloperAccountPage(url) { portalPageFinished = true }
            }
            check(webView: webView, url: url)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        private func report(_ error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            guard !finished else { return }
            if phase == .portal {
                // The identifiers page did not load. The account page cookies are still usable.
                HengeLog.log("onboarding", "web sign in: identifiers page failed (\(ns.domain) \(ns.code))")
                beginSettle()
                return
            }
            finished = true
            phase = .done
            stopPolling()
            cancelWork()
            DispatchQueue.main.async { self.onFailure(error.localizedDescription) }
        }

        // MARK: Readiness

        private func check(webView: WKWebView, url: URL?) {
            guard !finished, phase == .account || phase == .portal else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                DispatchQueue.main.async {
                    guard let self = self, !self.finished else { return }
                    self.handleCookies(cookies, url: url)
                }
            }
        }

        private func handleCookies(_ cookies: [HTTPCookie], url: URL?) {
            let current = webView?.url ?? url
            switch phase {
            case .account:
                let map = Self.cookieMap(from: cookies)
                let hasMyacinfo = map.keys.contains { $0.caseInsensitiveCompare("myacinfo") == .orderedSame }
                let hasDeveloperCookie = map.keys.contains { Self.isDeveloperSessionCookie($0) }
                let pageReady = accountPageFinished && Self.isDeveloperAccountPage(current)
                if pageReady || (hasMyacinfo && hasDeveloperCookie && !map.isEmpty) {
                    HengeLog.log("onboarding", "web sign in: account ready (page \(pageReady), myacinfo \(hasMyacinfo), developer cookies \(hasDeveloperCookie))")
                    beginPortalLoad()
                }
            case .portal:
                if portalPageFinished && Self.isDeveloperAccountPage(current) {
                    HengeLog.log("onboarding", "web sign in: identifiers page ready")
                    beginSettle()
                }
            case .settling, .done:
                break
            }
        }

        private func beginPortalLoad() {
            guard !finished, phase == .account, let webView = self.webView else { return }
            phase = .portal
            portalPageFinished = false
            HengeLog.log("onboarding", "web sign in: loading identifiers page")
            if let url = URL(string: Self.identifiersURL) {
                webView.load(URLRequest(url: url))
            }
            let timeout = DispatchWorkItem { [weak self] in
                guard let self = self, !self.finished, self.phase == .portal else { return }
                HengeLog.log("onboarding", "web sign in: identifiers page timeout, using cookies now")
                self.beginSettle()
            }
            portalTimeout?.cancel()
            portalTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.portalWaitSeconds, execute: timeout)
        }

        private func beginSettle() {
            guard !finished, phase == .account || phase == .portal else { return }
            phase = .settling
            stopPolling()
            cancelWork()
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.cookieWaitSeconds) { [weak self] in
                guard let self = self, !self.finished, self.phase == .settling, let webView = self.webView else { return }
                self.finishWithCookies(webView: webView)
            }
        }

        private func finishWithCookies(webView: WKWebView) {
            guard !finished else { return }
            phase = .done
            finished = true
            stopPolling()
            cancelWork()
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self = self else { return }
                let map = Self.cookieMap(from: cookies)
                HengeLog.log("onboarding", "web sign in: read \(map.count) cookies after page finish")
                DispatchQueue.main.async { self.onCookies(map) }
            }
        }

        // MARK: Cookies and pages

        /// True for a developer.apple.com page in the account area, never the sign-in page.
        static func isDeveloperAccountPage(_ url: URL?) -> Bool {
            let host = url?.host?.lowercased() ?? ""
            let path = url?.path.lowercased() ?? ""
            guard host == "developer.apple.com" || host.hasSuffix(".developer.apple.com") else { return false }
            guard path.hasPrefix("/account") else { return false }
            return !path.contains("signin") && !path.contains("login")
        }

        /// Developer session cookies Apple sets after sign-in: dqsid, itctx and the DES trust cookie.
        static func isDeveloperSessionCookie(_ name: String) -> Bool {
            let lower = name.lowercased()
            if lower == "dqsid" || lower == "itctx" { return true }
            return name.contains("DES")
        }

        /// One cookie map for the cookie header. Cookies from developer.apple.com and
        /// developerservices2.apple.com win over same-named cookies from other apple.com
        /// hosts, so nothing set for the developer portal is lost.
        static func cookieMap(from cookies: [HTTPCookie]) -> [String: String] {
            var map: [String: String] = [:]
            var ranks: [String: Int] = [:]
            for cookie in cookies {
                let domain = cookie.domain.lowercased()
                guard domain.hasSuffix("apple.com"), !cookie.value.isEmpty else { continue }
                let rank = domainRank(cookie.domain)
                if let old = ranks[cookie.name], old > rank { continue }
                map[cookie.name] = cookie.value
                ranks[cookie.name] = rank
            }
            return map
        }

        private static func domainRank(_ domain: String) -> Int {
            let d = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if d == "developer.apple.com" || d == "developerservices2.apple.com" { return 3 }
            if d == "apple.com" { return 2 }
            return 1
        }
    }
}
