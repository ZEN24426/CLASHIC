import { CoreLogLevel, CoreSettings, isCoreLogLevel } from '../subscription/CoreSettingsOverlay';
import { CLASHIC_BRAND, CLASHIC_CARD, CLASHIC_LINE, CLASHIC_MUTED, CLASHIC_SECONDARY, CLASHIC_TEXT,
  CLASHIC_TINT, CLASHIC_RADIUS_CARD, CLASHIC_SURFACE_BORDER } from './ClashicTheme';

const LOG_LEVELS: string[] = ['debug', 'info', 'warning', 'error', 'silent'];
const LOG_LEVEL_LABELS: Record<string, string> = {
  'debug': '调试', 'info': '信息', 'warning': '警告', 'error': '错误', 'silent': '静默'
};

@Component
export struct ClashicSettings {
  @Prop logLevel: string = 'info';
  @Prop ipv6: boolean = false;
  @Prop unifiedDelay: boolean = true;
  @Prop tcpConcurrent: boolean = true;
  @Prop ready: boolean = false;
  @Prop busy: boolean = false;
  @Prop status: string = '';
  onChange: (settings: CoreSettings) => void = () => {};

  private controlsEnabled(): boolean {
    return this.ready && !this.busy;
  }

  private chooseLogLevel(level: string): void {
    if (!this.controlsEnabled() || !isCoreLogLevel(level) || level === this.logLevel) return;
    this.onChange({ logLevel: level as CoreLogLevel, ipv6: this.ipv6,
      unifiedDelay: this.unifiedDelay, tcpConcurrent: this.tcpConcurrent });
  }

  private setUnifiedDelay(value: boolean): void {
    if (!this.controlsEnabled() || value === this.unifiedDelay) return;
    this.onChange({ logLevel: this.logLevel as CoreLogLevel, ipv6: this.ipv6,
      unifiedDelay: value, tcpConcurrent: this.tcpConcurrent });
  }

  private setTcpConcurrent(value: boolean): void {
    if (!this.controlsEnabled() || value === this.tcpConcurrent) return;
    this.onChange({ logLevel: this.logLevel as CoreLogLevel, ipv6: this.ipv6,
      unifiedDelay: this.unifiedDelay, tcpConcurrent: value });
  }

  @Builder
  ToggleRow(title: string, description: string, value: boolean, onToggle: (value: boolean) => void) {
    Row({ space: 12 }) {
      Column({ space: 3 }) {
        Text(title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
        Text(description).fontSize(13).fontColor(CLASHIC_SECONDARY)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: value })
        .selectedColor(CLASHIC_BRAND)
        .enabled(this.controlsEnabled())
        .accessibilityText(title)
        .onChange((next: boolean): void => { if (next !== value) onToggle(next); })
    }.width('100%').padding({ left: 16, right: 16, top: 13, bottom: 13 })
  }

  build() {
    Column({ space: 14 }) {
      Column({ space: 8 }) {
        Text('内核设置').fontSize(17).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
        Text('以下设置会在每次连接时合并进订阅配置，仅调整内核行为；连接期间的修改在下次连接后生效。')
          .fontSize(14).fontColor(CLASHIC_SECONDARY)
      }.width('100%').padding(16).backgroundColor(CLASHIC_CARD).borderRadius(CLASHIC_RADIUS_CARD).border({ width: 0.5, color: CLASHIC_SURFACE_BORDER }).alignItems(HorizontalAlign.Start)

      Column({ space: 12 }) {
        Text('日志级别').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
        Text('内核运行日志的输出级别，级别越低输出越详细。').fontSize(13).fontColor(CLASHIC_SECONDARY)
        Row({ space: 8 }) {
          ForEach(LOG_LEVELS, (level: string) => {
            Button(LOG_LEVEL_LABELS[level], { type: ButtonType.Capsule })
              .layoutWeight(1).constraintSize({ minHeight: 40 }).fontSize(13)
              .backgroundColor(level === this.logLevel ? CLASHIC_BRAND : CLASHIC_TINT)
              .fontColor(level === this.logLevel ? CLASHIC_CARD : CLASHIC_TEXT)
              .enabled(this.controlsEnabled())
              .accessibilityText(`日志级别${LOG_LEVEL_LABELS[level]}`)
              .onClick((): void => this.chooseLogLevel(level))
          }, (level: string): string => level)
        }.width('100%')
      }.width('100%').padding(16).backgroundColor(CLASHIC_CARD).borderRadius(CLASHIC_RADIUS_CARD).border({ width: 0.5, color: CLASHIC_SURFACE_BORDER }).alignItems(HorizontalAlign.Start)

      Column() {
        this.ToggleRow('统一延迟', '节点测速同时计算 TCP 握手与请求响应，取较长者，显示的延迟更接近实际体验。',
          this.unifiedDelay, (value: boolean): void => this.setUnifiedDelay(value))
        Divider().color(CLASHIC_LINE)
        this.ToggleRow('TCP 并发', '连接节点时并发尝试其全部地址，采用最先成功的连接。',
          this.tcpConcurrent, (value: boolean): void => this.setTcpConcurrent(value))
      }.width('100%').backgroundColor(CLASHIC_CARD).borderRadius(CLASHIC_RADIUS_CARD).border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })

      if (this.busy) {
        Row({ space: 8 }) {
          LoadingProgress().width(16).height(16).color(CLASHIC_BRAND).accessibilityLevel('no')
          Text('正在保存…').fontSize(13).fontColor(CLASHIC_SECONDARY)
        }.width('100%')
      } else if (this.status.length > 0) {
        Text(this.status).width('100%').fontSize(13).fontColor(CLASHIC_MUTED).padding({ left: 4, right: 4 })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
