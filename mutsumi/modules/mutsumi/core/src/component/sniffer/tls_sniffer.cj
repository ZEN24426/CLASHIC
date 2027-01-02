package mutsumi_core.component.sniffer

// 对照 mihomo component/sniffer/tls_sniffer.go。
// TLS ClientHello SNI 嗅探：record 头 5B（0x16 / 3.x / 长度）、
// handshake 头 4B（0x01 / 24bit 长度）、逐字段推进直至 server_name (0x00) 扩展。
// Go 的 errNeedAtLeastData{length} 映射为 SniffResult.NeedMore(length)，
// errNotTLS / errNotClientHello / ErrNoClue 一律映射为 SniffResult.Fail。

import mutsumi_base.common.utils.{IntRanges, NewUInt16RangesFromList}
import mutsumi_contract.constant
import mutsumi_contract.constant.sniffer.{Sniffer, SniffResult}
import std.collection.ArrayList

let tlsRecordHeaderLen: Int64 = 5
let tlsHandshakeHeaderLen: Int64 = 4
let tlsRecordTypeHandshake: Byte = 0x16
let tlsHandshakeTypeClientHello: Byte = 0x01
let tlsMaxPlaintext: Int64 = 1 << 14
let tlsMaxClientHelloSize: Int64 = 64 * 1024

public class TLSSniffer <: Sniffer {
    private let base: BaseSniffer

    public init(snifferConfig: SnifferConfig) {
        var ports = snifferConfig.Ports
        if (ports.isEmpty()) {
            ports = NewUInt16RangesFromList(["443"])
        }
        this.base = BaseSniffer(ports, constant.NetWork.TCP)
    }

    public func Protocol(): String {
        return "tls"
    }

    public func SupportNetwork(): constant.NetWork {
        return constant.NetWork.TCP
    }

    public func SupportPort(port: UInt16): Bool {
        return this.base.SupportPort(port)
    }

    public func SniffData(bytes: Array<Byte>): SniffResult {
        return SniffTLS(bytes)
    }
}

public func IsValidTLSVersion(major: Byte, _: Byte): Bool {
    return major == 3
}

// needCheck：长度需求检查的统一状态码。
// 返回 0=数据足够；-1=需求超过 helloSize（永久失败）；n>0=需至少 n 字节。
func needCheck(length: Int64, dSize: Int64, helloSize: Int64): Int64 {
    if (length > helloSize) {
        return -1
    }
    if (dSize < length) {
        return length
    }
    return 0
}

func needResult(st: Int64): Option<SniffResult> {
    if (st == 0) {
        return None
    }
    if (st < 0) {
        return Some(SniffResult.Fail)
    }
    return Some(SniffResult.NeedMore(st))
}

// clientHelloSize：handshake 头 4B + 24bit body 长度。
func clientHelloSize(data: Array<Byte>): Int64 {
    if (data.size < tlsHandshakeHeaderLen) {
        return 0
    }
    let bodyLen = (Int64(data[1]) << 16) | (Int64(data[2]) << 8) | Int64(data[3])
    return tlsHandshakeHeaderLen + bodyLen
}

// 合法 SNI 主机名字节预检（可打印非空白 ASCII，33..126），杜绝非法 UTF-8 / NUL 注入。
func isValidSniBytes(data: Array<Byte>, start: Int64, end: Int64): Bool {
    if (end - start < 1 || end - start > 253) {
        return false
    }
    if (data[start] == UInt8(46) || data[end - 1] == UInt8(46)) { // 首尾点均非法
        return false
    }
    for (i in start..end) {
        let c = data[i]
        if (c < 33 || c > 126) {
            return false
        }
    }
    return true
}

// ReadClientHello：从含 4 字节 handshake 头的 ClientHello 前缀中尽早提取 server_name。
// 对照 Go ReadClientHello（crypto/tls handshake_messages 提取版）。
func ReadClientHello(data: Array<Byte>): SniffResult {
    return ReadClientHelloRange(data, 0, data.size)
}

// ReadClientHelloRange：原地按绝对下标区间 [base, availEnd) 解析 ClientHello，
// 不创建切片视图与中间子数组；返回的 NeedMore(n) 仍以 ClientHello 起点为基准。
func ReadClientHelloRange(data: Array<Byte>, base: Int64, availEnd: Int64): SniffResult {
    if (base < 0 || availEnd > data.size || availEnd < base) {
        return SniffResult.Fail
    }
    let dSize = availEnd - base
    if (dSize == 0) {
        return SniffResult.NeedMore(1)
    }
    if (data[base] != tlsHandshakeTypeClientHello) {
        return SniffResult.Fail
    }
    if (dSize < tlsHandshakeHeaderLen) {
        return SniffResult.NeedMore(tlsHandshakeHeaderLen)
    }

    let bodyLen = (Int64(data[base + 1]) << 16) | (Int64(data[base + 2]) << 8) | Int64(data[base + 3])
    let helloSize = tlsHandshakeHeaderLen + bodyLen
    if (helloSize > tlsMaxClientHelloSize) {
        return SniffResult.Fail
    }

    var offset = tlsHandshakeHeaderLen + 2 + 32 // legacy_version + random
    var st = needCheck(offset + 1, dSize, helloSize)
    if (let Some(r) <- needResult(st)) {
        return r
    }
    let sessionIDLen = Int64(data[base + offset])
    if (sessionIDLen > 32) {
        return SniffResult.Fail
    }
    offset += 1
    st = needCheck(offset + sessionIDLen, dSize, helloSize)
    if (let Some(r) <- needResult(st)) {
        return r
    }
    offset += sessionIDLen

    // cipherSuiteLen 为 uint16 个数，必须为偶数字节数
    st = needCheck(offset + 2, dSize, helloSize)
    if (let Some(r) <- needResult(st)) {
        return r
    }
    let cipherSuiteLen = (Int64(data[base + offset]) << 8) | Int64(data[base + offset + 1])
    if (cipherSuiteLen % 2 == 1 || cipherSuiteLen == 0) {
        return SniffResult.Fail
    }
    offset += 2
    st = needCheck(offset + cipherSuiteLen, dSize, helloSize)
    if (let Some(r) <- needResult(st)) {
        return r
    }
    offset += cipherSuiteLen

    st = needCheck(offset + 1, dSize, helloSize)
    if (let Some(r) <- needResult(st)) {
        return r
    }
    let compressionMethodsLen = Int64(data[base + offset])
    offset += 1
    st = needCheck(offset + compressionMethodsLen, dSize, helloSize)
    if (let Some(r) <- needResult(st)) {
        return r
    }
    offset += compressionMethodsLen

    if (offset == helloSize) {
        return SniffResult.Fail
    }
    st = needCheck(offset + 2, dSize, helloSize)
    if (let Some(r) <- needResult(st)) {
        return r
    }

    let extensionsLength = (Int64(data[base + offset]) << 8) | Int64(data[base + offset + 1])
    offset += 2
    let extensionsEnd = offset + extensionsLength
    if (extensionsEnd != helloSize) {
        return SniffResult.Fail
    }

    while (offset < extensionsEnd) {
        st = needCheck(offset + 4, dSize, helloSize)
        if (let Some(r) <- needResult(st)) {
            return r
        }
        let extension = (UInt32(data[base + offset]) << 8) | UInt32(data[base + offset + 1])
        let length = (Int64(data[base + offset + 2]) << 8) | Int64(data[base + offset + 3])
        offset += 4
        let extensionEnd = offset + length
        if (extensionEnd > extensionsEnd) {
            return SniffResult.Fail
        }

        if (extension == 0x00) { /* extensionServerName */
            if (length < 2) {
                return SniffResult.Fail
            }
            st = needCheck(offset + 2, dSize, helloSize)
            if (let Some(r) <- needResult(st)) {
                return r
            }
            let namesLen = (Int64(data[base + offset]) << 8) | Int64(data[base + offset + 1])
            offset += 2
            let namesEnd = offset + namesLen
            if (namesEnd != extensionEnd) {
                return SniffResult.Fail
            }
            while (offset < namesEnd) {
                st = needCheck(offset + 3, dSize, helloSize)
                if (let Some(r) <- needResult(st)) {
                    return r
                }
                let nameType = data[base + offset]
                let nameLen = (Int64(data[base + offset + 1]) << 8) | Int64(data[base + offset + 2])
                offset += 3
                let nameEnd = offset + nameLen
                if (nameEnd > namesEnd) {
                    return SniffResult.Fail
                }
                st = needCheck(nameEnd, dSize, helloSize)
                if (let Some(r) <- needResult(st)) {
                    return r
                }
                if (nameType == 0) {
                    if (!isValidSniBytes(data, base + offset, base + nameEnd)) {
                        return SniffResult.Fail
                    }
                    let nameStart = base + offset
                    let nameBytes = Array<Byte>(nameLen, { i => data[nameStart + i] })
                    let serverName = try {
                        bytesToString(nameBytes)
                    } catch (_: Exception) {
                        return SniffResult.Fail
                    }
                    return SniffResult.Host(serverName)
                }
                offset = nameEnd
            }
        } else {
            if (extensionEnd == extensionsEnd) {
                // 最后一个扩展：其后不可能再有改变结论的 server_name
                return SniffResult.Fail // errNotTLS
            }
            st = needCheck(extensionEnd, dSize, helloSize)
            if (let Some(r) <- needResult(st)) {
                return r
            }
            offset = extensionEnd
        }
    }

    return SniffResult.Fail // errNotTLS
}

// SniffTLS：跨 TLS record 拼接 ClientHello 并提取 SNI。
// 首条完整 record 直接原地解析（零视图零拷贝），仅跨 record 时启用单一复用拼装缓冲。
public func SniffTLS(b: Array<Byte>): SniffResult {
    var chBuf: Option<ArrayList<Byte>> = None
    var wireOffset: Int64 = 0

    while (true) {
        if (b.size - wireOffset < tlsRecordHeaderLen) {
            return SniffResult.NeedMore(wireOffset + tlsRecordHeaderLen)
        }

        // record 头校验：类型 0x16 + 版本 major 3
        if (b[wireOffset] != tlsRecordTypeHandshake || !IsValidTLSVersion(b[wireOffset + 1], b[wireOffset + 2])) {
            return SniffResult.Fail
        }

        let recordLen = (Int64(b[wireOffset + 3]) << 8) | Int64(b[wireOffset + 4])
        // 初始 ClientHello 为明文，任何受支持 TLS 版本的 record 上限均为 2^14
        if (recordLen > tlsMaxPlaintext || recordLen == 0) {
            return SniffResult.Fail
        }

        let payloadOffset = wireOffset + tlsRecordHeaderLen
        let recordEnd = payloadOffset + recordLen
        var payloadEnd = b.size
        if (payloadEnd > recordEnd) {
            payloadEnd = recordEnd
        }

        if (chBuf.isNone()) {
            match (ReadClientHelloRange(b, payloadOffset, payloadEnd)) {
                case SniffResult.Host(host) =>
                    return SniffResult.Host(host)
                case SniffResult.Fail =>
                    return SniffResult.Fail
                case SniffResult.NeedMore(n) =>
                    if (payloadEnd < recordEnd) {
                        // 将所需 ClientHello 前缀长度换算回 wire 偏移，封顶于本 record 边界
                        var missing = n - (payloadEnd - payloadOffset)
                        let remaining = recordEnd - payloadEnd
                        if (missing > remaining) {
                            missing = remaining
                        }
                        return SniffResult.NeedMore(payloadEnd + missing)
                    }
            }
        }

        var buf = ArrayList<Byte>()
        match (chBuf) {
            case Some(existing) => buf = existing
            case None => ()
        }
        // 第二条起 chBuf 已 Some，上面那段「原地解析」整体被跳过，recordEnd 与 b.size 的
        // 关系不再有人核 ⇒ 对端报一个大 recordLen 而实际只到几个字节时，下面这圈按
        // recordEnd 取值直接越界。这里补回同一把闸：字节不够就是要继续等。
        if (recordEnd > b.size) {
            return SniffResult.NeedMore(recordEnd)
        }
        for (i in payloadOffset..recordEnd) {
            buf.add(b[i])
        }
        if (buf.size > tlsMaxClientHelloSize) {
            return SniffResult.Fail
        }
        chBuf = Some(buf)

        match (ReadClientHello(buf.toArray())) {
            case SniffResult.Host(host) =>
                return SniffResult.Host(host)
            case SniffResult.NeedMore(_) =>
                ()
            case SniffResult.Fail =>
                return SniffResult.Fail
        }
        wireOffset = recordEnd
    }
    throw IllegalStateException("unreachable")
}
