import { common } from '@kit.AbilityKit';
import { NODE_PROBE_ALL, NODE_REQUEST_WINDOW_MS, NODE_SNAPSHOT, NodeRequest, NodeSnapshot, NodeStatus,
  sameNodeTelemetry } from './NodeRuntimeProtocol';
import { readNodeRequest, writeNodeStatus } from './VpnControlJournal';
import type { NodeRuntimeAccess } from '../runtime/NodeRuntimeSession';

const SNAPSHOT_INTERVAL_MS = 2000;
const STARTUP_SNAPSHOT_INTERVAL_MS = 1000;

function scopedStatus(session: string, profile: string, request: string, result: number, snapshot: NodeSnapshot): NodeStatus {
  const status: NodeStatus = { session, profile, request, result, effective: snapshot.effective, manual: snapshot.manual,
    delays: snapshot.delays, selectable: snapshot.selectable };
  if (snapshot.startupPending !== undefined) status.startupPending = snapshot.startupPending;
  return status;
}

function snapshotInterval(snapshot: NodeSnapshot): number {
  return snapshot.startupPending === true ? STARTUP_SNAPSHOT_INTERVAL_MS : SNAPSHOT_INTERVAL_MS;
}

/** Poll the separate node mailbox without delaying VPN stop processing. */
export class NodeRuntimeMailbox {
  private busy: boolean = false;
  private state: NodeStatus | undefined;
  private needsWrite: boolean = false;
  private initialPublished: boolean = false;
  private nextSnapshot: number = 0;
  private context: common.Context;
  private currentSession: () => string | undefined;
  private runtime: () => NodeRuntimeAccess | undefined;
  private firstStatusPublished?: () => void;

  constructor(context: common.Context, currentSession: () => string | undefined,
    runtime: () => NodeRuntimeAccess | undefined, firstStatusPublished?: () => void) {
    this.context = context;
    this.currentSession = currentSession;
    this.runtime = runtime;
    this.firstStatusPublished = firstStatusPublished;
  }

  async poll(): Promise<void> {
    if (this.busy) return;
    const session = this.currentSession();
    const runtime = this.runtime();
    const profile = runtime?.profile();
    if (session === undefined || runtime === undefined || !profile) return;
    this.busy = true;
    try {
      if (this.state === undefined || this.state.session !== session || this.state.profile !== profile) {
        const initial = await runtime.run(NODE_SNAPSHOT, -1);
        if (initial === undefined || this.currentSession() !== session) return;
        this.state = scopedStatus(session, profile, '', 0, initial);
        this.needsWrite = false;
        this.initialPublished = false;
        this.nextSnapshot = Date.now() + snapshotInterval(initial);
      }

      // Initial telemetry does not depend on a node request.
      if (!this.initialPublished) {
        await writeNodeStatus(this.context, this.state);
        if (this.currentSession() !== session) return;
        this.initialPublished = true;
        this.firstStatusPublished?.();
      }

      const request: NodeRequest | undefined = await readNodeRequest(this.context);
      if (this.currentSession() !== session) return;
      const now = Date.now();
      if (request !== undefined && request.session === session && request.profile === profile &&
        request.id !== this.state.request && request.expires >= now && request.expires <= now + NODE_REQUEST_WINDOW_MS) {
        const previous: NodeStatus = this.state;
        if (request.operation === NODE_PROBE_ALL) {
          await writeNodeStatus(this.context, scopedStatus(session, profile, request.id, 3, previous));
          if (this.currentSession() !== session) return;
        }
        // Publishing the running status can outlast the request's admission window.
        const changed = request.expires < Date.now() ? undefined :
          await runtime.run(request.operation, request.index).catch((): undefined => undefined);
        if (this.currentSession() !== session) return;
        this.state = scopedStatus(session, profile, request.id, changed === undefined ? 2 : 1, changed ?? previous);
        this.needsWrite = true;
        this.nextSnapshot = Date.now() + snapshotInterval(this.state);
      } else if (now >= this.nextSnapshot) {
        // Read routing state without starting a probe or replacing the last acknowledgement.
        const latest = await runtime.run(NODE_SNAPSHOT, -1);
        if (this.currentSession() !== session) return;
        const previous: NodeStatus = this.state;
        this.nextSnapshot = now + snapshotInterval(latest ?? previous);
        if (latest !== undefined && !sameNodeTelemetry(previous, latest)) {
          this.state = scopedStatus(session, profile, previous.request, previous.result, latest);
          this.needsWrite = true;
        }
      }
      if (this.needsWrite && this.currentSession() === session) {
        await writeNodeStatus(this.context, this.state);
        this.needsWrite = false;
      }
    } catch (_) {
      // Telemetry and acknowledgements remain in memory if a publication fails.
    } finally { this.busy = false; }
  }
}
