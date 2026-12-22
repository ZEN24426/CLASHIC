/** The preferences migration and vault profile reader share a nonblocking
 * process lock. Run them in order so startup cannot make them contend. */
export async function initializeRegionAndProfile(loadRegions: () => Promise<boolean>,
  restoreProfile: () => Promise<void>, isCurrent: () => boolean): Promise<void> {
  if (!isCurrent()) return;
  if (!await loadRegions() || !isCurrent()) return;
  await restoreProfile();
}

/** Concurrent callers share one initialization. A rejected attempt is not
 * cached forever; a later page appearance may retry without changing data. */
export class RetryableAsyncCache<T> {
  private current: Promise<T> | undefined;
  get(create: () => Promise<T>): Promise<T> {
    if (this.current !== undefined) return this.current;
    const task = Promise.resolve().then(create);
    this.current = task;
    void task.catch((): void => { if (this.current === task) this.current = undefined; });
    return task;
  }
  /** Drop only the exact instance whose later operation failed. Never evict a
   * newer in-flight initialization after an older failure arrives late. */
  async invalidate(value: T): Promise<void> {
    const task = this.current;
    if (task === undefined) return;
    try {
      if (await task === value && this.current === task) this.current = undefined;
    } catch (_) { if (this.current === task) this.current = undefined; }
  }
}
