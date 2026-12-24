import Foundation

// Developer Portal calls for idmsa (cookie) sessions.
// See IdmsaAuth.swift and DeveloperServices.swift.

extension DeveloperServices {
    // MARK: - idmsa (cookie) developer portal

    // The idmsa web session has cookies (myacinfo, DES trust cookie) instead of a
    // GrandSlam token. The Developer Portal accepts those cookies on:
    // - QH65B2 team, certificate, device and profile calls (fastlane spaceship portal_client.rb)
    // - v1 JSON:API reads and PATCH, proxied as POST with X-HTTP-Method-Override: GET (asc-cli)

    /// A team signing certificate from the Developer Portal certificate list.
    struct PortalCertificate {
        let id: String
        let serial: String
        let name: String
    }

    struct CreatedCertificate {
        let data: Data
        let serial: String
        let id: String
    }

    private static let cookieSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    private static let portalBase = "https://developer.apple.com/services-account"
    private static let portalLegacyBase = portalBase + "/QH65B2"
    private static let portalReferer = "https://developer.apple.com/account/resources/identifiers/list"
    private static let bundleIDDetailQuery = "fields%5BbundleIds%5D=name%2Cidentifier%2Cplatform%2CseedId%2Cwildcard%2CbundleIdCapabilities%2C~permissions.delete%2C~permissions.edit&include=bundleIdCapabilities%2CbundleIdCapabilities.capability&limit%5BbundleIdCapabilities%5D=50"

    private struct PortalResponse {
        let data: Data
        let status: Int
        let headers: [AnyHashable: Any]
        let url: URL?
    }

    private static func portalHeaders(_ session: DeveloperSession, accept: String, contentType: String? = nil,
                                      referer: String? = nil, csrf: (csrf: String, csrfTS: String)? = nil,
                                      override: String? = nil) -> [String: String] {
        var h: [String: String] = [:]
        for (k, v) in session.anisette.httpHeaders where !v.isEmpty { h[k] = v }
        h["Accept"] = accept
        h["Accept-Language"] = "en-US,en;q=0.9"
        h["User-Agent"] = IdmsaAuth.userAgent
        h["X-Requested-With"] = "XMLHttpRequest"
        h["Origin"] = "https://developer.apple.com"
        h["Referer"] = referer ?? portalReferer
        h["Cookie"] = IdmsaAuth.cookieHeader(session.idmsaCookies)
        if let contentType { h["Content-Type"] = contentType }
        if let override { h["X-HTTP-Method-Override"] = override }
        if let csrf {
            if !csrf.csrf.isEmpty { h["csrf"] = csrf.csrf }
            if !csrf.csrfTS.isEmpty { h["csrf_ts"] = csrf.csrfTS }
        }
        return h
    }

    private static func portalSend(method: String, url: URL, headers: [String: String], body: Data?) async throws -> PortalResponse {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await cookieSession.data(for: req)
        } catch {
            let host = req.url?.host ?? "Apple"
            let path = req.url?.path ?? ""
            throw DeveloperServicesError.message("Could not reach Apple (\(host)\(path)). Check the network and try again.")
        }
        guard let http = response as? HTTPURLResponse else {
            throw DeveloperServicesError.message("Apple sent no HTTP answer.")
        }
        return PortalResponse(data: data, status: http.statusCode, headers: http.allHeaderFields, url: http.url)
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private static func formBody(_ pairs: [(String, String)]) -> Data {
        Data(pairs.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&").utf8)
    }

    private static func headerValue(_ headers: [AnyHashable: Any], _ name: String) -> String {
        for (k, v) in headers {
            if let key = k as? String, key.caseInsensitiveCompare(name) == .orderedSame, let s = v as? String {
                return s
            }
        }
        return ""
    }

    private static func portalError(_ response: PortalResponse, what: String) -> Error {
        let root = json(response.data)
        let host = response.url?.host?.lowercased() ?? ""
        let resultCode = intValue(root["resultCode"])
        let appleMessage = ((root["userString"] as? String) ?? (root["errorString"] as? String) ?? (root["errorMessage"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let errorDetail: String
        if let errors = root["errors"] as? [[String: Any]], let first = errors.first {
            errorDetail = ((first["detail"] as? String) ?? (first["title"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            errorDetail = ""
        }
        let shortMessage = String(appleMessage.prefix(240))
        let shortDetail = String(errorDetail.prefix(240))
        let combinedDetail = shortDetail.isEmpty ? shortMessage : shortDetail
        let detailPart = combinedDetail.isEmpty ? "" : ": \(combinedDetail)"
        let statusText = "HTTP \(response.status)"
        if resultCode == 1100 || appleMessage.lowercased().contains("session has expired") {
            return DeveloperServicesError.message("Apple did not accept the developer session for the \(what) (\(statusText)\(detailPart)). Sign in again.")
        }
        if !shortDetail.isEmpty {
            return DeveloperServicesError.message("\(statusText) for the \(what): \(shortDetail)")
        }
        if !shortMessage.isEmpty {
            return DeveloperServicesError.message("Apple did not answer the \(what) (\(statusText): \(shortMessage)).")
        }
        if host != "developer.apple.com" || response.status == 401 || response.status == 403 {
            return DeveloperServicesError.message("Apple did not accept the developer session for the \(what) (\(statusText)\(detailPart)). Sign in again.")
        }
        if let rc = resultCode, rc != 0 {
            return DeveloperServicesError.message("\(statusText) for the \(what) (code \(rc)).")
        }
        return DeveloperServicesError.message("\(statusText) for the \(what). Apple did not say why.")
    }

    /// The legacy team call also sets the Developer Portal team and CSRF context.
    private static func portalCSRF(_ session: DeveloperSession) async throws -> (csrf: String, csrfTS: String) {
        let url = try makeURL(portalLegacyBase + "/account/listTeams.action")
        let headers = portalHeaders(session, accept: "application/json, text/javascript, */*; q=0.01", contentType: "application/x-www-form-urlencoded")
        let response = try await portalSend(method: "POST", url: url, headers: headers, body: Data())
        guard response.status == 200 else { throw portalError(response, what: "team list") }
        let tokens = (csrf: headerValue(response.headers, "csrf"), csrfTS: headerValue(response.headers, "csrf_ts"))
        let root = json(response.data)
        if root["teams"] == nil, tokens.csrf.isEmpty, let rc = intValue(root["resultCode"]), rc != 0 {
            throw portalError(response, what: "team list")
        }
        return tokens
    }

    // MARK: Teams

    private static func parsePortalTeams(_ items: [[String: Any]]) -> [DevTeam] {
        var out: [DevTeam] = []
        for t in items {
            let attrs = t["attributes"] as? [String: Any] ?? [:]
            let id = stringField(t["teamId"]) ?? stringField(attrs["teamId"]) ?? stringField(t["id"]) ?? ""
            let name = stringField(t["name"]) ?? stringField(attrs["name"]) ?? stringField(attrs["teamName"]) ?? id
            if !id.isEmpty { out.append(DevTeam(id: id, name: name)) }
        }
        return out
    }

    private static func portalTeams(_ root: [String: Any]) -> [DevTeam] {
        var items = root["data"] as? [[String: Any]] ?? []
        if items.isEmpty { items = root["teams"] as? [[String: Any]] ?? [] }
        if items.isEmpty, let data = root["data"] as? [String: Any] {
            items = data["teams"] as? [[String: Any]] ?? []
        }
        return parsePortalTeams(items)
    }

    /// Up to 300 characters of a response body for a failure line, with whitespace collapsed.
    private static func bodyExcerpt(_ data: Data, limit: Int = 300) -> String {
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(collapsed.prefix(limit))
    }

    static func idmsaTeams(_ session: DeveloperSession) async throws -> [DevTeam] {
        let url = try makeURL(portalLegacyBase + "/account/listTeams.action")
        let headers = portalHeaders(session, accept: "application/json, text/javascript, */*; q=0.01", contentType: "application/x-www-form-urlencoded")
        let response = try await portalSend(method: "POST", url: url, headers: headers, body: Data())
        guard response.status == 200 else { throw portalError(response, what: "team list") }
        let root = json(response.data)
        let legacyKeys = root.keys.sorted().joined(separator: ", ")
        var list = root["teams"] as? [[String: Any]] ?? []
        if list.isEmpty, let data = root["data"] as? [String: Any] { list = data["teams"] as? [[String: Any]] ?? [] }
        log("teams (idmsa): listTeams.action HTTP \(response.status), keys [\(legacyKeys)], teams \(list.count)")
        var out = parsePortalTeams(list)
        var notes: [String] = ["HTTP \(response.status), keys: \(legacyKeys.isEmpty ? "none" : legacyKeys), teams: \(list.count)"]
        var excerpt = bodyExcerpt(response.data)

        if out.isEmpty {
            // The v1 portal read: POST services-account/v1/teams with X-HTTP-Method-Override: GET.
            if let proxy = try? await idmsaProxyRead(session, teamID: "", path: "/teams", query: "") {
                let body = json(proxy.data)
                let keys = body.keys.sorted().joined(separator: ", ")
                let teams = portalTeams(body)
                log("teams (idmsa): v1 teams proxy read HTTP \(proxy.status), keys [\(keys)], teams \(teams.count)")
                notes.append("v1 proxy read HTTP \(proxy.status), keys: \(keys.isEmpty ? "none" : keys), teams: \(teams.count)")
                if !teams.isEmpty { out = teams }
                if proxy.status == 200 || excerpt.isEmpty { excerpt = bodyExcerpt(proxy.data) }
            } else {
                log("teams (idmsa): v1 teams proxy read request failed")
                notes.append("v1 proxy read request failed")
            }
        }

        if out.isEmpty {
            // The same v1 endpoint as a plain POST with method override and an empty JSON body.
            if let directURL = try? makeURL(portalBase + "/v1/teams") {
                let directHeaders = portalHeaders(session, accept: "application/vnd.api+json, application/json",
                                                  contentType: "application/vnd.api+json", override: "GET")
                if let direct = try? await portalSend(method: "POST", url: directURL, headers: directHeaders, body: Data("{}".utf8)) {
                    let body = json(direct.data)
                    let keys = body.keys.sorted().joined(separator: ", ")
                    let teams = portalTeams(body)
                    log("teams (idmsa): v1 teams direct POST HTTP \(direct.status), keys [\(keys)], teams \(teams.count)")
                    notes.append("v1 POST HTTP \(direct.status), keys: \(keys.isEmpty ? "none" : keys), teams: \(teams.count)")
                    if !teams.isEmpty { out = teams }
                    if direct.status == 200 || excerpt.isEmpty { excerpt = bodyExcerpt(direct.data) }
                } else {
                    log("teams (idmsa): v1 teams direct POST request failed")
                    notes.append("v1 POST request failed")
                }
            }
        }

        if out.isEmpty {
            if let rc = intValue(root["resultCode"]), rc != 0 {
                throw portalError(response, what: "team list")
            }
            let bodyPart = excerpt.isEmpty ? "" : "; body: \(excerpt)"
            throw DeveloperServicesError.message("No developer team was found for this Apple ID (\(notes.joined(separator: "; "))\(bodyPart)).")
        }
        log("teams (idmsa): \(out.count) found")
        return out
    }

    // MARK: App IDs (services-account/v1)

    private static func idmsaProxyRead(_ session: DeveloperSession, team: DevTeam, path: String,
                                       query: String, referer: String? = nil) async throws -> PortalResponse {
        return try await idmsaProxyRead(session, teamID: team.id, path: path, query: query, referer: referer)
    }

    private static func idmsaProxyRead(_ session: DeveloperSession, teamID: String, path: String,
                                       query: String, referer: String? = nil) async throws -> PortalResponse {
        let url = try makeURL(portalBase + "/v1" + path)
        let headers = portalHeaders(session, accept: "application/vnd.api+json, application/json",
                                    contentType: "application/vnd.api+json", referer: referer, override: "GET")
        let payload: [String: Any] = ["urlEncodedQueryParams": query, "teamId": teamID]
        return try await portalSend(method: "POST", url: url, headers: headers, body: try JSONSerialization.data(withJSONObject: payload))
    }

    private static func idmsaBundleIDDetail(_ session: DeveloperSession, team: DevTeam, id: String,
                                            bundleIdentifier: String, csrf: (csrf: String, csrfTS: String)? = nil) async throws -> [String: Any] {
        let encodedID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let url = try makeURL(portalBase + "/v1/bundleIds/" + encodedID + "?" + bundleIDDetailQuery)
        let encodedBundle = bundleIdentifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bundleIdentifier
        let referer = "https://developer.apple.com/account/resources/identifiers/bundleId/edit/" + encodedBundle
        let headers = portalHeaders(session, accept: "application/vnd.api+json, application/json",
                                    contentType: "application/vnd.api+json", referer: referer, csrf: csrf, override: "GET")
        let body = try JSONSerialization.data(withJSONObject: ["teamId": team.id])
        let response = try await portalSend(method: "POST", url: url, headers: headers, body: body)
        guard response.status == 200 else { throw portalError(response, what: "App ID details") }
        return json(response.data)
    }

    private static func idmsaHasIncreasedMemory(_ detail: [String: Any]) -> Bool {
        let data = detail["data"] as? [String: Any] ?? [:]
        let included = detail["included"] as? [[String: Any]] ?? []
        let refs = ((data["relationships"] as? [String: Any])?["bundleIdCapabilities"] as? [String: Any])?["data"] as? [[String: Any]] ?? []
        var enabledByID: [String: Bool] = [:]
        var capabilityByID: [String: String] = [:]
        for inc in included {
            guard let iid = stringField(inc["id"]) else { continue }
            let attrs = inc["attributes"] as? [String: Any] ?? [:]
            if let b = attrs["enabled"] as? Bool { enabledByID[iid] = b }
            else if let s = attrs["enabled"] as? String { enabledByID[iid] = (s as NSString).boolValue }
            if let rel = (inc["relationships"] as? [String: Any])?["capability"] as? [String: Any],
               let cdata = rel["data"] as? [String: Any], let cid = cdata["id"] as? String {
                capabilityByID[iid] = cid
            }
        }
        for ref in refs {
            guard let rid = stringField(ref["id"]) else { continue }
            if rid.uppercased() == "INCREASED_MEMORY_LIMIT" { return true }
            let capability = capabilityByID[rid] ?? rid
            let enabled = enabledByID[rid] ?? true
            if enabled && capability.uppercased() == "INCREASED_MEMORY_LIMIT" { return true }
        }
        return false
    }

    static func idmsaAppIDs(_ session: DeveloperSession, team: DevTeam) async throws -> [DevAppID] {
        let listResponse = try await idmsaProxyRead(session, team: team, path: "/bundleIds",
                                                    query: "limit=1000&sort=name&filter%5Bplatform%5D=IOS%2CMACOS")
        guard listResponse.status == 200 else { throw portalError(listResponse, what: "App ID list") }
        let items = json(listResponse.data)["data"] as? [[String: Any]] ?? []
        let wanted = Set(macBoxIdentifiers(team: team).map { $0.lowercased() })
        var out: [DevAppID] = []
        for item in items {
            guard let id = stringField(item["id"]), !id.isEmpty else { continue }
            let attrs = item["attributes"] as? [String: Any] ?? [:]
            let identifier = (attrs["identifier"] as? String) ?? ""
            let name = (attrs["name"] as? String) ?? identifier
            guard !identifier.isEmpty else { continue }
            if wanted.contains(identifier.lowercased()) {
                let detail = try await idmsaBundleIDDetail(session, team: team, id: id, bundleIdentifier: identifier)
                if let resource = detail["data"] as? [String: Any] {
                    let detailAttrs = resource["attributes"] as? [String: Any] ?? [:]
                    let detailID = stringField(resource["id"]) ?? id
                    let detailIdentifier = (detailAttrs["identifier"] as? String) ?? identifier
                    let detailName = (detailAttrs["name"] as? String) ?? name
                    out.append(DevAppID(id: detailID, identifier: detailIdentifier, name: detailName,
                                        hasIncreasedMemory: idmsaHasIncreasedMemory(detail)))
                    continue
                }
            }
            out.append(DevAppID(id: id, identifier: identifier, name: name, hasIncreasedMemory: false))
        }
        log("app ids (idmsa): \(out.count) found for team \(team.id)")
        return out
    }

    static func idmsaEnableIncreasedMemory(_ appID: DevAppID, team: DevTeam, session: DeveloperSession) async throws {
        // The legacy team call sets the Developer Portal team and CSRF context.
        let csrf = try await portalCSRF(session)
        guard !csrf.csrf.isEmpty, !csrf.csrfTS.isEmpty else {
            throw DeveloperServicesError.message("Apple did not give a developer session token. Sign in again.")
        }
        let detail = try await idmsaBundleIDDetail(session, team: team, id: appID.id, bundleIdentifier: appID.identifier, csrf: csrf)
        guard let data = detail["data"] as? [String: Any], (stringField(data["id"]) ?? "") == appID.id else {
            throw DeveloperServicesError.message("Apple did not return the App ID \(appID.identifier). Try again.")
        }
        var attributes = data["attributes"] as? [String: Any] ?? [:]
        for key in Array(attributes.keys) where key == "permissions" || key.hasPrefix("~permissions.") {
            attributes.removeValue(forKey: key)
        }
        attributes["teamId"] = team.id

        let included = detail["included"] as? [[String: Any]] ?? []
        var includedByID: [String: [String: Any]] = [:]
        for inc in included { if let iid = stringField(inc["id"]) { includedByID[iid] = inc } }
        let refs = ((data["relationships"] as? [String: Any])?["bundleIdCapabilities"] as? [String: Any])?["data"] as? [[String: Any]] ?? []
        var capabilities: [[String: Any]] = []
        var addedMemory = false
        for ref in refs {
            guard let rid = stringField(ref["id"]), let resource = includedByID[rid] else { continue }
            var capAttrs = resource["attributes"] as? [String: Any] ?? [:]
            let capRelationships = resource["relationships"] as? [String: Any] ?? [:]
            let capID = ((capRelationships["capability"] as? [String: Any])?["data"] as? [String: Any])?["id"] as? String ?? rid
            let enabled: Bool
            if let b = capAttrs["enabled"] as? Bool { enabled = b }
            else if let s = capAttrs["enabled"] as? String { enabled = (s as NSString).boolValue }
            else { enabled = true }
            if capID.uppercased() == "INCREASED_MEMORY_LIMIT" {
                if enabled {
                    log("enable capability (idmsa): already on for \(appID.identifier)")
                    return
                }
                capAttrs["enabled"] = true
                if capAttrs["settings"] == nil { capAttrs["settings"] = [] }
                addedMemory = true
            }
            var clean: [String: Any] = ["type": (resource["type"] as? String) ?? "bundleIdCapabilities", "attributes": capAttrs]
            clean["id"] = rid
            if !capRelationships.isEmpty { clean["relationships"] = capRelationships }
            capabilities.append(clean)
        }
        if !addedMemory {
            capabilities.append([
                "type": "bundleIdCapabilities",
                "attributes": ["settings": [], "enabled": true] as [String: Any],
                "relationships": ["capability": ["data": ["id": "INCREASED_MEMORY_LIMIT", "type": "capabilities"]]],
            ])
        }
        let payload: [String: Any] = [
            "data": [
                "type": "bundleIds",
                "id": appID.id,
                "attributes": attributes,
                "relationships": ["bundleIdCapabilities": ["data": capabilities]],
            ],
        ]
        let encodedID = appID.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? appID.id
        let url = try makeURL(portalBase + "/v1/bundleIds/" + encodedID)
        let encodedBundle = appID.identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? appID.identifier
        let referer = "https://developer.apple.com/account/resources/identifiers/bundleId/edit/" + encodedBundle
        let headers = portalHeaders(session, accept: "application/vnd.api+json, application/json",
                                    contentType: "application/vnd.api+json", referer: referer, csrf: csrf)
        let response = try await portalSend(method: "PATCH", url: url, headers: headers,
                                            body: try JSONSerialization.data(withJSONObject: payload))
        let body = json(response.data)
        log("enable capability (idmsa): HTTP \(response.status), keys \(body.keys.sorted())")
        guard (200..<300).contains(response.status) else {
            log("enable capability (idmsa): failed for \(appID.identifier)")
            throw DeveloperServicesError.message("Apple did not enable the capability for \(appID.identifier): \(errorText(body, response.status))")
        }
        log("enable capability (idmsa): done for \(appID.identifier)")
    }

    // MARK: Certificates (QH65B2)

    /// Team Apple Development certificates for the idmsa cookie session.
    static func portalCertificates(session: DeveloperSession, team: DevTeam) async throws -> [PortalCertificate] {
        let rows = try await idmsaCertificateRows(session, team: team)
        var out: [PortalCertificate] = []
        for row in rows {
            let status = ((row["statusString"] as? String) ?? "").lowercased()
            guard status.isEmpty || status == "issued" else { continue }
            let certID = (row["certificateId"] as? String) ?? (row["certRequestId"] as? String) ?? ""
            let serial = (row["serialNum"] as? String) ?? (row["serialNumber"] as? String) ?? ""
            let name = (row["name"] as? String) ?? ""
            guard !certID.isEmpty, !serial.isEmpty else { continue }
            out.append(PortalCertificate(id: certID, serial: serial, name: name))
        }
        return out
    }

    private static func idmsaCertificateRows(_ session: DeveloperSession, team: DevTeam) async throws -> [[String: Any]] {
        let url = try makeURL(portalLegacyBase + "/account/ios/certificate/listCertRequests.action")
        let headers = portalHeaders(session, accept: "application/json, text/javascript, */*; q=0.01", contentType: "application/x-www-form-urlencoded")
        // Apple Development (83Q87W3TGH) and iOS Development (5QPB9NHCEI).
        let body = formBody([("teamId", team.id), ("types", "83Q87W3TGH,5QPB9NHCEI"), ("pageNumber", "1"),
                             ("pageSize", "500"), ("sort", "certRequestStatusCode=asc")])
        let response = try await portalSend(method: "POST", url: url, headers: headers, body: body)
        guard response.status == 200 else { throw portalError(response, what: "certificate list") }
        let root = json(response.data)
        if let rc = intValue(root["resultCode"]), rc != 0 { throw portalError(response, what: "certificate list") }
        return root["certRequests"] as? [[String: Any]] ?? []
    }

    /// Submit a CSR to the Developer Portal and download the new Apple Development certificate.
    static func createDevelopmentCertificate(session: DeveloperSession, team: DevTeam, csrPEM: String, machineName: String) async throws -> CreatedCertificate {
        let csrf = try await portalCSRF(session)
        guard !csrf.csrf.isEmpty, !csrf.csrfTS.isEmpty else {
            throw DeveloperServicesError.message("Apple did not give a developer session token. Sign in again.")
        }
        let url = try makeURL(portalLegacyBase + "/account/ios/certificate/submitCertificateRequest.action")
        let headers = portalHeaders(session, accept: "application/json, text/javascript, */*; q=0.01", contentType: "application/x-www-form-urlencoded", csrf: csrf)
        let body = formBody([("teamId", team.id), ("type", "83Q87W3TGH"), ("csrContent", csrPEM),
                             ("machineName", machineName), ("machineId", UUID().uuidString.uppercased())])
        let response = try await portalSend(method: "POST", url: url, headers: headers, body: body)
        guard response.status == 200 else { throw portalError(response, what: "certificate request") }
        let root = json(response.data)
        if let rc = intValue(root["resultCode"]), rc != 0 { throw portalError(response, what: "certificate request") }
        let created = root["certRequest"] as? [String: Any] ?? [:]
        var certID = (created["certificateId"] as? String) ?? (created["certRequestId"] as? String) ?? ""
        let serial = (created["serialNum"] as? String) ?? ((created["certificate"] as? [String: Any])?["serialNumber"] as? String) ?? ""
        guard !certID.isEmpty || !serial.isEmpty else {
            throw DeveloperServicesError.message("Apple did not return the new certificate ID.")
        }
        // The listed row carries the certificateId and type the download call needs.
        var downloadType = "83Q87W3TGH"
        if let rows = try? await idmsaCertificateRows(session, team: team),
           let match = rows.first(where: { row in
               if let id = row["certificateId"] as? String, !certID.isEmpty, id == certID { return true }
               if let sn = row["serialNum"] as? String, !serial.isEmpty, sn.caseInsensitiveCompare(serial) == .orderedSame { return true }
               return false
           }) {
            if let id = match["certificateId"] as? String, !id.isEmpty { certID = id }
            if let type = match["certificateTypeDisplayId"] as? String, !type.isEmpty { downloadType = type }
        }
        guard !certID.isEmpty else {
            throw DeveloperServicesError.message("Apple did not return the new certificate ID.")
        }
        let query = "certificateId=\(formEncode(certID))&teamId=\(formEncode(team.id))&type=\(formEncode(downloadType))"
        let dlURL = try makeURL(portalLegacyBase + "/account/ios/certificate/downloadCertificateContent.action?" + query)
        var lastError: Error = DeveloperServicesError.message("Apple did not send the new certificate. Try again.")
        for attempt in 0..<3 {
            let download = try await portalSend(method: "GET", url: dlURL, headers: portalHeaders(session, accept: "*/*"), body: nil)
            if download.status == 200, !download.data.isEmpty {
                log("certificate (idmsa): got \(download.data.count) bytes")
                return CreatedCertificate(data: download.data, serial: serial, id: certID)
            }
            lastError = portalError(download, what: "certificate download")
            if attempt < 2 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
        }
        throw lastError
    }

    // MARK: Provisioning profile (QH65B2)

    private static func idmsaDevices(_ session: DeveloperSession, team: DevTeam) async throws -> [String] {
        let url = try makeURL(portalLegacyBase + "/account/ios/device/listDevices.action")
        let headers = portalHeaders(session, accept: "application/json, text/javascript, */*; q=0.01", contentType: "application/x-www-form-urlencoded")
        let body = formBody([("teamId", team.id), ("pageNumber", "1"), ("pageSize", "500"), ("sort", "name=asc")])
        let response = try await portalSend(method: "POST", url: url, headers: headers, body: body)
        guard response.status == 200 else { throw portalError(response, what: "device list") }
        let items = json(response.data)["devices"] as? [[String: Any]] ?? []
        return items.compactMap { $0["deviceNumber"] as? String }.filter { !$0.isEmpty }
    }

    private static func idmsaListProfiles(_ session: DeveloperSession, team: DevTeam, csrf: (csrf: String, csrfTS: String)) async throws -> [[String: Any]] {
        let url = try makeURL(portalLegacyBase + "/account/ios/profile/listProvisioningProfiles.action")
        let headers = portalHeaders(session, accept: "application/json, text/javascript, */*; q=0.01", contentType: "application/x-www-form-urlencoded", csrf: csrf)
        let body = formBody([("teamId", team.id), ("pageNumber", "1"), ("pageSize", "500"), ("sort", "name=asc"), ("includeInactiveProfiles", "true")])
        let response = try await portalSend(method: "POST", url: url, headers: headers, body: body)
        guard response.status == 200 else { throw portalError(response, what: "provisioning profile list") }
        let root = json(response.data)
        if let rc = intValue(root["resultCode"]), rc != 0 { throw portalError(response, what: "provisioning profile list") }
        return root["provisioningProfiles"] as? [[String: Any]] ?? []
    }

    private static func profilePlist(_ profileData: Data) -> [String: Any]? {
        let start = Data("<?xml".utf8)
        let end = Data("</plist>".utf8)
        guard let startRange = profileData.range(of: start),
              let endRange = profileData.range(of: end, options: [], in: startRange.lowerBound..<profileData.endIndex) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: Data(profileData[startRange.lowerBound..<endRange.upperBound]), options: [], format: nil)) as? [String: Any]
    }

    static func idmsaDownloadTeamProvisioningProfile(appID: DevAppID, team: DevTeam, session: DeveloperSession) async throws -> ProvisioningProfile {
        let csrf = try await portalCSRF(session)
        guard !csrf.csrf.isEmpty, !csrf.csrfTS.isEmpty else {
            throw DeveloperServicesError.message("Apple did not give a developer session token. Sign in again.")
        }
        let certificates = try await portalCertificates(session: session, team: team)
        let certificateList = certificates.map { $0.id }.joined(separator: ",")
        guard !certificateList.isEmpty else {
            throw DeveloperServicesError.message("Apple found no Apple Development certificate for this team. Try again.")
        }
        let devices = try await idmsaDevices(session, team: team)
        let deviceList = devices.joined(separator: ",")
        let preferredName = "iOS Team Provisioning Profile: \(appID.identifier)"

        func pickProfile(_ list: [[String: Any]]) -> [String: Any]? {
            let limited = list.filter { (($0["distributionMethod"] as? String) ?? "").lowercased() == "limited" }
            if let exact = limited.first(where: { (($0["name"] as? String) ?? "") == preferredName }) { return exact }
            return limited.first(where: { (($0["name"] as? String) ?? "").lowercased().contains(appID.identifier.lowercased()) })
        }

        var profiles = try await idmsaListProfiles(session, team: team, csrf: csrf)
        var profile = pickProfile(profiles)
        var profileID = (profile?["provisioningProfileId"] as? String) ?? ""
        var profileName = (profile?["name"] as? String) ?? preferredName

        if profileID.isEmpty {
            // Make a new development profile with all team development certificates and devices.
            let url = try makeURL(portalLegacyBase + "/account/ios/profile/createProvisioningProfile.action")
            let headers = portalHeaders(session, accept: "application/json, text/javascript, */*; q=0.01", contentType: "application/x-www-form-urlencoded", csrf: csrf)
            let body = formBody([("teamId", team.id), ("provisioningProfileName", preferredName), ("appIdId", appID.id),
                                 ("distributionType", "limited"), ("certificateIds", certificateList), ("deviceIds", deviceList)])
            let response = try await portalSend(method: "POST", url: url, headers: headers, body: body)
            let root = json(response.data)
            if let created = root["provisioningProfile"] as? [String: Any],
               let id = created["provisioningProfileId"] as? String, !id.isEmpty {
                profileID = id
                profileName = (created["name"] as? String) ?? preferredName
            } else {
                // The name may be taken by a profile the list did not show.
                profiles = try await idmsaListProfiles(session, team: team, csrf: csrf)
                profile = pickProfile(profiles) ?? profiles.first(where: { (($0["name"] as? String) ?? "") == preferredName })
                profileID = (profile?["provisioningProfileId"] as? String) ?? ""
                profileName = (profile?["name"] as? String) ?? preferredName
                if profileID.isEmpty { throw portalError(response, what: "provisioning profile creation") }
            }
        } else {
            // Refresh the existing profile with all team development certificates and devices.
            let url = try makeURL(portalLegacyBase + "/account/ios/profile/regenProvisioningProfile.action")
            let headers = portalHeaders(session, accept: "application/json, text/javascript, */*; q=0.01", contentType: "application/x-www-form-urlencoded", csrf: csrf)
            let body = formBody([("teamId", team.id), ("provisioningProfileId", profileID), ("provisioningProfileName", profileName),
                                 ("appIdId", appID.id), ("distributionType", "limited"), ("certificateIds", certificateList), ("deviceIds", deviceList)])
            let response = try await portalSend(method: "POST", url: url, headers: headers, body: body)
            guard response.status == 200 else { throw portalError(response, what: "provisioning profile update") }
            let root = json(response.data)
            if let rc = intValue(root["resultCode"]), rc != 0 { throw portalError(response, what: "provisioning profile update") }
        }

        let query = "provisioningProfileId=\(formEncode(profileID))&teamId=\(formEncode(team.id))"
        let dlURL = try makeURL(portalLegacyBase + "/account/ios/profile/downloadProfileContent?" + query)
        let download = try await portalSend(method: "GET", url: dlURL, headers: portalHeaders(session, accept: "*/*"), body: nil)
        guard download.status == 200, !download.data.isEmpty else {
            throw portalError(download, what: "provisioning profile download")
        }
        guard let plist = profilePlist(download.data) else {
            throw DeveloperServicesError.message("Apple sent no provisioning profile for \(appID.identifier). Try again in a minute.")
        }
        let name = (plist["Name"] as? String) ?? profileName
        let uuid = (plist["UUID"] as? String) ?? ""
        let expires = plist["ExpirationDate"] as? Date
        log("profile (idmsa): got \(download.data.count) bytes for \(appID.identifier)")
        return ProvisioningProfile(data: download.data, uuid: uuid, name: name, expires: expires)
    }
}
