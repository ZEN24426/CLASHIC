package clashic.kernel

import kernel_api.InspectionResult

/**
 * 离线检查结果的固定结构契约（原 subscription/InspectionShape.ts）。
 *
 * 七十类计数加一个健康分组索引。索引由内核按受控分组集合的
 * UTF-8 字节序产生；绝不来自节点的地区、分组名或分组在文档中的位置。
 * 只有分组类型计数证明存在可健康检查分组的完整结构化结果，
 * 才能携带非负索引。
 */

/** 文档没有受控分组、或结果本身不符合固定结构契约时的返回值。 */
public let NO_HEALTH_GROUP: Int64 = -1

/** 离线检查返回恰七十项类别计数加一个健康分组索引。 */
public func validInspection(value: InspectionResult): Bool {
    if (value.code < 0 || value.code > 7) {
        return false
    }
    let c = value.counts
    if (c.size != 70) {
        return false
    }
    let healthOpt = value.health
    if (healthOpt.isNone()) {
        return false
    }
    let health = healthOpt.getOrThrow()
    if (health < NO_HEALTH_GROUP || health > 255) {
        return false
    }
    for (v in c) {
        if (v < 0 || v > 10000) {
            return false
        }
    }
    var ruleTotal: Int64 = 0
    var i = 32
    while (i < 70) {
        ruleTotal += c[i]
        i += 1
    }
    if (!(c[3] <= c[0] && c[7] + c[8] + c[9] + c[10] == c[5] &&
        c[11] + c[12] + c[13] + c[14] == c[5] &&
        c[15] + c[16] + c[17] + c[18] == c[5] &&
        c[20] <= c[19] && c[21] <= c[19] && c[23] <= c[5] &&
        c[24] + c[25] + c[26] == c[7] &&
        c[27] + c[28] + c[29] + c[30] + c[31] == c[1] && ruleTotal == c[2])) {
        return false
    }
    let healthGroups = c[28] + c[29]
    if (health == NO_HEALTH_GROUP) {
        return healthGroups == 0 || value.code != 7
    }
    return value.code == 7 && healthGroups >= 1
}

/**
 * 随启动请求发送的索引；结果无法给出可健康检查分组时为 NO_HEALTH_GROUP。
 * 调用方不得在缺失时用自己的猜测顶替。
 */
public func healthGroupOf(value: InspectionResult): Int64 {
    if (!validInspection(value)) {
        return NO_HEALTH_GROUP
    }
    let healthOpt = value.health
    if (healthOpt.isNone()) {
        return NO_HEALTH_GROUP
    }
    return healthOpt.getOrThrow()
}
