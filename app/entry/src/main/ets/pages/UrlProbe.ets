import { url } from '@kit.ArkTS';
import { checkedUrl, ParsedUrl, UrlParser } from '../subscription/SubscriptionMigration';

class DeviceParser implements UrlParser {
  parse(value: string, base?: string): ParsedUrl {
    return url.URL.parseURL(value, base);
  }
}

interface Fixture {
  input: string;
  base: string | undefined;
  expected: string;
}

@Entry
@Component
struct UrlProbe {
  @State result: string = '正在运行';

  aboutToAppear(): void {
    const parser = new DeviceParser();
    const fixtures: Fixture[] = [
      { input: 'https://EXAMPLE.com:443/a/../b?q=x', base: undefined, expected: 'https://example.com/b?q=x' },
      { input: '../next', base: 'https://example.com/a/b', expected: 'https://example.com/next' },
      { input: '//other.example/path', base: 'https://example.com/a', expected: 'https://other.example/path' },
      { input: 'https://例子.测试/path', base: undefined, expected: 'https://xn--fsqu00a.xn--0zwm56d/path' },
      { input: 'http://example.com/', base: undefined, expected: '' },
      { input: 'https://user@example.com/', base: undefined, expected: '' },
      { input: 'https://@example.com/', base: undefined, expected: '' },
      { input: 'https://127.0.0.1/', base: undefined, expected: '' },
      { input: 'https://0x7f000001/', base: undefined, expected: '' },
      { input: 'https://example.local/', base: undefined, expected: '' },
      { input: 'https://example.com/#fragment', base: undefined, expected: '' },
      { input: 'https://example.com\\@evil.test/', base: undefined, expected: '' },
      { input: 'https://example.com:99999/', base: undefined, expected: '' },
    ];
    let failures: string = '';
    fixtures.forEach((fixture: Fixture, index: number): void => {
      let actual: string = '';
      try { actual = checkedUrl(fixture.input, parser, fixture.base).href; } catch (_) { actual = ''; }
      if (actual !== fixture.expected) failures += `${index + 1}: ${actual || '拒绝'} `;
    });
    if (failures.length > 0) {
      try { failures += `IDN=${url.URL.parseURL('https://例子.测试/path').hostname}`; } catch (_) { failures += 'IDN=解析错误'; }
    }
    this.result = failures.length === 0 ? `通过 ${fixtures.length}/${fixtures.length}` : `失败用例: ${failures}`;
  }

  build() {
    Column({ space: 20 }) {
      Text('订阅地址解析离线测试').fontSize(24)
      Text(this.result).fontSize(20)
      Text('仅使用合成测试地址，不联网。').fontSize(14)
    }.width('100%').height('100%').justifyContent(FlexAlign.Center)
  }
}
