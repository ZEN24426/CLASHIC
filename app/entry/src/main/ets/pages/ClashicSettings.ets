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
import type {
  ConnectionSnapshotItem,
  ControlLogEntry,
  RuleMatchResult
} from '../control/types';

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

const LOG_STREAM_LEVELS: string[] = ['debug', 'info', 'warning', 'error'];
const MATCH_NETWORKS: string[] = ['tcp', 'udp'];

function formatBytesText(bytes: number): string {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  if (bytes < 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}

@Component
export struct ClashicSettings {
  @Prop routeMode: string = 'rule';
  @Prop logLevel: string = 'info';
  @Prop hasError: boolean = false;
  @Prop kernelRunning: boolean = false;
  @Prop kernelHostVersion: string = '';
  @Prop kernelVersion: string = '';
  @Prop kernelXhttpText: string = '—';
  @Prop kernelSchemaVersion: number = -1;
  @Prop memoryInuseBytes: number = 0;
  @Prop memoryLimitBytes: number = 0;
  @Prop geoUpdating: boolean = false;
  @Prop geoStatusText: string = '';

  @Prop connections: ConnectionSnapshotItem[] = [];
  @Prop connectionsUploadTotal: number = 0;
  @Prop connectionsDownloadTotal: number = 0;

  @Prop logs: ControlLogEntry[] = [];
  @Prop logsFilterLevel: string = 'info';
  @Prop logsPaused: boolean = false;
  @Prop logsWindowOnly: boolean = false;

  @Prop ruleMatchBusy: boolean = false;
  @Prop ruleMatchError: string = '';
  @Prop ruleMatchResult: RuleMatchResult | null = null;

  @State private showConnections: boolean = false;
  @State private showLogs: boolean = false;
  @State private showRuleMatch: boolean = false;
  @State private connFilterText: string = '';
  @State private matchHost: string = '';
  @State private matchPort: string = '443';
  @State private matchNetwork: string = 'tcp';

  onRouteModeChange: (mode: string) => void = (_: string): void => {};
  onLogLevelChange: (level: string) => void = (_: string): void => {};
  onRefreshGroups: () => void = (): void => {};
  onClearError: () => void = (): void => {};
  onRefreshTelemetry: () => void = (): void => {};
  onUpdateGeo: () => void = (): void => {};
  onRefreshConnections: () => void = (): void => {};
  onCloseConnection: (id: string) => void = (_: string): void => {};
  onCloseAllConnections: () => void = (): void => {};
  onRefreshLogs: (level: string) => void = (_: string): void => {};
  onChangeLogsLevel: (level: string) => void = (_: string): void => {};
  onToggleLogsPaused: () => void = (): void => {};
  onClearLogs: () => void = (): void => {};
  onRunRuleMatch: (host: string, dstPort: number, network: string) => void = (_: string, __: number, ___: string): void => {};

  private memorySummaryText(): string {
    if (!this.kernelRunning && this.memoryInuseBytes <= 0) return '内核未运行';
    if (this.memoryInuseBytes <= 0) return '—';
    if (this.memoryLimitBytes > 0) {
      return `${formatBytesText(this.memoryInuseBytes)} / ${formatBytesText(this.memoryLimitBytes)}`;
    }
    return formatBytesText(this.memoryInuseBytes);
  }

  private filteredConnections(): ConnectionSnapshotItem[] {
    const kw = this.connFilterText.trim().toLowerCase();
    if (kw.length === 0) return this.connections;
    return this.connections.filter((item: ConnectionSnapshotItem): boolean => {
      const target = `${item.host} ${item.destinationIP} ${item.rule} ${item.rulePayload} ${item.chains.join(' ')}`.toLowerCase();
      return target.indexOf(kw) >= 0;
    });
  }

  private logColor(level: string): ResourceColor {
    const lv = level.toLowerCase();
    if (lv === 'error') return '#C62828';
    if (lv === 'warning' || lv === 'warn') return '#EF6C00';
    if (lv === 'debug') return CLASHIC_MUTED;
    return CLASHIC_TEXT;
  }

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

      // Kernel telemetry & Geo updater card
      Column({ space: 10 }) {
        Row() {
          Text('内核遥测').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT).layoutWeight(1)
          Button('刷新状态', { type: ButtonType.Capsule })
            .height(32).padding({ left: 12, right: 12 })
            .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
            .onClick((): void => { this.onRefreshTelemetry(); })
        }.width('100%').alignItems(VerticalAlign.Center)

        Column({ space: 4 }) {
          Text(`宿主/内核：${this.kernelHostVersion.length > 0 ? this.kernelHostVersion : '—'} / ${this.kernelVersion.length > 0 ? this.kernelVersion : '—'}`)
            .fontSize(12).fontColor(CLASHIC_SECONDARY)
          Text(`特性：xhttp=${this.kernelXhttpText} · schema=${this.kernelSchemaVersion >= 0 ? String(this.kernelSchemaVersion) : '—'}`)
            .fontSize(12).fontColor(CLASHIC_SECONDARY)
          Text(`内存 (inuse / oslimit)：${this.memorySummaryText()}`)
            .fontSize(12).fontColor(CLASHIC_TEXT)
        }.width('100%').alignItems(HorizontalAlign.Start)

        Divider().color(CLASHIC_LINE)

        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text('Geo 数据库').fontSize(14).fontColor(CLASHIC_TEXT)
            Text(this.geoStatusText.length > 0 ? this.geoStatusText : '原子更新并热刷新（POST /configs/geo）')
              .fontSize(11).fontColor(CLASHIC_MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Button(this.geoUpdating ? '更新中…' : '更新 Geo', { type: ButtonType.Capsule })
            .height(34).padding({ left: 14, right: 14 })
            .fontSize(12)
            .enabled(!this.geoUpdating && this.kernelRunning)
            .fontColor(CLASHIC_BRAND_ON).backgroundColor(CLASHIC_BRAND)
            .onClick((): void => { this.onUpdateGeo(); })
        }.width('100%').alignItems(VerticalAlign.Center)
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

      // Collapsible: Connections manager
      Column({ space: 10 }) {
        Row() {
          Column({ space: 2 }) {
            Text(`连接管理 (${this.connections.length})`).fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
            Text(`↑ ${formatBytesText(this.connectionsUploadTotal)} · ↓ ${formatBytesText(this.connectionsDownloadTotal)}`)
              .fontSize(11).fontColor(CLASHIC_MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Button(this.showConnections ? '收起' : '展开', { type: ButtonType.Capsule })
            .height(32).padding({ left: 12, right: 12 })
            .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
            .onClick((): void => {
              this.showConnections = !this.showConnections;
              if (this.showConnections) {
                this.onRefreshConnections();
              }
            })
        }.width('100%').alignItems(VerticalAlign.Center)

        if (this.showConnections) {
          Row({ space: 8 }) {
            TextInput({ placeholder: '搜索域名 / IP / 规则 / 策略', text: this.connFilterText })
              .layoutWeight(1).height(38).fontSize(13)
              .onChange((v: string): void => { this.connFilterText = v; })
            Button('刷新', { type: ButtonType.Capsule })
              .height(34).padding({ left: 12, right: 12 })
              .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
              .onClick((): void => { this.onRefreshConnections(); })
            Button('全清', { type: ButtonType.Capsule })
              .height(34).padding({ left: 12, right: 12 })
              .fontSize(12).fontColor('#FFFFFF').backgroundColor('#C62828')
              .onClick((): void => { this.onCloseAllConnections(); })
          }.width('100%')

          if (this.filteredConnections().length === 0) {
            Text('暂无匹配连接').fontSize(12).fontColor(CLASHIC_MUTED)
          } else {
            Column({ space: 6 }) {
              ForEach(this.filteredConnections(), (item: ConnectionSnapshotItem) => {
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(`${item.host.length > 0 ? item.host : item.destinationIP}:${item.destinationPort}`)
                      .fontSize(13).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`${item.rule}${item.rulePayload.length > 0 ? `: ${item.rulePayload}` : ''}`)
                      .fontSize(11).fontColor(CLASHIC_SECONDARY)
                    Text(`${item.chains.join(' → ')} · ${item.network.toUpperCase()}`)
                      .fontSize(11).fontColor(CLASHIC_MUTED)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                  Button('断开', { type: ButtonType.Capsule })
                    .height(30).padding({ left: 10, right: 10 })
                    .fontSize(11).fontColor('#C62828').backgroundColor(CLASHIC_TINT)
                    .onClick((): void => { this.onCloseConnection(item.id); })
                }
                .width('100%').padding(10)
                .borderRadius(CLASHIC_RADIUS_INNER)
                .backgroundColor(CLASHIC_TINT)
              }, (item: ConnectionSnapshotItem): string => item.id)
            }.width('100%')
          }
        }
      }
      .width('100%').padding(16)
      .borderRadius(CLASHIC_RADIUS_CARD)
      .backgroundColor(CLASHIC_CARD)
      .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
      .alignItems(HorizontalAlign.Start)

      // Collapsible: Live Logs viewer
      Column({ space: 10 }) {
        Row() {
          Column({ space: 2 }) {
            Text(`实时日志 (${this.logs.length})`).fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
            Text(this.logsPaused ? '已暂停' : (this.logsWindowOnly ? '当前窗口暂无新日志' : 'GET /logs 结构化窗口'))
              .fontSize(11).fontColor(CLASHIC_MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Button(this.showLogs ? '收起' : '展开', { type: ButtonType.Capsule })
            .height(32).padding({ left: 12, right: 12 })
            .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
            .onClick((): void => {
              this.showLogs = !this.showLogs;
              if (this.showLogs) {
                this.onRefreshLogs(this.logsFilterLevel);
              }
            })
        }.width('100%').alignItems(VerticalAlign.Center)

        if (this.showLogs) {
          Row({ space: 6 }) {
            ForEach(LOG_STREAM_LEVELS, (lv: string) => {
              Button(lv, { type: ButtonType.Capsule })
                .layoutWeight(1).height(32).fontSize(11)
                .backgroundColor(lv === this.logsFilterLevel ? CLASHIC_BRAND : CLASHIC_TINT)
                .fontColor(lv === this.logsFilterLevel ? CLASHIC_BRAND_ON : CLASHIC_TEXT)
                .onClick((): void => { this.onChangeLogsLevel(lv); })
            }, (lv: string): string => `${lv}:${lv === this.logsFilterLevel}`)
          }.width('100%')

          Row({ space: 8 }) {
            Button('刷新', { type: ButtonType.Capsule })
              .height(32).padding({ left: 12, right: 12 })
              .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
              .onClick((): void => { this.onRefreshLogs(this.logsFilterLevel); })
            Button(this.logsPaused ? '恢复' : '暂停', { type: ButtonType.Capsule })
              .height(32).padding({ left: 12, right: 12 })
              .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
              .onClick((): void => { this.onToggleLogsPaused(); })
            Button('清空', { type: ButtonType.Capsule })
              .height(32).padding({ left: 12, right: 12 })
              .fontSize(12).fontColor(CLASHIC_SECONDARY).backgroundColor(CLASHIC_TINT)
              .onClick((): void => { this.onClearLogs(); })
          }.width('100%')

          Scroll() {
            Column({ space: 4 }) {
              if (this.logs.length === 0) {
                Text('暂无日志').fontSize(12).fontColor(CLASHIC_MUTED)
              } else {
                ForEach(this.logs, (entry: ControlLogEntry, idx: number) => {
                  Text(`[${entry.level}] ${entry.time.length > 0 ? `${entry.time} ` : ''}${entry.payload}`)
                    .width('100%')
                    .fontSize(11)
                    .fontColor(this.logColor(entry.level))
                }, (entry: ControlLogEntry, idx: number): string => `${idx}:${entry.time}:${entry.payload}`)
              }
            }.width('100%').alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .constraintSize({ maxHeight: 220 })
          .padding(10)
          .borderRadius(CLASHIC_RADIUS_INNER)
          .backgroundColor(CLASHIC_TINT)
        }
      }
      .width('100%').padding(16)
      .borderRadius(CLASHIC_RADIUS_CARD)
      .backgroundColor(CLASHIC_CARD)
      .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
      .alignItems(HorizontalAlign.Start)

      // Collapsible: Rule Match Dry-Run Diagnostics
      Column({ space: 10 }) {
        Row() {
          Column({ space: 2 }) {
            Text('规则命中干跑诊断').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
            Text('只读 POST /rules/match，不产生真实连接').fontSize(11).fontColor(CLASHIC_MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Button(this.showRuleMatch ? '收起' : '展开', { type: ButtonType.Capsule })
            .height(32).padding({ left: 12, right: 12 })
            .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
            .onClick((): void => { this.showRuleMatch = !this.showRuleMatch; })
        }.width('100%').alignItems(VerticalAlign.Center)

        if (this.showRuleMatch) {
          TextInput({ placeholder: '目标域名，例如 www.google.com', text: this.matchHost })
            .width('100%').height(38).fontSize(13)
            .onChange((v: string): void => { this.matchHost = v; })

          Row({ space: 8 }) {
            TextInput({ placeholder: '端口 443', text: this.matchPort })
              .width(100).height(38).fontSize(13)
              .type(InputType.Number)
              .onChange((v: string): void => { this.matchPort = v; })
            ForEach(MATCH_NETWORKS, (net: string) => {
              Button(net.toUpperCase(), { type: ButtonType.Capsule })
                .height(34).padding({ left: 12, right: 12 }).fontSize(12)
                .backgroundColor(net === this.matchNetwork ? CLASHIC_BRAND : CLASHIC_TINT)
                .fontColor(net === this.matchNetwork ? CLASHIC_BRAND_ON : CLASHIC_TEXT)
                .onClick((): void => { this.matchNetwork = net; })
            }, (net: string): string => `${net}:${net === this.matchNetwork}`)
            Button(this.ruleMatchBusy ? '诊断中…' : '测试命中', { type: ButtonType.Capsule })
              .layoutWeight(1).height(34).fontSize(12)
              .enabled(!this.ruleMatchBusy)
              .fontColor(CLASHIC_BRAND_ON).backgroundColor(CLASHIC_BRAND)
              .onClick((): void => {
                const parsedPort = Number(this.matchPort.trim());
                const port = Number.isFinite(parsedPort) ? parsedPort : 443;
                this.onRunRuleMatch(this.matchHost.trim(), port, this.matchNetwork);
              })
          }.width('100%')

          if (this.ruleMatchError.length > 0) {
            Text(this.ruleMatchError).fontSize(12).fontColor('#C62828')
          }
          if (this.ruleMatchResult !== null) {
            Column({ space: 3 }) {
              Text(`模式：${this.ruleMatchResult.mode} · 命中：${this.ruleMatchResult.matched ? '是' : '否'}`)
                .fontSize(12).fontColor(CLASHIC_TEXT)
              Text(`规则：${this.ruleMatchResult.ruleType}${this.ruleMatchResult.rulePayload.length > 0 ? `: ${this.ruleMatchResult.rulePayload}` : ''}`)
                .fontSize(12).fontColor(CLASHIC_SECONDARY)
              Text(`出口：${this.ruleMatchResult.adapter}`)
                .fontSize(12).fontColor(CLASHIC_SECONDARY)
              Text(`策略链：${this.ruleMatchResult.chain.join(' → ')}`)
                .fontSize(12).fontWeight(FontWeight.Medium).fontColor(CLASHIC_BRAND)
            }
            .width('100%').padding(10)
            .borderRadius(CLASHIC_RADIUS_INNER)
            .backgroundColor(CLASHIC_TINT)
            .alignItems(HorizontalAlign.Start)
          }
        }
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
