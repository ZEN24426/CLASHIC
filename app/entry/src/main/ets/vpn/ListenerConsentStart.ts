/** The store serializes pending writes and locks subsequent changes before
 * it reads and dispatches the snapshot. This does not establish VPN liveness
 * or allow unlocking across process restarts. */
export interface ListenerChoiceReader {
  startWithSnapshot<T>(dispatch: (approved: boolean) => Promise<T>): Promise<T>;
}
export interface ListenerChoiceTarget<T> {
  start(groupIndex: number, timeoutMs: number, listenerConsent: boolean): Promise<T>;
}

export async function startWithListenerChoice<T>(reader: ListenerChoiceReader, target: ListenerChoiceTarget<T>,
	groupIndex: number, timeoutMs: number, isCurrent?: () => boolean): Promise<T> {
  return await reader.startWithSnapshot(async (choice: boolean): Promise<T> => {
    if (typeof choice !== 'boolean') throw new Error('listener preference unavailable');
	if (isCurrent !== undefined && !isCurrent()) throw new Error('start cancelled');
    return await target.start(groupIndex, timeoutMs, choice);
  });
}
