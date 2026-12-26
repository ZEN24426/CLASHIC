import { ReadmePanelAccount } from '../subscription/ReadmeAccountStore';
import type { PanelType } from '../subscription/ProfileModel';
import { discoverReadmeSites, ReadmeSite } from '../subscription/ReadmeDiscovery';
import { ReadmeSubscription, requestReadmeSubscription } from '../subscription/ReadmePanel';
import { readmeNetwork, readmeUrlParser } from '../subscription/ReadmeSubscriptionNetwork';
import { ClashicControlClient, formatControlError } from '../ClashicControlClient';
import type { ImportResultDto } from '../ClashicControlClient';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { promptAction } from '@kit.ArkUI';
import { CLASHIC_BRAND, CLASHIC_CANVAS, CLASHIC_SECONDARY, CLASHIC_TEXT, CLASHIC_TINT, CLASHIC_BRAND_ON, CLASHIC_RADIUS_INNER } from './ClashicTheme';

@Component
export struct ClashicReadmeImport {
  @Prop canImport: boolean = false;
  @Prop accounts: ReadmePanelAccount[] = [];
  canContinue: () => boolean = (): boolean => false;
  onBack: () => void = (): void => {};
  onImport: (url: string, panel: PanelType) => void = (_: string, __: PanelType): void => {};
  onImported: (result: ImportResultDto) => void = (_: ImportResultDto): void => {};
  onSaveAccount: (account: ReadmePanelAccount) => void = (_: ReadmePanelAccount): void => {};
  onRemoveAccount: (origin: string) => void = (_: string): void => {};
  @State private source: string = '';
  @State private sites: ReadmeSite[] = [];
  @State private origin: string = '';
  @State private email: string = '';
  @State private password: string = '';
  @State private subscription: ReadmeSubscription | undefined = undefined;
  @State private status: string = '';
  @State private busy: boolean = false;
  private revision: number = 0;

  aboutToDisappear(): void {
    this.revision++;
    this.email = '';
    this.password = '';
    this.subscription = undefined;
  }

  private isCurrent(revision: number): boolean {
    return revision === this.revision && this.canImport && this.canContinue();
  }

  private async findSites(): Promise<void> {
    if (this.busy || !this.canImport || !this.canContinue() || this.source.trim().length === 0) return;
    const revision = ++this.revision;
    this.sites = [];
    this.busy = true;
    this.status = '正在读取发布页并探测入口…';
    try {
      const found = await discoverReadmeSites(this.source, readmeUrlParser, readmeNetwork,
        (): boolean => this.isCurrent(revision));
      if (!this.isCurrent(revision)) return;
      this.sites = found;
      this.status = found.length > 0 ? '' : '发布页中没有找到 HTTPS 面板入口。';
    } catch (error) {
      if (!this.isCurrent(revision)) return;
      this.status = (error as Error).message === 'invalid-source' ?
        '请输入有效的 HTTPS 发布页或仓库地址。' : '无法读取发布页，请检查地址和网络。';
    } finally {
      if (revision === this.revision) this.busy = false;
    }
  }

  private selectSite(site: ReadmeSite): void {
    if (this.busy || !this.canImport) return;
    this.origin = site.origin;
    this.status = '';
  }

  private returnToSites(): void {
    this.revision++;
    this.origin = '';
    this.email = '';
    this.password = '';
    this.subscription = undefined;
    this.busy = false;
    this.status = '';
  }

  private async login(): Promise<void> {
    if (this.busy || !this.canImport || !this.canContinue() || !this.origin || !this.email.trim() || !this.password) return;
    const revision = ++this.revision;
    const password = this.password;
    const email = this.email.trim();
    this.password = '';
    this.busy = true;
    this.status = '正在登录并获取订阅地址…';
    try {
      hilog.info(0x0000, 'ClashicCB', '[ClashicCB] readmeLogin start origin=%{public}s', this.origin);
      const res = await ClashicControlClient.readmeLoginAndImportAsync(this.origin, email, password);
      hilog.info(0x0000, 'ClashicCB', '[ClashicCB] readmeLogin ok=%{public}s size=%{public}d err=%{public}s',
        String(res.ok), res.byteSize ?? 0, res.error ? res.error.code : '');
      if (revision !== this.revision) return;
      if (!res.ok) {
        const msg = formatControlError(res.error);
        this.status = msg;
        try { promptAction.showToast({ message: msg, duration: 3000 }); } catch (_) { /* ignore */ }
        return;
      }
      this.email = '';
      const saved: ReadmePanelAccount = {
        origin: this.origin, email: email, password: password, source: this.source.trim()
      };
      this.onSaveAccount(saved);
      const okMsg = `导入成功（${res.panelType ?? 'panel'}，${res.byteSize ?? 0} B，重定向 ${res.redirectCount ?? 0} 次）`;
      this.status = okMsg;
      try { promptAction.showToast({ message: okMsg, duration: 3000 }); } catch (_) { /* ignore */ }
      this.onImported(res);
      return;
    } catch (error) {
      if (revision !== this.revision) return;
      const code = (error as Error).message;
      if (code === 'rejected' || code === 'invalid-credentials') {
        this.status = '面板未接受登录，请核对入口、账号和密码。';
      } else if (code === 'unsupported') {
        this.status = '未能从该入口取得订阅。请确认面板类型和账号的订阅状态。';
      } else {
        this.status = `获取订阅失败：${code}`;
      }
      try { promptAction.showToast({ message: this.status, duration: 3000 }); } catch (_) { /* ignore */ }
    } finally {
      if (revision === this.revision) this.busy = false;
    }
  }

  /** Re-queries the subscription with a saved panel account without asking
   * for credentials again. The saved password is used only for this request. */
  private async queryAccount(account: ReadmePanelAccount): Promise<void> {
    if (this.busy || !this.canImport || !this.canContinue() || this.subscription !== undefined) return;
    const revision = ++this.revision;
    this.origin = account.origin;
    this.busy = true;
    this.status = '正在使用已保存的账号查询订阅…';
    try {
      hilog.info(0x0000, 'ClashicCB', '[ClashicCB] readmeQuery start origin=%{public}s', account.origin);
      const res = await ClashicControlClient.readmeLoginAndImportAsync(account.origin, account.email, account.password);
      hilog.info(0x0000, 'ClashicCB', '[ClashicCB] readmeQuery ok=%{public}s size=%{public}d err=%{public}s',
        String(res.ok), res.byteSize ?? 0, res.error ? res.error.code : '');
      if (revision !== this.revision) return;
      if (!res.ok) {
        const msg = formatControlError(res.error);
        this.status = msg;
        try { promptAction.showToast({ message: msg, duration: 3000 }); } catch (_) { /* ignore */ }
        return;
      }
      const okMsg = `查询并导入成功（${res.panelType ?? 'panel'}，${res.byteSize ?? 0} B，重定向 ${res.redirectCount ?? 0} 次）`;
      this.status = okMsg;
      try { promptAction.showToast({ message: okMsg, duration: 3000 }); } catch (_) { /* ignore */ }
      this.onImported(res);
      return;
    } catch (error) {
      if (revision !== this.revision) return;
      const code = (error as Error).message;
      if (code === 'rejected' || code === 'invalid-credentials') {
        this.status = '面板未接受已保存的账号，请重新登录或更新密码。';
      } else if (code === 'unsupported') {
        this.status = '未能从该入口取得订阅。请确认面板类型和账号的订阅状态。';
      } else {
        this.status = `查询订阅失败：${code}`;
      }
      try { promptAction.showToast({ message: this.status, duration: 3000 }); } catch (_) { /* ignore */ }
    } finally {
      if (revision === this.revision) this.busy = false;
    }
  }

  @Builder
  BackButton(label: string, action: () => void) {
    Button(label, { type: ButtonType.Capsule }).height(45).layoutWeight(1)
      .fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT).onClick(action)
  }

  /* Availability must be passed as a callback: a by-value boolean parameter of a
   * private @Builder is snapshotted once and never re-evaluated when the state
   * it was computed from changes (faqs-arkui-1078), which left the buttons
   * permanently disabled after the user typed input. */
  @Builder
  PrimaryButton(label: string, available: () => boolean, action: () => void) {
    Button(label, { type: ButtonType.Capsule }).height(45).layoutWeight(2)
      .fontColor(CLASHIC_BRAND_ON).backgroundColor(CLASHIC_BRAND).enabled(available()).onClick(action)
  }

  @Builder
  SiteDiscovery() {
    Text('README 订阅').width('100%').fontSize(18).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
    TextInput({ placeholder: '发布页、仓库或 README 的 HTTPS 地址', text: this.source })
      .width('100%').height(48).backgroundColor(CLASHIC_CANVAS).fontColor(CLASHIC_TEXT)
      .type(InputType.URL).enableAutoFill(false).maxLength(2048).enterKeyType(EnterKeyType.Search)
      .enabled(!this.busy).accessibilityText('README 发布页地址')
      .onChange((value: string) => {
        if (value === this.source) return;
        this.source = value;
        this.sites = [];
        this.status = '';
      })
      .onSubmit((): void => { void this.findSites(); })
    Row({ space: 10 }) {
      this.BackButton('返回', this.onBack)
      this.PrimaryButton('查找入口', (): boolean => !this.busy && this.canImport && this.source.trim().length > 0,
        (): void => { void this.findSites(); })
    }.width('100%')
    if (this.accounts.length > 0) {
      Text('已保存的账号').width('100%').fontSize(14).fontColor(CLASHIC_SECONDARY)
      Column({ space: 5 }) {
        ForEach(this.accounts, (account: ReadmePanelAccount) => {
          Row({ space: 8 }) {
            Column({ space: 2 }) {
              Text(account.origin.slice('https://'.length)).fontSize(14).fontColor(CLASHIC_TEXT)
              Text(account.email).fontSize(12).fontColor(CLASHIC_SECONDARY)
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            Button('查询', { type: ButtonType.Normal })
              .height(32).borderRadius(10).hoverEffect(HoverEffect.Highlight).padding({ left: 12, right: 12 }).fontSize(12)
              .fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
              .enabled(!this.busy && this.canImport)
              .accessibilityText(`查询已保存的账号 ${account.email}`)
              .onClick((): void => { void this.queryAccount(account); })
            Button('删除', { type: ButtonType.Normal })
              .height(32).borderRadius(10).hoverEffect(HoverEffect.Highlight).padding({ left: 12, right: 12 }).fontSize(12)
              .fontColor(CLASHIC_SECONDARY).backgroundColor(CLASHIC_TINT)
              .enabled(!this.busy)
              .accessibilityText(`删除已保存的账号 ${account.email}`)
              .onClick((): void => { this.onRemoveAccount(account.origin); })
          }.width('100%').padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .borderRadius(CLASHIC_RADIUS_INNER).backgroundColor(CLASHIC_CANVAS)
        }, (account: ReadmePanelAccount): string => account.origin)
      }.width('100%')
    }
    if (this.sites.length > 0) {
      Text('选择服务商的官方入口').width('100%').fontSize(14).fontColor(CLASHIC_SECONDARY)
      Scroll() {
        Column({ space: 5 }) {
          ForEach(this.sites, (site: ReadmeSite) => {
            Button({ type: ButtonType.Normal }) {
              Row({ space: 8 }) {
                Text(site.host).layoutWeight(1).fontSize(14).fontColor(CLASHIC_TEXT)
                Text(site.latency >= 0 ? `${site.latency} ms` : '未测通')
                  .fontSize(13).fontColor(CLASHIC_SECONDARY)
              }.width('100%')
            }.width('100%').constraintSize({ minHeight: 44 }).padding({ left: 12, right: 12 })
              .borderRadius(CLASHIC_RADIUS_INNER).backgroundColor(CLASHIC_CANVAS).enabled(!this.busy && this.canImport)
              .onClick((): void => this.selectSite(site))
          }, (site: ReadmeSite): string => site.origin)
        }.width('100%')
      }.width('100%').constraintSize({ maxHeight: 232 }).scrollBar(BarState.Auto)
    }
  }

  @Builder
  AccountLogin() {
    Text('授权登录').width('100%').fontSize(18).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
    Text(this.origin).width('100%').fontSize(14).fontWeight(FontWeight.Medium).fontColor(CLASHIC_BRAND)
    Text('核对官方域名。确认后，账号和密码会发送到上方入口。')
      .width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY)
    TextInput({ placeholder: '账号邮箱', text: this.email })
      .width('100%').height(46).backgroundColor(CLASHIC_CANVAS).fontColor(CLASHIC_TEXT)
      .type(InputType.Email).enableAutoFill(false).maxLength(320).enabled(!this.busy)
      .accessibilityText('账号邮箱').onChange((value: string) => { this.email = value; })
    TextInput({ placeholder: '密码', text: this.password })
      .width('100%').height(46).backgroundColor(CLASHIC_CANVAS).fontColor(CLASHIC_TEXT)
      .type(InputType.Password).enableAutoFill(false).maxLength(1024).enabled(!this.busy)
      .accessibilityText('密码').onChange((value: string) => { this.password = value; })
    Row({ space: 10 }) {
      this.BackButton('返回', (): void => this.returnToSites())
      this.PrimaryButton('确认信任并登录', (): boolean => !this.busy && this.canImport &&
        this.email.trim().length > 0 && this.password.length > 0, (): void => { void this.login(); })
    }.width('100%')
  }

  @Builder
  SubscriptionReview() {
    Text('已获取订阅').width('100%').fontSize(18).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
    Text(this.subscription?.host ?? '').width('100%').fontSize(15)
      .fontWeight(FontWeight.Medium).fontColor(CLASHIC_BRAND)
    Text(`${this.subscription?.panel ?? ''} · 确认域名后下载并导入 Clash 格式配置。`)
      .width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY)
    Row({ space: 10 }) {
      this.BackButton('返回', (): void => this.returnToSites())
      this.PrimaryButton('下载并保存', (): boolean => this.canImport, (): void => {
        const subscription = this.subscription;
        if (this.canImport && this.canContinue() && subscription !== undefined) {
          const panelType: PanelType = subscription.panel === 'SSPanel' ? 'SSPanel' : 'V2Board';
          this.onImport(subscription.url, panelType);
        }
      })
    }.width('100%')
  }

  build() {
    Column({ space: 9 }) {
      if (this.subscription !== undefined) {
        this.SubscriptionReview()
      } else if (this.origin.length > 0) {
        this.AccountLogin()
      } else {
        this.SiteDiscovery()
      }
      if (this.status.length > 0) {
        Text(this.status).width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
