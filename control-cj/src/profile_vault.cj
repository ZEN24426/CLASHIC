package clashic_control

import std.collection.HashMap
import std.collection.ArrayList
import std.fs.{File, Path, OpenMode, exists, remove, rename}

/**
 * Abstract storage backend for ProfileVault.
 * Keeps control plane independent from OHOS-only file APIs.
 */
public interface StorageBackend {
    func writeAtomic(key: String, data: Array<UInt8>): Option<ControlError>
    func read(key: String): Option<Array<UInt8>>
    func delete(key: String): Option<ControlError>
    func listKeys(prefix: String): Array<String>
    func contains(key: String): Bool
}

/**
 * In-memory StorageBackend for fast deterministic unit tests.
 */
public class MemoryStorageBackend <: StorageBackend {
    private var entries: HashMap<String, Array<UInt8>> = HashMap<String, Array<UInt8>>()
    public var failNextWrite: Bool = false

    public init() {}

    public func writeAtomic(key: String, data: Array<UInt8>): Option<ControlError> {
        if (this.failNextWrite) {
            this.failNextWrite = false
            return Some(ControlError("STORAGE_WRITE_INJECTED_FAIL", "Injected storage write failure", detail: key))
        }
        let copy = Array<UInt8>(data.size, repeat: 0u8)
        for (i in 0..data.size) {
            copy[i] = data[i]
        }
        this.entries.add(key, copy)
        return None
    }

    public func read(key: String): Option<Array<UInt8>> {
        if (let Some(val) <- this.entries.get(key)) {
            let copy = Array<UInt8>(val.size, repeat: 0u8)
            for (i in 0..val.size) {
                copy[i] = val[i]
            }
            return Some(copy)
        }
        return None
    }

    public func delete(key: String): Option<ControlError> {
        let _ = this.entries.remove(key)
        return None
    }

    public func listKeys(prefix: String): Array<String> {
        let out = ArrayList<String>()
        for ((k, _) in this.entries) {
            if (prefix.isEmpty() || k.startsWith(prefix)) {
                out.add(k)
            }
        }
        return out.toArray()
    }

    public func contains(key: String): Bool {
        return this.entries.contains(key)
    }
}

/**
 * Local filesystem StorageBackend using atomic temp-file + rename.
 * Compatible with Windows host and OHOS native std.fs.
 */
public class FileStorageBackend <: StorageBackend {
    private let baseDir: String
    private var knownKeys: ArrayList<String> = ArrayList<String>()

    public init(baseDir: String) {
        this.baseDir = baseDir
    }

    private func sanitizeKey(key: String): String {
        return key.replace("/", "_").replace("\\", "_").replace("..", "_")
    }

    private func fullPath(key: String): String {
        return "${this.baseDir}/${this.sanitizeKey(key)}"
    }

    public func writeAtomic(key: String, data: Array<UInt8>): Option<ControlError> {
        let targetPath = this.fullPath(key)
        let tempPath = "${targetPath}.tmp"
        try {
            let tmpFile = File(Path(tempPath), OpenMode.Write)
            tmpFile.write(data)
            tmpFile.flush()
            tmpFile.close()
            if (exists(Path(targetPath))) {
                remove(Path(targetPath))
            }
            rename(Path(tempPath), to: Path(targetPath))
            var found = false
            for (k in this.knownKeys) {
                if (k == key) {
                    found = true
                    break
                }
            }
            if (!found) {
                this.knownKeys.add(key)
            }
            return None
        } catch (ex: Exception) {
            try {
                if (exists(Path(tempPath))) {
                    remove(Path(tempPath))
                }
            } catch (_: Exception) {
            }
            return Some(ControlError("STORAGE_FS_WRITE_ERROR", "Atomic file write failed", detail: ex.message))
        }
    }

    public func read(key: String): Option<Array<UInt8>> {
        let targetPath = this.fullPath(key)
        try {
            if (!exists(Path(targetPath))) {
                return None
            }
            return Some(File.readFrom(Path(targetPath)))
        } catch (_: Exception) {
            return None
        }
    }

    public func delete(key: String): Option<ControlError> {
        let targetPath = this.fullPath(key)
        try {
            if (exists(Path(targetPath))) {
                remove(Path(targetPath))
            }
            let next = ArrayList<String>()
            for (k in this.knownKeys) {
                if (k != key) {
                    next.add(k)
                }
            }
            this.knownKeys = next
            return None
        } catch (ex: Exception) {
            return Some(ControlError("STORAGE_FS_DELETE_ERROR", "File delete failed", detail: ex.message))
        }
    }

    public func listKeys(prefix: String): Array<String> {
        let out = ArrayList<String>()
        for (k in this.knownKeys) {
            if (prefix.isEmpty() || k.startsWith(prefix)) {
                out.add(k)
            }
        }
        return out.toArray()
    }

    public func contains(key: String): Bool {
        return exists(Path(this.fullPath(key)))
    }
}

public class TrafficInfo {
    public let uploadBytes: Int64
    public let downloadBytes: Int64
    public let totalBytes: Int64
    public let expireTimestamp: Int64

    public init(uploadBytes!: Int64 = 0, downloadBytes!: Int64 = 0, totalBytes!: Int64 = 0, expireTimestamp!: Int64 = 0) {
        this.uploadBytes = uploadBytes
        this.downloadBytes = downloadBytes
        this.totalBytes = totalBytes
        this.expireTimestamp = expireTimestamp
    }
}

public class ProfileMetadata {
    public let id: String
    public var name: String
    public var sourceUrl: String
    public var sourceKind: String
    public var panelType: String
    public var updatedAtMs: Int64
    public var revision: Int64
    public var byteSize: Int64
    public var traffic: Option<TrafficInfo>

    public init(
        id: String,
        name: String,
        sourceUrl!: String = "",
        sourceKind!: String = "local",
        panelType!: String = "",
        updatedAtMs!: Int64 = 0,
        revision!: Int64 = 1,
        byteSize!: Int64 = 0,
        traffic!: Option<TrafficInfo> = None
    ) {
        this.id = id
        this.name = name
        this.sourceUrl = sourceUrl
        this.sourceKind = sourceKind
        this.panelType = panelType
        this.updatedAtMs = updatedAtMs
        this.revision = revision
        this.byteSize = byteSize
        this.traffic = traffic
    }
}

public class VaultResult {
    public let ok: Bool
    public let error: Option<ControlError>

    public init(ok: Bool, error!: Option<ControlError> = None) {
        this.ok = ok
        this.error = error
    }
}

/**
 * Pure Cangjie local profile vault with zero Harbor restrictions.
 * Supports up to 16 MiB profiles with atomic write semantics.
 */
public class ProfileVault {
    public static let DEFAULT_MAX_PROFILE_BYTES: Int64 = 16 * 1024 * 1024

    private let backend: StorageBackend
    private let maxProfileBytes: Int64
    private var metadataMap: HashMap<String, ProfileMetadata> = HashMap<String, ProfileMetadata>()
    private var orderedIds: ArrayList<String> = ArrayList<String>()
    private var _activeProfileId: Option<String> = None

    public init(backend: StorageBackend, maxProfileBytes!: Int64 = 16 * 1024 * 1024) {
        this.backend = backend
        this.maxProfileBytes = maxProfileBytes
    }

    public prop activeProfileId: Option<String> {
        get() { this._activeProfileId }
    }

    private func contentKey(profileId: String): String {
        return "profile_${profileId}.yaml"
    }

    public func saveProfile(
        id: String,
        name: String,
        content: Array<UInt8>,
        sourceUrl!: String = "",
        sourceKind!: String = "local",
        panelType!: String = "",
        updatedAtMs!: Int64 = 0,
        traffic!: Option<TrafficInfo> = None
    ): VaultResult {
        if (id.isEmpty()) {
            return VaultResult(false, error: Some(ControlError("VAULT_EMPTY_ID", "Profile id cannot be empty")))
        }
        if (content.size == 0) {
            return VaultResult(false, error: Some(ControlError("VAULT_EMPTY_CONTENT", "Profile content cannot be empty", detail: id)))
        }
        if (content.size > this.maxProfileBytes) {
            return VaultResult(
                false,
                error: Some(ControlError(
                    "VAULT_SIZE_EXCEEDED",
                    "Profile content exceeds maximum allowed size",
                    detail: "size=${content.size}, max=${this.maxProfileBytes}"
                ))
            )
        }

        if (let Some(err) <- this.backend.writeAtomic(this.contentKey(id), content)) {
            return VaultResult(false, error: Some(err))
        }

        let existing = this.metadataMap.get(id)
        let nextRev = if (let Some(m) <- existing) { m.revision + 1 } else { 1 }
        let meta = ProfileMetadata(
            id,
            name,
            sourceUrl: sourceUrl,
            sourceKind: sourceKind,
            panelType: panelType,
            updatedAtMs: updatedAtMs,
            revision: nextRev,
            byteSize: content.size,
            traffic: traffic
        )
        if (let None <- existing) {
            this.orderedIds.add(id)
        }
        this.metadataMap.add(id, meta)
        return VaultResult(true)
    }

    public func updateMetadata(
        id: String,
        sourceUrl!: Option<String> = None,
        updatedAtMs!: Option<Int64> = None,
        traffic!: Option<TrafficInfo> = None,
        bumpRevision!: Bool = false
    ): VaultResult {
        if (let Some(meta) <- this.metadataMap.get(id)) {
            if (let Some(u) <- sourceUrl) {
                meta.sourceUrl = u
            }
            if (let Some(ts) <- updatedAtMs) {
                meta.updatedAtMs = ts
            }
            if (let Some(t) <- traffic) {
                meta.traffic = Some(t)
            }
            if (bumpRevision) {
                meta.revision = meta.revision + 1
            }
            return VaultResult(true)
        }
        return VaultResult(false, error: Some(ControlError("VAULT_NOT_FOUND", "Profile metadata not found", detail: id)))
    }

    public func readProfile(id: String): Option<Array<UInt8>> {
        return this.backend.read(this.contentKey(id))
    }

    public func readProfileString(id: String): Option<String> {
        if (let Some(bytes) <- this.readProfile(id)) {
            try {
                return Some(String.fromUtf8(bytes))
            } catch (_: Exception) {
                return None
            }
        }
        return None
    }

    public func getMetadata(id: String): Option<ProfileMetadata> {
        return this.metadataMap.get(id)
    }

    /**
     * FlClash-style optimistic race guard checked immediately before committing a refresh.
     * Returns None when safe to overwrite; returns a structured ControlError if the profile
     * was deleted, its sourceUrl changed, or its revision moved while the download was in flight.
     */
    public func acceptRefresh(
        id: String,
        expectedSourceUrl: Option<String>,
        expectedRevision: Option<Int64>
    ): Option<ControlError> {
        let metaOpt = this.metadataMap.get(id)
        if (let None <- metaOpt) {
            return Some(ControlError(
                "SUB_REFRESH_STALE_ABORTED",
                "Profile was deleted while refresh was in flight; write aborted",
                detail: id
            ))
        }
        let meta = metaOpt.getOrThrow()
        if (let Some(expUrl) <- expectedSourceUrl) {
            if (meta.sourceUrl != expUrl) {
                return Some(ControlError(
                    "SUB_REFRESH_STALE_ABORTED",
                    "Profile source URL changed while refresh was in flight; write aborted",
                    detail: "id=${id}, expected=${expUrl}, actual=${meta.sourceUrl}"
                ))
            }
        }
        if (let Some(expRev) <- expectedRevision) {
            if (meta.revision != expRev) {
                return Some(ControlError(
                    "SUB_REFRESH_STALE_ABORTED",
                    "Profile revision changed while refresh was in flight; write aborted",
                    detail: "id=${id}, expectedRev=${expRev}, actualRev=${meta.revision}"
                ))
            }
        }
        return None
    }

    public func listProfiles(): Array<ProfileMetadata> {
        let out = ArrayList<ProfileMetadata>()
        for (id in this.orderedIds) {
            if (let Some(meta) <- this.metadataMap.get(id)) {
                out.add(meta)
            }
        }
        return out.toArray()
    }

    public func setActive(id: String): VaultResult {
        if (!this.metadataMap.contains(id)) {
            return VaultResult(false, error: Some(ControlError("VAULT_NOT_FOUND", "Cannot activate missing profile", detail: id)))
        }
        this._activeProfileId = Some(id)
        return VaultResult(true)
    }

    public func deleteProfile(id: String): VaultResult {
        if (let Some(err) <- this.backend.delete(this.contentKey(id))) {
            return VaultResult(false, error: Some(err))
        }
        let _ = this.metadataMap.remove(id)
        let next = ArrayList<String>()
        for (existingId in this.orderedIds) {
            if (existingId != id) {
                next.add(existingId)
            }
        }
        this.orderedIds = next
        if (let Some(active) <- this._activeProfileId) {
            if (active == id) {
                this._activeProfileId = None
            }
        }
        return VaultResult(true)
    }
}
