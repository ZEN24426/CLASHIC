import {
  CLASHIC_BRAND,
  CLASHIC_CARD,
  CLASHIC_LINE,
  CLASHIC_MUTED,
  CLASHIC_RADIUS_CARD,
  CLASHIC_SECONDARY,
  CLASHIC_SURFACE_BORDER,
  CLASHIC_TEXT,
  CLASHIC_TINT
} from './ClashicTheme';

const LOG_LEVELS: string[] = ['debug', 'info', 'warning', 'error', 'silent'];
const LOG_LABELS: Record<string, string> = {
  'debug': '调试',
  'info': '信息',
  'warning': '警告',
  'error': '错误',
  'silent': '静默'
};

@Component
export struct ClashicSettings {
  @Prop coreVersion: string = 'mutsumi v1.3.1';
  @Prop activeConfigPath: string = '';
  @Prop vpnState: string = 'Idle';
  @Prop delayGeneration: number = 0;
  @Prop logLevel: string = 'info';
  onLogLevelChange: (level: string) => void = (_: string): void => {};

  build() {
    Column({ space: 14 }) {
      Column({ space: 8 }) {
        Text('运行架构').fontSize(17).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
        Row() {
          Text('数据面内核').fontSize(14).fontColor(CLASHIC_SECONDARY).layoutWeight(1)
          Text(this.coreVersion).fontSize(14).fontColor(CLASHIC_TEXT)
        }.width('100%')
        Divider().color(CLASHIC_LINE)
        Row() {
          Text('控制面').fontSize(14).fontColor(CLASHIC_SECONDARY).layoutWeight(1)
          Text('mortis (Native ArkTS)').fontSize(14).fontColor(CLASHIC_TEXT)
        }.width('100%')
        Divider().color(CLASHIC_LINE)
        Row() {
          Text('状态机阶段').fontSize(14).fontColor(CLASHIC_SECONDARY).layoutWeight(1)
          Text(this.vpnState).fontSize(14).fontColor(CLASHIC_BRAND)
        }.width('100%')
        Divider().color(CLASHIC_LINE)
        Row() {
          Text('测速代际').fontSize(14).fontColor(CLASHIC_SECONDARY).layoutWeight(1)
          Text(`#${this.delayGeneration}`).fontSize(14).fontColor(CLASHIC_TEXT)
        }.width('100%')
        if (this.activeConfigPath.length > 0) {
          Divider().color(CLASHIC_LINE)
          Column({ space: 3 }) {
            Text('活动配置路径').fontSize(12).fontColor(CLASHIC_SECONDARY)
            Text(this.activeConfigPath).fontSize(12).fontColor(CLASHIC_MUTED)
          }.width('100%').alignItems(HorizontalAlign.Start)
        }
      }
      .width('100%').padding(16)
      .borderRadius(CLASHIC_RADIUS_CARD)
      .backgroundColor(CLASHIC_CARD)
      .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
      .alignItems(HorizontalAlign.Start)

      Column({ space: 12 }) {
        Text('日志级别').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
        Row({ space: 8 }) {
          ForEach(LOG_LEVELS, (level: string) => {
            Button(LOG_LABELS[level], { type: ButtonType.Capsule })
              .layoutWeight(1).height(40).fontSize(13)
              .backgroundColor(level === this.logLevel ? CLASHIC_BRAND : CLASHIC_TINT)
              .fontColor(level === this.logLevel ? CLASHIC_CARD : CLASHIC_TEXT)
              .onClick((): void => { this.onLogLevelChange(level); })
          }, (level: string): string => level)
        }.width('100%')
      }
      .width('100%').padding(16)
      .borderRadius(CLASHIC_RADIUS_CARD)
      .backgroundColor(CLASHIC_CARD)
      .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
      .alignItems(HorizontalAlign.Start)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
