/**
 * The one bound on a wait for the GPU (docs/pdf-viewer.md § The fallback): a lost device may answer nothing at
 * all, so every wait the renderer depends on is given this long and no longer.
 */

/** How long a step that waits on the GPU may take before it counts as lost. */
export const STEP_TIMEOUT_MS = 8000

/**
 * How long a document's open waits for the adapter, and then for the device, before it opens as a Canvas 2D
 * document: the file is not asked for until this is over (docs/pdf-viewer.md § Stage 7: the memory budget and the
 * default).
 */
export const OPEN_TIMEOUT_MS = 2000

/** What `within` rejects with when the time is up. */
export class TimedOut extends Error {}

/** `promise`, or a `TimedOut` rejection once `ms` have passed. */
export function within<T>(promise: Promise<T>, ms = STEP_TIMEOUT_MS): Promise<T> {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new TimedOut()), ms)
    promise.then(resolve, reject).finally(() => clearTimeout(timer))
  })
}
