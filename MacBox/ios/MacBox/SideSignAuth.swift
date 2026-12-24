import Foundation
import CryptoKit
import CommonCrypto

/// Apple GrandSlam (GSA) sign-in, ported from SideStore's SideSign
/// (Sources/DeveloperPortal/Authentication.swift, AuthModels.swift, Constants.swift).
/// It uses the same GSACryptoKit SRP client (GSASRPClient.swift / GSABigUInt.swift),
/// the same ClientPayload, the same request envelope and headers, and the same
/// two-factor and app token steps. The Apple ID and password are never logged.
enum SideSignAuth {
    // Constants.swift, GrandSlam
    static let service = "iCloud"
    static let headerVersion = "1.0.1"
    static let authApp = "com.apple.gs.xcode.auth"
    static let gsaUserAgent = "AuthKit/1 (Macintosh; OS X 26.6) (com.apple.dt.Xcode/26.0)"
    static let developerUserAgent = "Xcode"
    static let xcodeVersion = "26.0"
    /// Apple refuses some newly made anisette identities with this code (since Dec 22 2026).
    static let anisetteIdentityRefusedCode = -29004

    static let gsaURL = "https://gsa.apple.com/grandslam/GsService2"
    static let validateURL = "https://gsa.apple.com/grandslam/GsService2/validate"
    static let trustedDeviceURL = "https://gsa.apple.com/auth/verify/trusteddevice"

    // SideSign / SideStore #1745: the Mac OS label must be "Mac OS X", not "macOS".
    static let defaultClientInfo = "<MacBookPro18,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    static let defaultLocalUserID = "0000000000000000000000000000000000000000000000000000000000000001"
    static let defaultRoutingInfo = "17106176"
    static let defaultSerialNumber = "0"
    static let defaultLocale = "en_US"
    static let defaultTimeZone = "UTC"

    static func log(_ line: String) { HengeLog.log("onboarding", line) }

    // MARK: Entry points

    static func signIn(appleID rawAppleID: String, password: String, maxAttempts attemptLimit: Int = 4) async throws -> DeveloperServices.SignInResult {
        let appleID = sanitize(appleID: rawAppleID)
        guard !appleID.isEmpty, !password.isEmpty else {
            throw DeveloperServicesError.message("Type your Apple ID and password first.")
        }
        log("sign in: start")
        let servers = AnisetteSettings.signInServers
        let maxSignInAttempts = max(1, attemptLimit)
        var attempts = 0
        var nextServer = 0
        var lastError: Error?

        // First try the anisette identity from an imported SideStore account file. It is tied to
        // the ADI blob from that file, so a server that does not know the blob is skipped.
        if let imported = SideConfImport.anisetteIdentity() {
            var pickedServer: String?
            var pickedAnisette: AnisetteHeaders?
            for server in servers {
                let host = hostName(server)
                log("sign in: imported identity via server \(host)")
                do {
                    pickedAnisette = try await RemoteAnisette.fetchImported(server: server, identity: imported)
                    pickedServer = server
                    break
                } catch {
                    lastError = error
                    log("sign in: server \(host) did not accept the imported SideStore identity")
                }
            }
            if let server = pickedServer, let anisette = pickedAnisette {
                let host = hostName(server)
                attempts += 1
                log("sign in: attempt \(attempts)/\(maxSignInAttempts) via server \(host) (imported SideStore identity)")
                do {
                    let outcome = try await authenticate(appleID: appleID, password: password,
                                                         anisette: anisette, server: server, importedIdentity: true)
                    switch outcome {
                    case .session(let session):
                        log("sign in: server \(host) ok")
                        return DeveloperServices.SignInResult(session: session, pending: nil, message: nil,
                                                              method: "GrandSlam fallback",
                                                              anisetteSource: anisetteSource(server: server, imported: true))
                    case .twoFactor(let pending, let message):
                        log("sign in: server \(host) needs a two-factor code")
                        return DeveloperServices.SignInResult(session: nil, pending: pending, message: message,
                                                              method: "GrandSlam fallback",
                                                              anisetteSource: anisetteSource(server: server, imported: true))
                    }
                } catch let refused as IdentityRefused {
                    lastError = refused
                    log("sign in: server \(host) failed at Apple sign-in: ec \(refused.code)")
                    if refused.code == anisetteIdentityRefusedCode {
                        AnisetteSettings.resetIdentity()
                        log("sign in: reset anisette identity after ec \(refused.code)")
                    }
                } catch {
                    lastError = error
                    log("sign in: server \(host) failed at Apple sign-in")
                }
            }
        }

        while attempts < maxSignInAttempts {
            // Get a fresh identity from the next server that answers. Fetch failures do not
            // use a sign-in attempt, so the full server list is still tried.
            var pickedServer: String?
            var pickedAnisette: AnisetteHeaders?
            while nextServer < servers.count {
                let server = servers[nextServer]
                nextServer += 1
                let host = hostName(server)
                log("sign in: server \(host)")
                do {
                    pickedAnisette = try await RemoteAnisette.fetch(server: server)
                    pickedServer = server
                    break
                } catch {
                    lastError = error
                    log("sign in: server \(host) failed at anisette")
                    continue
                }
            }
            guard let server = pickedServer, let anisette = pickedAnisette else { break }
            let host = hostName(server)
            attempts += 1
            log("sign in: attempt \(attempts)/\(maxSignInAttempts) via server \(host)")
            do {
                let outcome = try await authenticate(appleID: appleID, password: password, anisette: anisette, server: server)
                switch outcome {
                case .session(let session):
                    log("sign in: server \(host) ok")
                    return DeveloperServices.SignInResult(session: session, pending: nil, message: nil,
                                                          method: "GrandSlam fallback",
                                                          anisetteSource: anisetteSource(server: server, imported: false))
                case .twoFactor(let pending, let message):
                    log("sign in: server \(host) needs a two-factor code")
                    return DeveloperServices.SignInResult(session: nil, pending: pending, message: message,
                                                          method: "GrandSlam fallback",
                                                          anisetteSource: anisetteSource(server: server, imported: false))
                }
            } catch let refused as IdentityRefused {
                lastError = refused
                log("sign in: server \(host) failed at Apple sign-in: ec \(refused.code)")
                if refused.code == anisetteIdentityRefusedCode {
                    AnisetteSettings.resetIdentity()
                    log("sign in: reset anisette identity after ec \(refused.code)")
                }
                continue
            } catch {
                lastError = error
                log("sign in: server \(host) failed at Apple sign-in")
                continue
            }
        }
        if let error = lastError {
            if let refused = error as? IdentityRefused {
                if refused.code == anisetteIdentityRefusedCode {
                    throw DeveloperServicesError.message("Apple refused the anisette identity (\(refused.summary)) on every try. Check the anisette server in Settings, or tap Skip for now.")
                }
                throw DeveloperServicesError.message("Apple refused the anisette data from every server (\(refused.summary)). Check the anisette server in Settings, or tap Skip for now.")
            }
            throw DeveloperServicesError.message("Could not sign in. \(error.localizedDescription)")
        }
        throw DeveloperServicesError.message("Could not sign in. No anisette server answered. Check the anisette server in Settings, or tap Skip for now.")
    }

    static func submitCode(_ code: String, pending: PendingTwoFactor) async throws -> DeveloperSession {
        let clean = code.filter { $0.isNumber }
        guard clean.count == 6 else { throw DeveloperServicesError.message("The code has six digits. Type them all.") }
        let host = hostName(pending.server)
        log("two-factor validate: request via server \(host)")
        var anisette = pending.anisette
        if pending.importedIdentity, let imported = SideConfImport.anisetteIdentity(),
           let fresh = try? await RemoteAnisette.fetchImported(server: pending.server, identity: imported) {
            anisette = fresh
            log("two-factor validate: fresh imported headers from server \(host)")
        } else if let fresh = try? await RemoteAnisette.fetch(server: pending.server) {
            anisette = fresh
            log("two-factor validate: fresh headers from server \(host)")
        } else {
            log("two-factor validate: server \(host) did not answer; using the earlier headers from that server")
        }
        do {
            try await validateTrustedDeviceCode(clean, pending: pending, anisette: anisette, serverHost: host)
            log("two-factor validate: ok, signing in again via server \(host)")
            let outcome = try await authenticate(appleID: pending.appleID, password: pending.password,
                                                 anisette: anisette, server: pending.server,
                                                 importedIdentity: pending.importedIdentity, codeAlreadySent: true)
            switch outcome {
            case .session(let session):
                return session
            case .twoFactor:
                throw DeveloperServicesError.message("Apple still asks for a verification code. Sign in again to get a new code.")
            }
        } catch let refused as IdentityRefused where refused.code == anisetteIdentityRefusedCode {
            AnisetteSettings.resetIdentity()
            log("two-factor validate: server \(host) failed at Apple sign-in: ec \(refused.code)")
            throw DeveloperServicesError.message("Apple refused the anisette identity (code -29004). Sign in again to get a new code.")
        }
    }

    // MARK: Authentication (SideSign authenticate)

    private enum Outcome {
        case session(DeveloperSession)
        case twoFactor(PendingTwoFactor, String)
    }

    private struct IdentityRefused: Error, LocalizedError {
        let code: Int
        let status: Int
        let detail: String
        var summary: String {
            "code \(code), HTTP \(status)\(detail.isEmpty ? "" : ": \(detail)")"
        }
        var errorDescription: String? {
            if code == anisetteIdentityRefusedCode {
                return "Apple refused the anisette identity (\(summary)). Sign in again."
            }
            return "Apple refused the anisette data (\(summary)). Check the anisette server in Settings, or tap Skip for now."
        }
    }

    private static func sanitize(appleID: String) -> String {
        appleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// ClientPayload from AuthModels.swift plus the anisette fields
    /// Authentication.swift puts in cpd. One dictionary is used for every request.
    private static func clientPayload(_ anisette: AnisetteHeaders) -> [String: Any] {
        [
            "bootstrap": true,
            "icscrec": true,
            "pbe": false,
            "prkgen": true,
            "svct": service,
            "loc": anisette.locale,
            "pbkdf2": true,
            "X-Apple-Locale": anisette.locale,
            "X-Apple-I-MD": anisette.oneTimePassword,
            "X-Apple-I-MD-M": anisette.machineID,
            "X-Mme-Device-Id": anisette.deviceUniqueIdentifier,
            "X-Apple-I-MD-LU": anisette.localUserID,
            "X-Apple-I-MD-RINFO": anisette.routingInfo,
            "X-Apple-I-SRL-NO": anisette.serialNumber,
            "X-Apple-I-Client-Time": anisette.clientTime,
            "X-Apple-I-TimeZone": anisette.timeZone,
        ]
    }

    private static func authenticate(appleID: String,
                                     password: String,
                                     anisette: AnisetteHeaders,
                                     server: String,
                                     importedIdentity: Bool = false,
                                     codeAlreadySent: Bool = false) async throws -> Outcome {
        let host = hostName(server)
        let clientDictionary = clientPayload(anisette)

        guard let srpClient = SRPClient(), let publicKey = srpClient.startAuthentication() else {
            throw DeveloperServicesError.message("MacBox could not start sign-in. Try again.")
        }
        log("sign in [\(host)]: GsService2 init request")
        let initParameters: [String: Any] = [
            "A2k": publicKey,
            "cpd": clientDictionary,
            "ps": ["s2k", "s2k_fo"],
            "o": "init",
            "u": appleID,
        ]
        let initResponse = try await sendAuthenticationRequest(parameters: initParameters, anisette: anisette, serverHost: host)

        guard let c = initResponse["c"] as? String,
              let salt = initResponse["s"] as? Data,
              let iterations = intValue(initResponse["i"]),
              let serverPublicKey = initResponse["B"] as? Data else {
            throw DeveloperServicesError.message("Apple sent an answer MacBox could not read.")
        }

        let sp = initResponse["sp"] as? String
        let isHexadecimal = (sp == "s2k_fo")
        guard let passwordData = password.data(using: .utf8) else {
            throw DeveloperServicesError.message("MacBox could not read the password text. Try again.")
        }
        let digest = SideSignCrypto.sha256(passwordData)
        let inputDigest: Data = isHexadecimal ? Data(SideSignCrypto.hexString(digest).utf8) : digest
        guard let derivedPasswordKey = SideSignCrypto.pbkdf2SHA256(password: inputDigest, salt: salt,
                                                                  rounds: iterations, outputLength: digest.count) else {
            throw DeveloperServicesError.message("MacBox could not make the sign-in key. Try again.")
        }
        guard let verificationMessage = srpClient.processChallenge(username: appleID, password: derivedPasswordKey,
                                                                   salt: salt, serverPublicKey: serverPublicKey) else {
            throw DeveloperServicesError.message("MacBox could not answer Apple's sign-in challenge. Try again.")
        }

        log("sign in [\(host)]: GsService2 complete request")
        let completeParameters: [String: Any] = [
            "c": c,
            "cpd": clientDictionary,
            "M1": verificationMessage,
            "o": "complete",
            "u": appleID,
        ]
        let completeResponse = try await sendAuthenticationRequest(parameters: completeParameters, anisette: anisette, serverHost: host)

        guard let encryptedData = completeResponse["spd"] as? Data,
              let serverVerificationMessage = completeResponse["M2"] as? Data else {
            throw DeveloperServicesError.message("Apple sent an answer MacBox could not read.")
        }
        guard srpClient.verifyServerProof(serverVerificationMessage) else {
            throw DeveloperServicesError.message("Apple's answer did not prove it is genuine. Sign in again.")
        }
        guard let sharedSecret = srpClient.sessionKey(),
              let spdKey = SideSignCrypto.hmacSHA256(key: sharedSecret, strings: ["extra data key:"]),
              let spdIV = SideSignCrypto.hmacSHA256(key: sharedSecret, strings: ["extra data iv:"]),
              let decryptedData = SideSignCrypto.aesCBCDecrypt(key: spdKey, iv: spdIV, ciphertext: encryptedData),
              let decrypted = parsePlistOrJSON(decryptedData) else {
            throw DeveloperServicesError.message("MacBox could not read Apple's sign-in answer. Try again.")
        }

        guard let dsid = stringValue(decrypted["adsid"]) ?? stringValue(decrypted["dsid"]) else {
            throw DeveloperServicesError.message("Apple's answer had no account number. Try again.")
        }
        guard let idmsToken = stringValue(decrypted["GsIdmsToken"]) ?? stringValue(decrypted["idmsToken"]) else {
            throw DeveloperServicesError.message("Apple's answer had no sign-in token. Try again.")
        }
        _ = decrypted
        log("sign in [\(host)]: SRP ok")

        let statusDictionary = completeResponse["Status"] as? [String: Any]
        let authType = (statusDictionary?["au"] as? String)
            ?? (completeResponse["au"] as? String)
            ?? ((intValue(statusDictionary?["hsc"]) == 409) ? "pushedCode" : nil)

        let twoFactorTypes = ["trustedDeviceSecondaryAuth", "trustedDevice", "secondaryAuth", "sms", "voice", "phone", "pushedCode"]
        if let authType, twoFactorTypes.contains(authType) {
            let pushedCode = authType == "pushedCode"
            if !pushedCode {
                log("sign in [\(host)]: asking Apple to send a code")
                try await sendTrustedDeviceCode(appleID: appleID, dsid: dsid, idmsToken: idmsToken,
                                                anisette: anisette, xcodeVersion: xcodeVersion, serverHost: host)
            }
            let pending = PendingTwoFactor(appleID: appleID, password: password, dsid: dsid,
                                           idmsToken: idmsToken, anisette: anisette, server: server,
                                           importedIdentity: importedIdentity)
            return .twoFactor(pending, "Apple sent a six-digit code to your trusted devices. Type it below.")
        }
        if authType == "repair" {
            throw DeveloperServicesError.message("Apple asks for account verification. Sign in at developer.apple.com or appleid.apple.com, then try again.")
        }

        guard let sessionKey = decrypted["sk"] as? Data else {
            throw DeveloperServicesError.message("Apple's answer had no session key. Try again.")
        }
        guard let challengeData = decrypted["c"] as? Data else {
            throw DeveloperServicesError.message("Apple's answer had no token challenge. Try again.")
        }
        guard let checksum = SideSignCrypto.hmacSHA256(key: sessionKey, strings: ["apptokens", dsid, authApp]) else {
            throw DeveloperServicesError.message("MacBox could not make the token request. Try again.")
        }
        log("sign in [\(host)]: apptokens request")
        let appTokensParameters: [String: Any] = [
            "app": [authApp],
            "c": challengeData,
            "checksum": checksum,
            "cpd": clientDictionary,
            "o": "apptokens",
            "t": idmsToken,
            "u": dsid,
        ]
        let tokenResponse = try await sendAuthenticationRequest(parameters: appTokensParameters, anisette: anisette, serverHost: host)
        guard let encryptedToken = tokenResponse["et"] as? Data, encryptedToken.count > 35 else {
            throw DeveloperServicesError.message("Apple's answer had no developer token. Try again.")
        }
        let aad = Data(encryptedToken[..<3])
        let nonce = Data(encryptedToken[3..<19])
        let ciphertext = Data(encryptedToken[19..<(encryptedToken.count - 16)])
        let tag = Data(encryptedToken[(encryptedToken.count - 16)...])
        guard let tokenData = SideSignCrypto.aesGCMDecrypt(key: sessionKey, nonce: nonce, aad: aad,
                                                           ciphertext: ciphertext, tag: tag),
              let tokensDictionary = parsePlistOrJSON(tokenData),
              let appTokens = tokensDictionary["t"] as? [String: Any],
              let tokens = appTokens[authApp] as? [String: Any],
              let authToken = tokens["token"] as? String else {
            throw DeveloperServicesError.message("MacBox could not read the developer token. Try again.")
        }
        log("sign in [\(host)]: ok")
        return .session(DeveloperSession(appleID: appleID, dsid: dsid, gsToken: authToken, anisette: anisette,
                                        authMethod: "GrandSlam fallback",
                                        anisetteSource: anisetteSource(server: server, imported: importedIdentity)))
    }

    // MARK: GsService2 request (SideSign sendAuthenticationRequest)

    private static func sendAuthenticationRequest(parameters requestParameters: [String: Any],
                                                  anisette: AnisetteHeaders,
                                                  serverHost: String) async throws -> [String: Any] {
        guard let url = URL(string: gsaURL) else {
            throw DeveloperServicesError.message("MacBox could not make the sign-in address.")
        }
        let body: [String: Any] = [
            "Header": ["Version": headerVersion],
            "Request": requestParameters,
        ]
        let plistData: Data
        do {
            plistData = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        } catch {
            throw DeveloperServicesError.message("MacBox could not make the sign-in request.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.httpBody = plistData
        // SideSign sends only these headers here. Anisette data goes in Request.cpd.
        let headers: [String: String] = [
            "Content-Type": "text/x-xml-plist",
            "X-MMe-Client-Info": anisette.clientInfo,
            "Accept": "*/*",
            "User-Agent": anisette.userAgent,
            "Connection": "close",
        ]
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw DeveloperServicesError.message("Could not reach Apple. Check the network and try again.")
        }
        let http = (response as? HTTPURLResponse)?.statusCode ?? 0
        let step = (requestParameters["o"] as? String) ?? "request"
        guard !data.isEmpty else {
            log("sign in [\(serverHost)] \(step): HTTP \(http)")
            throw DeveloperServicesError.message("Apple answered with an error (HTTP \(http)) and no detail.")
        }
        guard let responseDictionary = parsePlistOrJSON(data) else {
            log("sign in [\(serverHost)] \(step): HTTP \(http)")
            throw DeveloperServicesError.message("Apple answered with an error (HTTP \(http)) and no detail.")
        }
        let dictionary = (responseDictionary["Response"] as? [String: Any]) ?? responseDictionary
        let status = dictionary["Status"] as? [String: Any]
        let ec = intValue(status?["ec"]) ?? intValue(dictionary["ec"])
        log("sign in [\(serverHost)] \(step): ec \(ec.map(String.init) ?? "none")")
        guard let status else {
            throw DeveloperServicesError.message("Apple answered with an error (HTTP \(http)) and no detail.")
        }
        let errorCode = intValue(status["ec"]) ?? 0
        if errorCode != 0 {
            let em = (status["em"] as? String) ?? ""
            throw error(for: errorCode, message: em, http: http)
        }
        return dictionary
    }

    private struct SignInFailure: Error, LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    private static func error(for code: Int, message: String, http: Int) -> Error {
        let detail = String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        let summary = detail.isEmpty ? "HTTP \(http)" : "HTTP \(http): \(detail)"
        switch code {
        case -22406, -20970, -20101, -20209, -20301:
            return SignInFailure(text: "Apple did not accept the Apple ID or password (code \(code), \(summary)). Check them and try again.")
        case -21669:
            return SignInFailure(text: "That code was not right (code \(code), \(summary)). Try again.")
        case -21668, -20102, -22411:
            return SignInFailure(text: "Too many attempts (code \(code), \(summary)). Wait a few minutes and try again.")
        case -80043, -80045, -80046, -22410, -22421, -23782, -29004:
            return IdentityRefused(code: code, status: http, detail: detail)
        case -20751:
            return SignInFailure(text: "Apple locked this Apple ID (code \(code), \(summary)). Unlock it at iforgot.apple.com and try again.")
        default:
            return SignInFailure(text: "Apple did not sign in (code \(code), \(summary)). Wait a moment and try again.")
        }
    }

    // MARK: Two-factor (SideSign makeTwoFactorAuthRequest, sendTrustedDevice2FACodeRequest, validateTrustedDevice2FACode)

    private static func makeTwoFactorRequest(url: URL, appleID: String, dsid: String, idmsToken: String,
                                             anisette: AnisetteHeaders, xcodeVersion: String) -> URLRequest {
        let identityToken = "\(dsid):\(idmsToken)"
        let encodedIdentityToken = Data(identityToken.utf8).base64EncodedString()
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let headers: [String: String] = [
            "Accept": "application/x-buddyml",
            "Accept-Language": "en-us",
            "Content-Type": "application/x-plist",
            "User-Agent": anisette.userAgent,
            "X-Apple-App-Info": authApp,
            "X-Xcode-Version": xcodeVersion,
            "X-Apple-Identity-Token": encodedIdentityToken,
            "X-Apple-I-MD": anisette.oneTimePassword,
            "X-Apple-I-MD-M": anisette.machineID,
            "X-Mme-Device-Id": anisette.deviceUniqueIdentifier,
            "X-MMe-Client-Info": anisette.clientInfo,
            "X-Apple-I-MD-LU": anisette.localUserID,
            "X-Apple-I-MD-RINFO": anisette.routingInfo,
            "X-Apple-I-SRL-NO": anisette.serialNumber,
            "X-Apple-I-Client-Time": anisette.clientTime,
            "X-Apple-Locale": anisette.locale,
            "X-Apple-I-TimeZone": anisette.timeZone,
            "Connection": "close",
        ]
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        return request
    }

    private static func sendTrustedDeviceCode(appleID: String, dsid: String, idmsToken: String,
                                              anisette: AnisetteHeaders, xcodeVersion: String,
                                              serverHost: String) async throws {
        guard let url = URL(string: trustedDeviceURL) else {
            throw DeveloperServicesError.message("MacBox could not make the code request address.")
        }
        var request = makeTwoFactorRequest(url: url, appleID: appleID, dsid: dsid, idmsToken: idmsToken,
                                           anisette: anisette, xcodeVersion: xcodeVersion)
        request.httpMethod = "GET"
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw DeveloperServicesError.message("Could not reach Apple to send the code. Check the network and try again.")
        }
        let http = (response as? HTTPURLResponse)?.statusCode ?? 0
        log("two-factor code request [\(serverHost)]: HTTP \(http)")
        guard http == 200 else {
            let dictionary = data.isEmpty ? [:] : (parsePlistOrJSON(data) ?? [:])
            let inner = (dictionary["Response"] as? [String: Any]) ?? dictionary
            let status = (inner["Status"] as? [String: Any]) ?? (dictionary["Status"] as? [String: Any])
            let em = (status?["em"] as? String) ?? (inner["em"] as? String) ?? (dictionary["em"] as? String) ?? ""
            let extra = em.isEmpty ? "" : ": \(String(em.prefix(200)))"
            throw DeveloperServicesError.message("Apple did not send a verification code (HTTP \(http)\(extra)). Wait a moment and try again.")
        }
    }

    private static func validateTrustedDeviceCode(_ code: String, pending: PendingTwoFactor,
                                                  anisette: AnisetteHeaders,
                                                  serverHost: String) async throws {
        guard let url = URL(string: validateURL) else {
            throw DeveloperServicesError.message("MacBox could not make the code check address.")
        }
        var request = makeTwoFactorRequest(url: url, appleID: pending.appleID, dsid: pending.dsid,
                                           idmsToken: pending.idmsToken, anisette: anisette,
                                           xcodeVersion: xcodeVersion)
        request.httpMethod = "GET"
        request.setValue(code, forHTTPHeaderField: "security-code")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw DeveloperServicesError.message("Could not reach Apple to check the code. Check the network and try again.")
        }
        let http = (response as? HTTPURLResponse)?.statusCode ?? 0
        let dictionary = data.isEmpty ? [:] : (parsePlistOrJSON(data) ?? [:])
        let inner = (dictionary["Response"] as? [String: Any]) ?? dictionary
        let status = (inner["Status"] as? [String: Any]) ?? (dictionary["Status"] as? [String: Any])
        let ec = intValue(status?["ec"]) ?? intValue(inner["ec"]) ?? intValue(dictionary["ec"]) ?? 0
        let em = (status?["em"] as? String) ?? (inner["em"] as? String) ?? (dictionary["em"] as? String) ?? ""
        log("two-factor validate [\(serverHost)]: HTTP \(http), ec \(ec)")
        if ec == -21669 { throw DeveloperServicesError.message("That code was not right (HTTP \(http)). Try again.") }
        if ec == -21668 || ec == -20102 || ec == -22411 || http == 429 {
            let detail = em.isEmpty ? "" : ": \(String(em.prefix(200)))"
            throw DeveloperServicesError.message("Too many attempts (HTTP \(http)\(detail)). Wait a few minutes and try again.")
        }
        if ec != 0 {
            let detail = em.isEmpty ? "" : ": \(String(em.prefix(200)))"
            throw DeveloperServicesError.message("Apple did not accept the code (code \(ec), HTTP \(http)\(detail)). Try again.")
        }
        guard http == 200 else {
            throw DeveloperServicesError.message("Apple did not accept the code (HTTP \(http)). Try again.")
        }
    }

    // MARK: Helpers

    private static func hostName(_ server: String) -> String {
        if let host = URL(string: AnisetteSettings.normalizedURLString(server))?.host, !host.isEmpty {
            return host
        }
        return server
    }

    private static func anisetteSource(server: String, imported: Bool) -> String {
        if server == "none" { return "no anisette headers (on-device anisette is off in this build)" }
        let host = hostName(server)
        return imported ? "imported SideStore identity on this iPhone, headers from server \(host)" : "server \(host)"
    }

    private static func parsePlistOrJSON(_ data: Data) -> [String: Any]? {
        if let p = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] {
            return p
        }
        if let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return j
        }
        return nil
    }

    private static func intValue(_ v: Any?) -> Int? {
        if let n = v as? NSNumber { return n.intValue }
        if let i = v as? Int { return i }
        if let s = v as? String { return Int(s) }
        return nil
    }

    private static func stringValue(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        if let d = v as? Data, let s = String(data: d, encoding: .utf8) { return s }
        return nil
    }
}

// MARK: - CryptoUtilities from GSACryptoKit, with CryptoKit and CommonCrypto

enum SideSignCrypto {
    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func hmacSHA256(key: Data, strings: [String]) -> Data? {
        var concatenated = Data()
        for s in strings { concatenated.append(Data(s.utf8)) }
        let symmetricKey = SymmetricKey(data: key)
        let code = HMAC<SHA256>.authenticationCode(for: concatenated, using: symmetricKey)
        return Data(code)
    }

    static func pbkdf2SHA256(password: Data, salt: Data, rounds: Int, outputLength: Int) -> Data? {
        guard rounds > 0, outputLength > 0, !password.isEmpty, !salt.isEmpty else { return nil }
        var out = [UInt8](repeating: 0, count: outputLength)
        let pw = [UInt8](password)
        let s = [UInt8](salt)
        let status = pw.withUnsafeBufferPointer { pp in
            s.withUnsafeBufferPointer { sp in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pp.baseAddress, pw.count,
                                     sp.baseAddress, s.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                     UInt32(rounds), &out, outputLength)
            }
        }
        return status == kCCSuccess ? Data(out) : nil
    }

    static func aesCBCDecrypt(key: Data, iv: Data, ciphertext: Data) -> Data? {
        guard iv.count >= 16 else { return nil }
        guard key.count == 16 || key.count == 24 || key.count == 32 else { return nil }
        guard !ciphertext.isEmpty, ciphertext.count % 16 == 0 else { return nil }
        var out = [UInt8](repeating: 0, count: ciphertext.count + kCCBlockSizeAES128)
        var moved = 0
        let ivBytes = [UInt8](iv.prefix(16))
        let status = key.withUnsafeBytes { keyPtr in
            ivBytes.withUnsafeBytes { ivPtr in
                Data(ciphertext).withUnsafeBytes { dataPtr in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, key.count, ivPtr.baseAddress,
                            dataPtr.baseAddress, ciphertext.count,
                            &out, out.count, &moved)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return Data(out.prefix(moved))
    }

    static func aesGCMDecrypt(key: Data, nonce: Data, aad: Data, ciphertext: Data, tag: Data) -> Data? {
        guard key.count == 16 || key.count == 24 || key.count == 32 else { return nil }
        guard let gcmNonce = try? AES.GCM.Nonce(data: nonce), tag.count == 16 else { return nil }
        do {
            let sealedBox = try AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ciphertext, tag: tag)
            let symmetricKey = SymmetricKey(data: key)
            if aad.isEmpty {
                return try AES.GCM.open(sealedBox, using: symmetricKey)
            }
            return try AES.GCM.open(sealedBox, using: symmetricKey, authenticating: aad)
        } catch {
            return nil
        }
    }
}
