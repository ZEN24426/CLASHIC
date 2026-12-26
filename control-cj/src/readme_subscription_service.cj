package clashic_control

import std.collection.HashMap
import std.collection.ArrayList

public class ReadmeAccountInfo {
    public let origin: String
    public let email: String
    public let panelType: String
    public let subscriptionUrl: String

    public init(origin: String, email: String, panelType: String, subscriptionUrl: String) {
        this.origin = origin
        this.email = email
        this.panelType = panelType
        this.subscriptionUrl = subscriptionUrl
    }
}

public class ReadmeLoginResult {
    public let ok: Bool
    public let subscriptionUrl: String
    public let host: String
    public let panelType: String
    public let error: Option<ControlError>

    public init(
        ok: Bool,
        subscriptionUrl!: String = "",
        host!: String = "",
        panelType!: String = "",
        error!: Option<ControlError> = None
    ) {
        this.ok = ok
        this.subscriptionUrl = subscriptionUrl
        this.host = host
        this.panelType = panelType
        this.error = error
    }
}

public class ReadmeImportResult {
    public let ok: Bool
    public let profileId: String
    public let panelType: String
    public let subscriptionUrl: String
    public let redirectCount: Int64
    public let byteSize: Int64
    public let traffic: Option<TrafficInfo>
    public let error: Option<ControlError>

    public init(
        ok: Bool,
        profileId!: String = "",
        panelType!: String = "",
        subscriptionUrl!: String = "",
        redirectCount!: Int64 = 0,
        byteSize!: Int64 = 0,
        traffic!: Option<TrafficInfo> = None,
        error!: Option<ControlError> = None
    ) {
        this.ok = ok
        this.profileId = profileId
        this.panelType = panelType
        this.subscriptionUrl = subscriptionUrl
        this.redirectCount = redirectCount
        this.byteSize = byteSize
        this.traffic = traffic
        this.error = error
    }
}

/**
 * Pure Cangjie rewrite of README subscription import (V2Board + SSPanel protocols).
 *
 * Preserves real panel business protocol from:
 *   - app/entry/src/main/ets/pages/ClashicReadmeImport.ets
 *   - app/entry/src/main/ets/subscription/ReadmePanel.ts
 *   - app/entry/src/main/ets/subscription/ReadmeSubscriptionNetwork.ts
 *
 * Removes legacy Harbor debt:
 *   - NO 48 KiB cap (delegates to SubscriptionEngine with 16 MiB default)
 *   - NO maxRedirects = 0 (allows up to 5 safe redirects on subscription fetch)
 *   - NO VaultTransaction / HuksCipher coupling (writes directly to ProfileVault)
 *   - Real structured errors preserved without swallowing into 'unavailable'
 */
public class ReadmeSubscriptionService {
    private let transport: HttpTransport
    private let subscriptionEngine: SubscriptionEngine

    public init(transport: HttpTransport, subscriptionEngine!: Option<SubscriptionEngine> = None) {
        this.transport = transport
        this.subscriptionEngine = subscriptionEngine ?? SubscriptionEngine(transport)
    }

    private static func normalizeOrigin(rawOrigin: String): Option<(String, String)> {
        let trimmed = stripUtf8BomAndTrim(rawOrigin)
        if (!startsWithIgnoreCase(trimmed, "https://")) {
            return None
        }
        var noSlash = trimmed
        if (noSlash.endsWith("/")) {
            noSlash = sliceAscii(noSlash, 0, noSlash.size - 1)
        }
        let host = sliceAscii(noSlash, 8, noSlash.size)
        if (host.isEmpty() || host.contains("/") || host.contains("?") || host.contains("#")) {
            return None
        }
        return Some((noSlash, host))
    }

    private static func jsonEscape(s: String): String {
        return s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n").replace("\r", "\\r")
    }

    private static func extractJsonString(json: String, field: String): Option<String> {
        let needle = "\"${field}\""
        if (let Some(kIdx) <- json.indexOf(needle)) {
            let afterKey = sliceAscii(json, kIdx + needle.size, json.size)
            if (let Some(colonIdx) <- afterKey.indexOf(":")) {
                let afterColon = stripUtf8BomAndTrim(sliceAscii(afterKey, colonIdx + 1, afterKey.size))
                if (afterColon.startsWith("\"")) {
                    let bytes = afterColon.toArray()
                    let buf = ArrayList<UInt8>()
                    var i: Int64 = 1
                    while (i < bytes.size) {
                        if (bytes[i] == 92u8 && i + 1 < bytes.size) {
                            let next = bytes[i + 1]
                            if (next == 47u8) { // \/ -> /
                                buf.add(47u8)
                            } else {
                                buf.add(next)
                            }
                            i += 2
                            continue
                        }
                        if (bytes[i] == 34u8) {
                            break
                        }
                        buf.add(bytes[i])
                        i++
                    }
                    return Some(String.fromUtf8(buf.toArray()))
                }
            }
        }
        return None
    }

    private static func extractJsonInt(json: String, field: String): Option<Int64> {
        let needle = "\"${field}\""
        if (let Some(kIdx) <- json.indexOf(needle)) {
            let afterKey = sliceAscii(json, kIdx + needle.size, json.size)
            if (let Some(colonIdx) <- afterKey.indexOf(":")) {
                let afterColon = stripUtf8BomAndTrim(sliceAscii(afterKey, colonIdx + 1, afterKey.size))
                let bytes = afterColon.toArray()
                var val: Int64 = 0
                var hasDigit = false
                var neg = false
                var i: Int64 = 0
                if (i < bytes.size && bytes[i] == 45u8) {
                    neg = true
                    i++
                }
                while (i < bytes.size && bytes[i] >= 48u8 && bytes[i] <= 57u8) {
                    hasDigit = true
                    val = val * 10 + Int64(bytes[i] - 48u8)
                    i++
                }
                if (hasDigit) {
                    return Some(if (neg) { -val } else { val })
                }
            }
        }
        return None
    }

    private static func buildCookieHeader(setCookies: Array<String>): String {
        let pairs = ArrayList<String>()
        for (line in setCookies) {
            let part = if (let Some(semi) <- line.indexOf(";")) {
                stripUtf8BomAndTrim(sliceAscii(line, 0, semi))
            } else {
                stripUtf8BomAndTrim(line)
            }
            if (!part.isEmpty() && part.contains("=")) {
                pairs.add(part)
            }
        }
        var out = ""
        for (i in 0..pairs.size) {
            if (i > 0) {
                out = out + "; "
            }
            out = out + pairs[i]
        }
        return out
    }

    private static func findSsPanelLink(html: String, origin: String): Option<String> {
        let normalized = html.replace("&amp;", "&").replace("&#38;", "&").replace("&#x26;", "&")
        let marker = "/link/"
        var searchFrom: Int64 = 0
        while (searchFrom < normalized.size) {
            let slice = sliceAscii(normalized, searchFrom, normalized.size)
            if (let Some(idx) <- slice.indexOf(marker)) {
                let start = searchFrom + idx + marker.size
                let bytes = normalized.toArray()
                var end = start
                while (end < bytes.size) {
                    let b = bytes[end]
                    if (b == 34u8 || b == 39u8 || b == 60u8 || b == 62u8 || b == 41u8 || isAsciiSpace(b)) {
                        break
                    }
                    end++
                }
                if (end > start) {
                    let tail = sliceAscii(normalized, start, end)
                    return Some("${origin}/link/${tail}")
                }
                searchFrom = start
            } else {
                break
            }
        }
        return None
    }

    /**
     * Authenticates against V2Board/Xboard first, then falls back to SSPanel on 404/405.
     */
    public func loginAndFetchSubscriptionUrl(originRaw: String, emailRaw: String, password: String): ReadmeLoginResult {
        let originOpt = normalizeOrigin(originRaw)
        if (let None <- originOpt) {
            return ReadmeLoginResult(
                false,
                error: Some(ControlError("README_INVALID_SITE", "Panel origin must be a valid HTTPS origin", detail: originRaw))
            )
        }
        let (origin, host) = originOpt.getOrThrow()
        let email = stripUtf8BomAndTrim(emailRaw)
        if (email.isEmpty() || !email.contains("@") || password.isEmpty()) {
            return ReadmeLoginResult(
                false,
                error: Some(ControlError("README_INVALID_CREDENTIALS", "Email or password is invalid"))
            )
        }

        // 1) Try V2Board / Xboard
        let v2Result = this.tryV2Board(origin, host, email, password)
        if (let Some(res) <- v2Result) {
            return res
        }

        // 2) Fallback to SSPanel
        return this.trySsPanel(origin, host, email, password)
    }

    private func tryV2Board(origin: String, host: String, email: String, password: String): Option<ReadmeLoginResult> {
        let headers = HashMap<String, String>()
        headers.add("Content-Type", "application/json")
        headers.add("User-Agent", SubscriptionEngine.DEFAULT_USER_AGENT)
        let body = "{\"email\":\"${jsonEscape(email)}\",\"password\":\"${jsonEscape(password)}\"}"
        let loginRes = this.transport.send(HttpRequest("${origin}/api/v1/passport/auth/login", method: "POST", headers: headers, body: body))
        if (!loginRes.ok) {
            let err = loginRes.error ?? ControlError("README_NETWORK_ERROR", "V2Board login request failed", detail: origin)
            return Some(ReadmeLoginResult(false, error: Some(err)))
        }
        let resp = loginRes.response.getOrThrow()
        if (resp.statusCode == 404 || resp.statusCode == 405) {
            // Route absent -> allow fallback to SSPanel
            return None
        }
        let respBody = resp.bodyAsUtf8()
        if (resp.statusCode < 200 || resp.statusCode >= 300) {
            let msg = extractJsonString(respBody, "message") ?? "HTTP ${resp.statusCode}"
            return Some(ReadmeLoginResult(
                false,
                error: Some(ControlError("README_LOGIN_REJECTED", "V2Board panel rejected login", detail: "status=${resp.statusCode}, msg=${msg}"))
            ))
        }

        var authHeader = extractJsonString(respBody, "auth_data") ?? ""
        let token = extractJsonString(respBody, "token") ?? ""
        if (authHeader.isEmpty()) {
            authHeader = token
        }
        if (authHeader.isEmpty()) {
            return Some(ReadmeLoginResult(
                false,
                error: Some(ControlError("README_MISSING_TOKEN", "V2Board login succeeded but returned no auth_data or token"))
            ))
        }

        let subHeaders = HashMap<String, String>()
        subHeaders.add("Authorization", authHeader)
        subHeaders.add("User-Agent", SubscriptionEngine.DEFAULT_USER_AGENT)
        let subRes = this.transport.send(HttpRequest("${origin}/api/v1/user/getSubscribe", method: "GET", headers: subHeaders))
        if (!subRes.ok) {
            let err = subRes.error ?? ControlError("README_NETWORK_ERROR", "V2Board getSubscribe failed", detail: origin)
            return Some(ReadmeLoginResult(false, error: Some(err)))
        }
        let subResp = subRes.response.getOrThrow()
        let subBody = subResp.bodyAsUtf8()
        if (subResp.statusCode < 200 || subResp.statusCode >= 300) {
            let msg = extractJsonString(subBody, "message") ?? "HTTP ${subResp.statusCode}"
            return Some(ReadmeLoginResult(
                false,
                error: Some(ControlError("README_GET_SUBSCRIBE_FAILED", "V2Board getSubscribe failed", detail: "status=${subResp.statusCode}, msg=${msg}"))
            ))
        }

        if (let Some(subUrl) <- extractJsonString(subBody, "subscribe_url")) {
            let trimmed = stripUtf8BomAndTrim(subUrl)
            if (startsWithIgnoreCase(trimmed, "https://") || startsWithIgnoreCase(trimmed, "http://")) {
                return Some(ReadmeLoginResult(true, subscriptionUrl: trimmed, host: host, panelType: "V2Board"))
            }
        }
        if (!token.isEmpty()) {
            let constructed = "${origin}/api/v1/client/subscribe?token=${urlEncode(token)}"
            return Some(ReadmeLoginResult(true, subscriptionUrl: constructed, host: host, panelType: "V2Board"))
        }
        return Some(ReadmeLoginResult(
            false,
            error: Some(ControlError("README_UNSUPPORTED_PANEL", "V2Board response missing subscribe_url and token"))
        ))
    }

    private func trySsPanel(origin: String, host: String, email: String, password: String): ReadmeLoginResult {
        let headers = HashMap<String, String>()
        headers.add("Content-Type", "application/x-www-form-urlencoded")
        headers.add("User-Agent", SubscriptionEngine.DEFAULT_USER_AGENT)
        let form = "email=${urlEncode(email)}&passwd=${urlEncode(password)}&remember_me=on"
        let loginRes = this.transport.send(HttpRequest("${origin}/auth/login", method: "POST", headers: headers, body: form))
        if (!loginRes.ok) {
            let err = loginRes.error ?? ControlError("README_NETWORK_ERROR", "SSPanel login request failed", detail: origin)
            return ReadmeLoginResult(false, error: Some(err))
        }
        let resp = loginRes.response.getOrThrow()
        let respBody = resp.bodyAsUtf8()
        if (resp.statusCode == 404 || resp.statusCode == 405) {
            return ReadmeLoginResult(
                false,
                error: Some(ControlError("README_UNSUPPORTED_PANEL", "Panel supports neither V2Board nor SSPanel login routes", detail: origin))
            )
        }
        if (resp.statusCode < 200 || resp.statusCode >= 300) {
            return ReadmeLoginResult(
                false,
                error: Some(ControlError("README_LOGIN_REJECTED", "SSPanel login rejected", detail: "status=${resp.statusCode}"))
            )
        }
        let retOpt = extractJsonInt(respBody, "ret")
        if (let None <- retOpt) {
            return ReadmeLoginResult(
                false,
                error: Some(ControlError("README_UNSUPPORTED_PANEL", "SSPanel login response missing numeric ret field"))
            )
        }
        if (retOpt.getOrThrow() != 1) {
            let msg = extractJsonString(respBody, "msg") ?? "ret=${retOpt.getOrThrow()}"
            return ReadmeLoginResult(
                false,
                error: Some(ControlError("README_LOGIN_REJECTED", "SSPanel rejected credentials", detail: msg))
            )
        }

        let cookie = buildCookieHeader(resp.setCookies)
        if (cookie.isEmpty()) {
            return ReadmeLoginResult(
                false,
                error: Some(ControlError("README_MISSING_COOKIE", "SSPanel login succeeded without Set-Cookie header"))
            )
        }

        let userHeaders = HashMap<String, String>()
        userHeaders.add("Cookie", cookie)
        userHeaders.add("User-Agent", SubscriptionEngine.DEFAULT_USER_AGENT)
        let pageRes = this.transport.send(HttpRequest("${origin}/user", method: "GET", headers: userHeaders))
        if (!pageRes.ok) {
            let err = pageRes.error ?? ControlError("README_NETWORK_ERROR", "SSPanel /user request failed", detail: origin)
            return ReadmeLoginResult(false, error: Some(err))
        }
        let pageResp = pageRes.response.getOrThrow()
        if (pageResp.statusCode < 200 || pageResp.statusCode >= 300) {
            return ReadmeLoginResult(
                false,
                error: Some(ControlError("README_USER_PAGE_FAILED", "SSPanel /user returned error status", detail: "status=${pageResp.statusCode}"))
            )
        }
        if (let Some(link) <- findSsPanelLink(pageResp.bodyAsUtf8(), origin)) {
            return ReadmeLoginResult(true, subscriptionUrl: link, host: host, panelType: "SSPanel")
        }
        return ReadmeLoginResult(
            false,
            error: Some(ControlError("README_MISSING_LINK", "No /link/ subscription URL found on SSPanel /user page"))
        )
    }

    /**
     * Full end-to-end README subscription import:
     *   login -> obtain subscription URL -> fetch via SubscriptionEngine (16 MiB, <=5 redirects) -> atomic write to ProfileVault.
     * On any failure, existing profile in vault is untouched.
     */
    public func loginAndImportToVault(
        vault: ProfileVault,
        profileId: String,
        profileName: String,
        originRaw: String,
        emailRaw: String,
        password: String,
        updatedAtMs!: Int64 = 0
    ): ReadmeImportResult {
        let login = this.loginAndFetchSubscriptionUrl(originRaw, emailRaw, password)
        if (!login.ok) {
            return ReadmeImportResult(false, error: login.error)
        }

        let fetched = this.subscriptionEngine.refreshProfile(
            vault,
            profileId,
            profileName,
            login.subscriptionUrl,
            updatedAtMs: updatedAtMs,
            sourceKind: "readme-subscription",
            panelType: login.panelType
        )
        if (!fetched.ok) {
            return ReadmeImportResult(
                false,
                profileId: profileId,
                panelType: login.panelType,
                subscriptionUrl: login.subscriptionUrl,
                redirectCount: fetched.redirectCount,
                error: fetched.error
            )
        }
        return ReadmeImportResult(
            true,
            profileId: profileId,
            panelType: login.panelType,
            subscriptionUrl: login.subscriptionUrl,
            redirectCount: fetched.redirectCount,
            byteSize: fetched.byteSize,
            traffic: fetched.traffic
        )
    }

    /**
     * One-click refresh using the sourceUrl saved in ProfileVault metadata.
     * Zero overwrite on failure.
     */
    public func refreshExisting(
        vault: ProfileVault,
        profileId: String,
        updatedAtMs!: Int64 = 0
    ): ReadmeImportResult {
        let metaOpt = vault.getMetadata(profileId)
        if (let None <- metaOpt) {
            return ReadmeImportResult(
                false,
                profileId: profileId,
                error: Some(ControlError("README_PROFILE_NOT_FOUND", "Cannot refresh unknown profile", detail: profileId))
            )
        }
        let meta = metaOpt.getOrThrow()
        if (meta.sourceUrl.isEmpty()) {
            return ReadmeImportResult(
                false,
                profileId: profileId,
                error: Some(ControlError("README_NO_SOURCE_URL", "Profile has no saved subscription URL", detail: profileId))
            )
        }
        let fetched = this.subscriptionEngine.refreshProfile(
            vault,
            profileId,
            meta.name,
            meta.sourceUrl,
            updatedAtMs: updatedAtMs,
            sourceKind: meta.sourceKind,
            panelType: meta.panelType,
            expectedSourceUrl: Some(meta.sourceUrl),
            expectedRevision: Some(meta.revision)
        )
        if (!fetched.ok) {
            return ReadmeImportResult(
                false,
                profileId: profileId,
                panelType: meta.panelType,
                subscriptionUrl: meta.sourceUrl,
                redirectCount: fetched.redirectCount,
                error: fetched.error
            )
        }
        return ReadmeImportResult(
            true,
            profileId: profileId,
            panelType: meta.panelType,
            subscriptionUrl: meta.sourceUrl,
            redirectCount: fetched.redirectCount,
            byteSize: fetched.byteSize,
            traffic: fetched.traffic
        )
    }
}
