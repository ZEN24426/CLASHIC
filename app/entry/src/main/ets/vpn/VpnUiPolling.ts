const POLL_INTERVAL_MS: number = 2000;

type VpnUiCallback = () => void;

const callbacks: Set<VpnUiCallback> = new Set<VpnUiCallback>();
let timerId: number = -1;

function fireCallbacks(): void {
  for (const callback of callbacks) {
    try { callback(); }
    catch (_) { /* a single failing callback must not stop the others */ }
  }
}

export function registerVpnUiPolling(callback: VpnUiCallback): void {
  callbacks.add(callback);
}

export function unregisterVpnUiPolling(callback: VpnUiCallback): void {
  callbacks.delete(callback);
}

export function rebuildVpnUiPolling(): void {
  if (timerId >= 0) {
    clearInterval(timerId);
    timerId = -1;
  }
  try {
    timerId = setInterval(fireCallbacks, POLL_INTERVAL_MS);
  } catch (_) {
    timerId = -1;
  }
}
