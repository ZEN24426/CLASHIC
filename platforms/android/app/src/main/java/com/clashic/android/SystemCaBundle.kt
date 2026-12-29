package com.clashic.android

import android.content.Context
import android.os.Build
import android.system.Os
import android.util.Base64
import android.util.Log
import java.io.File
import java.security.KeyStore
import java.security.cert.X509Certificate
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

/**
 * Exports Android system root CA certificates into a single PEM bundle and
 * injects `SSL_CERT_FILE` before native OpenSSL/mutsumi threads start.
 *
 * NOTE: Never use `SSL_CERT_DIR=/apex/com.android.conscrypt/cacerts` because
 * Android cert directories use legacy MD5 `subject_hash_old` symlinks/names
 * which are incompatible with modern OpenSSL SHA-1 hash lookups.
 */
object SystemCaBundle {
    private const val TAG = "CLASHIC"
    private const val PEM_FILE_NAME = "system-cacerts.pem"
    private const val MARKER_FILE_NAME = "system-cacerts.version"
    private val CERT_DIRS = arrayOf(
        "/apex/com.android.conscrypt/cacerts",
        "/system/etc/security/cacerts"
    )
    private val PEM_BLOCK_REGEX = Regex(
        "-----BEGIN CERTIFICATE-----\\s+[A-Za-z0-9+/=\\r\\n]+?-----END CERTIFICATE-----"
    )

    data class Result(
        val ok: Boolean,
        val certCount: Int,
        val cached: Boolean,
        val pemPath: String,
        val error: String = ""
    )

    @Volatile
    private var lastResult: Result? = null

    @Synchronized
    fun ensureInstalled(context: Context): Result {
        val appCtx = context.applicationContext
        val pemFile = File(appCtx.filesDir, PEM_FILE_NAME)
        val markerFile = File(appCtx.filesDir, MARKER_FILE_NAME)
        val expectedMarker = "${Build.FINGERPRINT}|${Build.VERSION.SECURITY_PATCH}"

        if (pemFile.isFile && pemFile.length() > 0L && markerFile.isFile) {
            val savedMarker = runCatching { markerFile.readText(Charsets.UTF_8).trim() }.getOrDefault("")
            if (savedMarker == expectedMarker) {
                val envErr = setSslCertFile(pemFile)
                val cachedCount = lastResult?.takeIf { it.ok }?.certCount ?: countPemBlocks(pemFile)
                val res = Result(
                    ok = envErr.isEmpty(),
                    certCount = cachedCount,
                    cached = true,
                    pemPath = pemFile.absolutePath,
                    error = envErr
                )
                lastResult = res
                return res
            }
        }

        val (pemContent, certCount) = buildPemBundle()
        if (certCount <= 0 || pemContent.isBlank()) {
            val res = Result(
                ok = false,
                certCount = 0,
                cached = false,
                pemPath = pemFile.absolutePath,
                error = "no system CA certificates found"
            )
            lastResult = res
            Log.e(TAG, "ca_bundle_failed: ${res.error}")
            return res
        }

        val writeErr = runCatching {
            val tmpPem = File(appCtx.filesDir, "$PEM_FILE_NAME.tmp")
            tmpPem.writeText(pemContent, Charsets.UTF_8)
            if (!tmpPem.renameTo(pemFile)) {
                tmpPem.copyTo(pemFile, overwrite = true)
                tmpPem.delete()
            }
            val tmpMarker = File(appCtx.filesDir, "$MARKER_FILE_NAME.tmp")
            tmpMarker.writeText(expectedMarker, Charsets.UTF_8)
            if (!tmpMarker.renameTo(markerFile)) {
                tmpMarker.copyTo(markerFile, overwrite = true)
                tmpMarker.delete()
            }
        }.exceptionOrNull()

        if (writeErr != null) {
            val res = Result(
                ok = false,
                certCount = certCount,
                cached = false,
                pemPath = pemFile.absolutePath,
                error = "${writeErr.javaClass.simpleName}: ${writeErr.message}"
            )
            lastResult = res
            Log.e(TAG, "ca_bundle_write_failed: ${res.error}")
            return res
        }

        val envErr = setSslCertFile(pemFile)
        val res = Result(
            ok = envErr.isEmpty(),
            certCount = certCount,
            cached = false,
            pemPath = pemFile.absolutePath,
            error = envErr
        )
        lastResult = res
        Log.i(TAG, "ca_bundle_ready certs=$certCount cached=false ok=${res.ok}")
        return res
    }

    private fun setSslCertFile(pemFile: File): String {
        return runCatching {
            Os.setenv("SSL_CERT_FILE", pemFile.absolutePath, true)
            ""
        }.getOrElse { e ->
            Log.e(TAG, "setenv SSL_CERT_FILE failed: ${e.message}")
            "${e.javaClass.simpleName}: ${e.message}"
        }
    }

    private fun buildPemBundle(): Pair<String, Int> {
        val fromTmf = runCatching { collectFromTrustManagerFactory() }.getOrElse { e ->
            Log.w(TAG, "TrustManagerFactory CA export failed, falling back to cert dirs: ${e.message}")
            emptyList()
        }
        if (fromTmf.isNotEmpty()) {
            return fromTmf.joinToString(separator = "\n", postfix = "\n") to fromTmf.size
        }
        val fromDirs = collectFromCertDirs()
        return if (fromDirs.isNotEmpty()) {
            fromDirs.joinToString(separator = "\n", postfix = "\n") to fromDirs.size
        } else {
            "" to 0
        }
    }

    private fun collectFromTrustManagerFactory(): List<String> {
        val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
        tmf.init(null as KeyStore?)
        val blocks = LinkedHashSet<String>()
        for (tm in tmf.trustManagers) {
            val xtm = tm as? X509TrustManager ?: continue
            val issuers: Array<X509Certificate> = xtm.acceptedIssuers ?: continue
            for (cert in issuers) {
                val b64 = Base64.encodeToString(cert.encoded, Base64.NO_WRAP)
                val sb = StringBuilder(b64.length + 80)
                sb.append("-----BEGIN CERTIFICATE-----\n")
                var i = 0
                while (i < b64.length) {
                    val end = minOf(i + 64, b64.length)
                    sb.append(b64, i, end).append('\n')
                    i = end
                }
                sb.append("-----END CERTIFICATE-----")
                blocks.add(sb.toString())
            }
        }
        return blocks.toList()
    }

    private fun collectFromCertDirs(): List<String> {
        val blocks = LinkedHashSet<String>()
        for (dirPath in CERT_DIRS) {
            val dir = File(dirPath)
            if (!dir.isDirectory) continue
            val files = dir.listFiles() ?: continue
            for (f in files) {
                if (!f.isFile || !f.canRead()) continue
                val text = runCatching { f.readText(Charsets.UTF_8) }.getOrNull() ?: continue
                for (m in PEM_BLOCK_REGEX.findAll(text)) {
                    blocks.add(m.value.replace("\r\n", "\n").trim())
                }
            }
        }
        return blocks.toList()
    }

    private fun countPemBlocks(pemFile: File): Int {
        return runCatching {
            pemFile.useLines(Charsets.UTF_8) { lines ->
                lines.count { it.trim() == "-----BEGIN CERTIFICATE-----" }
            }
        }.getOrDefault(0)
    }
}
