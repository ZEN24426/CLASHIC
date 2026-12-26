import { ClashicControlClient, formatControlError } from '../ClashicControlClient';
import type { ImportResultDto } from '../ClashicControlClient';
import {
  CLASHIC_BRAND,
  CLASHIC_BRAND_ON,
  CLASHIC_CANVAS,
  CLASHIC_RADIUS_INNER,
  CLASHIC_SECONDARY,
  CLASHIC_TEXT,
  CLASHIC_TINT
} from './ClashicTheme';

/**
 * Clean README / panel login importer backed directly by mortis control plane
 * (V2Board/Xboard JSON + SSPanel fallback, 16 MiB, <=5 redirects).
 */
@Component
export struct ClashicReadmeImport {
  onBack: () => void = (): void => {};
  onImported: (result: ImportResultDto) => void = (_: ImportResultDto): void => {};
  @State private origin: string = '';
  @State private email: string = '';
  @State private password: string = '';
  @State private status: string = '';
  @State private busy: boolean = false;

  private async submit(): Promise<void> {
    if (this.busy) return;
    const rawOrigin = this.origin.trim();
    const rawEmail = this.email.trim();
    const rawPassword = this.password;
    if (!rawOrigin.startsWith('https://') || !rawEmail.includes('@') || !rawPassword) {
      this.status = '请输入有效的 HTTPS 面板地址、邮箱与密码。';
      return;
    }
    this.busy = true;
    this.status = '正在登录面板并获取订阅（支持 V2Board / Xboard / SSPanel）…';
    try {
      const res = await ClashicControlClient.readmeLoginAndImportAsync(rawOrigin, rawEmail, rawPassword);
      if (!res.ok) {
        this.status = formatControlError(res.error);
        return;
      }
      this.password = '';
      this.status = `导入成功（${res.panelType ?? 'panel'}，${res.byteSize ?? 0} B，重定向 ${res.redirectCount ?? 0} 次）`;
      this.onImported(res);
    } catch (error) {
      this.status = `登录导入异常：${error instanceof Error ? error.message : String(error)}`;
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 10 }) {
      Text('README / 面板登录导入')
        .width('100%').fontSize(17).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
      Text('自动识别 V2Board / Xboard 与 SSPanel，拉取最新订阅并写入控制面。')
        .width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY)
      TextInput({ placeholder: 'https://panel.example.com', text: this.origin })
        .width('100%').height(46).borderRadius(CLASHIC_RADIUS_INNER)
        .backgroundColor(CLASHIC_CANVAS).fontColor(CLASHIC_TEXT)
        .type(InputType.URL).enableAutoFill(false).enabled(!this.busy)
        .onChange((v: string) => { this.origin = v; })
      TextInput({ placeholder: '账号邮箱', text: this.email })
        .width('100%').height(46).borderRadius(CLASHIC_RADIUS_INNER)
        .backgroundColor(CLASHIC_CANVAS).fontColor(CLASHIC_TEXT)
        .type(InputType.Email).enableAutoFill(false).enabled(!this.busy)
        .onChange((v: string) => { this.email = v; })
      TextInput({ placeholder: '密码', text: this.password })
        .width('100%').height(46).borderRadius(CLASHIC_RADIUS_INNER)
        .backgroundColor(CLASHIC_CANVAS).fontColor(CLASHIC_TEXT)
        .type(InputType.Password).enableAutoFill(false).enabled(!this.busy)
        .onChange((v: string) => { this.password = v; })
      Row({ space: 10 }) {
        Button('返回', { type: ButtonType.Capsule })
          .height(44).layoutWeight(1)
          .fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
          .enabled(!this.busy)
          .onClick((): void => { this.onBack(); })
        Button(this.busy ? '登录中…' : '登录并导入', { type: ButtonType.Capsule })
          .height(44).layoutWeight(2)
          .fontColor(CLASHIC_BRAND_ON).backgroundColor(CLASHIC_BRAND)
          .enabled(!this.busy && this.origin.trim().length > 0 && this.email.trim().length > 0 && this.password.length > 0)
          .onClick((): void => { void this.submit(); })
      }.width('100%')
      if (this.status.length > 0) {
        Text(this.status).width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
