export interface ResourceRequest { kind: string; name: string; url?: string; behavior?: number; }

export interface DecodedResourcePlan { resources: ResourceRequest[]; needsGeo: boolean; }

/** Takes ownership of the returned native buffer and clears it on every path. */
export function decodeResourcePlan(input: Uint8Array): DecodedResourcePlan {
  const entries: ResourceRequest[] = []; let complete: boolean = false;
  try {
    if (!(input instanceof Uint8Array) || input.length < 6 || input.length > 256 * 1024 ||
      input[0] !== 72 || input[1] !== 82 || input[2] !== 80 || input[3] !== 1 || input[4] > 1 || input[5] > 32) throw new Error('resource plan unavailable');
    const needsGeo = input[4] === 1; const count = input[5]; let offset = 6;
    for (let i = 0; i < count; i++) {
      if (offset + 5 > input.length) throw new Error('resource plan unavailable');
      const kind = input[offset++]; const nameLen = input[offset++] * 256 + input[offset++];
      const urlLen = input[offset++] * 256 + input[offset++];
      if ((kind !== 1 && kind !== 2) || nameLen < 1 || nameLen > 256 || urlLen < 1 || urlLen > 4096 || offset + nameLen + urlLen > input.length) throw new Error('resource plan unavailable');
      const name = input.slice(offset, offset + nameLen); offset += nameLen;
      const location = input.slice(offset, offset + urlLen); offset += urlLen;
      entries.push({ name, location, behavior: kind === 1 ? 'domain' : 'ipcidr' });
    }
    if (offset !== input.length) throw new Error('resource plan unavailable');
    complete = true; return { resources: entries, needsGeo };
  } finally {
    if (input instanceof Uint8Array) input.fill(0);
    if (!complete) for (const entry of entries) { entry.name.fill(0); entry.location.fill(0); }
  }
}

/** No GEOIP source is trusted by the application yet; reject before fetch. */
export function decodePlanWithoutGeo(input: Uint8Array): ResourceRequest[] {
  const plan = decodeResourcePlan(input);
  if (plan.needsGeo) {
    for (const entry of plan.resources) { entry.name.fill(0); entry.location.fill(0); }
    throw new Error('resources unavailable');
  }
  return plan.resources;
}
