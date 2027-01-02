package mutsumi_log.log

import std.collection.ArrayList

// 纯仓颉单趟线性凭据脱敏（零正则依赖）。覆盖：
//   1) Authorization / Proxy-Authorization 的 Bearer/Basic 值（保留 scheme，遮蔽凭据）
//   2) URL 中 user:pass@ 的密码段（保留用户名与 host/port/path）
//   3) JSON/YAML/KV 中敏感键的值：password/passwd/uuid/secret/token/private-key/
//      private_key/psk/obfs-password/auth_str/access_token 等
// 输出对已脱敏文本幂等；普通域名、IP:port、状态码等不含敏感键的文本逐字节不变。

private let redactPlaceholder: String = "<redacted>"

func rbIsKeyByte(b: Byte): Bool {
    return (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 45 || b == 95
}

func rbLowerByte(b: Byte): Byte {
    if (b >= 65 && b <= 90) {
        return b + 32
    }
    return b
}

func rbIsSpace(b: Byte): Bool {
    return b == 32 || b == 9
}

func rbLowerSlice(bytes: Array<Byte>, start: Int64, end: Int64): String {
    let tmp = Array<Byte>(end - start, repeat: 0)
    var i = start
    while (i < end) {
        tmp[i - start] = rbLowerByte(bytes[i])
        i += 1
    }
    return String.fromUtf8(tmp)
}

func rbIsSensitiveKey(key: String): Bool {
    if (key == "password" || key == "passwd" || key == "uuid" || key == "secret" || key == "token") {
        return true
    }
    if (key == "private-key" || key == "private_key" || key == "psk" || key == "obfs-password") {
        return true
    }
    if (key == "auth_str" || key == "auth-str" || key == "access_token" || key == "access-token") {
        return true
    }
    if (key == "authorization" || key == "proxy-authorization") {
        return true
    }
    return false
}

func rbIsAuthTerminator(b: Byte): Bool {
    return b == 47 || b == 63 || b == 35 || b == 32 || b == 9 || b == 10 || b == 13 ||
        b == 34 || b == 39 || b == 41 || b == 44 || b == 59 || b == 93 || b == 125
}

func rbAppendPlaceholder(out: ArrayList<Byte>): Unit {
    for (b in redactPlaceholder.toArray()) {
        out.add(b)
    }
}

func rbSkipQuotedValue(bytes: Array<Byte>, start: Int64, n: Int64, qbyte: Byte): Int64 {
    var p = start
    while (p < n) {
        let c = bytes[p]
        if (c == 92) {
            p += 2
            continue
        }
        if (c == qbyte || c == 10 || c == 13) {
            break
        }
        p += 1
    }
    return p
}

func rbSkipPlainValue(bytes: Array<Byte>, start: Int64, n: Int64, sep: Byte): Int64 {
    var p = start
    while (p < n) {
        let c = bytes[p]
        if (c == 10 || c == 13 || c == 44 || c == 125 || c == 93 || c == 38 || c == 59) {
            break
        }
        if (sep == 61 && (c == 32 || c == 9)) {
            break
        }
        p += 1
    }
    return p
}

func rbScanSchemeEnd(bytes: Array<Byte>, start: Int64, n: Int64, qbyte: Option<Byte>): Int64 {
    var p = start
    while (p < n) {
        let c = bytes[p]
        if (c == 32 || c == 9 || c == 10 || c == 13 || c == 44 || c == 125 || c == 93 || c == 38 || c == 59) {
            break
        }
        if (let Some(q) <- qbyte) {
            if (c == q) {
                break
            }
        }
        p += 1
    }
    return p
}

func rbCopyRange(out: ArrayList<Byte>, bytes: Array<Byte>, start: Int64, end: Int64): Unit {
    var i = start
    while (i < end) {
        out.add(bytes[i])
        i += 1
    }
}

public func RedactSensitive(input: String): String {
    if (input.size == 0) {
        return input
    }
    let bytes = input.toArray()
    let n = bytes.size
    let out = ArrayList<Byte>()
    var i: Int64 = 0
    var changed = false
    while (i < n) {
        let b = bytes[i]

        // URL userinfo：scheme://user:pass@host -> scheme://user:<redacted>@host
        if (b == 58 && i + 2 < n && bytes[i + 1] == 47 && bytes[i + 2] == 47) {
            let authStart = i + 3
            var j = authStart
            while (j < n && !rbIsAuthTerminator(bytes[j])) {
                j += 1
            }
            var atPos: Int64 = -1
            var k = authStart
            while (k < j) {
                if (bytes[k] == 64) {
                    atPos = k
                }
                k += 1
            }
            if (atPos > authStart) {
                var colonPos: Int64 = -1
                k = authStart
                while (k < atPos) {
                    if (bytes[k] == 58) {
                        colonPos = k
                        break
                    }
                    k += 1
                }
                if (colonPos >= authStart && atPos > colonPos) {
                    rbCopyRange(out, bytes, i, colonPos + 1)
                    rbAppendPlaceholder(out)
                    out.add(64)
                    i = atPos + 1
                    changed = true
                    continue
                }
            }
        }

        // 敏感键：JSON/YAML/KV 的 key[:=]value
        if (rbIsKeyByte(b)) {
            let prevOk = if (i == 0) { true } else { !rbIsKeyByte(bytes[i - 1]) }
            if (prevOk) {
                var keyEnd = i
                while (keyEnd < n && rbIsKeyByte(bytes[keyEnd])) {
                    keyEnd += 1
                }
                let keyLen = keyEnd - i
                if (keyLen > 0 && keyLen <= 32) {
                    let keyLower = rbLowerSlice(bytes, i, keyEnd)
                    if (rbIsSensitiveKey(keyLower)) {
                        var p = keyEnd
                        // JSON/YAML 带引号键：跳过闭合引号
                        if (p < n && (bytes[p] == 34 || bytes[p] == 39)) {
                            p += 1
                        }
                        while (p < n && rbIsSpace(bytes[p])) {
                            p += 1
                        }
                        if (p < n && (bytes[p] == 58 || bytes[p] == 61)) {
                            let sep = bytes[p]
                            p += 1
                            while (p < n && rbIsSpace(bytes[p])) {
                                p += 1
                            }
                            if (p < n && bytes[p] != 10 && bytes[p] != 13 && bytes[p] != 44 && bytes[p] != 125 && bytes[p] != 93) {
                                let isAuth = keyLower == "authorization" || keyLower == "proxy-authorization"
                                rbCopyRange(out, bytes, i, p)
                                let v = bytes[p]
                                if (v == 34 || v == 39) {
                                    out.add(v)
                                    p += 1
                                    if (isAuth) {
                                        let schemeEnd = rbScanSchemeEnd(bytes, p, n, Some(v))
                                        let scheme = rbLowerSlice(bytes, p, schemeEnd)
                                        if ((scheme == "bearer" || scheme == "basic") && schemeEnd < n && rbIsSpace(bytes[schemeEnd])) {
                                            rbCopyRange(out, bytes, p, schemeEnd + 1)
                                            var c = schemeEnd + 1
                                            while (c < n && rbIsSpace(bytes[c])) {
                                                out.add(bytes[c])
                                                c += 1
                                            }
                                            rbAppendPlaceholder(out)
                                            p = rbSkipQuotedValue(bytes, c, n, v)
                                        } else {
                                            rbAppendPlaceholder(out)
                                            p = rbSkipQuotedValue(bytes, p, n, v)
                                        }
                                    } else {
                                        rbAppendPlaceholder(out)
                                        p = rbSkipQuotedValue(bytes, p, n, v)
                                    }
                                    if (p < n && bytes[p] == v) {
                                        out.add(bytes[p])
                                        p += 1
                                    }
                                    i = p
                                    changed = true
                                    continue
                                }
                                if (isAuth) {
                                    let schemeEnd = rbScanSchemeEnd(bytes, p, n, None)
                                    let scheme = rbLowerSlice(bytes, p, schemeEnd)
                                    if ((scheme == "bearer" || scheme == "basic") && schemeEnd < n && rbIsSpace(bytes[schemeEnd])) {
                                        rbCopyRange(out, bytes, p, schemeEnd + 1)
                                        var c = schemeEnd + 1
                                        while (c < n && rbIsSpace(bytes[c])) {
                                            out.add(bytes[c])
                                            c += 1
                                        }
                                        rbAppendPlaceholder(out)
                                        p = rbSkipPlainValue(bytes, c, n, sep)
                                    } else {
                                        rbAppendPlaceholder(out)
                                        p = rbSkipPlainValue(bytes, p, n, sep)
                                    }
                                } else {
                                    rbAppendPlaceholder(out)
                                    p = rbSkipPlainValue(bytes, p, n, sep)
                                }
                                i = p
                                changed = true
                                continue
                            }
                        }
                    }
                }
            }
        }

        out.add(b)
        i += 1
    }
    if (!changed) {
        return input
    }
    return String.fromUtf8(out.toArray())
}
