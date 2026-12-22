import { LocalGeoResource } from './LocalGeoResource.ts';
import type { LocalGeoHasher, LocalGeoReader } from './LocalGeoResource.ts';
import type { GeoRequest, ResourcePlan } from './RestrictedStartWorkflow.ts';

/** One session's explicitly supplied local GEO source. This class does not
 * approve a pin or open a network connection. Native submission must verify
 * the same independently approved pin and all actual bytes again. */
export class SessionLocalGeo {
  private readonly resource: LocalGeoResource;
  private readonly reader: LocalGeoReader;
  private readonly hasher: LocalGeoHasher;
  private closing: boolean = false;
  private active: Promise<Uint8Array> | undefined;
  private closingTask: Promise<void> | undefined;

  constructor(resource: LocalGeoResource, reader: LocalGeoReader, hasher: LocalGeoHasher) {
    this.resource = resource; this.reader = reader; this.hasher = hasher;
  }

  plan(input: Uint8Array): ResourcePlan {
    if (this.closing) { if (input instanceof Uint8Array) input.fill(0); throw new Error('geo unavailable'); }
    return this.resource.plan(input);
  }

  async fetch(request: GeoRequest): Promise<Uint8Array> {
    if (this.closing || this.active !== undefined) throw new Error('geo unavailable');
    const task = this.resource.read(request, this.reader, this.hasher, (): boolean => this.closing);
    this.active = task;
    try {
      const data = await task;
      if (this.closing) { data.fill(0); throw new Error('geo unavailable'); }
      return data;
    } finally {
      if (this.active === task) this.active = undefined;
    }
  }

  /** Stop admission immediately and join any outstanding reader/hasher. A
   * provider that never settles keeps cancellation pending; it is not clean. */
  cancel(): Promise<void> {
    if (this.closingTask !== undefined) return this.closingTask;
    this.closing = true;
    const task = this.active;
    this.closingTask = (async (): Promise<void> => {
      if (task !== undefined) {
        try { const data = await task; data.fill(0); } catch (_) { /* source has settled */ }
      }
    })();
    return this.closingTask;
  }
}
