import type { VpnControlCommand } from './VpnControlProtocol.ts';
import { validVpnCommand, validVpnRequestId } from './VpnControlProtocol.ts';

/** The same exclusive cross-process lock must cover every writer and claimer. */
export interface ListenerGenerationPorts {
  acquire(): Promise<boolean>;
  release(): Promise<boolean>;
  readCommand(): Promise<VpnControlCommand | undefined>;
  writeCommand(command: VpnControlCommand): Promise<void>;
  readState(): Promise<string | undefined>;
  writeState(value: string): Promise<void>;
}
type Phase = 'pending' | 'challenged' | 'approved' | 'claimed' | 'terminal';
type Generation = { version: 1; sequence: number; phase: Phase; challenge: string; command: VpnControlCommand };

function parseState(raw: string | undefined): Generation | undefined {
  if (raw === undefined) return undefined;
  if (typeof raw !== 'string' || raw.length === 0 || raw.length > 512) throw new Error('generation unavailable');
  const value = JSON.parse(raw) as Generation;
  if (!value || typeof value !== 'object' || Array.isArray(value) || Object.keys(value).length !== 5 ||
    value.version !== 1 || !Number.isSafeInteger(value.sequence) || value.sequence < 1 ||
    (value.phase !== 'pending' && value.phase !== 'challenged' && value.phase !== 'approved' && value.phase !== 'claimed' && value.phase !== 'terminal') ||
    ((value.phase === 'pending' || value.phase === 'terminal') ? value.challenge !== '' : !validVpnRequestId(value.challenge)) ||
    !validVpnCommand(value.command) || value.command.action !== 'start' ||
    encode(value.sequence, value.phase, value.command, value.challenge) !== raw) {
    throw new Error('generation unavailable');
  }
  return value;
}
function snapshot(command: VpnControlCommand): VpnControlCommand {
  return { version: 2, id: command.id, action: 'start', groupIndex: command.groupIndex,
    timeoutMs: command.timeoutMs, listenerConsent: command.listenerConsent };
}
function sameRequest(a: VpnControlCommand | undefined, b: VpnControlCommand): boolean {
  return a !== undefined && validVpnCommand(a) && a.id === b.id && a.groupIndex === b.groupIndex &&
    a.timeoutMs === b.timeoutMs && a.listenerConsent === b.listenerConsent;
}
function encode(sequence: number, phase: Phase, command: VpnControlCommand, challenge: string = ''): string {
  return JSON.stringify({ version: 1, sequence, phase, challenge, command: snapshot(command) });
}
async function held<T>(ports: ListenerGenerationPorts, action: () => Promise<T>): Promise<T> {
  if (!await ports.acquire()) throw new Error('generation unavailable');
  let released = false;
  try { return await action(); }
  finally {
    try { released = await ports.release(); } catch (_) { released = false; }
    if (!released) throw new Error('generation unavailable');
  }
}
async function putState(ports: ListenerGenerationPorts, encoded: string): Promise<void> {
  await ports.writeState(encoded);
  if (await ports.readState() !== encoded) throw new Error('generation unavailable');
}

/** Publish pending before start, terminal before stop. A crash between writes
 * can only block dispatch. A new start also needs independent OS reconciliation. */
export async function writeListenerGenerationCommand(ports: ListenerGenerationPorts, command: VpnControlCommand): Promise<void> {
  if (!validVpnCommand(command)) throw new Error('generation unavailable');
  const current = snapshot(command);
  const action = command.action;
  await held(ports, async (): Promise<void> => {
    const previous = parseState(await ports.readState());
    if (action === 'start') {
      if (previous !== undefined && (previous.phase !== 'terminal' || previous.command.id === current.id ||
        previous.sequence >= Number.MAX_SAFE_INTEGER)) throw new Error('generation unavailable');
      await putState(ports, encode(previous === undefined ? 1 : previous.sequence + 1, 'pending', current));
    } else if (previous !== undefined) {
      if (!sameRequest(previous.command, current)) throw new Error('generation unavailable');
      if (previous.phase !== 'terminal') await putState(ports, encode(previous.sequence, 'terminal', previous.command));
    } else if (current.listenerConsent) {
      throw new Error('generation unavailable');
    }
    await ports.writeCommand({ ...current, action });
  });
}

/** An extension instance commits its fresh random challenge. A prior process's
 * challenge cannot be adopted; the UI must approve this exact new value. */
export async function challengeListenerGeneration(ports: ListenerGenerationPorts, expected: VpnControlCommand, challenge: string): Promise<boolean> {
  if (!validVpnCommand(expected) || expected.action !== 'start' || !validVpnRequestId(challenge)) return false;
  const request = snapshot(expected);
  try { return await held(ports, async (): Promise<boolean> => {
    const stored = await ports.readCommand(); const state = parseState(await ports.readState());
    if (stored === undefined || stored.action !== 'start' || !sameRequest(stored, request) || state === undefined ||
      state.phase !== 'pending' || !sameRequest(state.command, request)) return false;
    await putState(ports, encode(state.sequence, 'challenged', state.command, challenge));
    return true;
  }); } catch (_) { return false; }
}

/** Only the UI client which still owns the active request may approve. If a
 * stop occurs during the write, terminal is persisted before releasing lock. */
export async function approveListenerGeneration(ports: ListenerGenerationPorts, expected: VpnControlCommand, isCurrent: () => boolean): Promise<boolean> {
  if (!validVpnCommand(expected) || expected.action !== 'start' || typeof isCurrent !== 'function') return false;
  const request = snapshot(expected);
  try { return await held(ports, async (): Promise<boolean> => {
    const stored = await ports.readCommand(); const state = parseState(await ports.readState());
    if (!isCurrent() || stored === undefined || stored.action !== 'start' || !sameRequest(stored, request) || state === undefined ||
      state.phase !== 'challenged' || !sameRequest(state.command, request)) return false;
    await putState(ports, encode(state.sequence, 'approved', state.command, state.challenge));
    if (!isCurrent()) { await putState(ports, encode(state.sequence, 'terminal', state.command)); return false; }
    return true;
  }); } catch (_) { return false; }
}

/** Only the extension instance which generated the challenge may claim it. */
export async function claimListenerGeneration(ports: ListenerGenerationPorts, expected: VpnControlCommand, challenge: string): Promise<boolean> {
  if (!validVpnCommand(expected) || expected.action !== 'start' || !validVpnRequestId(challenge)) return false;
  const request = snapshot(expected);
  try {
    return await held(ports, async (): Promise<boolean> => {
      const stored = await ports.readCommand();
      const state = parseState(await ports.readState());
      if (stored === undefined || stored.action !== 'start' || !sameRequest(stored, request) || state === undefined ||
        state.phase !== 'approved' || state.challenge !== challenge || !sameRequest(state.command, request)) return false;
      await putState(ports, encode(state.sequence, 'claimed', state.command, challenge));
      const latest = await ports.readCommand();
      return latest !== undefined && latest.action === 'start' && sameRequest(latest, request);
    });
  } catch (_) { return false; }
}

/** Serialize initial synchronous dispatch with terminal writes; do not hold
 * the cross-process lock while the asynchronous session remains running. */
export async function dispatchListenerGeneration<T>(ports: ListenerGenerationPorts, expected: VpnControlCommand,
  isCurrent: () => boolean, dispatch: () => Promise<T>): Promise<T> {
  if (!validVpnCommand(expected) || expected.action !== 'start') throw new Error('generation unavailable');
  const request = snapshot(expected);
  const result = await held(ports, async (): Promise<{ operation: Promise<T> }> => {
    const stored = await ports.readCommand(); const state = parseState(await ports.readState());
    if (!isCurrent() || stored === undefined || stored.action !== 'start' || !sameRequest(stored, request) ||
      state === undefined || state.phase !== 'claimed' || !sameRequest(state.command, request)) throw new Error('generation unavailable');
    const operation = dispatch();
    // A failed or delayed lock release must not leave a rejected operation
    // unobserved while the caller requests cancellation.
    void operation.catch((): void => {});
    return { operation };
  });
  return await result.operation;
}
