package mutsumi_core.component.quic

// RFC 9001 §5.1/§5.2：QUIC 包保护密钥派生（AES-128-GCM 套件）。
// TLS 握手完成后同样用 HKDF-Expand-Label 从 traffic secret 导出 key/iv/hp。

import std.collection.ArrayList
import std.sync.Mutex

import mutsumi_base.common.crypto.{AES, EvpAead, EvpAeadFamily, hkdfExpand, hkdfExtract, SHA256}
import mutsumi_base.common.pool.{TinySlabPool, CopyArrayToRaw, CopyRawToArray}

@C
foreign func EVP_CIPHER_CTX_new(): CPointer<Unit>

@C
foreign func EVP_CIPHER_CTX_free(ctx: CPointer<Unit>): Unit

@C
foreign func EVP_aes_128_ecb(): CPointer<Unit>

@C
foreign func EVP_aes_192_ecb(): CPointer<Unit>

@C
foreign func EVP_aes_256_ecb(): CPointer<Unit>

@C
foreign func EVP_EncryptInit_ex(ctx: CPointer<Unit>, cipher: CPointer<Unit>, engine: CPointer<Unit>,
    key: CPointer<UInt8>, iv: CPointer<UInt8>): Int32

@C
foreign func EVP_EncryptUpdate(ctx: CPointer<Unit>, out: CPointer<UInt8>, outl: CPointer<Int32>,
    input: CPointer<UInt8>, inl: Int32): Int32

@C
foreign func EVP_CIPHER_CTX_set_padding(ctx: CPointer<Unit>, pad: Int32): Int32

func ecbCipherForKeySize(keyLen: Int64): CPointer<Unit> {
    if (keyLen == 16) {
        return unsafe { EVP_aes_128_ecb() }
    }
    if (keyLen == 24) {
        return unsafe { EVP_aes_192_ecb() }
    }
    if (keyLen == 32) {
        return unsafe { EVP_aes_256_ecb() }
    }
    return CPointer<Unit>()
}

// 复用槽：EVP_CIPHER_CTX 走固定上限的全局对象池（与 evp_aead.cj 同模型），
// 首次借出或算法变化时完整初始化并关闭 padding，之后每次只传 cipher=NULL + key
// 在既有 algctx 上重设密钥（不触发 EVP_CIPHER_CTX_reset，零每包堆分配），再做一次
// 无填充 ECB 的 EVP_EncryptUpdate。池满即 EVP_CIPHER_CTX_free，生命周期有界无泄漏。
class HpEcbSlot {
    let ctx: CPointer<Unit>
    var cipher: CPointer<Unit> = CPointer<Unit>()

    init(ctx: CPointer<Unit>) {
        this.ctx = ctx
    }
}

let hpEcbPoolCap: Int64 = 64
let hpEcbPoolLock = Mutex()
let hpEcbPool = ArrayList<HpEcbSlot>()

func borrowHpEcbSlot(): HpEcbSlot {
    hpEcbPoolLock.lock()
    if (hpEcbPool.size > 0) {
        let idx = hpEcbPool.size - 1
        let slot = hpEcbPool.get(idx).getOrThrow()
        hpEcbPool.remove(idx..(idx + 1))
        hpEcbPoolLock.unlock()
        return slot
    }
    hpEcbPoolLock.unlock()
    return HpEcbSlot(unsafe { EVP_CIPHER_CTX_new() })
}

func releaseHpEcbSlot(slot: HpEcbSlot): Unit {
    hpEcbPoolLock.lock()
    if (hpEcbPool.size < hpEcbPoolCap) {
        hpEcbPool.add(slot)
        hpEcbPoolLock.unlock()
        return
    }
    hpEcbPoolLock.unlock()
    unsafe { EVP_CIPHER_CTX_free(slot.ctx) }
}

func ecbEncryptBlockRaw(slot: HpEcbSlot, cipher: CPointer<Unit>, keyPtr: CPointer<UInt8>,
    inPtr: CPointer<UInt8>, outPtr: CPointer<UInt8>, outLenPtr: CPointer<Int32>): Bool {
    if (slot.ctx.isNull()) {
        return false
    }
    if (slot.cipher.toUIntNative() != cipher.toUIntNative()) {
        let initRc = unsafe { EVP_EncryptInit_ex(slot.ctx, cipher, CPointer<Unit>(), keyPtr, CPointer<UInt8>()) }
        if (initRc != 1) {
            return false
        }
        let padRc = unsafe { EVP_CIPHER_CTX_set_padding(slot.ctx, 0) }
        if (padRc != 1) {
            return false
        }
        slot.cipher = cipher
    } else {
        let rekeyRc = unsafe { EVP_EncryptInit_ex(slot.ctx, CPointer<Unit>(), CPointer<Unit>(), keyPtr, CPointer<UInt8>()) }
        if (rekeyRc != 1) {
            return false
        }
    }
    let updRc = unsafe { EVP_EncryptUpdate(slot.ctx, outPtr, outLenPtr, inPtr, 16) }
    if (updRc != 1) {
        return false
    }
    return unsafe { outLenPtr.read() } == 16
}

// aesEcbEncryptBlockEvp：单块无填充 AES-128/192/256-ECB（供 KAT 测试与复用路径使用）。
public func aesEcbEncryptBlockEvp(key: Array<Byte>, block: Array<Byte>): Option<Array<Byte>> {
    if ((key.size != 16 && key.size != 24 && key.size != 32) || block.size != 16) {
        return None
    }
    let cipher = ecbCipherForKeySize(Int64(key.size))
    if (cipher.isNull()) {
        return None
    }
    let slot = borrowHpEcbSlot()
    if (slot.ctx.isNull()) {
        releaseHpEcbSlot(slot)
        return None
    }
    let meta = TinySlabPool.Borrow()
    try {
        CopyArrayToRaw(key, 0, meta.ptr, Int64(key.size))
        CopyArrayToRaw(block, 0, unsafe { meta.ptr + 32 }, 16)
        let outPtr = unsafe { meta.ptr + 64 }
        let outLenPtr = unsafe { CPointer<Int32>(meta.ptr + 96) }
        if (!ecbEncryptBlockRaw(slot, cipher, meta.ptr, unsafe { meta.ptr + 32 }, outPtr, outLenPtr)) {
            return None
        }
        let out = Array<Byte>(16, repeat: 0)
        CopyRawToArray(outPtr, out, 0, 16)
        return Some(out)
    } finally {
        TinySlabPool.Release(meta)
        releaseHpEcbSlot(slot)
    }
}

// RFC 9001 §5.2 初始盐（QUIC v1）。
public let InitialSaltV1: Array<Byte> = [
    0x38, 0x76, 0x2c, 0xf7, 0xf5, 0x59, 0x34, 0xb3, 0x4d, 0x17,
    0x9a, 0xe6, 0xa4, 0xc8, 0x0c, 0xad, 0xcc, 0xbb, 0x7f, 0x0a
]

public class PacketKeys {
    public let key: Array<Byte>
    public let iv: Array<Byte>
    public let hp: Array<Byte>
    // 每密钥只构造一次：EVP 引擎与头保护 AES 块不再按包重建（热路径降分配）。
    let evpOpt: Option<EvpAead>
    let hpBlock: AES
    let hpCipher: CPointer<Unit>
    // 复用 scratch：调用方须按连接锁串行使用同一 PacketKeys（QUIC 客户端/服务端均如此）。
    let nonceScratch: Array<Byte>
    let sampleScratch: Array<Byte>
    let maskScratch: Array<Byte>
    let aadScratch: Array<Byte>

    public init(key: Array<Byte>, iv: Array<Byte>, hp: Array<Byte>) {
        this.key = key
        this.iv = iv
        this.hp = hp
        this.evpOpt = EvpAead.tryNew(EvpAeadFamily.AesGcm, key)
        this.hpBlock = AES(hp)
        this.hpCipher = ecbCipherForKeySize(Int64(hp.size))
        this.nonceScratch = Array<Byte>(12, repeat: 0)
        this.sampleScratch = Array<Byte>(16, repeat: 0)
        this.maskScratch = Array<Byte>(16, repeat: 0)
        this.aadScratch = Array<Byte>(256, repeat: 0)
    }
}

func writeNonceInto(keys: PacketKeys, packetNumber: Int64): Unit {
    let nonce = keys.nonceScratch
    var i: Int64 = 0
    while (i < Int64(keys.iv.size) && i < Int64(nonce.size)) {
        nonce[i] = keys.iv[i]
        i += 1
    }
    var j: Int64 = 0
    while (j < 8 && j < Int64(nonce.size)) {
        nonce[nonce.size - 1 - j] ^= UInt8((UInt64(packetNumber) >> UInt64(8 * j)) & 0xff)
        j += 1
    }
}

// 从 src[off..off+16] 取样本做头保护掩码，结果落在 keys.maskScratch。
func hpMaskInto(keys: PacketKeys, src: Array<Byte>, off: Int64): Unit {
    var i: Int64 = 0
    while (i < 16) {
        keys.sampleScratch[i] = src[off + i]
        i += 1
    }
    if (!keys.hpCipher.isNull() && tryHpMaskEvp(keys)) {
        return
    }
    keys.hpBlock.encryptBlock(keys.sampleScratch, keys.maskScratch)
}

func tryHpMaskEvp(keys: PacketKeys): Bool {
    let slot = borrowHpEcbSlot()
    if (slot.ctx.isNull()) {
        releaseHpEcbSlot(slot)
        return false
    }
    let meta = TinySlabPool.Borrow()
    try {
        let keyLen = Int64(keys.hp.size)
        CopyArrayToRaw(keys.hp, 0, meta.ptr, keyLen)
        CopyArrayToRaw(keys.sampleScratch, 0, unsafe { meta.ptr + 32 }, 16)
        let outPtr = unsafe { meta.ptr + 64 }
        let outLenPtr = unsafe { CPointer<Int32>(meta.ptr + 96) }
        if (!ecbEncryptBlockRaw(slot, keys.hpCipher, meta.ptr, unsafe { meta.ptr + 32 }, outPtr, outLenPtr)) {
            return false
        }
        CopyRawToArray(outPtr, keys.maskScratch, 0, 16)
        return true
    } finally {
        TinySlabPool.Release(meta)
        releaseHpEcbSlot(slot)
    }
}

// HKDF-Expand-Label（RFC 8446 §7.1；label 自动加 "tls13 " 前缀）。
public func ExpandLabel(secret: Array<Byte>, label: String, length: Int64): Array<Byte> {
    let info = ArrayList<Byte>()
    info.add(UInt8(length >> 8))
    info.add(UInt8(length & 0xff))
    info.add(UInt8(6 + label.toArray().size))
    for (b in "tls13 ".toArray()) {
        info.add(b)
    }
    for (b in label.toArray()) {
        info.add(b)
    }
    info.add(0) // 空 context
    return hkdfExpand(SHA256(), secret, info.toArray(), length)
}

public func KeysFromSecret(secret: Array<Byte>): PacketKeys {
    return PacketKeys(ExpandLabel(secret, "quic key", 16), ExpandLabel(secret, "quic iv", 12),
        ExpandLabel(secret, "quic hp", 16))
}

// InitialClientKeys：RFC 9001 §5.2 客户端初始密钥。
public func InitialClientKeys(dcid: Array<Byte>): PacketKeys {
    let initialSecret = hkdfExtract(SHA256(), InitialSaltV1, dcid)
    let clientSecret = ExpandLabel(initialSecret, "client in", 32)
    return KeysFromSecret(clientSecret)
}

public func InitialServerKeys(dcid: Array<Byte>): PacketKeys {
    let initialSecret = hkdfExtract(SHA256(), InitialSaltV1, dcid)
    let serverSecret = ExpandLabel(initialSecret, "server in", 32)
    return KeysFromSecret(serverSecret)
}

// DecodePacketNumber：RFC 9000 附录 A.3 的包号重建。
public func DecodePacketNumber(length: Int64, largest: Int64, truncated: Int64): Int64 {
    let expected = largest + 1
    let window = Int64(1) << (length * 8)
    let halfWindow = window / 2
    let mask = window - 1
    // Cangjie 无 ~ 运算符：按位取反用 mask ^ -1（旧实现误用 Int64.Max，PN>32767 时高位全错）。
    let candidate = (expected & (mask ^ Int64(-1))) | truncated
    if (candidate <= expected - halfWindow && candidate < (Int64(1) << 62) - window) {
        return candidate + window
    }
    if (candidate > expected + halfWindow && candidate >= window) {
        return candidate - window
    }
    return candidate
}

public func NonceFor(iv: Array<Byte>, packetNumber: Int64): Array<Byte> {
    let nonce = Array<Byte>(iv.size, repeat: 0)
    for (i in 0..iv.size) {
        nonce[i] = iv[i]
    }
    var i: Int64 = 0
    while (i < 8 && i < nonce.size) {
        nonce[nonce.size - 1 - i] ^= UInt8((UInt64(packetNumber) >> UInt64(8 * i)) & 0xff)
        i += 1
    }
    return nonce
}