import Foundation
import CryptoKit

/// Apple ID sign-in through Apple's idmsa web service: the SRP flow Apple's web
/// sign-in uses (signin/init -> signin/complete -> two-factor code -> 2sv/trust).
/// This is now the default sign-in for MacBox. It uses the same anisette providers
/// and imported .sideconf identity as the GrandSlam flow, and the same keychain
/// entries for the Apple ID and password. The Apple ID, password, cookies and
/// tokens are never logged.
///
/// References (current open-source implementations):
/// - fastlane spaceship (client.rb do_sirp, send_shared_login_request; portal_client.rb cookie portal)
/// - asc-cli web auth (idmsa SRP, hashcash, 2FA flow, Developer Portal web session)
/// - Skykeep quince-auth (current idmsa origins and 2FA endpoints)
/// - XcodesLoginKit (2FA headers and trust)
/// - rclone iclouddrive backend (auth-start, federate, full SRP headers, explicit push)
enum IdmsaAuth {
    static let base = "https://idmsa.apple.com/appleauth/auth"
    static let icloudOrigin = "https://icloud.com/"
    static let idmsaOrigin = "https://idmsa.apple.com/"
    /// App Store Connect widget key, used when the sign-out redirect gives no key.
    static let fallbackServiceKey = "e0b80c3bf78523bfe80974d320935bfa30add02e1bff88ec2166c6bd5a706c42"
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// idmsa cannot be used (network, service down, unexpected answer).
    /// DeveloperServices.signIn catches this and tries GrandSlam.
    struct Fallback: Error, LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// Apple refused the anisette identity itself (for example code -29004).
    private struct IdentityRefused: Error {
        let code: Int
        let status: Int
        let detail: String
        var summary: String {
            "code \(code), HTTP \(status)\(detail.isEmpty ? "" : ": \(detail)")"
        }
    }

    static func log(_ line: String) { HengeLog.log("onboarding", "idmsa: \(line)") }

    // MARK: HTTP sessions and cookies

    /// Uses the shared cookie store so Apple's Set-Cookie answers (myacinfo, dqsid,
    /// itctx, the DES trust cookie) stay and go out with the next requests.
    private static let idmsaSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    /// Does not follow redirects. Used only for the widget key in the sign-out Location header.
    private static let noRedirectSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        return URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// Drop old Apple cookies so an old session cookie is never sent before a new one.
    static func clearAppleCookies() {
        let store = HTTPCookieStorage.shared
        for cookie in store.cookies ?? [] where cookie.domain.lowercased().hasSuffix("apple.com") {
            store.deleteCookie(cookie)
        }
    }

    /// Snapshot the Apple cookies for the developer portal requests.
    static func appleCookies() -> [String: String] {
        var out: [String: String] = [:]
        for cookie in HTTPCookieStorage.shared.cookies ?? [] {
            guard cookie.domain.lowercased().hasSuffix("apple.com") else { continue }
            out[cookie.name] = cookie.value
        }
        return out
    }

    /// Put saved cookies back before a two-factor code is checked.
    static func restoreCookies(_ cookies: [String: String]) {
        clearAppleCookies()
        let store = HTTPCookieStorage.shared
        for (name, value) in cookies {
            let props: [HTTPCookiePropertyKey: Any] = [
                .domain: ".apple.com",
                .path: "/",
                .name: name,
                .value: value,
                .secure: "TRUE",
                .expires: Date().addingTimeInterval(3600),
            ]
            if let cookie = HTTPCookie(properties: props) { store.setCookie(cookie) }
        }
    }

    /// Cookie header for developer.apple.com requests. The two-factor trust cookie
    /// needs quotes around its value (fastlane's DES workaround).
    static func cookieHeader(_ cookies: [String: String]) -> String {
        cookies.keys.sorted().map { name in
            var value = cookies[name] ?? ""
            if name.contains("DES") && !value.hasPrefix("\"") { value = "\"\(value)\"" }
            return "\(name)=\(value)"
        }.joined(separator: "; ")
    }

    private struct HTTPResult {
        let data: Data
        let response: HTTPURLResponse
        var status: Int { response.statusCode }
    }

    private static func send(_ url: URL, method: String, headers: [String: String], body: Data?) async throws -> HTTPResult {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, response) = try await idmsaSession.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw Fallback(reason: "Apple sent no HTTP answer.")
            }
            return HTTPResult(data: data, response: http)
        } catch let fallback as Fallback {
            throw fallback
        } catch {
            let host = url.host ?? "idmsa.apple.com"
            throw Fallback(reason: "Could not reach Apple's sign-in service (\(host)). Check the network and try again.")
        }
    }

    /// Headers for idmsa calls. SRP calls carry the idmsa origin; every other
    /// call (auth options, verify, trust, phone) expects the icloud.com origin.
    private static func baseHeaders(anisette: AnisetteHeaders, serviceKey: String, srpOrigin: Bool, json: Bool = true) -> [String: String] {
        var h: [String: String] = [:]
        for (k, v) in anisette.httpHeaders where !v.isEmpty { h[k] = v }
        h["Accept"] = "application/json, text/javascript"
        h["Accept-Language"] = "en-US,en;q=0.9"
        h["User-Agent"] = userAgent
        if json { h["Content-Type"] = "application/json" }
        let origin = srpOrigin ? idmsaOrigin : icloudOrigin
        h["Origin"] = String(origin.dropLast())
        h["Referer"] = origin
        h["X-Apple-Widget-Key"] = serviceKey
        return h
    }

    /// Session headers Apple sends with its replies. Every reply updates these,
    /// and every later sign-in call sends them back (rclone iclouddrive flow).
    private struct SessionState {
        var frameID = ""
        var sessionID = ""
        var scnt = ""
        var authAttributes = ""
        var sessionToken = ""
        var trustToken = ""
        var accountCountry = ""
        var frameTag: String { "auth-" + frameID }

        mutating func extract(from response: HTTPURLResponse) {
            let headers = IdmsaAuth.normalizedHeaders(response)
            let values: [(String, WritableKeyPath<SessionState, String>)] = [
                ("X-Apple-ID-Session-Id", \.sessionID),
                ("scnt", \.scnt),
                ("X-Apple-Auth-Attributes", \.authAttributes),
                ("X-Apple-Session-Token", \.sessionToken),
                ("X-Apple-TwoSV-Trust-Token", \.trustToken),
                ("X-Apple-ID-Account-Country", \.accountCountry),
            ]
            for (name, keyPath) in values {
                let value = IdmsaAuth.headerValue(headers, name)
                if !value.isEmpty { self[keyPath: keyPath] = value }
            }
        }
    }

    /// Full SRP header set, ported from rclone's iclouddrive getSRPAuthHeaders.
    /// Every idmsa sign-in call sends these, plus the session headers Apple sent back.
    private static func srpHeaders(anisette: AnisetteHeaders, serviceKey: String, state: SessionState) -> [String: String] {
        var h = baseHeaders(anisette: anisette, serviceKey: serviceKey, srpOrigin: true)
        h["Accept"] = "application/json"
        h["X-Requested-With"] = "XMLHttpRequest"
        h["X-Apple-Widget-Key"] = serviceKey
        h["X-Apple-OAuth-Client-Id"] = serviceKey
        h["X-Apple-OAuth-Client-Type"] = "firstPartyAuth"
        h["X-Apple-OAuth-Redirect-URI"] = idmsaOrigin
        h["X-Apple-OAuth-Require-Grant-Code"] = "true"
        h["X-Apple-OAuth-Response-Mode"] = "web_message"
        h["X-Apple-OAuth-Response-Type"] = "code"
        h["X-Apple-OAuth-State"] = state.frameTag
        h["X-Apple-Frame-Id"] = state.frameTag
        h["X-Apple-Mandate-Security-Upgrade"] = "0"
        h["X-Apple-I-Require-UE"] = "true"
        h["X-Apple-I-FD-Client-Info"] = "{\"U\":\"\(userAgent)\",\"L\":\"en-US\",\"Z\":\"GMT-05:00\",\"V\":\"1.1\",\"F\":\"\"}"
        if !state.authAttributes.isEmpty { h["X-Apple-Auth-Attributes"] = state.authAttributes }
        if !state.scnt.isEmpty { h["scnt"] = state.scnt }
        if !state.sessionID.isEmpty { h["X-Apple-ID-Session-Id"] = state.sessionID }
        if !state.sessionToken.isEmpty { h["X-Apple-Session-Token"] = state.sessionToken }
        return h
    }

    /// Starts the web sign-in session at Apple's authorize/signin endpoint.
    private static func authStart(serviceKey: String, anisette: AnisetteHeaders, state: inout SessionState) async throws {
        guard var comps = URLComponents(string: base + "/authorize/signin") else {
            throw DeveloperServicesError.message("MacBox could not make the sign-in address.")
        }
        let frameTag = state.frameTag
        comps.queryItems = [
            URLQueryItem(name: "frame_id", value: frameTag),
            URLQueryItem(name: "language", value: "en_US"),
            URLQueryItem(name: "skVersion", value: "7"),
            URLQueryItem(name: "iframeId", value: frameTag),
            URLQueryItem(name: "client_id", value: serviceKey),
            URLQueryItem(name: "redirect_uri", value: idmsaOrigin),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "response_mode", value: "web_message"),
            URLQueryItem(name: "state", value: frameTag),
            URLQueryItem(name: "authVersion", value: "latest"),
        ]
        guard let url = comps.url else {
            throw DeveloperServicesError.message("MacBox could not make the sign-in address.")
        }
        var headers = baseHeaders(anisette: anisette, serviceKey: serviceKey, srpOrigin: true, json: false)
        headers["Accept"] = "*/*"
        headers["User-Agent"] = userAgent
        let result = try await send(url, method: "GET", headers: headers, body: nil)
        state.extract(from: result.response)
        guard result.status == 200 else { throw appleError(result, step: "authorize/signin") }
    }

    /// Submits the account name to Apple's federate endpoint.
    private static func authFederate(appleID: String, serviceKey: String, anisette: AnisetteHeaders, state: inout SessionState) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["accountName": appleID, "rememberMe": true])
        let result = try await send(try makeURL(base + "/federate?isRememberMeEnabled=true"), method: "POST",
                                    headers: srpHeaders(anisette: anisette, serviceKey: serviceKey, state: state), body: body)
        state.extract(from: result.response)
        guard result.status == 200 else { throw appleError(result, step: "federate") }
    }

    // MARK: Entry points

    static func signIn(appleID rawAppleID: String, password: String, maxAttempts attemptLimit: Int = 4) async throws -> DeveloperServices.SignInResult {
        let appleID = rawAppleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !appleID.isEmpty, !password.isEmpty else {
            throw DeveloperServicesError.message("Type your Apple ID and password first.")
        }
        log("sign in: start")
        clearAppleCookies()
        let serviceKey = await serviceKey()
        let servers = AnisetteSettings.signInServers
        let maxAttempts = max(1, attemptLimit)
        var attempts = 0
        var nextServer = 0
        var lastError: Error?

        // First try the anisette identity from an imported SideStore account file.
        if let imported = SideConfImport.anisetteIdentity() {
            for server in servers {
                let host = hostName(server)
                guard let anisette = try? await RemoteAnisette.fetchImported(server: server, identity: imported) else {
                    log("sign in: server \(host) did not accept the imported SideStore identity")
                    continue
                }
                attempts += 1
                log("sign in: attempt \(attempts)/\(maxAttempts) via server \(host) (imported SideStore identity)")
                do {
                    return try await runAuth(appleID: appleID, password: password, anisette: anisette,
                                             server: server, importedIdentity: true, serviceKey: serviceKey)
                } catch let refused as IdentityRefused {
                    lastError = refused
                    log("sign in: server \(host) refused the anisette identity (code \(refused.code))")
                    if refused.code == SideSignAuth.anisetteIdentityRefusedCode {
                        AnisetteSettings.resetIdentity()
                        log("sign in: reset anisette identity after code \(refused.code)")
                    }
                    break
                }
            }
        }

        // Then fresh identities from the anisette servers.
        while attempts < maxAttempts {
            var picked: (server: String, anisette: AnisetteHeaders)?
            while nextServer < servers.count {
                let server = servers[nextServer]
                nextServer += 1
                let host = hostName(server)
                do {
                    let anisette = try await RemoteAnisette.fetch(server: server)
                    picked = (server, anisette)
                    log("sign in: anisette via server \(host)")
                    break
                } catch {
                    lastError = error
                    log("sign in: server \(host) failed at anisette")
                }
            }
            guard let picked else { break }
            attempts += 1
            let host = hostName(picked.server)
            log("sign in: attempt \(attempts)/\(maxAttempts) via server \(host)")
            do {
                return try await runAuth(appleID: appleID, password: password, anisette: picked.anisette,
                                         server: picked.server, importedIdentity: false, serviceKey: serviceKey)
            } catch let refused as IdentityRefused {
                lastError = refused
                log("sign in: server \(host) refused the anisette identity (code \(refused.code))")
                if refused.code == SideSignAuth.anisetteIdentityRefusedCode {
                    AnisetteSettings.resetIdentity()
                    log("sign in: reset anisette identity after code \(refused.code)")
                }
                continue
            }
        }

        // idmsa does not always need anisette headers: if no anisette server answered at all, try once without them.
        if attempts == 0 {
            log("sign in: no anisette data; trying without anisette headers")
            return try await runAuth(appleID: appleID, password: password, anisette: .unavailable,
                                     server: "none", importedIdentity: false, serviceKey: serviceKey)
        }
        if let refused = lastError as? IdentityRefused {
            if refused.code == SideSignAuth.anisetteIdentityRefusedCode {
                throw DeveloperServicesError.message("Apple refused the anisette identity (\(refused.summary)) with web sign-in. Check the anisette server in Settings, or tap Skip for now.")
            }
            throw DeveloperServicesError.message("Apple refused the anisette data (\(refused.summary)) with web sign-in. Check the anisette server in Settings, or tap Skip for now.")
        }
        if let error = lastError {
            throw DeveloperServicesError.message("Could not sign in. \(error.localizedDescription)")
        }
        throw Fallback(reason: "No anisette server answered.")
    }

    static func submitCode(_ code: String, pending: PendingTwoFactor) async throws -> DeveloperSession {
        let clean = code.filter { $0.isNumber }
        guard clean.count == 6 else { throw DeveloperServicesError.message("The code has six digits. Type them all.") }
        guard !pending.idmsaSessionID.isEmpty, !pending.idmsaScnt.isEmpty else {
            throw DeveloperServicesError.message("Apple did not keep a verification session. Sign in again to get a new code.")
        }
        log("two-factor: check code")
        if !pending.idmsaCookies.isEmpty { restoreCookies(pending.idmsaCookies) }
        var anisette = pending.anisette
        if pending.importedIdentity, let imported = SideConfImport.anisetteIdentity(),
           let fresh = try? await RemoteAnisette.fetchImported(server: pending.server, identity: imported) {
            anisette = fresh
        } else if let fresh = try? await RemoteAnisette.fetch(server: pending.server) {
            anisette = fresh
        }

        var state = SessionState(frameID: pending.idmsaFrameID.isEmpty ? UUID().uuidString.lowercased() : pending.idmsaFrameID,
                                  sessionID: pending.idmsaSessionID, scnt: pending.idmsaScnt,
                                  authAttributes: pending.idmsaAuthAttributes,
                                  sessionToken: pending.idmsaSessionToken,
                                  trustToken: pending.idmsaTrustToken,
                                  accountCountry: pending.idmsaAccountCountry)

        var responseCookieJar: [String: String] = [:]

        let trustedURL = try makeURL(base + "/verify/trusteddevice/securitycode")
        let trustedBody = try JSONSerialization.data(withJSONObject: ["securityCode": ["code": clean]])
        let trustedHeaders = srpHeaders(anisette: anisette, serviceKey: pending.idmsaServiceKey, state: state)
        let trusted = try await send(trustedURL, method: "POST", headers: trustedHeaders, body: trustedBody)
        for (name, value) in responseCookies(trusted.response) { responseCookieJar[name] = value }
        state.extract(from: trusted.response)
        var accepted = (200..<300).contains(trusted.status)
            || (trusted.status == 409 && !headerValue(normalizedHeaders(trusted.response), "X-Apple-Session-Token").isEmpty)
        if accepted && trusted.status == 409 {
            log("two-factor: code accepted with HTTP 409 and a new X-Apple-Session-Token")
        }
        if !accepted, let phoneID = pending.idmsaPhoneID {
            log("two-factor: trusted device refused HTTP \(trusted.status); trying phone")
            let mode = pending.idmsaPhoneMode.isEmpty ? "sms" : pending.idmsaPhoneMode
            let phoneBody = try JSONSerialization.data(withJSONObject: [
                "securityCode": ["code": clean],
                "phoneNumber": ["id": phoneID],
                "mode": mode,
            ])
            let phoneURL = try makeURL(base + "/verify/phone/securitycode")
            let phoneHeaders = srpHeaders(anisette: anisette, serviceKey: pending.idmsaServiceKey, state: state)
            let phone = try await send(phoneURL, method: "POST", headers: phoneHeaders, body: phoneBody)
            for (name, value) in responseCookies(phone.response) { responseCookieJar[name] = value }
            state.extract(from: phone.response)
            let phoneAccepted = (200..<300).contains(phone.status)
                || (phone.status == 409 && !headerValue(normalizedHeaders(phone.response), "X-Apple-Session-Token").isEmpty)
            if phoneAccepted && phone.status == 409 {
                log("two-factor: phone code accepted with HTTP 409 and a new X-Apple-Session-Token")
            }
            guard phoneAccepted else {
                throw twoFactorError(phone)
            }
            accepted = true
        }
        guard accepted else {
            throw twoFactorError(trusted)
        }

        log("two-factor: trust")
        guard let trustURL = URL(string: base + "/2sv/trust") else {
            throw DeveloperServicesError.message("MacBox could not make the trust address.")
        }
        let trustHeaders = srpHeaders(anisette: anisette, serviceKey: pending.idmsaServiceKey, state: state)
        let trust = try await send(trustURL, method: "GET", headers: trustHeaders, body: nil)
        for (name, value) in responseCookies(trust.response) { responseCookieJar[name] = value }
        state.extract(from: trust.response)
        guard (200..<300).contains(trust.status) else {
            let fields = serviceFields(trust)
            let detail = fields.message.isEmpty ? "" : ": \(String(fields.message.prefix(200)))"
            log("two-factor: trust answered HTTP \(trust.status)")
            throw DeveloperServicesError.message("Apple accepted the code but did not finish the session (HTTP \(trust.status)\(detail)). Sign in again.")
        }
        var cookies = responseCookieJar
        for (name, value) in appleCookies() { cookies[name] = value }
        guard !cookies.isEmpty else {
            throw DeveloperServicesError.message("Apple accepted the code but sent no session. Sign in again.")
        }
        log("two-factor: ok")
        return DeveloperSession(appleID: pending.appleID, dsid: "", gsToken: "", anisette: anisette, idmsaCookies: cookies,
                                authMethod: "idmsa cookies",
                                anisetteSource: anisetteSource(server: pending.server, imported: pending.importedIdentity))
    }

    // MARK: SRP and two-factor

    private static func runAuth(appleID: String, password: String, anisette: AnisetteHeaders,
                                server: String, importedIdentity: Bool, serviceKey: String) async throws -> DeveloperServices.SignInResult {
        guard let srp = SRPClient(), let a = srp.startAuthentication() else {
            throw DeveloperServicesError.message("MacBox could not start sign-in. Try again.")
        }
        var state = SessionState(frameID: UUID().uuidString.lowercased())
        log("auth start")
        try await authStart(serviceKey: serviceKey, anisette: anisette, state: &state)
        log("federate")
        try await authFederate(appleID: appleID, serviceKey: serviceKey, anisette: anisette, state: &state)
        log("SRP init")
        let initBody: [String: Any] = [
            "a": a.base64EncodedString(),
            "accountName": appleID,
            "protocols": ["s2k", "s2k_fo"],
        ]
        let initHeaders = srpHeaders(anisette: anisette, serviceKey: serviceKey, state: state)
        let initResult = try await send(try makeURL(base + "/signin/init"), method: "POST",
                                        headers: initHeaders, body: try JSONSerialization.data(withJSONObject: initBody))
        state.extract(from: initResult.response)
        guard initResult.status == 200 else { throw appleError(initResult, step: "signin/init") }
        guard let initJSON = (try? JSONSerialization.jsonObject(with: initResult.data)) as? [String: Any],
              let saltB64 = initJSON["salt"] as? String, let salt = Data(base64Encoded: saltB64),
              let bB64 = initJSON["b"] as? String, let serverB = Data(base64Encoded: bB64),
              let iterations = intValue(initJSON["iteration"]),
              let proto = initJSON["protocol"] as? String,
              let challenge = initJSON["c"] else {
            let error = appleError(initResult, step: "signin/init")
            if let known = error as? DeveloperServicesError { throw known }
            if let refused = error as? IdentityRefused { throw refused }
            throw Fallback(reason: "Apple's sign-in service sent an answer MacBox could not read.")
        }

        // s2k: PBKDF2 over SHA256(password). s2k_fo: PBKDF2 over hex(SHA256(password)).
        let digest = SideSignCrypto.sha256(Data(password.utf8))
        let preparedPassword: Data = proto.lowercased() == "s2k_fo" ? Data(SideSignCrypto.hexString(digest).utf8) : digest
        guard let derived = SideSignCrypto.pbkdf2SHA256(password: preparedPassword, salt: salt, rounds: iterations, outputLength: 32),
              derived.count == 32 else {
            throw DeveloperServicesError.message("MacBox could not make the sign-in key. Try again.")
        }
        guard let m1 = srp.processChallenge(username: appleID, password: derived, salt: salt, serverPublicKey: serverB),
              let m2 = srp.expectedServerProof(), srp.sessionKey() != nil else {
            throw DeveloperServicesError.message("MacBox could not answer Apple's sign-in challenge. Try again.")
        }

        let hc = await hashcash(serviceKey: serviceKey, anisette: anisette)
        log("SRP complete")
        var trustTokens: [String] = []
        if !state.trustToken.isEmpty { trustTokens = [state.trustToken] }
        let completeBody: [String: Any] = [
            "accountName": appleID,
            "c": challenge,
            "m1": m1.base64EncodedString(),
            "m2": m2.base64EncodedString(),
            "rememberMe": true,
            "trustTokens": trustTokens,
        ]
        var completeHeaders = srpHeaders(anisette: anisette, serviceKey: serviceKey, state: state)
        if let hc { completeHeaders["X-Apple-HC"] = hc }
        let complete = try await send(try makeURL(base + "/signin/complete?isRememberMeEnabled=true"), method: "POST",
                                      headers: completeHeaders, body: try JSONSerialization.data(withJSONObject: completeBody))

        if (200..<300).contains(complete.status) {
            let cookies = appleCookies()
            guard !cookies.isEmpty else { throw Fallback(reason: "Apple's web sign-in sent no session cookie.") }
            log("sign in: ok")
            let source = anisetteSource(server: server, imported: importedIdentity)
            return DeveloperServices.SignInResult(session: DeveloperSession(appleID: appleID, dsid: "", gsToken: "", anisette: anisette, idmsaCookies: cookies,
                                                                            authMethod: "idmsa cookies", anisetteSource: source),
                                                  pending: nil, message: nil,
                                                  method: "idmsa cookies", anisetteSource: source)
        }
        guard complete.status == 409 else { throw appleError(complete, step: "signin/complete") }

        let completeSeen = normalizedHeaders(complete.response)
        let completeHadSessionID = !headerValue(completeSeen, "X-Apple-ID-Session-Id").isEmpty
        let completeHadScnt = !headerValue(completeSeen, "scnt").isEmpty
        state.extract(from: complete.response)
        let sessionID = state.sessionID
        let scnt = state.scnt
        let authAttributes = state.authAttributes
        let challengeCookies = responseCookies(complete.response)
        // Some answers omit the session headers. Use the values captured from earlier replies.
        if sessionID.isEmpty || scnt.isEmpty {
            let missing = [
                sessionID.isEmpty ? "X-Apple-ID-Session-Id" : nil,
                scnt.isEmpty ? "scnt" : nil,
            ].compactMap { $0 }.joined(separator: ", ")
            log("two-factor: HTTP \(complete.status), missing \(missing); headers seen: \(headerNames(complete.response))")
            let detail = responseDetail(complete)
            throw DeveloperServicesError.message("Apple asked for a verification code but sent no session headers (\(statusText(complete))\(detail.isEmpty ? "" : ": \(detail)")).")
        }
        if !completeHadSessionID || !completeHadScnt {
            log("two-factor: 409 headers missing; using earlier session headers")
        }
        log("two-factor required")

        // Apple no longer pushes the code on the 409 (iOS 26.4+). Ask for the push explicitly.
        // The code field is still shown if this fails, because a code can come from a trusted device.
        do {
            let push = try await send(try makeURL(base + "/verify/trusteddevice/securitycode"), method: "PUT",
                                      headers: srpHeaders(anisette: anisette, serviceKey: serviceKey, state: state), body: nil)
            state.extract(from: push.response)
            log("two-factor: push request HTTP \(push.status)")
        } catch {
            log("two-factor: push request failed; code field is still shown")
        }

        var phoneID: Int? = nil
        var phoneMode = ""
        if let options = try? await authOptions(state: &state, serviceKey: serviceKey, anisette: anisette),
           options.noTrustedDevices, let phone = options.phones.first, let id = intValue(phone["id"]) {
            var mode = "sms"
            if let pushMode = phone["pushMode"] as? String, !pushMode.isEmpty { mode = pushMode }
            do {
                try await requestPhoneCode(phoneID: id, mode: mode, state: &state,
                                           serviceKey: serviceKey, anisette: anisette)
                phoneID = id
                phoneMode = mode
                log("two-factor: SMS code requested")
            } catch {
                log("two-factor: SMS code request failed")
            }
        }

        var pendingCookies = appleCookies()
        for (name, value) in challengeCookies where pendingCookies[name] == nil {
            pendingCookies[name] = value
        }
        let pending = PendingTwoFactor(appleID: appleID, password: password, dsid: "", idmsToken: "",
                                       anisette: anisette, server: server, importedIdentity: importedIdentity,
                                       idmsaCookies: pendingCookies, idmsaSessionID: sessionID, idmsaScnt: scnt,
                                       idmsaServiceKey: serviceKey, idmsaPhoneID: phoneID, idmsaPhoneMode: phoneMode,
                                       idmsaAuthAttributes: authAttributes, idmsaFrameID: state.frameID,
                                       idmsaSessionToken: state.sessionToken, idmsaTrustToken: state.trustToken,
                                       idmsaAccountCountry: state.accountCountry)
        let message = phoneID != nil
            ? "Apple sent a six-digit code by SMS to your trusted phone number. Type it below."
            : "Apple sent a six-digit code to your trusted devices. Type it below."
        return DeveloperServices.SignInResult(session: nil, pending: pending, message: message,
                                              method: "idmsa cookies",
                                              anisetteSource: anisetteSource(server: server, imported: importedIdentity))
    }

    private static func authOptions(state: inout SessionState, serviceKey: String,
                                    anisette: AnisetteHeaders) async throws -> (phones: [[String: Any]], noTrustedDevices: Bool) {
        let headers = srpHeaders(anisette: anisette, serviceKey: serviceKey, state: state)
        let result = try await send(try makeURL(base), method: "GET", headers: headers, body: nil)
        state.extract(from: result.response)
        guard result.status == 200, let json = (try? JSONSerialization.jsonObject(with: result.data)) as? [String: Any] else {
            throw appleError(result, step: "auth options")
        }
        let phones = (deepFind("trustedPhoneNumbers", in: json) as? [[String: Any]]) ?? []
        let noTrusted = (deepFind("noTrustedDevices", in: json) as? Bool) ?? false
        return (phones, noTrusted)
    }

    private static func requestPhoneCode(phoneID: Int, mode: String, state: inout SessionState,
                                         serviceKey: String, anisette: AnisetteHeaders) async throws {
        let headers = srpHeaders(anisette: anisette, serviceKey: serviceKey, state: state)
        let payload: [String: Any] = ["phoneNumber": ["id": phoneID], "mode": mode]
        let result = try await send(try makeURL(base + "/verify/phone"), method: "PUT",
                                    headers: headers, body: try JSONSerialization.data(withJSONObject: payload))
        state.extract(from: result.response)
        guard (200..<300).contains(result.status) else { throw appleError(result, step: "verify/phone") }
    }

    // MARK: Service key and hashcash

    /// The widget key Apple puts in the sign-out redirect, as fastlane and asc-cli read it.
    static func serviceKey() async -> String {
        if let url = URL(string: "https://appstoreconnect.apple.com/logout") {
            var request = URLRequest(url: url)
            request.httpMethod = "HEAD"
            request.timeoutInterval = 10
            if let (_, response) = try? await noRedirectSession.data(for: request),
               let http = response as? HTTPURLResponse,
               (300..<400).contains(http.statusCode),
               let location = http.value(forHTTPHeaderField: "Location"),
               let comps = URLComponents(string: location),
               comps.host?.lowercased() == "idmsa.apple.com",
               comps.path == "/appleauth/signout",
               let key = comps.queryItems?.first(where: { $0.name == "widgetKey" })?.value,
               !key.isEmpty {
                return key
            }
        }
        return fallbackServiceKey
    }

    private static func hashcash(serviceKey: String, anisette: AnisetteHeaders) async -> String? {
        guard var comps = URLComponents(string: base + "/signin") else { return nil }
        comps.queryItems = [URLQueryItem(name: "widgetKey", value: serviceKey)]
        guard let url = comps.url else { return nil }
        var headers = baseHeaders(anisette: anisette, serviceKey: serviceKey, srpOrigin: false, json: false)
        headers["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
        headers["Content-Type"] = nil
        guard let result = try? await send(url, method: "GET", headers: headers.compactMapValues { $0.isEmpty ? nil : $0 }, body: nil),
              result.status == 200,
              let bitsText = result.response.value(forHTTPHeaderField: "X-Apple-HC-Bits"),
              let challenge = result.response.value(forHTTPHeaderField: "X-Apple-HC-Challenge"),
              let bits = Int(bitsText), bits > 0, bits <= 32 else { return nil }
        return makeHashcash(bits: bits, challenge: challenge)
    }

    private static func makeHashcash(bits: Int, challenge: String) -> String? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss"
        let date = formatter.string(from: Date())
        let fullBytes = bits / 8
        let remaining = bits % 8
        for counter in 0..<5_000_000 {
            let candidate = "1:\(bits):\(date):\(challenge)::\(counter)"
            let digest = [UInt8](Insecure.SHA1.hash(data: Data(candidate.utf8)))
            guard digest.count >= fullBytes + (remaining > 0 ? 1 : 0) else { continue }
            var ok = true
            for i in 0..<fullBytes where digest[i] != 0 { ok = false; break }
            if ok && remaining > 0 {
                let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - remaining))
                if digest[fullBytes] & mask != 0 { ok = false }
            }
            if ok { return candidate }
        }
        return nil
    }

    // MARK: Errors

    private static func serviceFields(_ result: HTTPResult) -> (code: String, message: String, authType: String) {
        let json = (try? JSONSerialization.jsonObject(with: result.data)) as? [String: Any] ?? [:]
        var code = ""
        var message = ""
        if let errors = json["serviceErrors"] as? [[String: Any]], let first = errors.first {
            code = stringValue(first["code"]) ?? ""
            message = (first["message"] as? String) ?? (first["title"] as? String) ?? ""
        }
        if message.isEmpty { message = (json["error"] as? String) ?? (json["userString"] as? String) ?? "" }
        let authType = (json["authType"] as? String) ?? ""
        return (code, message, authType)
    }

    /// HTTP status for result lines. Adds Apple's authType when Apple sends one (for example hsa2).
    private static func statusText(_ result: HTTPResult) -> String {
        let authType = serviceFields(result).authType
        return authType.isEmpty ? "HTTP \(result.status)" : "HTTP \(result.status) (\(authType))"
    }

    private static func appleError(_ result: HTTPResult, step: String) -> Error {
        let fields = serviceFields(result)
        log("\(step): HTTP \(result.status), code \(fields.code.isEmpty ? "none" : fields.code)")
        let detail = String(fields.message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        let summary = detail.isEmpty ? "HTTP \(result.status)" : "HTTP \(result.status): \(detail)"
        if result.status == 412 || ["sa", "hsa", "non-sa", "hsa2"].contains(fields.authType) {
            return DeveloperServicesError.message("Apple asks you to sign in at appleid.apple.com or developer.apple.com and accept the Apple ID and Privacy statement, then try again (\(summary)).")
        }
        if ["-29004", "-80043", "-80045", "-80046", "-22410", "-22421", "-23782"].contains(fields.code) {
            return IdentityRefused(code: Int(fields.code) ?? 0, status: result.status, detail: detail)
        }
        if fields.code == "-20751" || fields.message.lowercased().contains("locked") {
            return DeveloperServicesError.message("Apple locked this Apple ID (\(summary)). Unlock it at iforgot.apple.com and try again.")
        }
        if result.status == 429 || ["-21668", "-20102", "-22411"].contains(fields.code) || fields.message.lowercased().contains("too many") {
            return DeveloperServicesError.message("Too many attempts (\(summary)). Wait a few minutes and try again.")
        }
        if result.status == 401 || result.status == 403 || ["-20101", "-22406", "-20970", "-20209", "-20301"].contains(fields.code) {
            return DeveloperServicesError.message("Apple did not accept the Apple ID or password (\(summary)). Check them and try again.")
        }
        if result.status == 404 || result.status == 408 || result.status >= 500 {
            return Fallback(reason: "Apple's web sign-in service answered \(summary).")
        }
        if !detail.isEmpty {
            return DeveloperServicesError.message("Apple did not sign in (\(summary)).")
        }
        return Fallback(reason: "Apple's web sign-in service answered HTTP \(result.status) and no detail.")
    }

    private static func twoFactorError(_ result: HTTPResult) -> Error {
        let fields = serviceFields(result)
        log("two-factor: HTTP \(result.status), code \(fields.code.isEmpty ? "none" : fields.code)")
        let lower = fields.message.lowercased()
        let detail = String(fields.message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        let summary = detail.isEmpty ? "HTTP \(result.status)" : "HTTP \(result.status): \(detail)"
        if result.status == 429 || ["-21668", "-20102", "-22411"].contains(fields.code) || lower.contains("too many") {
            return DeveloperServicesError.message("Too many attempts (\(summary)). Wait a few minutes and try again.")
        }
        if lower.contains("incorrect") || lower.contains("invalid code") || result.status == 400 || fields.code == "-21669" {
            return DeveloperServicesError.message("That code was not right (\(summary)). Try again.")
        }
        if result.status == 401 || result.status == 403 {
            return DeveloperServicesError.message("Apple did not accept the code because the sign-in expired (\(summary)). Sign in again to get a new code.")
        }
        if !detail.isEmpty {
            return DeveloperServicesError.message("Apple did not accept the code (\(summary)).")
        }
        return DeveloperServicesError.message("Apple did not accept the code (HTTP \(result.status)) and no detail. Try again.")
    }

    // MARK: Response headers and cookies

    private static func normalizedHeaders(_ response: HTTPURLResponse) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in response.allHeaderFields {
            guard let key = k as? String else { continue }
            out[key] = "\(v)"
        }
        return out
    }

    /// Case-insensitive header lookup. Apple's header names can arrive in any case.
    private static func headerValue(_ headers: [String: String], _ name: String) -> String {
        for (key, value) in headers where key.caseInsensitiveCompare(name) == .orderedSame {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { return clean }
        }
        return ""
    }

    private static func headerNames(_ response: HTTPURLResponse) -> String {
        response.allHeaderFields.keys.compactMap { $0 as? String }
            .map { $0.lowercased() }.sorted().joined(separator: ",")
    }

    /// Short, non-secret detail from Apple's body for error lines.
    private static func responseDetail(_ result: HTTPResult) -> String {
        let fields = serviceFields(result)
        if !fields.message.isEmpty {
            return String(fields.message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        }
        guard let raw = String(data: result.data, encoding: .utf8) else { return "" }
        let clean = raw.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(clean.prefix(160))
    }

    /// Read Set-Cookie headers even when the shared cookie store drops them.
    private static func responseCookies(_ response: HTTPURLResponse) -> [String: String] {
        guard let url = response.url else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in response.allHeaderFields {
            guard let key = k as? String, key.caseInsensitiveCompare("Set-Cookie") == .orderedSame else { continue }
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "\(v)"], for: url) {
                HTTPCookieStorage.shared.setCookie(cookie)
                out[cookie.name] = cookie.value
            }
        }
        return out
    }

    // MARK: Helpers

    private static func makeURL(_ string: String) throws -> URL {
        guard let url = URL(string: string) else {
            throw DeveloperServicesError.message("MacBox could not make the sign-in address.")
        }
        return url
    }

    private static func hostName(_ server: String) -> String {
        if let host = URL(string: AnisetteSettings.normalizedURLString(server))?.host, !host.isEmpty { return host }
        return server
    }

    private static func anisetteSource(server: String, imported: Bool) -> String {
        if server == "none" { return "no anisette headers (on-device anisette is off in this build)" }
        let host = hostName(server)
        return imported ? "imported SideStore identity on this iPhone, headers from server \(host)" : "server \(host)"
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let i = value as? Int { return i }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        if let d = value as? Data, let s = String(data: d, encoding: .utf8) { return s }
        return nil
    }

    private static func deepFind(_ key: String, in value: Any, depth: Int = 0) -> Any? {
        guard depth <= 6 else { return nil }
        if let dict = value as? [String: Any] {
            if let found = dict[key] { return found }
            for (_, nested) in dict {
                if let found = deepFind(key, in: nested, depth: depth + 1) { return found }
            }
        } else if let list = value as? [Any] {
            for nested in list {
                if let found = deepFind(key, in: nested, depth: depth + 1) { return found }
            }
        }
        return nil
    }
}
