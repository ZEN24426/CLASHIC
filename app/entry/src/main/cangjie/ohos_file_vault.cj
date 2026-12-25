package ohos_app_cangjie_entry

import std.fs.{Directory, exists, File, OpenMode, Path, remove, rename}
import clashic_control.{ControlError, FileStorageBackend, ProfileVault}

/**
 * 16 MiB atomic file vault adapter backed by app sandbox filesDir.
 */
public class OhosFileVault {
    public let filesDir: String
    public let vaultDir: String
    public let coreHomeDir: String
    public let activeConfigPath: String
    public let backend: FileStorageBackend
    public let vault: ProfileVault

    public init(filesDir: String) {
        this.filesDir = filesDir
        this.vaultDir = "${filesDir}/clashic_vault"
        this.coreHomeDir = "${filesDir}/clashic_core"
        this.activeConfigPath = "${this.coreHomeDir}/config.yaml"

        ensureDir(this.filesDir)
        ensureDir(this.vaultDir)
        ensureDir(this.coreHomeDir)

        this.backend = FileStorageBackend(this.vaultDir)
        this.vault = ProfileVault(this.backend, maxProfileBytes: ProfileVault.DEFAULT_MAX_PROFILE_BYTES)
    }

    public static func ensureDir(dirPath: String): Unit {
        try {
            let p = Path(dirPath)
            if (!exists(p)) {
                Directory.create(p, recursive: true)
            }
        } catch (_: Exception) {
        }
    }

    public func writeActiveCoreConfig(content: Array<UInt8>): Option<ControlError> {
        ensureDir(this.coreHomeDir)
        let tmpPath = "${this.activeConfigPath}.tmp"
        try {
            let f = File(Path(tmpPath), OpenMode.Write)
            f.write(content)
            f.flush()
            f.close()
            if (exists(Path(this.activeConfigPath))) {
                remove(Path(this.activeConfigPath))
            }
            rename(Path(tmpPath), to: Path(this.activeConfigPath))
            return None
        } catch (ex: Exception) {
            try {
                if (exists(Path(tmpPath))) {
                    remove(Path(tmpPath))
                }
            } catch (_: Exception) {
            }
            return Some(ControlError("CORE_CONFIG_WRITE_ERROR", "Failed to write active config.yaml", detail: ex.message))
        }
    }
}
