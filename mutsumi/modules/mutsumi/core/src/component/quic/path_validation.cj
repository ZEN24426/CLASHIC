package mutsumi_core.component.quic

// RFC 9000 §8.2 路径验证的纯逻辑状态机：只管「本端 token / 是否在等应答 / 是否已验证」，
// 发包与收包由调用方负责，便于单测穷举。
//
// 口径：
//   - 换路径即生成新 token 并清掉已验证态，旧路径的应答不能验证新路径；
//   - 只有「正在等待、长度恰为 8、逐字节相同」的 PATH_RESPONSE 才算验证通过；
//   - 一次只挂一个 challenge：已在等待时不再重复发，重复应答也不改状态。
public class PathValidator {
    public static let TokenSize: Int64 = 8

    private let token: Array<Byte> = Array<Byte>(8, repeat: 0)
    public var pending: Bool = false
    public var validated: Bool = false

    public init() {
    }

    // 换路径时调用；返回本次要放进 PATH_CHALLENGE 的 token（独立拷贝）。
    public func Begin(seed: Int64): Array<Byte> {
        var i: Int64 = 0
        while (i < TokenSize) {
            token[i] = UInt8((seed >> (8 * i)) & 0xff)
            i += 1
        }
        pending = true
        validated = false
        return token.clone()
    }

    public func OnResponse(resp: Array<Byte>): Bool {
        if (!pending || Int64(resp.size) != TokenSize) {
            return false
        }
        var i: Int64 = 0
        while (i < TokenSize) {
            if (resp[i] != token[i]) {
                return false
            }
            i += 1
        }
        pending = false
        validated = true
        return true
    }
}
