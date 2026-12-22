/** The bundled experimental core and TUN bridge were verified on the target
 * device 2026-11-25. See research/DATA-PLANE-GATES-20261125.md. */
export class VpnReadiness {
  static unavailableReason(): string {
    return '鸿蒙内核与数据包桥接已在设备验证，可以发起连接。';
  }
}
