import native from 'libmutsumi_runtime.so';

export enum RuntimeMode {
  EMBEDDED = 'embedded',
  EXTERNAL_PROXY = 'external_proxy',
  DIRECT = 'direct'
}

export enum MutsumiErrorCode {
  E_OK = 0,
  E_INVALID_STATE = 1001,
  E_INVALID_CONFIG = 1002,
  E_PORT_IN_USE = 1003,
  E_LOOP_DETECTED = 1004,
  E_START_FAILED = 1005,
  E_INTERNAL = 1099
}

export interface MutsumiRuntimeOptions {
  homeDir?: string;
  lowMemory?: boolean;
  lenientMode?: boolean;
  mode?: RuntimeMode;
}

export interface MutsumiErrorInfo {
  code: number;
  message: string;
}

export interface MutsumiStatus {
  id: number;
  state: string;
  lifecycle: string;
  code: number;
  message: string;
  epoch: number;
  mixed_port: number;
  controller: string;
  tun_fd: number;
  tun_mtu: number;
  skipped_proxies: number;
  pruned_groups: number;
  last_error: string;
}

export class MutsumiRuntime {
  private sessionId: number = -1;
  private modeValue: RuntimeMode = RuntimeMode.EMBEDDED;
  private lastErrorInfo: MutsumiErrorInfo = { code: MutsumiErrorCode.E_OK, message: '' };

  constructor(mode: RuntimeMode = RuntimeMode.EMBEDDED) {
    this.modeValue = mode;
  }

  get mode(): RuntimeMode {
    return this.modeValue;
  }

  set mode(value: RuntimeMode) {
    this.modeValue = value;
  }

  get session(): number {
    return this.sessionId;
  }

  get lastError(): MutsumiErrorInfo {
    return this.lastErrorInfo;
  }

  create(options?: MutsumiRuntimeOptions): number {
    if (this.sessionId > 0) {
      return this.sessionId;
    }
    const homeDir: string = options?.homeDir ?? '';
    const lowMemory: boolean = options?.lowMemory ?? false;
    const lenientMode: boolean = options?.lenientMode ?? false;
    if (options?.mode !== undefined) {
      this.modeValue = options.mode;
    }
    const id: number = native.createSession(homeDir, lowMemory, lenientMode);
    if (id <= 0) {
      this.lastErrorInfo = {
        code: MutsumiErrorCode.E_INTERNAL,
        message: 'failed to create native session'
      };
      return -1;
    }
    this.sessionId = id;
    return id;
  }

  private ensureSession(): boolean {
    if (this.sessionId > 0) {
      return true;
    }
    const id: number = this.create();
    return id > 0;
  }

  private refreshError(rc: number): number {
    if (rc === 0) {
      this.lastErrorInfo = { code: MutsumiErrorCode.E_OK, message: '' };
      return 0;
    }
    try {
      const parsed: MutsumiStatus = JSON.parse(this.statusJson()) as MutsumiStatus;
      const code: number = parsed.code !== undefined ? parsed.code : MutsumiErrorCode.E_INTERNAL;
      const message: string = parsed.message !== undefined ? parsed.message : parsed.last_error;
      this.lastErrorInfo = { code: code, message: message };
    } catch (_err) {
      this.lastErrorInfo = { code: MutsumiErrorCode.E_INTERNAL, message: 'native call failed' };
    }
    return rc;
  }

  startFlat(flatJson: string, epoch: number = 1): number {
    if (!this.ensureSession()) {
      return -1;
    }
    return this.refreshError(native.start(this.sessionId, flatJson, epoch));
  }

  startYaml(yaml: string, epoch: number = 1): number {
    if (!this.ensureSession()) {
      return -1;
    }
    return this.refreshError(native.start(this.sessionId, yaml, epoch));
  }

  reloadFlat(flatJson: string, epoch: number): number {
    if (!this.ensureSession()) {
      return -1;
    }
    return this.refreshError(native.reload(this.sessionId, flatJson, epoch));
  }

  reloadYaml(yaml: string, epoch: number): number {
    if (!this.ensureSession()) {
      return -1;
    }
    return this.refreshError(native.reload(this.sessionId, yaml, epoch));
  }

  stop(epoch: number, timeoutMs: number = 2000): number {
    if (!this.ensureSession()) {
      return -1;
    }
    return this.refreshError(native.stop(this.sessionId, epoch, timeoutMs));
  }

  attachTunFd(fd: number, mtu: number, epoch: number): number {
    if (!this.ensureSession()) {
      return -1;
    }
    return this.refreshError(native.attachTunFd(this.sessionId, fd, mtu, epoch));
  }

  onNetworkChanged(): number {
    if (!this.ensureSession()) {
      return -1;
    }
    return this.refreshError(native.onNetworkChanged(this.sessionId));
  }

  setDnsServers(csv: string): number {
    return this.refreshError(native.setDnsServers(csv));
  }

  statusJson(): string {
    if (this.sessionId <= 0) {
      return '{"state":"idle","lifecycle":"STOPPED","code":0,"message":""}';
    }
    return native.statusJson(this.sessionId);
  }

  status(): MutsumiStatus {
    return JSON.parse(this.statusJson()) as MutsumiStatus;
  }

  shrinkMemory(): number {
    return native.shrinkMemory();
  }

  // onBackground 在应用退后台时调用：触发内存收缩，释放临时分配。
  onBackground(): number {
    return this.shrinkMemory();
  }

  destroy(): void {
    if (this.sessionId > 0) {
      native.destroy(this.sessionId);
      this.sessionId = -1;
    }
    this.lastErrorInfo = { code: MutsumiErrorCode.E_OK, message: '' };
  }
}
