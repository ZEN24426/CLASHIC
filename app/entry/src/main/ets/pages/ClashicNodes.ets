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

export interface NodeItemVm {
  name: string;
  selected: boolean;
  delayMs: number; // -1 untested, 0 timeout/error, >0 ms
}

@Component
export struct ClashicNodes {
  @Prop profileReady: boolean = false;
  @Prop selectorGroups: string[] = [];
  @Prop activeGroup: string = '';
  @Prop nodes: NodeItemVm[] = [];
  @Prop selectedNode: string = '';
  @Prop probeUrl: string = 'http://www.gstatic.com/generate_204';
  @Prop statusMessage: string = '';
  onImport: () => void = (): void => {};
  onSelectGroup: (name: string) => void = (_: string): void => {};
  onSelectNode: (name: string) => void = (_: string): void => {};
  onTestAll: () => void = (): void => {};
  onRestoreAuto: () => void = (): void => {};
  onRefreshGroups: () => void = (): void => {};

  private delayLabel(ms: number): string {
    if (ms < 0) return '未测速';
    if (ms === 0) return '超时';
    return `${ms} ms`;
  }

  build() {
    Column({ space: 12 }) {
      if (!this.profileReady || this.nodes.length === 0) {
        Column({ space: 12 }) {
          Text(this.profileReady ? '未解析到节点' : '尚未导入配置')
            .fontSize(20).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
          Text(this.profileReady ? '当前配置未包含 proxies 列表，仍可直接启动内核。' : '导入配置后可在此浏览与切换节点。')
            .fontSize(14).fontColor(CLASHIC_SECONDARY).textAlign(TextAlign.Center)
          Button('导入配置', { type: ButtonType.Capsule })
            .height(44).padding({ left: 24, right: 24 })
            .backgroundColor(CLASHIC_BRAND).fontColor(CLASHIC_BRAND_ON)
            .onClick((): void => { this.onImport(); })
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 28, bottom: 28 })
        .borderRadius(CLASHIC_RADIUS_CARD)
        .backgroundColor(CLASHIC_CARD)
        .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
      } else {
        Column({ space: 10 }) {
          Row({ space: 10 }) {
            Column({ space: 2 }) {
              Text(`共 ${this.nodes.length} 个节点`).fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
              Text(this.selectedNode ? `当前选中：${this.selectedNode}` : '模式：自动选择')
                .fontSize(12).fontColor(CLASHIC_SECONDARY)
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            Button('刷新', { type: ButtonType.Capsule })
              .height(36).padding({ left: 12, right: 12 })
              .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
              .onClick((): void => { this.onRefreshGroups(); })
            Button('测速', { type: ButtonType.Capsule })
              .height(36).padding({ left: 12, right: 12 })
              .fontSize(12).fontColor(CLASHIC_BRAND_ON).backgroundColor(CLASHIC_BRAND)
              .onClick((): void => { this.onTestAll(); })
          }.width('100%')
          if (this.selectorGroups.length > 0) {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.selectorGroups, (groupName: string) => {
                  Button(groupName, { type: ButtonType.Capsule })
                    .height(32)
                    .padding({ left: 12, right: 12 })
                    .fontSize(12)
                    .fontColor(groupName === this.activeGroup ? CLASHIC_BRAND_ON : CLASHIC_TEXT)
                    .backgroundColor(groupName === this.activeGroup ? CLASHIC_BRAND : CLASHIC_TINT)
                    .onClick((): void => { this.onSelectGroup(groupName); })
                }, (groupName: string): string => `${groupName}:${groupName === this.activeGroup}`)
              }
            }
            .width('100%')
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
          }
          Text(`默认探针：${this.probeUrl}`)
            .width('100%').fontSize(11).fontColor(CLASHIC_MUTED)
          if (this.statusMessage.length > 0) {
            Text(this.statusMessage).width('100%').fontSize(13).fontColor(CLASHIC_SECONDARY)
          }
        }
        .width('100%').padding(14)
        .borderRadius(CLASHIC_RADIUS_CARD)
        .backgroundColor(CLASHIC_CARD)
        .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })

        Column() {
          ForEach(this.nodes, (node: NodeItemVm, index: number) => {
            Column() {
              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Text(node.name).fontSize(14).fontColor(node.selected ? CLASHIC_BRAND : CLASHIC_TEXT)
                    .fontWeight(node.selected ? FontWeight.Bold : FontWeight.Normal)
                  if (node.selected) {
                    Text('当前选中').fontSize(11).fontColor(CLASHIC_BRAND)
                  }
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Text(this.delayLabel(node.delayMs))
                  .fontSize(12).fontColor(node.delayMs > 0 ? CLASHIC_BRAND : CLASHIC_MUTED)
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 12, bottom: 12 })
              .borderRadius(CLASHIC_RADIUS_INNER)
              .backgroundColor(node.selected ? CLASHIC_TINT : Color.Transparent)
              .onClick((): void => { this.onSelectNode(node.name); })
              if (index + 1 < this.nodes.length) {
                Divider().color(CLASHIC_LINE).margin({ left: 14, right: 14 })
              }
            }.width('100%')
          }, (node: NodeItemVm): string => `${node.name}:${node.selected}:${node.delayMs}`)
        }
        .width('100%').padding(4)
        .borderRadius(CLASHIC_RADIUS_CARD)
        .backgroundColor(CLASHIC_CARD)
        .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
