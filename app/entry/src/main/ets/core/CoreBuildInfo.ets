import coreInfo from 'libclashic_core_info.so';

/** Build metadata only; this does not verify that the core can proxy traffic. */
export function getCoreGoRuntimeVersion(): string {
  return coreInfo.goRuntimeVersion();
}
