export interface MutsumiNativeModule {
  createSession: (homeDir: string, lowMemory: boolean, lenientMode: boolean) => number;
  start: (id: number, configText: string, epoch: number) => number;
  reload: (id: number, configText: string, epoch: number) => number;
  stop: (id: number, epoch: number, timeoutMs: number) => number;
  destroy: (id: number) => void;
  attachTunFd: (id: number, fd: number, mtu: number, epoch: number) => number;
  onNetworkChanged: (id: number) => number;
  statusJson: (id: number) => string;
  setDnsServers: (csv: string) => number;
  shrinkMemory: () => number;
}

declare const nativeModule: MutsumiNativeModule;
export default nativeModule;
