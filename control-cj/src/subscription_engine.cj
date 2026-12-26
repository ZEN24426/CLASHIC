package clashic_control

import std.collection.HashMap
import std.collection.ArrayList

public class HttpRequest {
    public let url: String
    public let method: String
    public let headers: HashMap<String, String>
    public let body: String
    public let timeoutMs: Int64
    public let maxBytes: Int64

    public init(
        url: String,
        method!: String = "GET",
        headers!: HashMap<String, String> = HashMap<String, String>(),
        body!: String = "",
        timeoutMs!: Int64 = 15000,
        maxBytes!: Int64 = 16 * 1024 * 1024
    ) {
        this.url = url
        this.method = method
        this.headers = headers
        this.body = body
        this.timeoutMs = timeoutMs
        this.maxBytes = maxBytes
    }
}

public class HttpResponse {
    public let statusCode: Int64
    public let headers: HashMap<String, String>
    public let setCookies: Array<String>
    public let body: Array<UInt8>

    public init(
        statusCode: Int64,
        body: Array<UInt8>,
        headers!: HashMap<String, String> = HashMap<String, String>(),
        setCookies!: Array<String> = Array<String>()
    ) {
        this.statusCode = statusCode
        this.body = body
        this.headers = headers
        this.setCookies = setCookies
    }

    public func headerIgnoreCase(name: String): Option<String> {
        let target = toLowerAscii(name)
        for ((k, v) in this.headers) {
            if (toLowerAscii(k) == target) {
                return Some(v)
            }
        }
        return None
    }

    public func bodyAsUtf8(): String {
        return String.fromUtf8(this.body)
    }
}

public class HttpTransportResult {
    public let ok: Bool
    public let response: Option<HttpResponse>
    public let error: Option<ControlError>

    public init(ok: Bool, response!: Option<HttpResponse> = None, error!: Option<ControlError> = None) {
        this.ok = ok
        this.response = response
        this.error = error
    }

    public static func success(resp: HttpResponse): HttpTransportResult {
        return HttpTransportResult(true, response: Some(resp))
    }

    public static func fail(code: String, message: String, detail!: String = ""): HttpTransportResult {
        return HttpTransportResult(false, error: Some(ControlError(code, message, detail: detail)))
    }
}

/**
 * Abstract HTTP transport injected by OHOS ohos.net.http or unit test mock.
 */
public interface HttpTransport {
    func send(req: HttpRequest): HttpTransportResult
}

/**
 * Pluggable config validator. Default performs structural YAML validation with zero Harbor limits.
 * Phase 2 plugs in mutsumi v1.3.1 real parser directly here.
 */
public interface ConfigValidator {
    func validate(content: Array<UInt8>): Option<ControlError>
}

public class DefaultClashYamlValidator <: ConfigValidator {
    public init() {}

    public func validate(content: Array<UInt8>): Option<ControlError> {
        if (content.size == 0) {
            return Some(ControlError("CONFIG_EMPTY", "Subscription body is empty"))
        }
        try {
            let text = String.fromUtf8(content)
            if (!ImportPayloadParser.looksLikeClashYaml(text)) {
                return Some(ControlError("CONFIG_INVALID_YAML", "Content does not look like a Clash YAML profile"))
            }
            return None
        } catch (ex: Exception) {
            return Some(ControlError("CONFIG_INVALID_UTF8", "Subscription body is not valid UTF-8", detail: ex.message))
        }
    }
}

public class SubscriptionFetchResult {
    public let ok: Bool
    public let finalUrl: String
    public let redirectCount: Int64
    public let byteSize: Int64
    public let traffic: Option<TrafficInfo>
    public let body: Array<UInt8>
    public let error: Option<ControlError>

    public init(
        ok: Bool,
        finalUrl!: String = "",
        redirectCount!: Int64 = 0,
        byteSize!: Int64 = 0,
        traffic!: Option<TrafficInfo> = None,
        body!: Array<UInt8> = Array<UInt8>(),
        error!: Option<ControlError> = None
    ) {
        this.ok = ok
        this.finalUrl = finalUrl
        this.redirectCount = redirectCount
        this.byteSize = byteSize
        this.traffic = traffic
        this.body = body
        this.error = error
    }
}

/**
 * Generic subscription engine with zero legacy 48 KiB limit and full redirect support.
 * Defaults:
 *   - maxBytes = 16 MiB (16 * 1024 * 1024)
 *   - maxRedirects = 5 (supports 301 / 302 / 307 / 308)
 *   - User-Agent = clash.meta/v1.18.0 (Clash-compatible)
 */
public class SubscriptionEngine {
    public static let DEFAULT_MAX_BYTES: Int64 = 16 * 1024 * 1024
    public static let DEFAULT_MAX_REDIRECTS: Int64 = 5
    public static let DEFAULT_USER_AGENT: String = "clash.meta/v1.18.0"

    private let transport: HttpTransport
    private let validator: ConfigValidator
    public let maxBytes: Int64
    public let maxRedirects: Int64
    public let userAgent: String

    public init(
        transport: HttpTransport,
        validator!: ConfigValidator = DefaultClashYamlValidator(),
        maxBytes!: Int64 = 16 * 1024 * 1024,
        maxRedirects!: Int64 = 5,
        userAgent!: String = "clash.meta/v1.18.0"
    ) {
        this.transport = transport
        this.validator = validator
        this.maxBytes = maxBytes
        this.maxRedirects = maxRedirects
        this.userAgent = userAgent
    }

    public static func isRedirectStatus(statusCode: Int64): Bool {
        return statusCode == 301 || statusCode == 302 || statusCode == 307 || statusCode == 308
    }

    public static func resolveRedirectUrl(currentUrl: String, location: String): String {
        let loc = stripUtf8BomAndTrim(location)
        if (startsWithIgnoreCase(loc, "http://") || startsWithIgnoreCase(loc, "https://")) {
            return loc
        }
        // Extract origin from currentUrl
        if (let Some(schemeEnd) <- currentUrl.indexOf("://")) {
            let afterScheme = sliceAscii(currentUrl, schemeEnd + 3, currentUrl.size)
            let origin = if (let Some(slashIdx) <- afterScheme.indexOf("/")) {
                sliceAscii(currentUrl, 0, schemeEnd + 3 + slashIdx)
            } else {
                currentUrl
            }
            if (loc.startsWith("/")) {
                return origin + loc
            }
            if (let Some(lastSlash) <- currentUrl.lastIndexOf("/")) {
                if (lastSlash > schemeEnd + 2) {
                    return sliceAscii(currentUrl, 0, lastSlash + 1) + loc
                }
            }
            return origin + "/" + loc
        }
        return loc
    }

    public static func parseSubscriptionUserinfo(headerValue: String): Option<TrafficInfo> {
        var upload: Int64 = 0
        var download: Int64 = 0
        var total: Int64 = 0
        var expire: Int64 = 0
        var matchedAny = false

        let parts = headerValue.split(";")
        for (part in parts) {
            let trimmed = stripUtf8BomAndTrim(part)
            if (let Some(eqIdx) <- trimmed.indexOf("=")) {
                let k = toLowerAscii(stripUtf8BomAndTrim(sliceAscii(trimmed, 0, eqIdx)))
                let vStr = stripUtf8BomAndTrim(sliceAscii(trimmed, eqIdx + 1, trimmed.size))
                var v: Int64 = 0
                var validNum = !vStr.isEmpty()
                for (b in vStr.toArray()) {
                    if (b < 48u8 || b > 57u8) {
                        validNum = false
                        break
                    }
                    v = v * 10 + Int64(b - 48u8)
                }
                if (validNum) {
                    if (k == "upload") {
                        upload = v
                        matchedAny = true
                    } else if (k == "download") {
                        download = v
                        matchedAny = true
                    } else if (k == "total") {
                        total = v
                        matchedAny = true
                    } else if (k == "expire") {
                        expire = v
                        matchedAny = true
                    }
                }
            }
        }
        if (!matchedAny) {
            return None
        }
        return Some(TrafficInfo(uploadBytes: upload, downloadBytes: download, totalBytes: total, expireTimestamp: expire))
    }

    public func fetch(url: String, extraHeaders!: HashMap<String, String> = HashMap<String, String>()): SubscriptionFetchResult {
        let initial = stripUtf8BomAndTrim(url)
        if (!startsWithIgnoreCase(initial, "http://") && !startsWithIgnoreCase(initial, "https://")) {
            return SubscriptionFetchResult(
                false,
                error: Some(ControlError("SUB_INVALID_URL", "Subscription URL must use http:// or https://", detail: initial))
            )
        }

        var currentUrl = initial
        var redirects: Int64 = 0
        let visited = ArrayList<String>()

        while (true) {
            let headers = HashMap<String, String>()
            headers.add("User-Agent", this.userAgent)
            for ((k, v) in extraHeaders) {
                headers.add(k, v)
            }

            let req = HttpRequest(currentUrl, method: "GET", headers: headers, maxBytes: this.maxBytes)
            let res = this.transport.send(req)
            if (!res.ok) {
                let err = res.error ?? ControlError("SUB_NETWORK_ERROR", "HTTP request failed", detail: currentUrl)
                return SubscriptionFetchResult(false, finalUrl: currentUrl, redirectCount: redirects, error: Some(err))
            }
            let resp = res.response.getOrThrow()

            if (isRedirectStatus(resp.statusCode)) {
                let locOpt = resp.headerIgnoreCase("Location")
                if (let None <- locOpt) {
                    return SubscriptionFetchResult(
                        false,
                        finalUrl: currentUrl,
                        redirectCount: redirects,
                        error: Some(ControlError(
                            "SUB_REDIRECT_NO_LOCATION",
                            "Redirect response missing Location header",
                            detail: "status=${resp.statusCode}, url=${currentUrl}"
                        ))
                    )
                }
                let nextUrl = resolveRedirectUrl(currentUrl, locOpt.getOrThrow())
                if (redirects >= this.maxRedirects) {
                    return SubscriptionFetchResult(
                        false,
                        finalUrl: currentUrl,
                        redirectCount: redirects,
                        error: Some(ControlError(
                            "SUB_TOO_MANY_REDIRECTS",
                            "Exceeded maximum redirect hops",
                            detail: "max=${this.maxRedirects}, next=${nextUrl}"
                        ))
                    )
                }
                visited.add(currentUrl)
                for (seen in visited) {
                    if (seen == nextUrl) {
                        return SubscriptionFetchResult(
                            false,
                            finalUrl: currentUrl,
                            redirectCount: redirects,
                            error: Some(ControlError(
                                "SUB_REDIRECT_LOOP",
                                "Detected redirect loop",
                                detail: "target=${nextUrl}"
                            ))
                        )
                    }
                }
                redirects++
                currentUrl = nextUrl
                continue
            }

            if (resp.statusCode < 200 || resp.statusCode >= 300) {
                return SubscriptionFetchResult(
                    false,
                    finalUrl: currentUrl,
                    redirectCount: redirects,
                    error: Some(ControlError(
                        "SUB_HTTP_STATUS",
                        "Subscription server returned non-success status",
                        detail: "status=${resp.statusCode}, url=${currentUrl}"
                    ))
                )
            }

            if (resp.body.size > this.maxBytes) {
                return SubscriptionFetchResult(
                    false,
                    finalUrl: currentUrl,
                    redirectCount: redirects,
                    error: Some(ControlError(
                        "SUB_SIZE_EXCEEDED",
                        "Subscription body exceeds 16 MiB limit",
                        detail: "size=${resp.body.size}, max=${this.maxBytes}"
                    ))
                )
            }

            if (let Some(valErr) <- this.validator.validate(resp.body)) {
                return SubscriptionFetchResult(
                    false,
                    finalUrl: currentUrl,
                    redirectCount: redirects,
                    error: Some(valErr)
                )
            }

            var traffic: Option<TrafficInfo> = None
            if (let Some(ui) <- resp.headerIgnoreCase("subscription-userinfo")) {
                traffic = parseSubscriptionUserinfo(ui)
            }

            return SubscriptionFetchResult(
                true,
                finalUrl: currentUrl,
                redirectCount: redirects,
                byteSize: resp.body.size,
                traffic: traffic,
                body: resp.body
            )
        }
        // Unreachable
        return SubscriptionFetchResult(false)
    }

    /**
     * Atomic refresh into ProfileVault with FlClash-style accept() race guard.
     * Guarantees zero overwrite of existing profile content or metadata on ANY failure,
     * including deletion, source URL change, or revision drift while in flight.
     */
    public func refreshProfile(
        vault: ProfileVault,
        profileId: String,
        profileName: String,
        url: String,
        updatedAtMs!: Int64 = 0,
        sourceKind!: String = "subscription",
        panelType!: String = "",
        expectedSourceUrl!: Option<String> = None,
        expectedRevision!: Option<Int64> = None
    ): SubscriptionFetchResult {
        let fetched = this.fetch(url)
        if (!fetched.ok) {
            return fetched
        }
        if (expectedSourceUrl.isSome() || expectedRevision.isSome()) {
            if (let Some(staleErr) <- vault.acceptRefresh(profileId, expectedSourceUrl, expectedRevision)) {
                return SubscriptionFetchResult(
                    false,
                    finalUrl: fetched.finalUrl,
                    redirectCount: fetched.redirectCount,
                    error: Some(staleErr)
                )
            }
        }
        let saveRes = vault.saveProfile(
            profileId,
            profileName,
            fetched.body,
            sourceUrl: url,
            sourceKind: sourceKind,
            panelType: panelType,
            updatedAtMs: updatedAtMs,
            traffic: fetched.traffic
        )
        if (!saveRes.ok) {
            return SubscriptionFetchResult(
                false,
                finalUrl: fetched.finalUrl,
                redirectCount: fetched.redirectCount,
                error: saveRes.error
            )
        }
        return fetched
    }
}
