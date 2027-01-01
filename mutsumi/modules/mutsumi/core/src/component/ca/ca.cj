package mutsumi_core.component.ca

import std.collection.ArrayList
import std.fs.{File, Path, exists}
@When[env == "ohos" || env == "android"]
import std.fs.Directory
import std.sync.Mutex

import mutsumi_base.common.crypto.SHA256

// 全局自定义 CA 内存 PEM 池硬上限（4 MiB，防 OOM）。
public let MAX_GLOBAL_CA_PEM_BYTES: Int64 = 4 * 1024 * 1024

private let PEM_CERT_BEGIN: String = "-----BEGIN CERTIFICATE-----"
@When[env == "ohos" || env == "android"]
private let PEM_CERT_END: String = "-----END CERTIFICATE-----"
@When[env == "ohos" || env == "android"]
private let MAX_MOBILE_CA_BYTES: Int64 = 4 * 1024 * 1024

private let poolMutex = Mutex()
private var poolPem: String = ""
private var poolBytes: Int64 = 0
private var poolGeneration: Int64 = 0

public func CaPoolGeneration(): Int64 {
    poolMutex.lock()
    try {
        return poolGeneration
    } finally {
        poolMutex.unlock()
    }
}

func normalizePemEnding(pem: String): String {
    if (pem.endsWith("\n")) {
        return pem
    }
    return pem + "\n"
}

// ResetCertificate 清空全局内存 CA PEM 池。
public func ResetCertificate(): Unit {
    poolMutex.lock()
    try {
        poolPem = ""
        poolBytes = 0
        poolGeneration += 1
    } finally {
        poolMutex.unlock()
    }
}

// AddCertificatePem 直接将内存中的 PEM 证书（支持多证书 Bundle）追加到全局 CA 池。
public func AddCertificatePem(pem: String): Option<Exception> {
    let trimmed = pem.trimAscii()
    if (trimmed.size == 0) {
        return Some(Exception("ca: certificate PEM is empty"))
    }
    if (!trimmed.contains(PEM_CERT_BEGIN)) {
        return Some(Exception("ca: invalid certificate PEM (missing BEGIN CERTIFICATE marker)"))
    }
    let normalized = normalizePemEnding(trimmed)
    let addLen = Int64(normalized.toArray().size)
    if (addLen > MAX_GLOBAL_CA_PEM_BYTES) {
        return Some(Exception("ca: certificate PEM exceeds limit (${addLen} > ${MAX_GLOBAL_CA_PEM_BYTES})"))
    }
    poolMutex.lock()
    try {
        if (poolBytes + addLen > MAX_GLOBAL_CA_PEM_BYTES) {
            return Some(Exception("ca: global CA PEM pool exceeds limit (${poolBytes + addLen} > ${MAX_GLOBAL_CA_PEM_BYTES})"))
        }
        poolPem += normalized
        poolBytes += addLen
        poolGeneration += 1
    } finally {
        poolMutex.unlock()
    }
    return None
}

// AddCertificate 向全局内存 CA 池添加证书（向后兼容文件路径与内联 PEM 两种入参）：
// - 若入参包含 "-----BEGIN CERTIFICATE-----"，直接走内存追加（零文件 I/O）；
// - 否则按文件路径读取 UTF-8 文本后追加到内存池。
public func AddCertificate(certPathOrPem: String): Option<Exception> {
    if (certPathOrPem.contains(PEM_CERT_BEGIN)) {
        return AddCertificatePem(certPathOrPem)
    }
    let path = certPathOrPem.trimAscii()
    if (path.size == 0) {
        return Some(Exception("ca: certificate path is empty"))
    }
    if (!exists(Path(path))) {
        return Some(Exception("ca: certificate file not found: ${path}"))
    }
    try {
        let bytes = File.readFrom(path)
        if (Int64(bytes.size) > MAX_GLOBAL_CA_PEM_BYTES) {
            return Some(Exception("ca: certificate file too large (${bytes.size} > ${MAX_GLOBAL_CA_PEM_BYTES})"))
        }
        let pem = String.fromUtf8(bytes)
        return AddCertificatePem(pem)
    } catch (e: Exception) {
        return Some(Exception("ca: failed to read certificate file '${path}': ${e.message}"))
    }
}

// GetGlobalCaPem 返回合并后的全局内存 CA PEM bundle（空池返回 ""）。
public func GetGlobalCaPem(): String {
    poolMutex.lock()
    try {
        return poolPem
    } finally {
        poolMutex.unlock()
    }
}

private let BASE64_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

private func buildBase64Table(): Array<Int64> {
    let t = Array<Int64>(256, repeat: -1)
    let chars = BASE64_CHARS.toArray()
    var i: Int64 = 0
    while (i < chars.size) {
        t[Int64(chars[i])] = i
        i += 1
    }
    t[61] = 0
    return t
}

private let base64Table = buildBase64Table()

func decodeBase64Ascii(s: String): Array<Byte> {
    let out = ArrayList<Byte>()
    let bytes = s.toArray()
    var buf: Int64 = 0
    var bits: Int64 = 0
    var done = false
    for (b in bytes) {
        let v0 = Int64(b)
        if (v0 == 32 || v0 == 9 || v0 == 10 || v0 == 13) {
            continue
        }
        if (v0 == 61) {
            done = true
            break
        }
        let v = base64Table[v0]
        if (v < 0) {
            throw IllegalArgumentException("ca: invalid base64 character")
        }
        buf = (buf << 6) | v
        bits += 6
        if (bits >= 8) {
            bits -= 8
            out.add(UInt8((buf >> bits) & 0xff))
        }
    }
    if (!done && bits >= 6) {
        throw IllegalArgumentException("ca: truncated base64 input")
    }
    return out.toArray()
}

private func encodeBase64Raw(data: Array<Byte>): String {
    let out = ArrayList<Byte>()
    let table = BASE64_CHARS.toArray()
    var i: Int64 = 0
    let n = Int64(data.size)
    while (i + 2 < n) {
        let v = (Int64(data[i]) << 16) | (Int64(data[i + 1]) << 8) | Int64(data[i + 2])
        out.add(table[(v >> 18) & 63])
        out.add(table[(v >> 12) & 63])
        out.add(table[(v >> 6) & 63])
        out.add(table[v & 63])
        i += 3
    }
    let rem = n - i
    if (rem == 2) {
        let v = (Int64(data[i]) << 16) | (Int64(data[i + 1]) << 8)
        out.add(table[(v >> 18) & 63])
        out.add(table[(v >> 12) & 63])
        out.add(table[(v >> 6) & 63])
        out.add(UInt8(61))
    } else if (rem == 1) {
        let v = Int64(data[i]) << 16
        out.add(table[(v >> 18) & 63])
        out.add(table[(v >> 12) & 63])
        out.add(UInt8(61))
        out.add(UInt8(61))
    }
    return String.fromUtf8(out.toArray())
}

func lz4DecompressBlock(comp: Array<Byte>, expectedSize: Int64): Array<Byte> {
    if (expectedSize <= 0 || expectedSize > 64 * 1024 * 1024) {
        throw IllegalArgumentException("ca: invalid LZ4 expected size")
    }
    let out = Array<Byte>(expectedSize, repeat: 0)
    let n = Int64(comp.size)
    var ip: Int64 = 0
    var op: Int64 = 0
    while (ip < n) {
        let token = Int64(comp[ip])
        ip += 1
        var litLen = token >> 4
        if (litLen == 15) {
            while (true) {
                if (ip >= n) {
                    throw IllegalArgumentException("ca: truncated LZ4 literal length")
                }
                let b = Int64(comp[ip])
                ip += 1
                litLen += b
                if (b != 255) {
                    break
                }
            }
        }
        if (ip + litLen > n || op + litLen > expectedSize) {
            throw IllegalArgumentException("ca: LZ4 literal range overrun")
        }
        var k: Int64 = 0
        while (k < litLen) {
            out[op + k] = comp[ip + k]
            k += 1
        }
        ip += litLen
        op += litLen
        if (ip >= n) {
            break
        }
        if (ip + 2 > n) {
            throw IllegalArgumentException("ca: truncated LZ4 offset")
        }
        let off = Int64(comp[ip]) | (Int64(comp[ip + 1]) << 8)
        ip += 2
        if (off == 0 || off > op) {
            throw IllegalArgumentException("ca: invalid LZ4 match offset")
        }
        var ml = (token & 15) + 4
        if ((token & 15) == 15) {
            while (true) {
                if (ip >= n) {
                    throw IllegalArgumentException("ca: truncated LZ4 match length")
                }
                let b = Int64(comp[ip])
                ip += 1
                ml += b
                if (b != 255) {
                    break
                }
            }
        }
        if (op + ml > expectedSize) {
            throw IllegalArgumentException("ca: LZ4 match range overrun")
        }
        var j: Int64 = 0
        while (j < ml) {
            out[op] = out[op - off]
            op += 1
            j += 1
        }
    }
    if (op != expectedSize) {
        throw IllegalArgumentException("ca: LZ4 decoded size mismatch (${op} != ${expectedSize})")
    }
    return out
}

func sha256HexOfBytes(data: Array<Byte>): String {
    let d = SHA256()
    d.write(data)
    let hash = d.finish()
    let digits = "0123456789abcdef".toArray()
    let out = Array<Byte>(hash.size * 2, repeat: 0)
    var i: Int64 = 0
    while (i < hash.size) {
        let v = Int64(hash[i])
        out[2 * i] = digits[(v >> 4) & 0x0f]
        out[2 * i + 1] = digits[v & 0x0f]
        i += 1
    }
    return String.fromUtf8(out)
}

func derToPemString(der: Array<Byte>): String {
    let b64 = encodeBase64Raw(der).toArray()
    let sb = StringBuilder()
    sb.append("-----BEGIN CERTIFICATE-----\n")
    var i: Int64 = 0
    while (i < b64.size) {
        let endIdx = if (i + 64 < b64.size) { i + 64 } else { b64.size }
        sb.append(String.fromUtf8(b64[i..endIdx]))
        sb.append("\n")
        i = endIdx
    }
    sb.append("-----END CERTIFICATE-----\n")
    return sb.toString()
}

private let embeddedMux = Mutex()
private var embeddedPemList: Array<String> = []
private var embeddedBundle: String = ""

private func ensureEmbeddedCaLocked(): Unit {
    if (embeddedBundle != "") {
        return
    }
    let comp = decodeBase64Ascii(EmbeddedMozillaCaLz4B64)
    let raw = lz4DecompressBlock(comp, EmbeddedMozillaCaRawSize)
    let digest = sha256HexOfBytes(raw)
    if (digest != EmbeddedMozillaCaDigest) {
        throw Exception("ca: embedded Mozilla CA SHA-256 mismatch")
    }
    let list = ArrayList<String>()
    let sb = StringBuilder()
    var pos: Int64 = 0
    while (pos < raw.size) {
        if (pos + 4 > raw.size) {
            throw Exception("ca: embedded Mozilla CA frame header truncated")
        }
        let len = Int64(raw[pos]) | (Int64(raw[pos + 1]) << 8) | (Int64(raw[pos + 2]) << 16) | (Int64(raw[pos + 3]) << 24)
        pos += 4
        if (len <= 0 || pos + len > raw.size) {
            throw Exception("ca: embedded Mozilla CA frame length invalid")
        }
        let pem = derToPemString(raw[pos..pos + len])
        list.add(pem)
        sb.append(pem)
        pos += len
    }
    if (Int64(list.size) != EmbeddedMozillaCACount) {
        throw Exception("ca: embedded Mozilla CA count mismatch")
    }
    embeddedPemList = list.toArray()
    embeddedBundle = sb.toString()
}

// EmbeddedMozillaCaPemList 返回从内嵌 LZ4 压缩 DER 还原出的 113 张 PEM 证书列表（惰性一次解码并缓存）。
public func EmbeddedMozillaCaPemList(): Array<String> {
    embeddedMux.lock()
    try {
        ensureEmbeddedCaLocked()
        return embeddedPemList
    } finally {
        embeddedMux.unlock()
    }
}

// EmbeddedCaBundle 返回内置 Mozilla 根证书池拼接串（进程内惰性还原一次，只读复用）。
public func EmbeddedCaBundle(): String {
    embeddedMux.lock()
    try {
        ensureEmbeddedCaLocked()
        return embeddedBundle
    } finally {
        embeddedMux.unlock()
    }
}

@When[env == "ohos" || env == "android"]
private func isValidPemBundle(s: String): Bool {
    return s.contains(PEM_CERT_BEGIN) && s.contains(PEM_CERT_END)
}

@When[env == "ohos" || env == "android"]
private func readPemBundleFile(path: String): String {
    if (!exists(Path(path))) {
        return ""
    }
    try {
        let bytes = File.readFrom(path)
        if (bytes.size == 0 || Int64(bytes.size) > MAX_MOBILE_CA_BYTES) {
            return ""
        }
        let s = String.fromUtf8(bytes)
        if (isValidPemBundle(s)) {
            return normalizePemEnding(s.trimAscii())
        }
    } catch (_: Exception) {
        return ""
    }
    return ""
}

@When[env == "ohos" || env == "android"]
func probeMobileSystemCaPem(): String {
    let files = [
        "/etc/ssl/certs/ca-certificates.crt",
        "/etc/pki/tls/certs/ca-bundle.crt",
        "/system/etc/ssl/certs/ca-certificates.crt"
    ]
    for (p in files) {
        let pem = readPemBundleFile(p)
        if (pem != "") {
            return pem
        }
    }

    let dir = "/system/etc/security/cacerts"
    if (!exists(Path(dir))) {
        return ""
    }
    let sb = StringBuilder()
    var totalBytes: Int64 = 0
    var count: Int64 = 0
    try {
        for (fi in Directory.readFrom(dir)) {
            if (count >= 256 || totalBytes >= MAX_MOBILE_CA_BYTES) {
                break
            }
            let pem = readPemBundleFile(dir + "/" + fi.name)
            if (pem != "") {
                totalBytes += Int64(pem.toArray().size)
                if (totalBytes > MAX_MOBILE_CA_BYTES) {
                    break
                }
                sb.append(pem)
                count += 1
            }
        }
    } catch (_: Exception) {
        // 沙箱内目录权限受限时保留已读到的部分；一张未读到则回退内嵌根。
    }
    if (count == 0) {
        return ""
    }
    return sb.toString()
}

@When[env == "ohos" || env == "android"]
private let mobileCaMux = Mutex()
@When[env == "ohos" || env == "android"]
private var mobileExtraPemCache: String = ""

// MobileExtraRootCaPem：移动端只读探测系统根证书并与内嵌 Mozilla 根合并（系统在前）；
// 系统证书缺失或沙箱不可读时回退纯内嵌 Mozilla 根；非移动端返回空串（沿用系统默认路径）。
@When[env == "ohos" || env == "android"]
public func MobileExtraRootCaPem(): String {
    mobileCaMux.lock()
    try {
        if (mobileExtraPemCache == "") {
            let sysPem = probeMobileSystemCaPem()
            if (sysPem != "") {
                mobileExtraPemCache = normalizePemEnding(sysPem) + EmbeddedCaBundle()
            } else {
                mobileExtraPemCache = EmbeddedCaBundle()
            }
        }
        return mobileExtraPemCache
    } finally {
        mobileCaMux.unlock()
    }
}

@When[env != "ohos" && env != "android"]
public func MobileExtraRootCaPem(): String {
    return ""
}

@When[env == "ohos" || env == "android"]
func effectiveEmbeddedRootPem(): String {
    return MobileExtraRootCaPem()
}

@When[env != "ohos" && env != "android"]
func effectiveEmbeddedRootPem(): String {
    return EmbeddedCaBundle()
}

// GetEffectiveCaPem 返回 QUIC 校验生效的 CA bundle：用户自定义池优先在前，
// 内置 Mozilla 根（移动端合并/回退系统根）合并共存。
public func GetEffectiveCaPem(): String {
    let pool = GetGlobalCaPem()
    let emb = effectiveEmbeddedRootPem()
    if (pool == "") {
        return emb
    }
    if (pool.endsWith("\n")) {
        return pool + emb
    }
    return pool + "\n" + emb
}
