// Pure host-side state model. It performs no filesystem, network, or code loading.
// Production storage must atomically persist BOTH the pending record and high-water
// mark before trying a candidate, and must protect and revalidate that state.
import { verifyCandidate } from './verify.mjs';

export function stage(state, input) {
  if (!state || !state.active || state.pending || !Number.isSafeInteger(state.highestSequence) || state.highestSequence < 0) {
    throw new Error('invalid or busy state');
  }
  const verified = verifyCandidate({ ...input, config: { ...input.config,
    installedVersion: state.active.version, highestSequence: state.highestSequence } });
  return { active: { ...state.active }, pending: verified, highestSequence: verified.sequence };
}

export function settle(state, healthy) {
  if (!state?.pending || typeof healthy !== 'boolean') throw new Error('no pending candidate or invalid health result');
  if (healthy) return { active: { ...state.pending }, pending: null, highestSequence: state.highestSequence };
  return { active: { ...state.active }, pending: null, highestSequence: state.highestSequence };
}

// An interrupted, unconfirmed trial is treated as failed. This describes a
// recovery decision only: it does not implement crash-durable storage.
export function recover(state) {
  if (!state?.active || !Number.isSafeInteger(state.highestSequence) || state.highestSequence < 0) throw new Error('invalid state');
  return state.pending ? settle(state, false) : { active: { ...state.active }, pending: null, highestSequence: state.highestSequence };
}
