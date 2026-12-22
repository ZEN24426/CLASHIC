package clashic.kernel

import kernel_api.isValidEpoch

/**
 * 受检停止纪元校验（原 vpn/CoreStop.ts isValidStopEpoch）。
 * 0 或无前导零的 1..2^64-1 十进制串。
 */
public func isValidStopEpoch(value: String): Bool {
    return isValidEpoch(value)
}

/** '0' 与 '9' 的 ASCII 码。String.toArray() 产出 UTF-8 字节。 */
let DIGIT_MIN: UInt8 = 48
let DIGIT_MAX: UInt8 = 57

/**
 * 健康检查纪元校验（原 runtime/CoreHealthNative.ets 的
 * `^(0|[1-9][0-9]{0,19})$`）。0 或 1..20 位无前导零十进制串。
 */
public func isValidHealthEpoch(value: String): Bool {
    if (value == "0") {
        return true
    }
    let chars = value.toArray()
    if (chars.size < 1 || chars.size > 20) {
        return false
    }
    if (chars[0] == DIGIT_MIN) {
        return false
    }
    for (c in chars) {
        if (c < DIGIT_MIN || c > DIGIT_MAX) {
            return false
        }
    }
    return true
}

/** 健康检查参数域（原 CoreHealthNative.check 的守卫）。 */
public let HEALTH_GROUP_MIN: Int64 = 0
public let HEALTH_GROUP_MAX: Int64 = 255
public let HEALTH_TIMEOUT_MIN_MS: Int64 = 1
public let HEALTH_TIMEOUT_MAX_MS: Int64 = 60000
