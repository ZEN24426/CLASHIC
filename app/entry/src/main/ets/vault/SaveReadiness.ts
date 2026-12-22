import type { SaveOutcome } from './ConfigSaveWorkflow';

/** The page may only keep claiming that its displayed configuration is the one
 * in the vault when this save attempt provably wrote nothing. A cancelled,
 * oversized, empty or invalid selection fails before the lock is taken, so the
 * previously verified snapshot and the page's copy of it are still the same
 * document. Every other outcome either wrote, may have written, or could not
 * take the lock that would have proved nobody else wrote. */
export function saveOutcomeKeepsProfileReady(status: SaveOutcome['status']): boolean {
  return status === 'cancelled' || status === 'too-large' || status === 'empty' || status === 'invalid-content';
}
