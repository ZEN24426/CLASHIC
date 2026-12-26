package ohos_app_cangjie_entry

import std.sync.Mutex
import std.time.DateTime
import ohos.ark_interop.{JSCallInfo, JSContext, JSModule, JSObject}
import clashic_control.{
    ControlError,
    ImportPayloadKind,
    ImportPayloadParser,
    ProfileMetadata,
    ProxySelectionState,
    ReadmeSubscriptionService,
    SubscriptionEngine,
    TrafficInfo,
    VpnAdapterResult,
    VpnRuntimeAdapter,
    VpnSessionMachine,
    VpnTransitionResult
}

/**
 * Thin adapter wired by ArkTS host callbacks in Phase B; zero direct C++ coupling in Phase A.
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

private class ControlRuntime {
    public let fileVault: OhosFileVault
    public let http: OhosHttpTransport
    public let subEngine: SubscriptionEngine
    public let readmeService: ReadmeSubscriptionService
    public let vpnMachine: VpnSessionMachine
    public let selectionState: ProxySelectionState
    public var lastErrorText: String = ""

    public init(filesDir: String) {
        this.fileVault = OhosFileVault(filesDir)
        this.http = OhosHttpTransport()
        this.subEngine = SubscriptionEngine(this.http)
        this.readmeService = ReadmeSubscriptionService(this.http, subscriptionEngine: Some(this.subEngine))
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

private func ensureProfileId(rawName: String, prefix: String): String {
    let _ = rawName
    return "${prefix}-${nowMs()}"
}

private func strArg(call: JSCallInfo, idx: Int64, fallback: String): String {
    if (call.count > idx) {
        let v = call[idx]
        if (v.isString()) {
            return v.toString()
        }
    }
    return fallback
}

private func intArg(call: JSCallInfo, idx: Int64, fallback: Int64): Int64 {
    if (call.count > idx) {
        let v = call[idx]
        if (v.isNumber()) {
            return Int64(v.toNumber())
        }
    }
    return fallback
}

private func boolArg(call: JSCallInfo, idx: Int64, fallback: Bool): Bool {
    if (call.count > idx) {
        let v = call[idx]
        if (v.isBoolean()) {
            return v.toBoolean()
        }
    }
    return fallback
}

/**
 * Pure Cangjie ArkInterop facade registered as "clashicControl".
 * Exposes lock-free control-cj operations to existing ArkTS UI without altering layouts.
 */
public class ClashicControlFacade {
    private static let mutex: Mutex = Mutex()
    private static var runtime: Option<ControlRuntime> = None

    private static func getRuntime(): Option<ControlRuntime> {
        mutex.lock()
        let rt = runtime
        mutex.unlock()
        return rt
    }

    private static func notInitJson(): String {
        return "{\"ok\":false,\"error\":{\"code\":\"CONTROL_NOT_INITIALIZED\",\"message\":\"Call clashicControl.init(filesDir) first\",\"detail\":\"\"}}"
    }

    private static func initFacade(filesDir: String): String {
        mutex.lock()
        let rt = ControlRuntime(filesDir)
        runtime = Some(rt)
        mutex.unlock()
        return "{\"ok\":true,\"snapshot\":${snapshotJson(rt)}}"
    }

    public static let _registered: Bool = { =>
        JSModule.registerModule("clashicControl") { ctx: JSContext, exports: JSObject =>
            exports["init"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                let filesDir = strArg(call, 0, "")
                if (filesDir.isEmpty()) {
                    return fnCtx.string("{\"ok\":false,\"error\":{\"code\":\"INVALID_FILES_DIR\",\"message\":\"filesDir must not be empty\",\"detail\":\"\"}}").toJSValue()
                }
                return fnCtx.string(initFacade(filesDir)).toJSValue()
            }.toJSValue()

            exports["getSnapshot"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                let _ = call
                if (let Some(rt) <- getRuntime()) {
                    return fnCtx.string(snapshotJson(rt)).toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["beginStart"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let profileId = strArg(call, 0, "")
                    let runId = rt.vpnMachine.beginStart(profileId)
                    return fnCtx.string("{\"ok\":${rt.vpnMachine.isRunCurrent(runId)},\"runId\":${runId},\"state\":\"${rt.vpnMachine.state.toString()}\",\"error\":${errorJson(rt.vpnMachine.lastError)}}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["markTunReady"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let runId = intArg(call, 0, 0)
                    let tunFd = Int32(intArg(call, 1, -1))
                    return fnCtx.string(transitionJson(rt.vpnMachine.markTunReady(runId, tunFd))).toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["markCoreStarting"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let runId = intArg(call, 0, 0)
                    return fnCtx.string(transitionJson(rt.vpnMachine.markCoreStarting(runId))).toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["completeCoreStart"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let runId = intArg(call, 0, 0)
                    let profileId = strArg(call, 1, "")
                    let tunFd = Int32(intArg(call, 2, -1))
                    return fnCtx.string(transitionJson(rt.vpnMachine.completeCoreStart(runId, profileId, tunFd: tunFd))).toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["failTransition"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let runId = intArg(call, 0, 0)
                    let code = strArg(call, 1, "VPN_ERROR")
                    let msg = strArg(call, 2, "VPN transition failed")
                    let detail = strArg(call, 3, "")
                    let err = ControlError(code, msg, detail: detail)
                    rt.lastErrorText = err.toDisplayString()
                    return fnCtx.string(transitionJson(rt.vpnMachine.failTransition(runId, err))).toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["stopVpn"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                let _ = call
                if (let Some(rt) <- getRuntime()) {
                    let _ = rt.selectionState.cancelDelayTests()
                    return fnCtx.string(transitionJson(rt.vpnMachine.stop())).toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["handleWatchdogTimeout"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let reason = strArg(call, 0, "watchdog timeout")
                    return fnCtx.string(transitionJson(rt.vpnMachine.handleWatchdogTimeout(reason))).toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["reconcileVpnState"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let running = boolArg(call, 0, false)
                    let activeId = strArg(call, 1, "")
                    let optId: Option<String> = if (activeId.isEmpty()) { None } else { Some(activeId) }
                    rt.vpnMachine.reconcile(running, optId)
                    return fnCtx.string(snapshotJson(rt)).toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["switchProfile"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let targetId = strArg(call, 0, "")
                    let autoRollback = boolArg(call, 1, true)
                    let keepSelection = boolArg(call, 2, true)
                    let _ = rt.selectionState.cancelDelayTests()
                    let res = rt.vpnMachine.switchProfile(
                        targetId,
                        autoRollback: autoRollback,
                        keepSelectionOnFailure: keepSelection
                    )
                    if (let Some(e) <- res.error) {
                        rt.lastErrorText = e.toDisplayString()
                    }
                    return fnCtx.string(transitionJson(res)).toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["listProfiles"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                let _ = call
                if (let Some(rt) <- getRuntime()) {
                    return fnCtx.string(profilesListJson(rt)).toJSValue()
                }
                return fnCtx.string("[]").toJSValue()
            }.toJSValue()

            exports["deleteProfile"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let id = strArg(call, 0, "")
                    let delRes = rt.fileVault.vault.deleteProfile(id)
                    return fnCtx.string("{\"ok\":${delRes.ok},\"error\":${errorJson(delRes.error)}}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["parseAndImportPayload"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let rawText = strArg(call, 0, "")
                    let name = strArg(call, 1, "Imported Profile")
                    let parsed = ImportPayloadParser.parse(rawText)
                    if (!parsed.ok) {
                        if (let Some(e) <- parsed.error) {
                            rt.lastErrorText = e.toDisplayString()
                        }
                        return fnCtx.string("{\"ok\":false,\"error\":${errorJson(parsed.error)}}").toJSValue()
                    }
                    let kind = parsed.kind.getOrThrow()
                    let profileId = ensureProfileId(name, "imp")
                    if (kind == ImportPayloadKind.RemoteSubscription) {
                        let fetched = rt.subEngine.refreshProfile(
                            rt.fileVault.vault,
                            profileId,
                            name,
                            parsed.subscriptionUrl,
                            updatedAtMs: nowMs(),
                            sourceKind: parsed.sourceLabel
                        )
                        if (!fetched.ok) {
                            if (let Some(e) <- fetched.error) {
                                rt.lastErrorText = e.toDisplayString()
                            }
                            return fnCtx.string("{\"ok\":false,\"kind\":\"RemoteSubscription\",\"redirectCount\":${fetched.redirectCount},\"error\":${errorJson(fetched.error)}}").toJSValue()
                        }
                        let _ = rt.fileVault.vault.setActive(profileId)
                        let _ = rt.fileVault.writeActiveCoreConfig(fetched.body)
                        return fnCtx.string("{\"ok\":true,\"kind\":\"RemoteSubscription\",\"profileId\":\"${jsonEscape(profileId)}\",\"redirectCount\":${fetched.redirectCount},\"byteSize\":${fetched.byteSize},\"traffic\":${trafficJson(fetched.traffic)}}").toJSValue()
                    }
                    let bytes = parsed.yamlContent.toArray()
                    let saveRes = rt.fileVault.vault.saveProfile(
                        profileId,
                        name,
                        bytes,
                        sourceKind: parsed.sourceLabel,
                        updatedAtMs: nowMs()
                    )
                    if (!saveRes.ok) {
                        return fnCtx.string("{\"ok\":false,\"kind\":\"${kind.toString()}\",\"error\":${errorJson(saveRes.error)}}").toJSValue()
                    }
                    let _ = rt.fileVault.vault.setActive(profileId)
                    let _ = rt.fileVault.writeActiveCoreConfig(bytes)
                    return fnCtx.string("{\"ok\":true,\"kind\":\"${kind.toString()}\",\"profileId\":\"${jsonEscape(profileId)}\",\"byteSize\":${bytes.size},\"nodeCount\":${parsed.nodeCount},\"decodedFromBase64\":${parsed.decodedFromBase64}}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["importRawFileBytes"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    if (call.count < 1 || !call[0].isArrayBuffer()) {
                        return fnCtx.string("{\"ok\":false,\"error\":{\"code\":\"INVALID_BYTES\",\"message\":\"First argument must be an ArrayBuffer\",\"detail\":\"\"}}").toJSValue()
                    }
                    let bytes = call[0].asArrayBuffer().toUInt8Array()
                    let name = strArg(call, 1, "Imported File")
                    let profileId = ensureProfileId(name, "file")
                    let saveRes = rt.fileVault.vault.saveProfile(
                        profileId,
                        name,
                        bytes,
                        sourceKind: "file",
                        updatedAtMs: nowMs()
                    )
                    if (!saveRes.ok) {
                        return fnCtx.string("{\"ok\":false,\"error\":${errorJson(saveRes.error)}}").toJSValue()
                    }
                    let _ = rt.fileVault.vault.setActive(profileId)
                    let _ = rt.fileVault.writeActiveCoreConfig(bytes)
                    return fnCtx.string("{\"ok\":true,\"profileId\":\"${jsonEscape(profileId)}\",\"byteSize\":${bytes.size}}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["readmeLoginAndImport"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let origin = strArg(call, 0, "")
                    let email = strArg(call, 1, "")
                    let password = strArg(call, 2, "")
                    let name = strArg(call, 3, "README Subscription")
                    let profileId = ensureProfileId(name, "readme")
                    let res = rt.readmeService.loginAndImportToVault(
                        rt.fileVault.vault,
                        profileId,
                        name,
                        origin,
                        email,
                        password,
                        updatedAtMs: nowMs()
                    )
                    if (!res.ok) {
                        if (let Some(e) <- res.error) {
                            rt.lastErrorText = e.toDisplayString()
                        }
                        return fnCtx.string("{\"ok\":false,\"panelType\":\"${jsonEscape(res.panelType)}\",\"redirectCount\":${res.redirectCount},\"error\":${errorJson(res.error)}}").toJSValue()
                    }
                    return fnCtx.string("{\"ok\":true,\"profileId\":\"${jsonEscape(res.profileId)}\",\"panelType\":\"${jsonEscape(res.panelType)}\",\"redirectCount\":${res.redirectCount},\"byteSize\":${res.byteSize},\"traffic\":${trafficJson(res.traffic)}}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["refreshProfile"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let profileId = strArg(call, 0, "")
                    let res = rt.readmeService.refreshExisting(rt.fileVault.vault, profileId, updatedAtMs: nowMs())
                    if (!res.ok) {
                        if (let Some(e) <- res.error) {
                            rt.lastErrorText = e.toDisplayString()
                        }
                        return fnCtx.string("{\"ok\":false,\"profileId\":\"${jsonEscape(profileId)}\",\"redirectCount\":${res.redirectCount},\"error\":${errorJson(res.error)}}").toJSValue()
                    }
                    return fnCtx.string("{\"ok\":true,\"profileId\":\"${jsonEscape(res.profileId)}\",\"panelType\":\"${jsonEscape(res.panelType)}\",\"redirectCount\":${res.redirectCount},\"byteSize\":${res.byteSize},\"traffic\":${trafficJson(res.traffic)}}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["optimisticSelectProxy"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let group = strArg(call, 0, "")
                    let proxy = strArg(call, 1, "")
                    let prev = rt.selectionState.optimisticSelect(group, proxy)
                    return fnCtx.string("{\"ok\":true,\"group\":\"${jsonEscape(group)}\",\"selected\":\"${jsonEscape(proxy)}\",\"previous\":\"${jsonEscape(prev)}\"}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["confirmSelectProxy"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let group = strArg(call, 0, "")
                    let proxy = strArg(call, 1, "")
                    let optProxy: Option<String> = if (proxy.isEmpty()) { None } else { Some(proxy) }
                    rt.selectionState.confirmSelection(group, proxyName: optProxy)
                    return fnCtx.string("{\"ok\":true,\"group\":\"${jsonEscape(group)}\"}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["rollbackSelectProxy"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let group = strArg(call, 0, "")
                    let reverted = rt.selectionState.rollbackSelection(group)
                    return fnCtx.string("{\"ok\":true,\"group\":\"${jsonEscape(group)}\",\"selected\":${optStrJson(reverted)}}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["nextDelayGeneration"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                let _ = call
                if (let Some(rt) <- getRuntime()) {
                    let gen = rt.selectionState.nextDelayTestGeneration()
                    return fnCtx.string("{\"ok\":true,\"generation\":${gen}}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["cancelDelayTests"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                let _ = call
                if (let Some(rt) <- getRuntime()) {
                    let gen = rt.selectionState.cancelDelayTests()
                    return fnCtx.string("{\"ok\":true,\"generation\":${gen}}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["clearError"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                let _ = call
                if (let Some(rt) <- getRuntime()) {
                    rt.lastErrorText = ""
                    return fnCtx.string(snapshotJson(rt)).toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["getProfileContent"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                if (let Some(rt) <- getRuntime()) {
                    let profileId = strArg(call, 0, "")
                    if (profileId.isEmpty()) {
                        return fnCtx.string("{\"ok\":false,\"error\":{\"code\":\"VAULT_EMPTY_ID\",\"message\":\"Profile id must not be empty\",\"detail\":\"\"}}").toJSValue()
                    }
                    if (let Some(text) <- rt.fileVault.vault.readProfileString(profileId)) {
                        return fnCtx.string("{\"ok\":true,\"profileId\":\"${jsonEscape(profileId)}\",\"byteSize\":${text.size},\"content\":\"${jsonEscape(text)}\"}").toJSValue()
                    }
                    return fnCtx.string("{\"ok\":false,\"profileId\":\"${jsonEscape(profileId)}\",\"error\":{\"code\":\"VAULT_NOT_FOUND\",\"message\":\"Profile content not found\",\"detail\":\"${jsonEscape(profileId)}\"}}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            exports["getActiveProfilePath"] = ctx.function { fnCtx: JSContext, call: JSCallInfo =>
                let _ = call
                if (let Some(rt) <- getRuntime()) {
                    let activeId = optStrJson(rt.vpnMachine.activeProfileId)
                    return fnCtx.string("{\"ok\":true,\"activeProfileId\":${activeId},\"activeConfigPath\":\"${jsonEscape(rt.fileVault.activeConfigPath)}\",\"coreHomeDir\":\"${jsonEscape(rt.fileVault.coreHomeDir)}\",\"vaultDir\":\"${jsonEscape(rt.fileVault.vaultDir)}\"}").toJSValue()
                }
                return fnCtx.string(notInitJson()).toJSValue()
            }.toJSValue()

            ctx.global["clashicControl"] = exports.toJSValue()
        }
        true
    }()
}
