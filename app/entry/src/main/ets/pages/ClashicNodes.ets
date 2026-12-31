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
  @Prop activeGroupType: string = 'Selector';
  @Prop nodes: NodeItemVm[] = [];
  @Prop selectedNode: string = '';
  @Prop probeUrl: string = 'http://www.gstatic.com/generate_204';
  @Prop statusMessage: string = '';
  @Prop testing: boolean = false;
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

  private delayColor(ms: number): ResourceColor {
    if (ms <= 0) return CLASHIC_MUTED;
    if (ms < 150) return '#2E7D32';
    if (ms < 350) return '#EF6C00';
    return '#C62828';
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
        // Policy Group Pill Rail (top horizontal scrollable selector)
        if (this.selectorGroups.length > 0) {
          Scroll() {
            Row({ space: 8 }) {
              ForEach(this.selectorGroups, (groupName: string) => {
                Button(groupName, { type: ButtonType.Capsule })
                  .height(36)
                  .padding({ left: 16, right: 16 })
                  .fontSize(13)
                  .fontWeight(groupName === this.activeGroup ? FontWeight.Bold : FontWeight.Medium)
                  .fontColor(groupName === this.activeGroup ? CLASHIC_BRAND_ON : CLASHIC_TEXT)
                  .backgroundColor(groupName === this.activeGroup ? CLASHIC_BRAND : CLASHIC_CARD)
                  .border({
                    width: 0.5,
                    color: groupName === this.activeGroup ? CLASHIC_BRAND : CLASHIC_SURFACE_BORDER
                  })
                  .onClick((): void => { this.onSelectGroup(groupName); })
              }, (groupName: string): string => `${groupName}:${groupName === this.activeGroup}`)
            }.padding({ left: 2, right: 2 })
          }
          .width('100%')
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
        }

        // Lightweight Policy Group Control Bar
        Column({ space: 8 }) {
          Row({ space: 8 }) {
            Column({ space: 4 }) {
              Row({ space: 6 }) {
                Text(this.activeGroupType.length > 0 ? this.activeGroupType : 'Selector')
                  .fontSize(11)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(CLASHIC_BRAND)
                  .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  .borderRadius(10)
                  .backgroundColor(CLASHIC_TINT)
                Text(`${this.nodes.length} 个节点`)
                  .fontSize(12)
                  .fontColor(CLASHIC_MUTED)
              }
              Text(this.selectedNode.length > 0 ? this.selectedNode : '自动选择')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(CLASHIC_TEXT)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)

            Button('刷新', { type: ButtonType.Capsule })
              .height(34).padding({ left: 12, right: 12 })
              .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
              .onClick((): void => { this.onRefreshGroups(); })
            Button(this.testing ? '测速中…' : '一键测速', { type: ButtonType.Capsule })
              .height(34).padding({ left: 14, right: 14 })
              .fontSize(12).fontWeight(FontWeight.Medium)
              .enabled(!this.testing)
              .fontColor(CLASHIC_BRAND_ON).backgroundColor(CLASHIC_BRAND)
              .onClick((): void => { this.onTestAll(); })
          }.width('100%').alignItems(VerticalAlign.Center)

          Text(`探针：${this.probeUrl}`)
            .width('100%').fontSize(11).fontColor(CLASHIC_MUTED)
          if (this.statusMessage.length > 0) {
            Text(this.statusMessage).width('100%').fontSize(12).fontColor(CLASHIC_SECONDARY)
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
                  .fontSize(12)
                  .fontWeight(node.delayMs > 0 ? FontWeight.Medium : FontWeight.Normal)
                  .fontColor(this.delayColor(node.delayMs))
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
