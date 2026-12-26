package ohos_app_cangjie_entry

import std.collection.{ArrayList, HashMap}
import std.sync.Mutex
import std.time.DateTime
import clashic_control.{
    ControlError,
    ImportPayloadKind,
    ImportPayloadParser,
    ProfileMetadata,
    ProxySelectionState,
    SubscriptionEngine,
    TrafficInfo,
    VpnAdapterResult,
    VpnRuntimeAdapter,
    VpnSessionMachine,
    VpnTransitionResult,
    sliceAscii,
    startsWithIgnoreCase,
    stripUtf8BomAndTrim,
    toLowerAscii,
    urlEncode
}

/**
 * Pure Cangjie @C control facade — ZERO ohos.* Kit dynamic library dependencies.
 * All HTTP I/O is driven asynchronously by the host via Sans-I/O startHttpFlow /
 * submitHttpResponse, while 100% of redirect, cookie, V2Board/SSPanel fallback,
 * 16 MiB, subscription-userinfo, acceptRefresh, and vault logic stays in Cangjie.
 */
private class FacadeVpnAdapter <: VpnRuntimeAdapter {
    private let fileVault: OhosFileVault
    private var running: Bool = false
    private var activeId: Option<String> = None

    public init(fileVault: OhosFileVault) {
        this.fileVault = fileVault
    }

    public func supportsHotReload(): Bool {
        return false
    }

    public func activateProfile(profileId: String): VpnAdapterResult {
        if (let Some(bytes) <- this.fileVault.vault.readProfile(profileId)) {
            if (let Some(err) <- this.fileVault.writeActiveCoreConfig(bytes)) {
                return VpnAdapterResult(false, error: Some(err))
            }
            let setRes = this.fileVault.vault.setActive(profileId)
            if (!setRes.ok) {
                return VpnAdapterResult(false, error: setRes.error)
            }
            this.activeId = Some(profileId)
            return VpnAdapterResult.success()
        }
        return VpnAdapterResult.fail("PROFILE_NOT_FOUND", "Profile file missing in vault", detail: profileId)
    }

    public func start(profileId: String, timeoutMs: Int64): VpnAdapterResult {
        let _ = timeoutMs
        this.running = true
        this.activeId = Some(profileId)
        return VpnAdapterResult.success()
    }

    public func stop(timeoutMs: Int64): VpnAdapterResult {
        let _ = timeoutMs
        this.running = false
        return VpnAdapterResult.success()
    }

    public func reload(profileId: String, timeoutMs: Int64): VpnAdapterResult {
        let _ = profileId
        let _ = timeoutMs
        return VpnAdapterResult.fail("HOT_RELOAD_UNSUPPORTED", "Using atomic stop-activate-start")
    }

    public func discardTun(runId: Int64, tunFd: Int32): Unit {
        let _ = runId
        let _ = tunFd
    }

    public func isActuallyRunning(): Bool {
        return this.running
    }

    public func currentActiveProfileId(): Option<String> {
        return this.activeId
    }
}

class HttpFlowSession {
    public let sessionId: Int64
    public var kind: String
    public var phase: String
    public var profileId: String
    public var profileName: String
    public var sourceKind: String
    public var panelType: String
    public var origin: String
    public var email: String
    public var password: String
    public var currentUrl: String
    public var initialUrl: String
    public var token: String = ""
    public var cookie: String = ""
    public var redirectCount: Int64 = 0
    public var visited: ArrayList<String> = ArrayList<String>()
    public var expectedSourceUrl: Option<String> = None
    public var expectedRevision: Option<Int64> = None

    public init(
        sessionId: Int64,
        kind: String,
        phase: String,
        profileId: String,
        profileName: String,
        sourceKind: String,
        panelType: String,
        origin: String,
        email: String,
        password: String,
        currentUrl: String,
        initialUrl: String
    ) {
        this.sessionId = sessionId
        this.kind = kind
        this.phase = phase
        this.profileId = profileId
        this.profileName = profileName
        this.sourceKind = sourceKind
        this.panelType = panelType
        this.origin = origin
        this.email = email
        this.password = password
        this.currentUrl = currentUrl
        this.initialUrl = initialUrl
    }
}

class ControlRuntime {
    public let fileVault: OhosFileVault
    public let vpnMachine: VpnSessionMachine
    public let selectionState: ProxySelectionState
    public var lastErrorText: String = ""
    public var nextFlowId: Int64 = 0
    public var flows: HashMap<Int64, HttpFlowSession> = HashMap<Int64, HttpFlowSession>()

    public init(filesDir: String) {
        this.fileVault = OhosFileVault(filesDir)
        let adapter = FacadeVpnAdapter(this.fileVault)
        this.vpnMachine = VpnSessionMachine(adapter)
        this.selectionState = ProxySelectionState()
    }
}

private func jsonEscape(s: String): String {
    return s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\r", "\\r").replace("\n", "\\n")
}

private func optStrJson(v: Option<String>): String {
    if (let Some(s) <- v) {
        return "\"${jsonEscape(s)}\""
    }
    return "null"
}

private func errorJson(err: Option<ControlError>): String {
    if (let Some(e) <- err) {
        return "{\"code\":\"${jsonEscape(e.code)}\",\"message\":\"${jsonEscape(e.message)}\",\"detail\":\"${jsonEscape(e.detail)}\"}"
    }
    return "null"
}

private func trafficJson(t: Option<TrafficInfo>): String {
    if (let Some(info) <- t) {
        return "{\"upload\":${info.uploadBytes},\"download\":${info.downloadBytes},\"total\":${info.totalBytes},\"expire\":${info.expireTimestamp}}"
    }
    return "null"
}

private func profileMetaJson(m: ProfileMetadata): String {
    return "{\"id\":\"${jsonEscape(m.id)}\",\"name\":\"${jsonEscape(m.name)}\",\"sourceUrl\":\"${jsonEscape(m.sourceUrl)}\",\"sourceKind\":\"${jsonEscape(m.sourceKind)}\",\"panelType\":\"${jsonEscape(m.panelType)}\",\"updatedAtMs\":${m.updatedAtMs},\"revision\":${m.revision},\"byteSize\":${m.byteSize},\"traffic\":${trafficJson(m.traffic)}}"
}

private func profilesListJson(rt: ControlRuntime): String {
    let list = rt.fileVault.vault.listProfiles()
    var sb = "["
    for (i in 0..list.size) {
        if (i > 0) {
            sb = sb + ","
        }
        sb = sb + profileMetaJson(list[i])
    }
    return sb + "]"
}

private func snapshotJson(rt: ControlRuntime): String {
    let sm = rt.vpnMachine
    let derived = sm.deriveState().toString()
    let activeId = optStrJson(sm.activeProfileId)
    let selectedId = optStrJson(sm.selectedProfileId)
    let errObj = errorJson(sm.lastError)
    return "{\"state\":\"${sm.state.toString()}\",\"derivedState\":\"${derived}\",\"runId\":${sm.currentRunId},\"activeProfileId\":${activeId},\"selectedProfileId\":${selectedId},\"canEditOrImport\":${sm.canEditOrImportProfile()},\"canSwitchProfile\":${sm.canSwitchProfile()},\"delayGeneration\":${rt.selectionState.delayGeneration},\"lastError\":${errObj},\"lastErrorText\":\"${jsonEscape(rt.lastErrorText)}\",\"profiles\":${profilesListJson(rt)}}"
}

private func transitionJson(res: VpnTransitionResult): String {
    return "{\"ok\":${res.ok},\"runId\":${res.runId},\"state\":\"${res.state.toString()}\",\"activeProfileId\":${optStrJson(res.activeProfileId)},\"selectedProfileId\":${optStrJson(res.selectedProfileId)},\"usedHotReload\":${res.usedHotReload},\"rolledBack\":${res.rolledBack},\"discardedStaleTun\":${res.discardedStaleTun},\"error\":${errorJson(res.error)}}"
}

private func nowMs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds()
}

private func ensureProfileId(prefix: String): String {
    return "${prefix}-${nowMs()}"
}

private func needHttpJson(sessionId: Int64, method: String, url: String, headersJson: String, body: String): String {
    return "{\"status\":\"need_http\",\"sessionId\":${sessionId},\"request\":{\"method\":\"${jsonEscape(method)}\",\"url\":\"${jsonEscape(url)}\",\"headers\":${headersJson},\"body\":\"${jsonEscape(body)}\",\"timeoutMs\":15000,\"maxBytes\":16777216}}"
}

private func extractHeaderFromJson(headersJson: String, targetName: String): Option<String> {
    let lowerTarget = toLowerAscii(targetName)
    let lowerJson = toLowerAscii(headersJson)
    let needle = "\"${lowerTarget}\""
    if (let Some(idx) <- lowerJson.indexOf(needle)) {
        let afterKey = sliceAscii(headersJson, idx + needle.size, headersJson.size)
        if (let Some(colonIdx) <- afterKey.indexOf(":")) {
            let afterColon = stripUtf8BomAndTrim(sliceAscii(afterKey, colonIdx + 1, afterKey.size))
            if (afterColon.startsWith("\"")) {
                let bytes = afterColon.toArray()
                let buf = ArrayList<UInt8>()
                var i: Int64 = 1
                while (i < bytes.size) {
                    if (bytes[i] == 92u8 && i + 1 < bytes.size) {
                        let next = bytes[i + 1]
                        if (next == 110u8) { buf.add(10u8) }
                        else if (next == 114u8) { buf.add(13u8) }
                        else if (next == 116u8) { buf.add(9u8) }
                        else { buf.add(next) }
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

private func extractJsonStringSimple(json: String, field: String): Option<String> {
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
                        if (next == 47u8) { buf.add(47u8) }
                        else { buf.add(next) }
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

private func extractJsonIntSimple(json: String, field: String): Option<Int64> {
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

private func findSsPanelLink(html: String, origin: String): Option<String> {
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
                if (b == 34u8 || b == 39u8 || b == 60u8 || b == 62u8 || b == 41u8 || b == 32u8 || b == 9u8 || b == 10u8 || b == 13u8) {
                    break
                }
                end++
            }
            if (end > start) {
                return Some("${origin}/link/${sliceAscii(normalized, start, end)}")
            }
            searchFrom = start
        } else {
            break
        }
    }
    return None
}

private func buildCookieHeaderFromRaw(rawSetCookie: String): String {
    let parts = ArrayList<String>()
    for (line in rawSetCookie.split("\n")) {
        let trimmed = stripUtf8BomAndTrim(line)
        if (trimmed.isEmpty()) {
            continue
        }
        let kv = if (let Some(semi) <- trimmed.indexOf(";")) {
            stripUtf8BomAndTrim(sliceAscii(trimmed, 0, semi))
        } else {
            trimmed
        }
        if (kv.contains("=")) {
            parts.add(kv)
        }
    }
    var out = ""
    for (i in 0..parts.size) {
        if (i > 0) { out = out + "; " }
        out = out + parts[i]
    }
    return out
}

private func failFlow(rt: ControlRuntime, sessionId: Int64, err: ControlError, panelType!: String = "", redirects!: Int64 = 0): String {
    let _ = rt.flows.remove(sessionId)
    rt.lastErrorText = err.toDisplayString()
    return "{\"status\":\"error\",\"ok\":false,\"panelType\":\"${jsonEscape(panelType)}\",\"redirectCount\":${redirects},\"error\":${errorJson(Some(err))}}"
}

private func normalizeOriginSimple(rawOrigin: String): Option<String> {
    let trimmed = stripUtf8BomAndTrim(rawOrigin)
    if (!startsWithIgnoreCase(trimmed, "https://")) {
        return None
    }
    let noSlash = if (trimmed.endsWith("/")) { sliceAscii(trimmed, 0, trimmed.size - 1) } else { trimmed }
    let host = sliceAscii(noSlash, 8, noSlash.size)
    if (host.isEmpty() || host.contains("/") || host.contains("?") || host.contains("#")) {
        return None
    }
    return Some(noSlash)
}

private func startHttpFlowInternal(rt: ControlRuntime, kind: String, a1: String, a2: String, a3: String): String {
    if (kind == "payload") {
        let name = if (a2.isEmpty()) { "Imported Profile" } else { a2 }
        let parsed = ImportPayloadParser.parse(a1)
        if (!parsed.ok) {
            if (let Some(e) <- parsed.error) {
                rt.lastErrorText = e.toDisplayString()
            }
            return "{\"status\":\"error\",\"ok\":false,\"error\":${errorJson(parsed.error)}}"
        }
        let pKind = parsed.kind.getOrThrow()
        let profileId = ensureProfileId("imp")
        if (pKind == ImportPayloadKind.RemoteSubscription) {
            rt.nextFlowId++
            let sid = rt.nextFlowId
            let flow = HttpFlowSession(
                sid, "payload", "fetch_sub", profileId, name,
                parsed.sourceLabel, "direct", "", "", "",
                parsed.subscriptionUrl, parsed.subscriptionUrl
            )
            rt.flows.add(sid, flow)
            return needHttpJson(sid, "GET", parsed.subscriptionUrl, "{\"User-Agent\":\"clash.meta/v1.18.0\"}", "")
        }
        let bytes = parsed.yamlContent.toArray()
        let saveRes = rt.fileVault.vault.saveProfile(profileId, name, bytes, sourceKind: parsed.sourceLabel, updatedAtMs: nowMs())
        if (!saveRes.ok) {
            return "{\"status\":\"error\",\"ok\":false,\"error\":${errorJson(saveRes.error)}}"
        }
        let _ = rt.fileVault.vault.setActive(profileId)
        let _ = rt.fileVault.writeActiveCoreConfig(bytes)
        return "{\"status\":\"done\",\"ok\":true,\"kind\":\"${pKind.toString()}\",\"profileId\":\"${jsonEscape(profileId)}\",\"byteSize\":${bytes.size},\"nodeCount\":${parsed.nodeCount},\"decodedFromBase64\":${parsed.decodedFromBase64}}"
    } else if (kind == "readme") {
        let originOpt = normalizeOriginSimple(a1)
        if (let None <- originOpt) {
            let err = ControlError("README_INVALID_SITE", "Panel origin must be a valid HTTPS origin", detail: a1)
            rt.lastErrorText = err.toDisplayString()
            return "{\"status\":\"error\",\"ok\":false,\"error\":${errorJson(Some(err))}}"
        }
        let origin = originOpt.getOrThrow()
        let email = stripUtf8BomAndTrim(a2)
        if (email.isEmpty() || !email.contains("@") || a3.isEmpty()) {
            let err = ControlError("README_INVALID_CREDENTIALS", "Email or password is invalid")
            rt.lastErrorText = err.toDisplayString()
            return "{\"status\":\"error\",\"ok\":false,\"error\":${errorJson(Some(err))}}"
        }
        let profileId = ensureProfileId("readme")
        rt.nextFlowId++
        let sid = rt.nextFlowId
        let flow = HttpFlowSession(
            sid, "readme", "v2_login", profileId, origin,
            "readme-subscription", "", origin, email, a3, "", ""
        )
        rt.flows.add(sid, flow)
        let body = "{\"email\":\"${jsonEscape(email)}\",\"password\":\"${jsonEscape(a3)}\"}"
        return needHttpJson(sid, "POST", "${origin}/api/v1/passport/auth/login", "{\"Content-Type\":\"application/json\",\"User-Agent\":\"clash.meta/v1.18.0\"}", body)
    } else if (kind == "refresh") {
        let metaOpt = rt.fileVault.vault.getMetadata(a1)
        if (let None <- metaOpt) {
            let err = ControlError("README_PROFILE_NOT_FOUND", "Cannot refresh unknown profile", detail: a1)
            rt.lastErrorText = err.toDisplayString()
            return "{\"status\":\"error\",\"ok\":false,\"error\":${errorJson(Some(err))}}"
        }
        let meta = metaOpt.getOrThrow()
        if (meta.sourceUrl.isEmpty()) {
            let err = ControlError("README_NO_SOURCE_URL", "Profile has no saved subscription URL", detail: a1)
            rt.lastErrorText = err.toDisplayString()
            return "{\"status\":\"error\",\"ok\":false,\"error\":${errorJson(Some(err))}}"
        }
        rt.nextFlowId++
        let sid = rt.nextFlowId
        let flow = HttpFlowSession(
            sid, "refresh", "fetch_sub", a1, meta.name,
            meta.sourceKind, meta.panelType, "", "", "",
            meta.sourceUrl, meta.sourceUrl
        )
        flow.expectedSourceUrl = Some(meta.sourceUrl)
        flow.expectedRevision = Some(meta.revision)
        rt.flows.add(sid, flow)
        return needHttpJson(sid, "GET", meta.sourceUrl, "{\"User-Agent\":\"clash.meta/v1.18.0\"}", "")
    }
    return "{\"status\":\"error\",\"ok\":false,\"error\":{\"code\":\"INVALID_FLOW_KIND\",\"message\":\"Unknown HTTP flow kind\",\"detail\":\"${jsonEscape(kind)}\"}}"
}

private func submitHttpResponseInternal(rt: ControlRuntime, sessionId: Int64, statusCode: Int64, headersJson: String, bodyOrErr: String): String {
    let flowOpt = rt.flows.get(sessionId)
    if (let None <- flowOpt) {
        return "{\"status\":\"error\",\"ok\":false,\"error\":{\"code\":\"FLOW_NOT_FOUND\",\"message\":\"HTTP flow session not found\",\"detail\":\"id=${sessionId}\"}}"
    }
    let flow = flowOpt.getOrThrow()

    if (statusCode < 0) {
        let msg = if (bodyOrErr.isEmpty()) { "HTTP transport failed" } else { bodyOrErr }
        return failFlow(rt, sessionId, ControlError("SUB_NETWORK_ERROR", msg, detail: flow.currentUrl), panelType: flow.panelType, redirects: flow.redirectCount)
    }

    if (flow.phase == "fetch_sub") {
        if (SubscriptionEngine.isRedirectStatus(statusCode)) {
            let locOpt = extractHeaderFromJson(headersJson, "location")
            if (let None <- locOpt) {
                return failFlow(rt, sessionId, ControlError("SUB_REDIRECT_NO_LOCATION", "Redirect missing Location header", detail: "status=${statusCode}"), panelType: flow.panelType, redirects: flow.redirectCount)
            }
            let nextUrl = SubscriptionEngine.resolveRedirectUrl(flow.currentUrl, locOpt.getOrThrow())
            if (flow.redirectCount >= SubscriptionEngine.DEFAULT_MAX_REDIRECTS) {
                return failFlow(rt, sessionId, ControlError("SUB_TOO_MANY_REDIRECTS", "Exceeded maximum redirect hops (5)", detail: nextUrl), panelType: flow.panelType, redirects: flow.redirectCount)
            }
            flow.visited.add(flow.currentUrl)
            for (seen in flow.visited) {
                if (seen == nextUrl) {
                    return failFlow(rt, sessionId, ControlError("SUB_REDIRECT_LOOP", "Detected redirect loop", detail: nextUrl), panelType: flow.panelType, redirects: flow.redirectCount)
                }
            }
            flow.redirectCount++
            flow.currentUrl = nextUrl
            return needHttpJson(sessionId, "GET", nextUrl, "{\"User-Agent\":\"clash.meta/v1.18.0\"}", "")
        }
        if (statusCode < 200 || statusCode >= 300) {
            return failFlow(rt, sessionId, ControlError("SUB_HTTP_STATUS", "Subscription returned HTTP ${statusCode}", detail: flow.currentUrl), panelType: flow.panelType, redirects: flow.redirectCount)
        }
        let bodyBytes = bodyOrErr.toArray()
        if (bodyBytes.size == 0) {
            return failFlow(rt, sessionId, ControlError("CONFIG_EMPTY", "Subscription body is empty", detail: flow.currentUrl), panelType: flow.panelType, redirects: flow.redirectCount)
        }
        if (bodyBytes.size > SubscriptionEngine.DEFAULT_MAX_BYTES) {
            return failFlow(rt, sessionId, ControlError("SUB_SIZE_EXCEEDED", "Subscription body exceeds 16 MiB limit", detail: "size=${bodyBytes.size}"), panelType: flow.panelType, redirects: flow.redirectCount)
        }
        if (!ImportPayloadParser.looksLikeClashYaml(bodyOrErr)) {
            return failFlow(rt, sessionId, ControlError("CONFIG_INVALID_YAML", "Response does not look like a Clash YAML profile", detail: flow.currentUrl), panelType: flow.panelType, redirects: flow.redirectCount)
        }
        if (flow.expectedSourceUrl.isSome() || flow.expectedRevision.isSome()) {
            if (let Some(staleErr) <- rt.fileVault.vault.acceptRefresh(flow.profileId, flow.expectedSourceUrl, flow.expectedRevision)) {
                return failFlow(rt, sessionId, staleErr, panelType: flow.panelType, redirects: flow.redirectCount)
            }
        }
        var traffic: Option<TrafficInfo> = None
        if (let Some(ui) <- extractHeaderFromJson(headersJson, "subscription-userinfo")) {
            traffic = SubscriptionEngine.parseSubscriptionUserinfo(ui)
        }
        let saveRes = rt.fileVault.vault.saveProfile(
            flow.profileId,
            flow.profileName,
            bodyBytes,
            sourceUrl: flow.initialUrl,
            sourceKind: flow.sourceKind,
            panelType: flow.panelType,
            updatedAtMs: nowMs(),
            traffic: traffic
        )
        if (!saveRes.ok) {
            let err = saveRes.error ?? ControlError("VAULT_SAVE_FAILED", "Failed to save profile")
            return failFlow(rt, sessionId, err, panelType: flow.panelType, redirects: flow.redirectCount)
        }
        let _ = rt.fileVault.vault.setActive(flow.profileId)
        let _ = rt.fileVault.writeActiveCoreConfig(bodyBytes)
        let _ = rt.flows.remove(sessionId)
        return "{\"status\":\"done\",\"ok\":true,\"kind\":\"RemoteSubscription\",\"profileId\":\"${jsonEscape(flow.profileId)}\",\"panelType\":\"${jsonEscape(flow.panelType)}\",\"redirectCount\":${flow.redirectCount},\"byteSize\":${bodyBytes.size},\"traffic\":${trafficJson(traffic)}}"
    } else if (flow.phase == "v2_login") {
        if (statusCode == 404 || statusCode == 405) {
            flow.phase = "ss_login"
            let form = "email=${urlEncode(flow.email)}&passwd=${urlEncode(flow.password)}&remember_me=on"
            return needHttpJson(sessionId, "POST", "${flow.origin}/auth/login", "{\"Content-Type\":\"application/x-www-form-urlencoded\",\"User-Agent\":\"clash.meta/v1.18.0\"}", form)
        }
        if (statusCode < 200 || statusCode >= 300) {
            let msg = extractJsonStringSimple(bodyOrErr, "message") ?? "HTTP ${statusCode}"
            return failFlow(rt, sessionId, ControlError("README_LOGIN_REJECTED", "V2Board rejected login", detail: msg))
        }
        let authData = extractJsonStringSimple(bodyOrErr, "auth_data") ?? ""
        let token = extractJsonStringSimple(bodyOrErr, "token") ?? ""
        let authHeader = if (!authData.isEmpty()) { authData } else { token }
        if (authHeader.isEmpty()) {
            return failFlow(rt, sessionId, ControlError("README_MISSING_TOKEN", "V2Board login returned no token"))
        }
        flow.token = token
        flow.panelType = "V2Board"
        flow.phase = "v2_get_sub"
        return needHttpJson(sessionId, "GET", "${flow.origin}/api/v1/user/getSubscribe", "{\"Authorization\":\"${jsonEscape(authHeader)}\",\"User-Agent\":\"clash.meta/v1.18.0\"}", "")
    } else if (flow.phase == "v2_get_sub") {
        if (statusCode < 200 || statusCode >= 300) {
            let msg = extractJsonStringSimple(bodyOrErr, "message") ?? "HTTP ${statusCode}"
            return failFlow(rt, sessionId, ControlError("README_GET_SUBSCRIBE_FAILED", "V2Board getSubscribe failed", detail: msg), panelType: "V2Board")
        }
        var subUrl = ""
        if (let Some(u) <- extractJsonStringSimple(bodyOrErr, "subscribe_url")) {
            let t = stripUtf8BomAndTrim(u)
            if (startsWithIgnoreCase(t, "http://") || startsWithIgnoreCase(t, "https://")) {
                subUrl = t
            }
        }
        if (subUrl.isEmpty() && !flow.token.isEmpty()) {
            subUrl = "${flow.origin}/api/v1/client/subscribe?token=${urlEncode(flow.token)}"
        }
        if (subUrl.isEmpty()) {
            return failFlow(rt, sessionId, ControlError("README_UNSUPPORTED_PANEL", "V2Board response missing subscribe_url"), panelType: "V2Board")
        }
        flow.initialUrl = subUrl
        flow.currentUrl = subUrl
        flow.phase = "fetch_sub"
        return needHttpJson(sessionId, "GET", subUrl, "{\"User-Agent\":\"clash.meta/v1.18.0\"}", "")
    } else if (flow.phase == "ss_login") {
        if (statusCode < 200 || statusCode >= 300) {
            return failFlow(rt, sessionId, ControlError("README_LOGIN_REJECTED", "SSPanel login rejected", detail: "HTTP ${statusCode}"))
        }
        let retOpt = extractJsonIntSimple(bodyOrErr, "ret")
        if (let None <- retOpt) {
            return failFlow(rt, sessionId, ControlError("README_UNSUPPORTED_PANEL", "SSPanel response missing numeric ret"))
        }
        if (retOpt.getOrThrow() != 1) {
            let msg = extractJsonStringSimple(bodyOrErr, "msg") ?? "ret=${retOpt.getOrThrow()}"
            return failFlow(rt, sessionId, ControlError("README_LOGIN_REJECTED", "SSPanel rejected credentials", detail: msg))
        }
        let rawCookie = extractHeaderFromJson(headersJson, "set-cookie") ?? ""
        let cookie = buildCookieHeaderFromRaw(rawCookie)
        if (cookie.isEmpty()) {
            return failFlow(rt, sessionId, ControlError("README_MISSING_COOKIE", "SSPanel login returned no Set-Cookie"))
        }
        flow.cookie = cookie
        flow.panelType = "SSPanel"
        flow.phase = "ss_user"
        return needHttpJson(sessionId, "GET", "${flow.origin}/user", "{\"Cookie\":\"${jsonEscape(cookie)}\",\"User-Agent\":\"clash.meta/v1.18.0\"}", "")
    } else if (flow.phase == "ss_user") {
        if (statusCode < 200 || statusCode >= 300) {
            return failFlow(rt, sessionId, ControlError("README_USER_PAGE_FAILED", "SSPanel /user returned HTTP ${statusCode}"), panelType: "SSPanel")
        }
        if (let Some(link) <- findSsPanelLink(bodyOrErr, flow.origin)) {
            flow.initialUrl = link
            flow.currentUrl = link
            flow.phase = "fetch_sub"
            return needHttpJson(sessionId, "GET", link, "{\"User-Agent\":\"clash.meta/v1.18.0\"}", "")
        }
        return failFlow(rt, sessionId, ControlError("README_MISSING_LINK", "No /link/ subscription URL found on SSPanel /user page"), panelType: "SSPanel")
    }
    return failFlow(rt, sessionId, ControlError("FLOW_INVALID_PHASE", "Invalid HTTP flow phase", detail: flow.phase))
}

public class ClashicControlFacade {
    private static let mutex: Mutex = Mutex()
    private static var runtime: Option<ControlRuntime> = None

    static func initFromC(filesDir: String): String {
        mutex.lock()
        let rt = ControlRuntime(filesDir)
        runtime = Some(rt)
        mutex.unlock()
        return "{\"ok\":true,\"snapshot\":${snapshotJson(rt)}}"
    }

    static func runtimeFromC(): Option<ControlRuntime> {
        mutex.lock()
        let rt = runtime
        mutex.unlock()
        return rt
    }
}

private func cstrToString(cs: CString): String {
    if (cs.isNull()) {
        return ""
    }
    return cs.toString()
}

private func allocCStr(s: String): CString {
    return unsafe { LibC.mallocCString(s) }
}

private func parseInt64Safe(s: String, fallback: Int64): Int64 {
    let bytes = s.toArray()
    if (bytes.size == 0) {
        return fallback
    }
    var i: Int64 = 0
    var neg = false
    if (bytes[0] == 45u8) {
        neg = true
        i = 1
    }
    if (i >= bytes.size) {
        return fallback
    }
    var val: Int64 = 0
    while (i < bytes.size) {
        let b = bytes[i]
        if (b < 48u8 || b > 57u8) {
            return fallback
        }
        val = val * 10 + Int64(b - 48u8)
        i++
    }
    return if (neg) { -val } else { val }
}

private func dispatchControlString(method: String, a0: String, a1: String, a2: String, a3: String): String {
    if (method == "init") {
        if (a0.isEmpty()) {
            return "{\"ok\":false,\"error\":{\"code\":\"INVALID_FILES_DIR\",\"message\":\"filesDir must not be empty\",\"detail\":\"\"}}"
        }
        return ClashicControlFacade.initFromC(a0)
    }
    let rtOpt = ClashicControlFacade.runtimeFromC()
    if (let None <- rtOpt) {
        return "{\"ok\":false,\"error\":{\"code\":\"CONTROL_NOT_INITIALIZED\",\"message\":\"Call clashicControl.init(filesDir) first\",\"detail\":\"\"}}"
    }
    let rt = rtOpt.getOrThrow()

    if (method == "getSnapshot") {
        return snapshotJson(rt)
    } else if (method == "clearError") {
        rt.lastErrorText = ""
        return snapshotJson(rt)
    } else if (method == "beginStart") {
        let runId = rt.vpnMachine.beginStart(a0)
        return "{\"ok\":${rt.vpnMachine.isRunCurrent(runId)},\"runId\":${runId},\"state\":\"${rt.vpnMachine.state.toString()}\",\"error\":${errorJson(rt.vpnMachine.lastError)}}"
    } else if (method == "markTunReady") {
        let rid = parseInt64Safe(a0, 0)
        let fd = Int32(parseInt64Safe(a1, -1))
        return transitionJson(rt.vpnMachine.markTunReady(rid, fd))
    } else if (method == "markCoreStarting") {
        let rid = parseInt64Safe(a0, 0)
        return transitionJson(rt.vpnMachine.markCoreStarting(rid))
    } else if (method == "completeCoreStart") {
        let rid = parseInt64Safe(a0, 0)
        let fd = Int32(parseInt64Safe(a2, -1))
        return transitionJson(rt.vpnMachine.completeCoreStart(rid, a1, tunFd: fd))
    } else if (method == "failTransition") {
        let rid = parseInt64Safe(a0, 0)
        let err = ControlError(a1, a2, detail: a3)
        rt.lastErrorText = err.toDisplayString()
        return transitionJson(rt.vpnMachine.failTransition(rid, err))
    } else if (method == "stopVpn") {
        let _ = rt.selectionState.cancelDelayTests()
        return transitionJson(rt.vpnMachine.stop())
    } else if (method == "handleWatchdogTimeout") {
        return transitionJson(rt.vpnMachine.handleWatchdogTimeout(if (a0.isEmpty()) { "watchdog timeout" } else { a0 }))
    } else if (method == "reconcileVpnState") {
        let running = (a0 == "true" || a0 == "1")
        let optId: Option<String> = if (a1.isEmpty()) { None } else { Some(a1) }
        rt.vpnMachine.reconcile(running, optId)
        return snapshotJson(rt)
    } else if (method == "switchProfile") {
        let autoRb = !(a1 == "false" || a1 == "0")
        let keepSel = !(a2 == "false" || a2 == "0")
        let _ = rt.selectionState.cancelDelayTests()
        let res = rt.vpnMachine.switchProfile(a0, autoRollback: autoRb, keepSelectionOnFailure: keepSel)
        if (let Some(e) <- res.error) {
            rt.lastErrorText = e.toDisplayString()
        }
        return transitionJson(res)
    } else if (method == "listProfiles") {
        return profilesListJson(rt)
    } else if (method == "deleteProfile") {
        let delRes = rt.fileVault.vault.deleteProfile(a0)
        return "{\"ok\":${delRes.ok},\"error\":${errorJson(delRes.error)}}"
    } else if (method == "startHttpFlow") {
        return startHttpFlowInternal(rt, a0, a1, a2, a3)
    } else if (method == "submitHttpResponse") {
        let sid = parseInt64Safe(a0, 0)
        let code = parseInt64Safe(a1, -1)
        return submitHttpResponseInternal(rt, sid, code, a2, a3)
    } else if (method == "parseAndImportPayload") {
        return startHttpFlowInternal(rt, "payload", a0, a1, "")
    } else if (method == "readmeLoginAndImport") {
        return startHttpFlowInternal(rt, "readme", a0, a1, a2)
    } else if (method == "refreshProfile") {
        return startHttpFlowInternal(rt, "refresh", a0, "", "")
    } else if (method == "optimisticSelectProxy") {
        let prev = rt.selectionState.optimisticSelect(a0, a1)
        return "{\"ok\":true,\"group\":\"${jsonEscape(a0)}\",\"selected\":\"${jsonEscape(a1)}\",\"previous\":\"${jsonEscape(prev)}\"}"
    } else if (method == "confirmSelectProxy") {
        let optProxy: Option<String> = if (a1.isEmpty()) { None } else { Some(a1) }
        rt.selectionState.confirmSelection(a0, proxyName: optProxy)
        return "{\"ok\":true,\"group\":\"${jsonEscape(a0)}\"}"
    } else if (method == "rollbackSelectProxy") {
        let reverted = rt.selectionState.rollbackSelection(a0)
        return "{\"ok\":true,\"group\":\"${jsonEscape(a0)}\",\"selected\":${optStrJson(reverted)}}"
    } else if (method == "nextDelayGeneration") {
        let gen = rt.selectionState.nextDelayTestGeneration()
        return "{\"ok\":true,\"generation\":${gen}}"
    } else if (method == "cancelDelayTests") {
        let gen = rt.selectionState.cancelDelayTests()
        return "{\"ok\":true,\"generation\":${gen}}"
    } else if (method == "getProfileContent") {
        if (a0.isEmpty()) {
            return "{\"ok\":false,\"error\":{\"code\":\"VAULT_EMPTY_ID\",\"message\":\"Profile id must not be empty\",\"detail\":\"\"}}"
        }
        if (let Some(text) <- rt.fileVault.vault.readProfileString(a0)) {
            return "{\"ok\":true,\"profileId\":\"${jsonEscape(a0)}\",\"byteSize\":${text.size},\"content\":\"${jsonEscape(text)}\"}"
        }
        return "{\"ok\":false,\"profileId\":\"${jsonEscape(a0)}\",\"error\":{\"code\":\"VAULT_NOT_FOUND\",\"message\":\"Profile content not found\",\"detail\":\"${jsonEscape(a0)}\"}}"
    } else if (method == "getActiveProfilePath") {
        let activeId = optStrJson(rt.vpnMachine.activeProfileId)
        return "{\"ok\":true,\"activeProfileId\":${activeId},\"activeConfigPath\":\"${jsonEscape(rt.fileVault.activeConfigPath)}\",\"coreHomeDir\":\"${jsonEscape(rt.fileVault.coreHomeDir)}\",\"vaultDir\":\"${jsonEscape(rt.fileVault.vaultDir)}\"}"
    }
    return "{\"ok\":false,\"error\":{\"code\":\"UNKNOWN_METHOD\",\"message\":\"Unknown clashicControl method\",\"detail\":\"${jsonEscape(method)}\"}}"
}

@C
public func cj_clashic_control_invoke(method: CString, a0: CString, a1: CString, a2: CString, a3: CString): CString {
    try {
        let m = cstrToString(method)
        let s0 = cstrToString(a0)
        let s1 = cstrToString(a1)
        let s2 = cstrToString(a2)
        let s3 = cstrToString(a3)
        return allocCStr(dispatchControlString(m, s0, s1, s2, s3))
    } catch (ex: Exception) {
        return allocCStr("{\"ok\":false,\"error\":{\"code\":\"CJ_EXCEPTION\",\"message\":\"Unhandled Cangjie exception\",\"detail\":\"${jsonEscape(ex.message)}\"}}")
    }
}

@C
public func cj_clashic_control_invoke_bytes(data: CPointer<UInt8>, len: Int64, name: CString): CString {
    try {
        let rtOpt = ClashicControlFacade.runtimeFromC()
        if (let None <- rtOpt) {
            return allocCStr("{\"ok\":false,\"error\":{\"code\":\"CONTROL_NOT_INITIALIZED\",\"message\":\"Call clashicControl.init(filesDir) first\",\"detail\":\"\"}}")
        }
        if (data.isNull() || len <= 0) {
            return allocCStr("{\"ok\":false,\"error\":{\"code\":\"INVALID_BYTES\",\"message\":\"Empty byte buffer\",\"detail\":\"\"}}")
        }
        let rt = rtOpt.getOrThrow()
        let bytes = Array<UInt8>(len, repeat: 0u8)
        unsafe {
            for (i in 0..len) {
                bytes[i] = data.read(i)
            }
        }
        let profileName = { =>
            let s = cstrToString(name)
            if (s.isEmpty()) { "Imported File" } else { s }
        }()
        let profileId = ensureProfileId("file")
        let saveRes = rt.fileVault.vault.saveProfile(profileId, profileName, bytes, sourceKind: "file", updatedAtMs: nowMs())
        if (!saveRes.ok) {
            return allocCStr("{\"ok\":false,\"error\":${errorJson(saveRes.error)}}")
        }
        let _ = rt.fileVault.vault.setActive(profileId)
        let _ = rt.fileVault.writeActiveCoreConfig(bytes)
        return allocCStr("{\"ok\":true,\"profileId\":\"${jsonEscape(profileId)}\",\"byteSize\":${bytes.size}}")
    } catch (ex: Exception) {
        return allocCStr("{\"ok\":false,\"error\":{\"code\":\"CJ_EXCEPTION\",\"message\":\"Unhandled Cangjie exception\",\"detail\":\"${jsonEscape(ex.message)}\"}}")
    }
}

@C
public func cj_clashic_control_free(ptr: CString): Unit {
    if (!ptr.isNull()) {
        unsafe { LibC.free(ptr) }
    }
}
