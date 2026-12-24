import SwiftUI
import WebKit
import UIKit

/// In-app Apple sign-in: Apple's own accessible sign-in page in a WKWebView.
/// The user types their Apple ID, password and two-factor code directly in
/// Apple's page. MacBox never reads or logs them. When the page returns to the
/// developer.apple.com account home, or a myacinfo cookie appears for apple.com,
/// MacBox reads the apple.com cookies from the web view's persistent cookie
/// store and hands them over.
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
        webView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCookies: ([String: String]) -> Void
        let onFailure: (String) -> Void
        weak var webView: WKWebView?
        private var finished = false
        private var timer: Timer?

        init(onCookies: @escaping ([String: String]) -> Void, onFailure: @escaping (String) -> Void) {
            self.onCookies = onCookies
            self.onFailure = onFailure
        }

        deinit {
            timer?.invalidate()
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

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            check(webView: webView, url: webView.url)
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
            finished = true
            stopPolling()
            DispatchQueue.main.async { self.onFailure(error.localizedDescription) }
        }

        /// Success when a myacinfo cookie for apple.com exists, or the page is
        /// back on the developer.apple.com account home (not the sign-in page).
        private func check(webView: WKWebView, url: URL?) {
            guard !finished else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self = self, !self.finished else { return }
                var map: [String: String] = [:]
                for cookie in cookies where cookie.domain.lowercased().hasSuffix("apple.com") {
                    if !cookie.value.isEmpty { map[cookie.name] = cookie.value }
                }
                let hasMyacinfo = map.keys.contains { $0.caseInsensitiveCompare("myacinfo") == .orderedSame }
                let host = url?.host?.lowercased() ?? ""
                let path = url?.path.lowercased() ?? ""
                let onAccount = (host == "developer.apple.com" || host.hasSuffix(".developer.apple.com"))
                    && path.hasPrefix("/account")
                    && !path.contains("signin") && !path.contains("login")
                guard hasMyacinfo || onAccount, !map.isEmpty else { return }
                self.finished = true
                self.stopPolling()
                DispatchQueue.main.async { self.onCookies(map) }
            }
        }
    }
}
