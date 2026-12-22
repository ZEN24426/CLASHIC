/** Fixed GEOIP pin for the local restricted-load path.
 *
 * This pin MUST equal the pin embedded in the shipped native core
 * (clashic/geopin/pin.go inside libclashic_core.so): the native capture step
 * re-checks size and digest at session start, so an ArkTS-side pin drift
 * makes every connect fail closed at submit (result 13 / trace 233, seen
 * 2026-11-26 when this file briefly pinned the newer "latest" snapshot
 * 16,676,025 / 9dc8e7de... while the shipped core still embedded the pin
 * below). Until the core is rebuilt, this pin stays at the core's value:
 * release 452238397 / asset 770319989, 16,503,149 bytes, SHA-256
 * d4ec4c5e5d5a38c1399964ea9fd8c94288426a3b31b483904b67819fc07f4466
 * (verified copy: research/geoip-verified/geoip.dat; the same bytes ship as
 * the rawfile asset geoip.dat, so provisioning works offline and no longer
 * depends on the moving upstream "latest" tag). The download URLs below are
 * kept as last-resort fallbacks; the pin makes any changed or substituted
 * content fail closed. The pin is not a publisher signature, does not
 * establish data accuracy, freshness, or distribution terms
 * (research/GEOIP-SOURCE-AND-PLATFORM-20261121.md), and the native loader
 * re-hashes and parses its own copy before publication (verifiedgeo).
 */
export const GEO_PIN_SIZE: number = 16503149;

export const GEO_PIN_SHA256: Uint8Array = new Uint8Array([
  0xd4, 0xec, 0x4c, 0x5e, 0x5d, 0x5a, 0x38, 0xc1,
  0x39, 0x99, 0x64, 0xea, 0x9f, 0xd8, 0xc9, 0x42,
  0x88, 0x42, 0x6a, 0x3b, 0x31, 0xb4, 0x83, 0x90,
  0x4b, 0x67, 0x81, 0x9f, 0xc0, 0x7f, 0x44, 0x66
]);

/** Tried in order; every response is verified against the pin above, so the
 * transport only has to deliver the exact bytes. The public release proxy is
 * first because the primary host was unreachable or far slower on the target
 * network (first device provisioning took about seven minutes with the
 * primary first); integrity is unchanged. NOTE: upstream "latest" now
 * publishes a newer snapshot that fails this pin; these URLs only succeed
 * again if upstream re-publishes the pinned bytes. The bundled rawfile
 * source is tried before them. */
export const GEO_SOURCE_URLS: string[] = [
  'https://gh-proxy.com/https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.dat',
  'https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.dat'
];
