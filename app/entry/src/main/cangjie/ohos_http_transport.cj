package ohos_app_cangjie_entry

import std.collection.{ArrayList, HashMap}
import std.sync.AtomicBool
import ohos.business_exception.BusinessException
import ohos.net.http.{
    createHttp,
    HttpData,
    HttpDataType,
    HttpRequestOptions,
    HttpResponse as OhosHttpResponse,
    RequestMethod,
    UsingProxy
}
import clashic_control.{
    HttpRequest,
    HttpResponse,
    HttpTransport,
    HttpTransportResult,
    toLowerAscii
}

private class HttpResultBox {
    public var value: HttpTransportResult

    public init(initial: HttpTransportResult) {
        this.value = initial
    }
}

/**
 * Real OHOS HTTP transport backed by ohos.net.http.
 * - Supports bodies up to 16 MiB (no legacy 48 KiB cap).
 * - Forwards raw HTTP status (including 3xx), Location, Set-Cookie, and
 *   subscription-userinfo verbatim to control-cj.
 * - Preserves real BusinessException error codes and messages.
 */
public class OhosHttpTransport <: HttpTransport {
    public static let MAX_BODY_LIMIT: UInt32 = 16u32 * 1024u32 * 1024u32

    public init() {}

    private static func mapMethod(method: String): RequestMethod {
        let upper = method.toAsciiUpper()
        match (upper) {
            case "POST" => RequestMethod.Post
            case "PUT" => RequestMethod.Put
            case "DELETE" => RequestMethod.Delete
            case "HEAD" => RequestMethod.Head
            case "OPTIONS" => RequestMethod.Options
            case _ => RequestMethod.Get
        }
    }

    private static func extractSetCookies(headers: HashMap<String, String>, rawCookies: String): Array<String> {
        let out = ArrayList<String>()
        for ((k, v) in headers) {
            if (toLowerAscii(k) == "set-cookie" && !v.isEmpty()) {
                for (line in v.split("\n")) {
                    let trimmed = line.trimAscii()
                    if (!trimmed.isEmpty()) {
                        out.add(trimmed)
                    }
                }
            }
        }
        if (out.isEmpty() && !rawCookies.trimAscii().isEmpty()) {
            for (line in rawCookies.split("\n")) {
                let trimmed = line.trimAscii()
                if (!trimmed.isEmpty()) {
                    out.add(trimmed)
                }
            }
        }
        return out.toArray()
    }

    private static func bodyBytesOf(resp: OhosHttpResponse): Array<UInt8> {
        match (resp.result) {
            case HttpData.ArrayData(bytes) => return bytes
            case HttpData.StringData(text) => return text.toArray()
            case _ => return Array<UInt8>()
        }
    }

    public func send(req: HttpRequest): HttpTransportResult {
        let limitU32: UInt32 = if (req.maxBytes > 0 && req.maxBytes <= Int64(MAX_BODY_LIMIT)) {
            UInt32(req.maxBytes)
        } else {
            MAX_BODY_LIMIT
        }
        let timeoutU32: UInt32 = if (req.timeoutMs > 0) {
            UInt32(req.timeoutMs)
        } else {
            15000u32
        }

        let httpReq = createHttp()
        let options = HttpRequestOptions(
            method: mapMethod(req.method),
            extraData: HttpData.StringData(req.body),
            expectDataType: Some(HttpDataType.ArrayBuffer),
            usingCache: false,
            header: req.headers,
            readTimeout: timeoutU32,
            connectTimeout: timeoutU32,
            usingProxy: UsingProxy.UseDefault,
            maxLimit: limitU32
        )

        let done = AtomicBool(false)
        let box = HttpResultBox(
            HttpTransportResult.fail(
                "OHOS_HTTP_TIMEOUT",
                "HTTP request timed out",
                detail: req.url
            )
        )

        try {
            httpReq.request(req.url, options) { err: ?BusinessException, resp: ?OhosHttpResponse =>
                try {
                    if (let Some(bex) <- err) {
                        box.value = HttpTransportResult.fail(
                            "OHOS_HTTP_${bex.code}",
                            bex.message,
                            detail: req.url
                        )
                    } else if (let Some(r) <- resp) {
                        let bytes = bodyBytesOf(r)
                        let cookies = extractSetCookies(r.header, r.cookies)
                        let wrapped = HttpResponse(
                            Int64(r.responseCode),
                            bytes,
                            headers: r.header,
                            setCookies: cookies
                        )
                        box.value = HttpTransportResult.success(wrapped)
                    } else {
                        box.value = HttpTransportResult.fail(
                            "OHOS_HTTP_EMPTY",
                            "HTTP callback returned neither error nor response",
                            detail: req.url
                        )
                    }
                } finally {
                    done.store(true)
                }
            }

            let waitLimitMs = Int64(timeoutU32) + 2000
            var waitedMs: Int64 = 0
            while (!done.load() && waitedMs < waitLimitMs) {
                sleep(Duration.millisecond * 10)
                waitedMs += 10
            }
        } catch (ex: Exception) {
            box.value = HttpTransportResult.fail(
                "OHOS_HTTP_EXCEPTION",
                "Failed to dispatch OHOS HTTP request",
                detail: "${req.url}: ${ex.message}"
            )
        } finally {
            try {
                httpReq.destroy()
            } catch (_: Exception) {
            }
        }
        return box.value
    }
}
