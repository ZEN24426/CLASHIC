import { CLASHIC_BRAND, CLASHIC_BRAND_ON, CLASHIC_CARD, CLASHIC_LINE, CLASHIC_MUTED, CLASHIC_RADIUS_CARD, CLASHIC_RADIUS_CONTROL, CLASHIC_RADIUS_INNER, CLASHIC_SECONDARY, CLASHIC_SURFACE_BORDER, CLASHIC_TEXT, CLASHIC_TINT } from './ClashicTheme';
import type { SubscriptionProfile, TrafficInfo } from '../subscription/ProfileModel';

@Component
export struct ClashicConfig {
  @Prop profileReady: boolean = false;
  @Prop saveUnconfirmed: boolean = false;
  @Prop loading: boolean = false;
  @Prop importEnabled: boolean = false;
  @Prop controlsEnabled: boolean = false;
  @Prop nodeCount: number = 0;
  @Prop groupCount: number = 0;
  @Prop ruleCount: number = 0;
  @Prop saveStatus: string = '';
  @Prop inspectionStatus: string = '';
  @Prop profiles: SubscriptionProfile[] = [];
  @Prop profileListReady: boolean = false;
  @Prop trafficMap: Record<string, TrafficInfo | undefined> = {};
  @Prop refreshingId: string = '';
  onSwitch: (id: string) => void = (_: string): void => {};
  onDelete: (id: string) => void = (_: string): void => {};
  onRefresh: (id: string) => void = (_: string): void => {};
  onImport: () => void = (): void => {};
  onAdoptSaved: () => void = (): void => {};

  @Builder
  metric(label: string, count: number) {
    Column({ space: 4 }) {
      Text(`${count}`).fontSize(22).fontWeight(FontWeight.Bold).fontColor(CLASHIC_TEXT)
      Text(label).fontSize(12).fontColor(CLASHIC_SECONDARY)
    }.layoutWeight(1)
  }

  private formatBytes(bytes: number): string {
    if (!Number.isSafeInteger(bytes) || bytes <= 0) return '0 B';
    const units: string[] = ['B', 'KB', 'MB', 'GB', 'TB'];
    let value: number = bytes;
    let unit: number = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value = value / 1024;
      unit++;
    }
    return unit === 0 ? `${value} B` : `${value.toFixed(1)} ${units[unit]}`;
  }

  private trafficOf(profile: SubscriptionProfile): TrafficInfo | undefined {
    const traffic = this.trafficMap[profile.id];
    if (traffic === undefined || !traffic.available) return undefined;
    return traffic;
  }

  private trafficRemainingBytes(profile: SubscriptionProfile): number {
    const traffic = this.trafficOf(profile);
    if (traffic === undefined || traffic.total <= 0) return 0;
    const remaining = traffic.total - (traffic.upload + traffic.download);
    return remaining < 0 ? 0 : remaining;
  }

  private trafficRingVisible(profile: SubscriptionProfile): boolean {
    const traffic = this.trafficOf(profile);
    return traffic !== undefined && traffic.total > 0;
  }

  private trafficRemainingPercent(profile: SubscriptionProfile): number {
    const traffic = this.trafficOf(profile);
    if (traffic === undefined || traffic.total <= 0) return 0;
    const percent = Math.round((this.trafficRemainingBytes(profile) / traffic.total) * 100);
    if (percent < 0) return 0;
    if (percent > 100) return 100;
    return percent;
  }

  private trafficPercentText(profile: SubscriptionProfile): string {
    if (!this.trafficRingVisible(profile)) return '--';
    return `${this.trafficRemainingPercent(profile)}%`;
  }

  private trafficRemainingText(profile: SubscriptionProfile): string {
    const traffic = this.trafficOf(profile);
    if (traffic === undefined) return '流量信息不可用';
    if (traffic.total <= 0) return `已用 ${this.formatBytes(traffic.upload + traffic.download)}`;
    return `${this.formatBytes(this.trafficRemainingBytes(profile))} / ${this.formatBytes(traffic.total)}`;
  }

  private trafficExpireText(profile: SubscriptionProfile): string {
    const traffic = this.trafficOf(profile);
    if (traffic === undefined) return '流量信息不可用';
    if (traffic.expire <= 0) return '未知';
    const date = new Date(traffic.expire * 1000);
    const text = `${date.getFullYear()}-${(date.getMonth() + 1).toString().padStart(2, '0')}-${date.getDate().toString().padStart(2, '0')}`;
    return traffic.expire * 1000 < Date.now() ? `${text}（已过期）` : text;
  }

  private canRefreshProfile(profile: SubscriptionProfile): boolean {
    const trimmed: string = profile.url.trim();
    return trimmed.startsWith('https://') || trimmed.startsWith('http://');
  }

  private profileSubtitle(profile: SubscriptionProfile): string {
    if (!Number.isFinite(profile.updatedAt) || profile.updatedAt <= 0) {
      return profile.panelType;
    }
    const date = new Date(profile.updatedAt);
    const mm = (date.getMonth() + 1).toString().padStart(2, '0');
    const dd = date.getDate().toString().padStart(2, '0');
    const hh = date.getHours().toString().padStart(2, '0');
    const min = date.getMinutes().toString().padStart(2, '0');
    return `${profile.panelType} · 更新于 ${mm}-${dd} ${hh}:${min}`;
  }

  @Builder
  ProfileListItem(profile: SubscriptionProfile) {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Row({ space: 6 }) {
            if (profile.active) {
              Circle().width(8).height(8).fill(CLASHIC_BRAND)
            }
            Text(profile.name).fontSize(15).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
          }
          Text(this.profileSubtitle(profile)).fontSize(12).fontColor(CLASHIC_SECONDARY)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        if (this.trafficRingVisible(profile)) {
          Stack() {
            Progress({ value: this.trafficRemainingPercent(profile), total: 100, type: ProgressType.Ring })
              .width(44).height(44).color(CLASHIC_BRAND).style({ strokeWidth: 4 })
            Text(this.trafficPercentText(profile)).fontSize(10).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
          }
        }
        Column({ space: 4 }) {
          if (this.canRefreshProfile(profile)) {
            Button(this.refreshingId === profile.id ? '刷新中' : '刷新', { type: ButtonType.Normal })
              .height(32).borderRadius(10).hoverEffect(HoverEffect.Highlight).padding({ left: 12, right: 12 })
              .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
              .enabled(this.controlsEnabled && this.refreshingId === '')
              .onClick((): void => { this.onRefresh(profile.id); })
          }
          Button('切换', { type: ButtonType.Normal })
            .height(32).borderRadius(10).hoverEffect(HoverEffect.Highlight).padding({ left: 12, right: 12 })
            .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
            .enabled(this.controlsEnabled && !profile.active && this.refreshingId === '')
            .onClick((): void => { this.onSwitch(profile.id); })
          Button('删除', { type: ButtonType.Normal })
            .height(32).borderRadius(10).hoverEffect(HoverEffect.Highlight).padding({ left: 12, right: 12 })
            .fontSize(12).fontColor(CLASHIC_MUTED).backgroundColor(CLASHIC_TINT)
            .enabled(this.controlsEnabled && this.refreshingId === '')
            .onClick((): void => { this.onDelete(profile.id); })
        }
      }.width('100%')
      Divider().color(CLASHIC_LINE)
      Row() {
        Column({ space: 2 }) {
          Text('剩余').fontSize(11).fontColor(CLASHIC_SECONDARY)
          Text(this.trafficRemainingText(profile)).fontSize(13).fontColor(CLASHIC_TEXT)
        }.layoutWeight(3).alignItems(HorizontalAlign.Start)
        Column({ space: 2 }) {
          Text('过期').fontSize(11).fontColor(CLASHIC_SECONDARY)
          Text(this.trafficExpireText(profile)).fontSize(13).fontColor(CLASHIC_TEXT)
        }.layoutWeight(2).alignItems(HorizontalAlign.Start)
      }.width('100%')
    }.width('100%').padding(12).borderRadius(CLASHIC_RADIUS_INNER).backgroundColor(CLASHIC_TINT)
  }

  build() {
    Column({ space: 12 }) {
      Column({ space: 14 }) {
        Row({ space: 12 }) {
          Column({ space: 4 }) {
            Text('当前配置').fontSize(13).fontColor(CLASHIC_SECONDARY).width('100%')
            Text(this.loading ? '正在载入' :
              (this.profileReady ? '已保存' : (this.saveUnconfirmed ? '保存状态待确认' : '暂无可用配置')))
              .fontSize(22).fontWeight(FontWeight.Bold).fontColor(CLASHIC_TEXT).width('100%')
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          if (this.profileReady) {
            Button('重新导入', { type: ButtonType.Normal })
              .height(44).borderRadius(CLASHIC_RADIUS_CONTROL).hoverEffect(HoverEffect.Highlight).padding({ left: 12, right: 12 })
              .fontSize(14).fontWeight(FontWeight.Medium).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
              .enabled(this.importEnabled).onClick((): void => { this.onImport(); })
          }
        }.width('100%')

        if (this.profileReady) {
          Row() {
            this.metric('节点', this.nodeCount)
            Divider().vertical(true).height(30).color(CLASHIC_LINE)
            this.metric('策略组', this.groupCount)
            Divider().vertical(true).height(30).color(CLASHIC_LINE)
            this.metric('规则', this.ruleCount)
          }.width('100%').padding({ top: 12, bottom: 12 }).borderRadius(CLASHIC_RADIUS_INNER).backgroundColor(CLASHIC_TINT)
        } else if (this.saveUnconfirmed) {
          Button('核验并采用已保存配置', { type: ButtonType.Normal })
            .width('100%').height(44).borderRadius(CLASHIC_RADIUS_CONTROL).hoverEffect(HoverEffect.Highlight)
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
            .enabled(this.importEnabled).onClick((): void => { this.onAdoptSaved(); })
          Button('重新导入配置', { type: ButtonType.Normal })
            .width('100%').height(44).borderRadius(CLASHIC_RADIUS_CONTROL).hoverEffect(HoverEffect.Highlight)
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
            .enabled(this.importEnabled).onClick((): void => { this.onImport(); })
        } else {
          Button('导入配置', { type: ButtonType.Normal })
            .width('100%').height(48).borderRadius(CLASHIC_RADIUS_CONTROL).hoverEffect(HoverEffect.Highlight)
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(CLASHIC_BRAND_ON).backgroundColor(CLASHIC_BRAND)
            .enabled(this.importEnabled).onClick((): void => { this.onImport(); })
        }

        if (!this.importEnabled && this.controlsEnabled) {
          Text('停止 VPN 后可更换配置。').width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY)
        }

        if (this.saveStatus !== '') {
          Text(this.saveStatus).width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY)
        }

        if (this.inspectionStatus !== '') {
          Text(this.inspectionStatus).width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY)
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding(16).borderRadius(CLASHIC_RADIUS_CARD).backgroundColor(CLASHIC_CARD).border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })

      if (this.profileListReady && this.profiles.length > 0) {
        Column({ space: 8 }) {
          Text('订阅配置列表').fontSize(13).fontColor(CLASHIC_SECONDARY).width('100%')
          ForEach(this.profiles, (profile: SubscriptionProfile) => {
            this.ProfileListItem(profile)
          }, (profile: SubscriptionProfile) => profile.id)
        }.width('100%').alignItems(HorizontalAlign.Start)
      } else if (this.profileListReady) {
        Text('暂无可用配置，请导入订阅配置。').width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
