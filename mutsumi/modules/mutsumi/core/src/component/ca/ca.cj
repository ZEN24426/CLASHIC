package mutsumi_core.component.ca

import std.fs.{File, Path, exists}
import std.sync.Mutex

// 全局自定义 CA 内存 PEM 池硬上限（4 MiB，防 OOM）。
public let MAX_GLOBAL_CA_PEM_BYTES: Int64 = 4 * 1024 * 1024

private let PEM_CERT_BEGIN: String = "-----BEGIN CERTIFICATE-----"

private let poolMutex = Mutex()
private var poolPem: String = ""
private var poolBytes: Int64 = 0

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

private let embeddedMux = Mutex()
private var embeddedBundle: String = ""

// EmbeddedCaBundle 返回内置 Mozilla 根证书池拼接串（进程内惰性拼接一次，只读复用）。
public func EmbeddedCaBundle(): String {
    embeddedMux.lock()
    try {
        if (embeddedBundle == "") {
            let sb = StringBuilder()
            for (pem in EmbeddedMozillaCAPem) {
                sb.append(pem)
                sb.append("\n")
            }
            embeddedBundle = sb.toString()
        }
        return embeddedBundle
    } finally {
        embeddedMux.unlock()
    }
}

// GetEffectiveCaPem 返回 QUIC 校验生效的 CA bundle：用户自定义池优先在前，
// 内置 Mozilla 池合并共存（自定义池为空时即纯内置兜底）。
// 与 GetGlobalCaPem 的区别：后者只反映 tls: 自定义面，供非 QUIC 路径沿用原语义。
public func GetEffectiveCaPem(): String {
    let pool = GetGlobalCaPem()
    let emb = EmbeddedCaBundle()
    if (pool == "") {
        return emb
    }
    if (pool.endsWith("\n")) {
        return pool + emb
    }
    return pool + "\n" + emb
}

