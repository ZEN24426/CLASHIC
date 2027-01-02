package mortis_ctl.embed

import raana_pal as raana
import mutsumi_core.engine.EngineInstance

// Exact 64-bit C ABI layout matching CLASHIC/app/entry/src/main/cpp/include/mutsumi_embed.h
@C
public struct MutsumiOptions {
    public var abi_version: UInt32 = 1
    public var _pad: UInt32 = 0
    public var home_dir: CString = CString(CPointer<UInt8>())
    public var ca_pem: CString = CString(CPointer<UInt8>())
    public var low_memory: Int32 = 0
    public var lenient_mode: Int32 = 0
    public var protect_fd_cb: CFunc<(Int32, CPointer<Unit>) -> Int32> = unsafe { CFunc<(Int32, CPointer<Unit>) -> Int32>(CPointer<Unit>()) }
    public var packet_write_cb: CFunc<(CPointer<UInt8>, UInt32, CPointer<Unit>) -> Int32> = unsafe { CFunc<(CPointer<UInt8>, UInt32, CPointer<Unit>) -> Int32>(CPointer<Unit>()) }
    public var log_cb: CFunc<(Int32, CString, CPointer<Unit>) -> Unit> = unsafe { CFunc<(Int32, CString, CPointer<Unit>) -> Unit>(CPointer<Unit>()) }
    public var user_ctx: CPointer<Unit> = CPointer<Unit>()
}

private func readYamlBytes(yaml: CPointer<UInt8>, len: UInt32): Array<Byte> {
    if (yaml.isNull() || len == 0) {
        return Array<Byte>(0, repeat: 0)
    }
    let n = Int64(len)
    let out = Array<Byte>(n, repeat: 0)
    var i: Int64 = 0
    while (i < n) {
        out[i] = unsafe { (yaml + i).read() }
        i += 1
    }
    return out
}

@C
public func mutsumi_cj_create(opts: CPointer<MutsumiOptions>): Int64 {
    var home = ""
    var lowMem = false
    var lenient = false
    if (!opts.isNull()) {
        let o = unsafe { opts.read() }
        if (!o.home_dir.isNull()) {
            home = o.home_dir.toString()
        }
        lowMem = o.low_memory != 0
        lenient = o.lenient_mode != 0
        let pCb = o.protect_fd_cb
        let lCb = o.log_cb
        let uCtx = o.user_ctx
        if (!unsafe { CPointer<Unit>(pCb) }.isNull()) {
            raana.setProtectFdHook({ fd: Int32 =>
                return unsafe { pCb(fd, uCtx) } != 0
            })
        }
        if (!unsafe { CPointer<Unit>(lCb) }.isNull()) {
            raana.setLogHook({ level: Int32, msg: String =>
                let cs = unsafe { LibC.mallocCString(msg) }
                unsafe { lCb(level, cs, uCtx) }
                unsafe { LibC.free(cs) }
            })
        }
    }
    let s = createSession(homeDir: home, lowMemory: lowMem, lenientMode: lenient)
    return s.id
}

@C
public func mutsumi_cj_start(id: Int64, yaml: CPointer<UInt8>, len: UInt32, epoch: Int64): Int32 {
    match (getSession(id)) {
        case Some(s) => return s.start(readYamlBytes(yaml, len), epoch)
        case None => return -1
    }
}

@C
public func mutsumi_cj_reload(id: Int64, yaml: CPointer<UInt8>, len: UInt32, epoch: Int64): Int32 {
    match (getSession(id)) {
        case Some(s) => return s.reload(readYamlBytes(yaml, len), epoch)
        case None => return -1
    }
}

@C
public func mutsumi_cj_stop(id: Int64, epoch: Int64, timeoutMs: Int32): Int32 {
    match (getSession(id)) {
        case Some(s) => return s.stop(epoch, timeoutMs)
        case None => return -1
    }
}

@C
public func mutsumi_cj_destroy(id: Int64): Unit {
    match (removeSession(id)) {
        case Some(s) => s.destroy()
        case None => ()
    }
}

@C
public func mutsumi_cj_attach_tun_fd(id: Int64, fd: Int32, mtu: Int32, epoch: Int64): Int32 {
    match (getSession(id)) {
        case Some(s) => return s.attachTunFd(fd, mtu, epoch)
        case None => return -1
    }
}

@C
public func mutsumi_cj_push_packet(id: Int64, buf: CPointer<UInt8>, len: UInt32): Int32 {
    if (buf.isNull()) {
        return -3
    }
    match (getSession(id)) {
        case Some(s) => return s.pushPacket(len)
        case None => return -1
    }
}

@C
public func mutsumi_cj_on_network_changed(id: Int64): Int32 {
    match (getSession(id)) {
        case Some(s) => return s.onNetworkChanged()
        case None => return -1
    }
}

@C
public func mutsumi_cj_status_json(id: Int64): CString {
    let text = match (getSession(id)) {
        case Some(s) => s.statusJson()
        case None => "{\"state\":\"missing\"}"
    }
    return unsafe { LibC.mallocCString(text) }
}

@C
public func mutsumi_cj_free_str(ptr: CString): Unit {
    if (!ptr.isNull()) {
        unsafe { LibC.free(ptr) }
    }
}

@C
public func mutsumi_cj_set_dns_servers(csv: CString): Int32 {
    if (csv.isNull()) {
        raana.clearSystemDnsServers()
        EngineInstance.Default().DnsState().ClearServers()
        return 0
    }
    let text = csv.toString().trimAscii()
    if (text.size == 0) {
        raana.clearSystemDnsServers()
        EngineInstance.Default().DnsState().ClearServers()
        return 0
    }
    let trimmed = text.split(",")
    raana.setSystemDnsServers(trimmed)
    EngineInstance.Default().DnsState().SetServers(trimmed)
    return 0
}
