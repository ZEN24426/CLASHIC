import {
  CLASHIC_BRAND,
  CLASHIC_BRAND_ON,
  CLASHIC_CARD,
  CLASHIC_LINE,
  CLASHIC_MUTED,
  CLASHIC_RADIUS_CARD,
  CLASHIC_RADIUS_CONTROL,
  CLASHIC_RADIUS_INNER,
  CLASHIC_SECONDARY,
  CLASHIC_SURFACE_BORDER,
  CLASHIC_TEXT,
  CLASHIC_TINT
} from './ClashicTheme';
import type { ProfileCardDto } from '../ClashicControlClient';

@Component
export struct ClashicConfig {
  @Prop profiles: ProfileCardDto[] = [];
  @Prop activeProfileId: string = '';
  @Prop nodeCount: number = 0;
  @Prop groupCount: number = 0;
  @Prop ruleCount: number = 0;
  @Prop statusMessage: string = '';
  @Prop busy: boolean = false;
  @Prop refreshingId: string = '';
  onImport: () => void = (): void => {};
  onSwitch: (id: string) => void = (_: string): void => {};
  onRefresh: (id: string) => void = (_: string): void => {};
  onDelete: (id: string) => void = (_: string): void => {};

  @Builder
  metric(label: string, count: number) {
    Column({ space: 4 }) {
      Text(`${count}`).fontSize(22).fontWeight(FontWeight.Bold).fontColor(CLASHIC_TEXT)
      Text(label).fontSize(12).fontColor(CLASHIC_SECONDARY)
    }.layoutWeight(1)
  }

  private formatBytes(bytes: number): string {
    if (!Number.isFinite(bytes) || bytes <= 0) return '0 B';
    const units: string[] = ['B', 'KB', 'MB', 'GB', 'TB'];
    let value = bytes;
    let unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return unit === 0 ? `${Math.round(value)} B` : `${value.toFixed(1)} ${units[unit]}`;
  }

  private trafficRemainingText(profile: ProfileCardDto): string {
    const t = profile.traffic;
    if (!t) return '无流量信息';
    if (t.total <= 0) return `已用 ${this.formatBytes(t.upload + t.download)}`;
    const rem = Math.max(0, t.total - (t.upload + t.download));
    return `${this.formatBytes(rem)} / ${this.formatBytes(t.total)}`;
  }

  private trafficExpireText(profile: ProfileCardDto): string {
    const t = profile.traffic;
    if (!t || t.expire <= 0) return '长期 / 未知';
    const d = new Date(t.expire * 1000);
    const label = `${d.getFullYear()}-${(d.getMonth() + 1).toString().padStart(2, '0')}-${d.getDate().toString().padStart(2, '0')}`;
    return t.expire * 1000 < Date.now() ? `${label}（已过期）` : label;
  }

  private trafficPercent(profile: ProfileCardDto): number {
    const t = profile.traffic;
    if (!t || t.total <= 0) return 0;
    const rem = Math.max(0, t.total - (t.upload + t.download));
    return Math.min(100, Math.max(0, Math.round((rem / t.total) * 100)));
  }

  private profileSubtitle(profile: ProfileCardDto): string {
    const tag = profile.panelType || profile.sourceKind || 'local';
    if (profile.updatedAtMs <= 0) return `${tag} · ${this.formatBytes(profile.byteSize)}`;
    const d = new Date(profile.updatedAtMs);
    const mm = (d.getMonth() + 1).toString().padStart(2, '0');
    const dd = d.getDate().toString().padStart(2, '0');
    const hh = d.getHours().toString().padStart(2, '0');
    const min = d.getMinutes().toString().padStart(2, '0');
    return `${tag} · ${this.formatBytes(profile.byteSize)} · ${mm}-${dd} ${hh}:${min}`;
  }

  private canRefresh(profile: ProfileCardDto): boolean {
    const u = profile.sourceUrl.trim().toLowerCase();
    return u.startsWith('https://') || u.startsWith('http://');
  }

  @Builder
  ProfileCard(profile: ProfileCardDto) {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Row({ space: 6 }) {
            if (profile.id === this.activeProfileId) {
              Circle().width(8).height(8).fill(CLASHIC_BRAND)
            }
            Text(profile.name).fontSize(15).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
          }
          Text(this.profileSubtitle(profile)).fontSize(12).fontColor(CLASHIC_SECONDARY)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)

        if (profile.traffic && profile.traffic.total > 0) {
          Stack() {
            Progress({ value: this.trafficPercent(profile), total: 100, type: ProgressType.Ring })
              .width(44).height(44).color(CLASHIC_BRAND).style({ strokeWidth: 4 })
            Text(`${this.trafficPercent(profile)}%`).fontSize(10).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
          }
        }

        Column({ space: 4 }) {
          if (this.canRefresh(profile)) {
            Button(this.refreshingId === profile.id ? '刷新中' : '刷新', { type: ButtonType.Normal })
              .height(32).borderRadius(10).padding({ left: 12, right: 12 })
              .fontSize(12).fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
              .enabled(!this.busy && this.refreshingId === '')
              .onClick((): void => { this.onRefresh(profile.id); })
          }
          Button(profile.id === this.activeProfileId ? '当前使用' : '切换', { type: ButtonType.Normal })
            .height(32).borderRadius(10).padding({ left: 12, right: 12 })
            .fontSize(12)
            .fontColor(profile.id === this.activeProfileId ? CLASHIC_BRAND_ON : CLASHIC_BRAND)
            .backgroundColor(profile.id === this.activeProfileId ? CLASHIC_BRAND : CLASHIC_TINT)
            .enabled(!this.busy && profile.id !== this.activeProfileId)
            .onClick((): void => { this.onSwitch(profile.id); })
          Button('删除', { type: ButtonType.Normal })
            .height(32).borderRadius(10).padding({ left: 12, right: 12 })
            .fontSize(12).fontColor(CLASHIC_MUTED).backgroundColor(CLASHIC_TINT)
            .enabled(!this.busy && this.refreshingId === '')
            .onClick((): void => { this.onDelete(profile.id); })
        }
      }.width('100%')

      if (profile.traffic) {
        Divider().color(CLASHIC_LINE)
        Row() {
          Column({ space: 2 }) {
            Text('剩余').fontSize(11).fontColor(CLASHIC_SECONDARY)
            Text(this.trafficRemainingText(profile)).fontSize(13).fontColor(CLASHIC_TEXT)
          }.layoutWeight(3).alignItems(HorizontalAlign.Start)
          Column({ space: 2 }) {
            Text('到期').fontSize(11).fontColor(CLASHIC_SECONDARY)
            Text(this.trafficExpireText(profile)).fontSize(13).fontColor(CLASHIC_TEXT)
          }.layoutWeight(2).alignItems(HorizontalAlign.Start)
        }.width('100%')
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(CLASHIC_RADIUS_INNER)
    .backgroundColor(CLASHIC_TINT)
  }

  build() {
    Column({ space: 12 }) {
      Column({ space: 14 }) {
        Row({ space: 12 }) {
          Column({ space: 4 }) {
            Text('当前配置').fontSize(13).fontColor(CLASHIC_SECONDARY).width('100%')
            Text(this.profiles.length > 0 ? '已就绪' : '暂无配置')
              .fontSize(22).fontWeight(FontWeight.Bold).fontColor(CLASHIC_TEXT).width('100%')
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Button(this.profiles.length > 0 ? '导入新配置' : '导入配置', { type: ButtonType.Normal })
            .height(44).borderRadius(CLASHIC_RADIUS_CONTROL).padding({ left: 14, right: 14 })
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor(CLASHIC_BRAND_ON).backgroundColor(CLASHIC_BRAND)
            .enabled(!this.busy)
            .onClick((): void => { this.onImport(); })
        }.width('100%')

        if (this.profiles.length > 0) {
          Row() {
            this.metric('节点', this.nodeCount)
            Divider().vertical(true).height(30).color(CLASHIC_LINE)
            this.metric('策略组', this.groupCount)
            Divider().vertical(true).height(30).color(CLASHIC_LINE)
            this.metric('规则', this.ruleCount)
          }.width('100%').padding({ top: 12, bottom: 12 }).borderRadius(CLASHIC_RADIUS_INNER).backgroundColor(CLASHIC_TINT)
        }

        if (this.statusMessage !== '') {
          Text(this.statusMessage).width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY)
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(16)
      .borderRadius(CLASHIC_RADIUS_CARD)
      .backgroundColor(CLASHIC_CARD)
      .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })

      if (this.profiles.length > 0) {
        Column({ space: 8 }) {
          Text('订阅配置列表（随时无锁切换）').fontSize(13).fontColor(CLASHIC_SECONDARY).width('100%')
          ForEach(this.profiles, (profile: ProfileCardDto) => {
            this.ProfileCard(profile)
          }, (profile: ProfileCardDto): string => `${profile.id}:${profile.revision}:${profile.id === this.activeProfileId}`)
        }.width('100%').alignItems(HorizontalAlign.Start)
      } else {
        Text('点击上方「导入配置」，支持二维码、订阅链接、节点 URI、YAML 文本、本地文件及 README 面板登录。')
          .width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
