import {
  CLASHIC_BRAND,
  CLASHIC_BRAND_ON,
  CLASHIC_CARD,
  CLASHIC_LINE,
  CLASHIC_MUTED,
  CLASHIC_RADIUS_CARD,
  CLASHIC_RADIUS_INNER,
  CLASHIC_SECONDARY,
  CLASHIC_SURFACE_BORDER,
  CLASHIC_TEXT,
  CLASHIC_TINT
} from './ClashicTheme';

const ROUTE_MODES: string[] = ['rule', 'global', 'direct'];
const ROUTE_MODE_LABELS: Record<string, string> = {
  'rule': '规则 Rule',
  'global': '全局 Global',
  'direct': '直连 Direct'
};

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
  @Prop routeMode: string = 'rule';
  @Prop logLevel: string = 'info';
  @Prop hasError: boolean = false;
  onRouteModeChange: (mode: string) => void = (_: string): void => {};
  onLogLevelChange: (level: string) => void = (_: string): void => {};
  onRefreshGroups: () => void = (): void => {};
  onClearError: () => void = (): void => {};

  build() {
    Column({ space: 14 }) {
      // Routing mode 3-segment capsule switcher
      Column({ space: 12 }) {
        Column({ space: 2 }) {
          Text('路由模式').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
          Text('内核运行中即时热切换（PATCH /configs）；未运行时保存偏好，下次启动内核后自动下发。')
            .fontSize(11).fontColor(CLASHIC_MUTED)
        }.width('100%').alignItems(HorizontalAlign.Start)

        Row({ space: 6 }) {
          ForEach(ROUTE_MODES, (mode: string) => {
            Button(ROUTE_MODE_LABELS[mode], { type: ButtonType.Capsule })
              .layoutWeight(1)
              .height(40)
              .fontSize(13)
              .fontWeight(mode === this.routeMode ? FontWeight.Bold : FontWeight.Medium)
              .backgroundColor(mode === this.routeMode ? CLASHIC_BRAND : Color.Transparent)
              .fontColor(mode === this.routeMode ? CLASHIC_BRAND_ON : CLASHIC_SECONDARY)
              .onClick((): void => { this.onRouteModeChange(mode); })
          }, (mode: string): string => `${mode}:${mode === this.routeMode}`)
        }
        .width('100%')
        .padding(4)
        .borderRadius(CLASHIC_RADIUS_INNER)
        .backgroundColor(CLASHIC_TINT)
      }
      .width('100%').padding(16)
      .borderRadius(CLASHIC_RADIUS_CARD)
      .backgroundColor(CLASHIC_CARD)
      .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
      .alignItems(HorizontalAlign.Start)

      // Log level control (wired directly to Index.ets state)
      Column({ space: 12 }) {
        Text('日志级别').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
        Row({ space: 8 }) {
          ForEach(LOG_LEVELS, (level: string) => {
            Button(LOG_LABELS[level], { type: ButtonType.Capsule })
              .layoutWeight(1).height(40).fontSize(13)
              .fontWeight(level === this.logLevel ? FontWeight.Bold : FontWeight.Medium)
              .backgroundColor(level === this.logLevel ? CLASHIC_BRAND : CLASHIC_TINT)
              .fontColor(level === this.logLevel ? CLASHIC_BRAND_ON : CLASHIC_TEXT)
              .onClick((): void => { this.onLogLevelChange(level); })
          }, (level: string): string => `${level}:${level === this.logLevel}`)
        }.width('100%')
      }
      .width('100%').padding(16)
      .borderRadius(CLASHIC_RADIUS_CARD)
      .backgroundColor(CLASHIC_CARD)
      .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
      .alignItems(HorizontalAlign.Start)

      // Wired control-plane actions
      Column({ space: 10 }) {
        Text('控制面操作').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
        Row() {
          Column({ space: 2 }) {
            Text('刷新策略组与节点').fontSize(14).fontColor(CLASHIC_TEXT)
            Text('从当前内核控制器拉取最新代理组状态').fontSize(11).fontColor(CLASHIC_MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Button('刷新', { type: ButtonType.Capsule })
            .height(34).padding({ left: 14, right: 14 })
            .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
            .onClick((): void => { this.onRefreshGroups(); })
        }.width('100%')

        Divider().color(CLASHIC_LINE)

        Row() {
          Column({ space: 2 }) {
            Text('清除错误状态').fontSize(14).fontColor(CLASHIC_TEXT)
            Text(this.hasError ? '当前存在待清除的错误提示' : '当前无活动错误')
              .fontSize(11).fontColor(CLASHIC_MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Button('清除', { type: ButtonType.Capsule })
            .height(34).padding({ left: 14, right: 14 })
            .fontSize(12)
            .enabled(this.hasError)
            .fontColor(this.hasError ? CLASHIC_BRAND : CLASHIC_MUTED)
            .backgroundColor(CLASHIC_TINT)
            .onClick((): void => { this.onClearError(); })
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
