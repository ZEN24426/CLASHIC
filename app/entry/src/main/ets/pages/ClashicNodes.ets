import { NamedNode, RegionGroup, RegionId } from '../subscription/RegionGroups';
import { CLASHIC_BRAND, CLASHIC_CARD, CLASHIC_LINE, CLASHIC_MUTED, CLASHIC_SECONDARY, CLASHIC_TEXT, CLASHIC_TINT, CLASHIC_RADIUS_CARD, CLASHIC_RADIUS_CONTROL, CLASHIC_SURFACE_BORDER } from './ClashicTheme';

export type ClashicNodeReadingState = 'untested' | 'testing' | 'measured' | 'unreachable' | 'disabled';

export interface ClashicNodeReading {
  id: string;
  state: ClashicNodeReadingState;
  delayMs?: number;
  selectable: boolean;
}

type NodeOverviewKind = 'active' | 'requested' | 'pending';

interface RankedNode {
  node: NamedNode;
  region: string;
  enabled: boolean;
  rank: number;
  delay: number;
  order: number;
}

const LATENCY_PAGE_SIZE: number = 100;

@Component
export struct ClashicNodes {
  @Prop groups: RegionGroup[] = [];
  @Prop @Watch('resetExpansion') revision: number = 0;
  @Prop profileReady: boolean = false;
  @Prop settingsReady: boolean = false;
  @Prop settingsBusy: boolean = false;
  @Prop editingAllowed: boolean = false;
  @Prop status: string = '';
  @Prop nodeReadings: ClashicNodeReading[] = [];
  @Prop activeNodeId: string = '';
  @Prop activeNodeConfirmed: boolean = false;
  @Prop activeManualNodeId: string = '';
  @Prop requestedNodeId: string = '';
  @Prop pendingNodeId: string = '';
  @Prop pendingTestNodeId: string = '';
  @Prop selectionAllowed: boolean = false;
  @Prop testingAllowed: boolean = false;
  @Prop batchTesting: boolean = false;
  @Prop batchTotal: number = 0;
  @Prop nodeStatus: string = '';
  @Prop manualSelection: boolean = true;
  onToggle: (id: RegionId, enabled: boolean) => void = () => {};
  onImport: () => void = () => {};
  onSelectNode: (id: string) => void = () => {};
  onTestNode: (id: string) => void = () => {};
  onTestAll: () => void = () => {};
  onRestoreAutomatic: () => void = () => {};
  @State private expandedRegion: string = '';
  @State private latencyView: boolean = false;
  @State private latencyLimit: number = LATENCY_PAGE_SIZE;
  private indexedReadings: ClashicNodeReading[] | undefined;
  private readingsByNode: Map<string, ClashicNodeReading> = new Map();

  private resetExpansion(): void {
    this.expandedRegion = '';
    this.latencyLimit = LATENCY_PAGE_SIZE;
  }

  private toggleExpansion(id: RegionId): void {
    this.expandedRegion = this.expandedRegion === id ? '' : id;
  }

  private nodeCount(): number {
    return this.groups.reduce((count: number, group: RegionGroup): number => count + group.nodes.length, 0);
  }

  private measuredDelay(reading: ClashicNodeReading | undefined): number {
    const delay = reading?.delayMs;
    return reading?.state === 'measured' && typeof delay === 'number' && Number.isSafeInteger(delay) &&
      delay >= 0 && delay <= 65535 ? delay : -1;
  }

  private nodeEnabled(regionEnabled: boolean, reading: ClashicNodeReading | undefined): boolean {
    return regionEnabled && (!this.activeNodeConfirmed || reading?.state !== 'disabled');
  }

  private readingIndex(): Map<string, ClashicNodeReading> {
    const readings = this.nodeReadings;
    // Index replaces the full reading array when a native snapshot changes.
    if (this.indexedReadings !== readings) {
      this.readingsByNode.clear();
      for (const reading of readings) this.readingsByNode.set(reading.id, reading);
      this.indexedReadings = readings;
    }
    return this.readingsByNode;
  }

  private rankedNodes(): RankedNode[] {
    const readings = this.readingIndex();
    const rows: RankedNode[] = [];
    for (const group of this.groups) {
      for (const node of group.nodes) {
        const reading = readings.get(node.id);
        const delay = this.measuredDelay(reading);
        const enabled = this.nodeEnabled(group.enabled, reading);
        let rank = 2;
        if (!enabled) rank = 4;
        else if (delay >= 0) rank = this.activeNodeConfirmed && !reading?.selectable ? 1 : 0;
        else if (reading?.state === 'unreachable') rank = 3;
        rows.push({ node, region: group.label, enabled, rank, delay, order: rows.length });
      }
    }
    rows.sort((first: RankedNode, second: RankedNode): number => {
      if (first.rank !== second.rank) return first.rank - second.rank;
      if (first.delay !== second.delay) return first.delay - second.delay;
      return first.order - second.order;
    });
    return rows.slice(0, this.latencyLimit);
  }

  private readingFor(id: string): ClashicNodeReading | undefined {
    return this.readingIndex().get(id);
  }

  private nodeName(id: string): string {
    for (const group of this.groups) {
      const node = group.nodes.find((item: NamedNode): boolean => item.id === id);
      if (node !== undefined) return node.name;
    }
    return id;
  }

  private delayLabel(id: string, enabled: boolean): string {
    if (!enabled) return '已停用';
    const reading = this.readingFor(id);
    if (this.pendingTestNodeId === id || reading?.state === 'testing') return '测速中';
    if (reading?.state === 'unreachable') return '不可用';
    const delay = this.measuredDelay(reading);
    return delay >= 0 ? `${delay} ms` : '未测速';
  }

  private selectionLabel(id: string, enabled: boolean): string {
    if (this.pendingNodeId === id) return '正在切换';
    if (this.activeNodeId === id && this.activeNodeConfirmed) return '当前使用';
    if (this.requestedNodeId === id) return this.activeNodeConfirmed ? '首选节点' : '下次连接优先';
    if (this.activeNodeId === id) return '上次使用';
    if (enabled && this.activeNodeConfirmed) {
      const reading = this.readingFor(id);
      if (reading?.state === 'measured' && !reading.selectable) return '当前不可选';
    }
    return this.canSelect(id, enabled) ? '选择此节点' : '';
  }

  private canChangeSelection(): boolean {
    return this.selectionAllowed && !this.batchTesting && this.pendingNodeId.length === 0 && this.pendingTestNodeId.length === 0;
  }

  private canSelect(id: string, enabled: boolean): boolean {
    if (!this.manualSelection) return false;
    const alreadySelected = this.activeNodeConfirmed ? this.activeManualNodeId === id : this.requestedNodeId === id;
    return enabled && this.canChangeSelection() && (!this.activeNodeConfirmed || this.readingFor(id)?.selectable === true) &&
      !alreadySelected;
  }

  private canTest(enabled: boolean): boolean {
    return enabled && this.testingAllowed && !this.batchTesting && this.pendingNodeId.length === 0 &&
      this.pendingTestNodeId.length === 0;
  }

  private canTestAll(): boolean {
    return this.canTest(true) && this.groups.some((group: RegionGroup): boolean => group.enabled && group.nodes.length > 0);
  }

  @Builder
  EmptyNodes() {
    Column({ space: 12 }) {
      Text(this.profileReady ? '暂无节点' : '尚未载入配置')
        .fontSize(20).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
      Text(this.profileReady ? '当前配置没有可按地区显示的节点。' : '导入配置后，可按地区浏览和启用节点。')
        .fontSize(15).fontColor(CLASHIC_SECONDARY).textAlign(TextAlign.Center)
      Button('导入配置', { type: ButtonType.Capsule })
        .constraintSize({ minHeight: 44 })
        .buttonStyle(ButtonStyleMode.EMPHASIZED)
        .margin({ top: 4 })
        .onClick((): void => this.onImport())
    }
    .width('100%').padding({ left: 20, right: 20, top: 28, bottom: 28 })
    .backgroundColor(CLASHIC_CARD).borderRadius(CLASHIC_RADIUS_CARD).border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
  }

  @Builder
  NodeControls() {
    Column({ space: 10 }) {
      if (this.batchTesting) {
        if (this.batchTotal > 0) {
          Row({ space: 8 }) {
            LoadingProgress().width(18).height(18).color(CLASHIC_BRAND).accessibilityLevel('no')
            Text(`正在测速 · ${this.batchTotal} 个节点`).fontSize(13).fontColor(CLASHIC_SECONDARY)
          }.width('100%')
        } else {
          Text('正在准备测速…').width('100%').fontSize(13).fontColor(CLASHIC_SECONDARY)
        }
      }
      Row({ space: 6 }) {
        Button('按地区', { type: ButtonType.Capsule })
          .layoutWeight(1).constraintSize({ minHeight: 44 })
          .backgroundColor(this.latencyView ? CLASHIC_TINT : CLASHIC_BRAND)
          .fontColor(this.latencyView ? CLASHIC_TEXT : CLASHIC_CARD)
          .accessibilityDescription(this.latencyView ? '切换到地区分组' : '当前视图')
          .onClick((): void => { this.latencyView = false; })
        Button('按延迟', { type: ButtonType.Capsule })
          .layoutWeight(1).constraintSize({ minHeight: 44 })
          .backgroundColor(this.latencyView ? CLASHIC_BRAND : CLASHIC_TINT)
          .fontColor(this.latencyView ? CLASHIC_CARD : CLASHIC_TEXT)
          .accessibilityDescription(this.latencyView ? '当前视图' : '按延迟排序，优先显示可选节点')
          .onClick((): void => { this.latencyView = true; })
        Button({ type: ButtonType.Normal }) {
          if (this.batchTesting) {
            LoadingProgress().width(20).height(20).color(CLASHIC_BRAND).accessibilityLevel('no')
          } else {
            Image($r('app.media.ic_public_rotate'))
              .width(20).height(20)
              .fillColor(this.canTestAll() ? CLASHIC_BRAND : CLASHIC_MUTED)
          }
        }
        .width(44).height(44).borderRadius(22)
        .backgroundColor(CLASHIC_TINT)
        .enabled(this.canTestAll())
        .accessibilityText(this.batchTesting ? '正在全部测速' : '全部测速')
        .accessibilityDescription('为所有已启用的节点测速')
        .onClick((): void => { if (this.canTestAll()) this.onTestAll(); })
      }.width('100%')
    }.width('100%').padding(14).backgroundColor(CLASHIC_CARD).borderRadius(CLASHIC_RADIUS_CARD).border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
  }

  @Builder
  NodeOverviewLine(kind: NodeOverviewKind) {
    Row({ space: 12 }) {
      Text(kind === 'active' ? (this.activeNodeConfirmed ? '当前使用' : '上次使用') :
        (kind === 'requested' ? (this.activeNodeConfirmed ? '首选节点' : '下次连接优先') : '正在切换'))
        .fontSize(13).fontColor(CLASHIC_SECONDARY)
      Text(this.nodeName(kind === 'active' ? this.activeNodeId :
        (kind === 'requested' ? this.requestedNodeId : this.pendingNodeId)))
        .fontSize(15).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
        .layoutWeight(1).textAlign(TextAlign.End)
    }.width('100%')
  }

  @Builder
  SelectionOverview() {
    Column({ space: 10 }) {
      if (this.activeNodeId.length > 0) {
        this.NodeOverviewLine('active')
      }
      if (this.requestedNodeId.length > 0 && (!this.activeNodeConfirmed || this.requestedNodeId !== this.activeNodeId)) {
        this.NodeOverviewLine('requested')
      }
      if (this.pendingNodeId.length > 0) {
        this.NodeOverviewLine('pending')
      }
      if (this.manualSelection && (this.requestedNodeId.length > 0 || this.activeManualNodeId.length > 0)) {
        Button('恢复自动', { type: ButtonType.Capsule })
          .buttonStyle(ButtonStyleMode.TEXTUAL).fontColor(CLASHIC_BRAND)
          .constraintSize({ minHeight: 44 })
          .enabled(this.canChangeSelection())
          .onClick((): void => { if (this.canChangeSelection()) this.onRestoreAutomatic(); })
      }
    }.width('100%').padding(16).backgroundColor(CLASHIC_CARD).borderRadius(CLASHIC_RADIUS_CARD).border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  NodeDetails(node: NamedNode, enabled: boolean, region: string) {
    Row({ space: 8 }) {
      Column({ space: 3 }) {
        Text(node.name).width('100%').fontSize(14).fontColor(CLASHIC_TEXT)
        if (region.length > 0 || this.selectionLabel(node.id, enabled).length > 0) {
          Text(region.length > 0 && this.selectionLabel(node.id, enabled).length > 0 ?
            `${region} · ${this.selectionLabel(node.id, enabled)}` : region + this.selectionLabel(node.id, enabled))
            .width('100%').fontSize(12)
            .fontColor(this.pendingNodeId === node.id || (this.activeNodeId === node.id && this.activeNodeConfirmed) ?
              CLASHIC_BRAND : CLASHIC_MUTED)
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text(this.delayLabel(node.id, enabled)).fontSize(13).fontColor(CLASHIC_SECONDARY).textAlign(TextAlign.End)
    }.width('100%').constraintSize({ minHeight: 46 }).padding({ top: 7, bottom: 7 })
  }

  @Builder
  NodeRow(node: NamedNode, enabled: boolean, region: string) {
    Row({ space: 8 }) {
      if (this.canSelect(node.id, enabled)) {
        Button({ type: ButtonType.Normal }) {
          this.NodeDetails(node, enabled, region)
        }.layoutWeight(1).padding(0).backgroundColor(Color.Transparent)
        .accessibilityText(`${node.name}，${this.delayLabel(node.id, enabled)}，选择此节点`)
        .onClick((): void => { if (this.canSelect(node.id, enabled)) this.onSelectNode(node.id); })
      } else {
        Column() { this.NodeDetails(node, enabled, region) }.layoutWeight(1)
      }
      if (enabled && (this.activeNodeConfirmed || this.pendingTestNodeId.length > 0 || this.batchTesting)) {
        Button('测速', { type: ButtonType.Capsule })
          .buttonStyle(ButtonStyleMode.TEXTUAL).fontColor(CLASHIC_BRAND)
          .constraintSize({ minHeight: 44 }).fontSize(12)
          .enabled(this.canTest(enabled))
          .accessibilityText(`测试${node.name}的延迟`)
          .onClick((): void => { if (this.canTest(enabled)) this.onTestNode(node.id); })
      }
    }.width('100%')
  }

  @Builder
  RegionRow(group: RegionGroup) {
    Column() {
      Row({ space: 16 }) {
        Row({ space: 8 }) {
          Column({ space: 4 }) {
            Text(group.label).fontSize(17).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
            Text(`${group.nodes.length} 个节点`).fontSize(13).fontColor(CLASHIC_SECONDARY)
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          Text(this.expandedRegion === group.id ? '收起' : '展开')
            .fontSize(13).fontColor(this.expandedRegion === group.id ? CLASHIC_BRAND : CLASHIC_SECONDARY)
        }
        .constraintSize({ minHeight: 52 }).layoutWeight(1)
        .accessibilityGroup(true).accessibilityRole(AccessibilityRoleType.BUTTON)
        .accessibilityText(`${group.label}，${group.nodes.length} 个节点，${this.expandedRegion === group.id ? '收起' : '展开'}`)
        .onClick((): void => this.toggleExpansion(group.id))

        Toggle({ type: ToggleType.Switch, isOn: group.enabled })
          .selectedColor(CLASHIC_BRAND)
          .enabled(this.settingsReady && !this.settingsBusy && this.editingAllowed)
          .accessibilityText(`启用${group.label}节点`)
          .onChange((enabled: boolean): void => {
            if (enabled !== group.enabled && this.settingsReady && !this.settingsBusy && this.editingAllowed) {
              this.onToggle(group.id, enabled);
            }
          })
      }.width('100%').padding({ left: 16, right: 16, top: 4, bottom: 4 })
      if (this.expandedRegion === group.id) {
        Column() {
          ForEach(group.nodes, (node: NamedNode, index: number) => {
            Column() {
              this.NodeRow(node, this.nodeEnabled(group.enabled, this.readingFor(node.id)), '')
              if (index + 1 < group.nodes.length) {
                Divider().color(CLASHIC_LINE)
              }
            }.width('100%')
          }, (node: NamedNode): string => node.id)
        }
        .width('100%').padding({ left: 14, right: 14, top: 4, bottom: 4 })
        .backgroundColor(CLASHIC_TINT).borderRadius(CLASHIC_RADIUS_CONTROL).hoverEffect(HoverEffect.Highlight)
      }
    }.width('100%').padding({ bottom: this.expandedRegion === group.id ? 8 : 0 })
  }

  @Builder
  LatencyList() {
    Column() {
      ForEach(this.rankedNodes(), (row: RankedNode) => {
        Column() {
          this.NodeRow(row.node, row.enabled, row.region)
          Divider().color(CLASHIC_LINE)
        }.width('100%')
      }, (row: RankedNode): string => `${this.revision}:${row.node.id}:${row.enabled}`)
      if (this.latencyLimit < this.nodeCount()) {
        Button('显示更多', { type: ButtonType.Capsule })
          .buttonStyle(ButtonStyleMode.TEXTUAL).fontColor(CLASHIC_BRAND)
          .constraintSize({ minHeight: 44 })
          .onClick((): void => { this.latencyLimit += LATENCY_PAGE_SIZE; })
      }
    }.width('100%').padding({ left: 14, right: 14, top: 4, bottom: 4 })
    .backgroundColor(CLASHIC_CARD).borderRadius(CLASHIC_RADIUS_CARD).border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
  }

  build() {
    Column({ space: 14 }) {
      if (!this.profileReady || this.groups.length === 0) {
        this.EmptyNodes()
      } else {
        this.NodeControls()
        if (this.activeNodeId.length > 0 || this.requestedNodeId.length > 0 || this.pendingNodeId.length > 0) {
          this.SelectionOverview()
        }
        if (this.nodeStatus.length > 0) {
          Text(this.nodeStatus).width('100%').fontSize(14).fontColor(CLASHIC_SECONDARY).padding({ left: 4, right: 4 })
        }
        Column({ space: 5 }) {
          Text(`${this.groups.length} 个地区，${this.nodeCount()} 个节点`)
            .fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
          Text(this.latencyView ? '优先显示可选节点，同类节点按延迟从低到高排列。' :
            (!this.manualSelection ? '此配置来自订阅面板，全部测速后自动使用延迟最低的节点。' :
              (this.editingAllowed ? '地区按节点名称识别。关闭的地区在下次连接时停用。' : 'VPN 停止后可修改地区开关。')))
            .fontSize(14).fontColor(CLASHIC_SECONDARY)
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 4, right: 4 })

        if (this.latencyView) {
          this.LatencyList()
        } else {
          Column() {
            ForEach(this.groups, (group: RegionGroup, index: number) => {
              Column() {
                this.RegionRow(group)
                if (index + 1 < this.groups.length) {
                  Divider().color(CLASHIC_LINE).margin({ left: 16, right: 16 })
                }
              }.width('100%')
            }, (group: RegionGroup): string => `${this.revision}:${group.id}:${group.enabled}:${this.settingsReady}`)
          }.width('100%').backgroundColor(CLASHIC_CARD).borderRadius(CLASHIC_RADIUS_CARD).border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
        }

        if (this.settingsBusy || this.status.length > 0) {
          Text(this.settingsBusy ? '正在处理…' : this.status)
            .width('100%').fontSize(13).fontColor(CLASHIC_MUTED).padding({ left: 4, right: 4 })
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
