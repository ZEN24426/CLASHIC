/** Platform-free workflow for one-click subscription refresh.
 * Guarantees that download, size, YAML inspection, or storage failures never
 * overwrite the existing saved profile, and that refreshing the active profile
 * mirrors the updated bytes back to the VPN vault before reloading UI state. */

export interface RefreshTrafficLike {
  upload: number;
  download: number;
  total: number;
  expire: number;
  fetchedAt: number;
  available: boolean;
}

export interface RefreshProfileRef {
  id: string;
  url: string;
  active: boolean;
}

export interface RefreshDownloadOutcome {
  status: 'fetched' | 'invalid-url' | 'too-large' | 'bad-response' | 'network-error';
  data?: Uint8Array;
  traffic?: RefreshTrafficLike;
}

export interface RefreshSaveOutcome {
  status: 'updated' | 'not-found' | 'no-url' | 'too-large' | 'invalid-content' | 'save-failed';
  wasActive?: boolean;
}

export interface SubscriptionRefreshAdapters {
  getProfile(id: string): Promise<RefreshProfileRef | undefined>;
  download(url: string): Promise<RefreshDownloadOutcome>;
  saveRefreshed(id: string, data: Uint8Array, traffic: RefreshTrafficLike | undefined): Promise<RefreshSaveOutcome>;
  mirrorActiveToVault(): Promise<void>;
  reloadDisplay(): Promise<void>;
}

export type SubscriptionRefreshStatus =
  | 'updated'
  | 'no-url'
  | 'not-found'
  | 'invalid-url'
  | 'too-large'
  | 'bad-response'
  | 'network-error'
  | 'invalid-content'
  | 'save-failed';

export interface SubscriptionRefreshOutcome {
  status: SubscriptionRefreshStatus;
  mirrored: boolean;
  message: string;
}

export function isRefreshableSubscriptionUrl(url: string): boolean {
  if (typeof url !== 'string') return false;
  const trimmed: string = url.trim();
  return trimmed.startsWith('https://') || trimmed.startsWith('http://');
}

function downloadErrorMessage(status: RefreshDownloadOutcome['status']): string {
  switch (status) {
    case 'invalid-url':
      return '订阅链接无效，未覆盖旧配置。';
    case 'too-large':
      return '订阅内容超过 48 KiB，未覆盖旧配置。';
    case 'bad-response':
      return '服务器未返回可用内容，未覆盖旧配置。';
    default:
      return '网络请求失败，未覆盖旧配置。';
  }
}

function saveErrorMessage(status: RefreshSaveOutcome['status']): string {
  switch (status) {
    case 'not-found':
      return '配置不存在，未覆盖旧配置。';
    case 'no-url':
      return '本地导入配置不支持订阅刷新。';
    case 'too-large':
      return '订阅内容超过 48 KiB，已保留旧配置。';
    case 'invalid-content':
      return '订阅 YAML 无法解析，已保留旧配置。';
    default:
      return '保存更新失败，已保留旧配置。';
  }
}

export async function refreshSubscriptionProfile(
  id: string,
  adapters: SubscriptionRefreshAdapters
): Promise<SubscriptionRefreshOutcome> {
  const profile = await adapters.getProfile(id);
  if (profile === undefined) {
    return { status: 'not-found', mirrored: false, message: '配置不存在。' };
  }
  const targetUrl: string = profile.url.trim();
  if (!isRefreshableSubscriptionUrl(targetUrl)) {
    return { status: 'no-url', mirrored: false, message: '本地导入配置不支持订阅刷新。' };
  }

  let downloadResult: RefreshDownloadOutcome;
  try {
    downloadResult = await adapters.download(targetUrl);
  } catch (_) {
    return { status: 'network-error', mirrored: false, message: '网络请求失败，未覆盖旧配置。' };
  }

  if (downloadResult.status !== 'fetched' || downloadResult.data === undefined) {
    downloadResult.data?.fill(0);
    const status = downloadResult.status === 'fetched' ? 'bad-response' : downloadResult.status;
    return { status, mirrored: false, message: downloadErrorMessage(status) };
  }

  const bytes: Uint8Array = downloadResult.data;
  let saved: RefreshSaveOutcome;
  try {
    saved = await adapters.saveRefreshed(id, bytes, downloadResult.traffic);
  } catch (_) {
    bytes.fill(0);
    return { status: 'save-failed', mirrored: false, message: '保存更新失败，已保留旧配置。' };
  } finally {
    bytes.fill(0);
  }

  if (saved.status !== 'updated') {
    return { status: saved.status, mirrored: false, message: saveErrorMessage(saved.status) };
  }

  const mirrored: boolean = saved.wasActive === true || profile.active;
  if (mirrored) {
    await adapters.mirrorActiveToVault();
  }
  await adapters.reloadDisplay();
  return {
    status: 'updated',
    mirrored,
    message: mirrored ? '订阅已刷新并同步。' : '订阅已刷新。'
  };
}
