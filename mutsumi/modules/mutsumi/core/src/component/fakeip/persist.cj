// Fake-IP 轻量原子持久化：Magic + 版本 + CIDR 子网指纹 + 游标 + 条目 + FNV-1a64 校验。
// 超上限（65536 条 / 8 MiB）、截断、乱码、校验失败或子网不符均安全忽略（返回 None 不抛异常）。
package mutsumi_core.component.fakeip

import mutsumi_base.common.netip
import std.collection.{ArrayList, HashMap}
import std.fs

let fakeIpMagic: Array<Byte> = [77, 70, 73, 80] // "MFIP"
let fakeIpVersion: UInt32 = 1
let fakeIpMaxEntries: Int64 = 65536
let fakeIpMaxFileBytes: Int64 = 8 * 1024 * 1024
let fakeIpMaxHostLen: Int64 = 1024

class FakeIpPersistState {
    let offset: netip.Addr
    let cycle: Bool
    let entries: ArrayList<(String, netip.Addr)>

    init(offset: netip.Addr, cycle: Bool, entries: ArrayList<(String, netip.Addr)>) {
        this.offset = offset
        this.cycle = cycle
        this.entries = entries
    }
}

@OverflowWrapping
func fnv1a64(data: Array<Byte>, end: Int64): UInt64 {
    var h: UInt64 = 14695981039346656037
    for (i in 0..end) {
        h = (h ^ UInt64(data[i])) * 1099511628211
    }
    return h
}

func appendU32(out: ArrayList<Byte>, v: UInt32): Unit {
    out.add(UInt8((v >> 24) & 0xFF))
    out.add(UInt8((v >> 16) & 0xFF))
    out.add(UInt8((v >> 8) & 0xFF))
    out.add(UInt8(v & 0xFF))
}

func appendU64(out: ArrayList<Byte>, v: UInt64): Unit {
    for (shift in [56, 48, 40, 32, 24, 16, 8, 0]) {
        out.add(UInt8((v >> UInt64(shift)) & 0xFF))
    }
}

func encodeFakeIpState(cidr: String, cycle: Bool, offset: netip.Addr, entries: ArrayList<(String, netip.Addr)>): Array<Byte> {
    let out = ArrayList<Byte>()
    for (b in fakeIpMagic) {
        out.add(b)
    }
    appendU32(out, fakeIpVersion)
    let cb = cidr.toArray()
    appendU32(out, UInt32(cb.size))
    for (b in cb) {
        out.add(b)
    }
    out.add(if (cycle) { UInt8(1) } else { UInt8(0) })
    let ob = offset.toString().toArray()
    appendU32(out, UInt32(ob.size))
    for (b in ob) {
        out.add(b)
    }
    let n = if (entries.size > fakeIpMaxEntries) { fakeIpMaxEntries } else { entries.size }
    appendU32(out, UInt32(n))
    for (i in 0..n) {
        let (host, ip) = entries[i]
        let ib = ip.AsSlice()
        out.add(UInt8(ib.size))
        for (b in ib) {
            out.add(b)
        }
        let hb = host.toArray()
        appendU32(out, UInt32(hb.size))
        for (b in hb) {
            out.add(b)
        }
    }
    appendU64(out, fnv1a64(out.toArray(), out.size))
    return out.toArray()
}

class FakeIpCursor {
    let data: Array<Byte>
    let end: Int64
    var pos: Int64 = 0

    init(data: Array<Byte>, end: Int64) {
        this.data = data
        this.end = end
    }

    func u8(): Option<UInt8> {
        if (pos + 1 > end) {
            return None
        }
        let v = data[pos]
        pos += 1
        return Some(v)
    }

    func u32(): Option<Int64> {
        if (pos + 4 > end) {
            return None
        }
        let v = (Int64(data[pos]) << 24) | (Int64(data[pos + 1]) << 16) |
            (Int64(data[pos + 2]) << 8) | Int64(data[pos + 3])
        pos += 4
        return Some(v)
    }

    func bytes(n: Int64): Option<Array<Byte>> {
        if (n < 0 || pos + n > end) {
            return None
        }
        let out = Array<Byte>(n, { i => data[pos + i] })
        pos += n
        return Some(out)
    }

    func text(maxLen: Int64): Option<String> {
        let lenOpt = u32()
        if (lenOpt.isNone()) {
            return None
        }
        let n = lenOpt.getOrThrow()
        if (n < 0 || n > maxLen) {
            return None
        }
        let bOpt = bytes(n)
        if (bOpt.isNone()) {
            return None
        }
        try {
            return String.fromUtf8(bOpt.getOrThrow())
        } catch (_: Exception) {
            return None
        }
    }
}

func validFakeHostBytes(b: Array<Byte>): Bool {
    if (b.size < 1 || b.size > fakeIpMaxHostLen) {
        return false
    }
    for (ch in b) {
        if (ch < 33 || ch > 126) {
            return false
        }
    }
    return true
}

func decodeFakeIpState(data: Array<Byte>, wantCidr: String, ipnet: netip.Prefix): Option<FakeIpPersistState> {
    if (data.size < 4 + 4 + 4 + 1 + 4 + 4 + 8 || data.size > fakeIpMaxFileBytes) {
        return None
    }
    let bodyEnd = data.size - 8
    let wantSum = fnv1a64(data, bodyEnd)
    var gotSum: UInt64 = 0
    for (i in bodyEnd..data.size) {
        gotSum = (gotSum << 8) | UInt64(data[i])
    }
    if (wantSum != gotSum) {
        return None
    }
    let cur = FakeIpCursor(data, bodyEnd)
    for (m in fakeIpMagic) {
        let bOpt = cur.u8()
        if (bOpt.isNone() || bOpt.getOrThrow() != m) {
            return None
        }
    }
    let verOpt = cur.u32()
    if (verOpt.isNone() || UInt32(verOpt.getOrThrow()) != fakeIpVersion) {
        return None
    }
    let cidrOpt = cur.text(128)
    if (cidrOpt.isNone() || cidrOpt.getOrThrow() != wantCidr) {
        return None
    }
    let cycOpt = cur.u8()
    if (cycOpt.isNone() || (cycOpt.getOrThrow() != 0 && cycOpt.getOrThrow() != 1)) {
        return None
    }
    let cycle = cycOpt.getOrThrow() == 1
    let offOpt = cur.text(64)
    if (offOpt.isNone()) {
        return None
    }
    let offAddr = netip.ParseAddr(offOpt.getOrThrow())
    if (offAddr.isNone() || !offAddr.getOrThrow().IsValid() ||
        offAddr.getOrThrow().Is4() != ipnet.addr.Is4()) {
        return None
    }
    let cntOpt = cur.u32()
    if (cntOpt.isNone() || cntOpt.getOrThrow() > fakeIpMaxEntries) {
        return None
    }
    let entries = ArrayList<(String, netip.Addr)>()
    let seenHosts = HashMap<String, Bool>()
    let seenIps = HashMap<netip.Addr, Bool>()
    for (_ in 0..cntOpt.getOrThrow()) {
        let ipLenOpt = cur.u8()
        if (ipLenOpt.isNone()) {
            return None
        }
        let il = Int64(ipLenOpt.getOrThrow())
        if (il != 4 && il != 16) {
            return None
        }
        let ibOpt = cur.bytes(il)
        let hlOpt = cur.u32()
        if (ibOpt.isNone() || hlOpt.isNone()) {
            return None
        }
        let hl = hlOpt.getOrThrow()
        if (hl < 1 || hl > fakeIpMaxHostLen) {
            return None
        }
        let hbOpt = cur.bytes(hl)
        if (hbOpt.isNone()) {
            return None
        }
        let hb = hbOpt.getOrThrow()
        if (!validFakeHostBytes(hb)) {
            return None
        }
        let host = String.fromUtf8(hb)
        let ib = ibOpt.getOrThrow()
        let ip = if (il == 4) {
            netip.AddrFrom4(ib)
        } else {
            netip.AddrFrom16(ib)
        }
        if (!ip.IsValid() || !ipnet.Contains(ip)) {
            continue
        }
        if (seenHosts.contains(host) || seenIps.contains(ip)) {
            continue
        }
        seenHosts[host] = true
        seenIps[ip] = true
        entries.add((host, ip))
    }
    if (cur.pos != cur.end) {
        return None
    }
    return Some(FakeIpPersistState(offAddr.getOrThrow(), cycle, entries))
}

func readFakeIpFileIfSmall(path: String): Option<Array<Byte>> {
    try {
        if (!fs.exists(path)) {
            return None
        }
        let f = fs.File(path, fs.OpenMode.Read)
        var sz: Int64 = -1
        try {
            sz = f.info.size
        } finally {
            f.close()
        }
        if (sz < 0 || sz > fakeIpMaxFileBytes) {
            return None
        }
        return fs.File.readFrom(path)
    } catch (_: Exception) {
        return None
    }
}

func writeFakeIpFileAtomic(path: String, data: Array<Byte>): Option<Exception> {
    if (data.size > fakeIpMaxFileBytes) {
        return Some(Exception("fakeip: state file exceeds size limit"))
    }
    let tmp = "${path}.tmp"
    try {
        let slash = path.lastIndexOf("/")
        if (let Some(i) <- slash) {
            if (i > 0) {
                let dir = path[0..i]
                if (!fs.exists(dir)) {
                    fs.Directory.create(dir, recursive: true)
                }
            }
        }
        let f = fs.File(tmp, fs.OpenMode.Write)
        try {
            f.write(data)
            f.flush()
        } finally {
            f.close()
        }
        fs.rename(tmp, to: path, overwrite: true)
        return None
    } catch (e: Exception) {
        if (fs.exists(tmp)) {
            try {
                fs.remove(tmp)
            } catch (_: Exception) {}
        }
        return Some(e)
    }
}
