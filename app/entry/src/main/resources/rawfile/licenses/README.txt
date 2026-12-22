Third-party notices are NOT complete. Do not distribute or publish until each entry below
has been reviewed against the actual shipped dependency set.

Current native core: the Cangjie kernel `mutsumi`, pinned to the frozen tag
v1.0.0-rc1 (commit 1f9237b). It is consumed as a read-only dependency tree pointed at by
adapter/kernel.path and regenerated into the cjpm.toml dependency blocks by
scripts/sync-deps.sh; the kernel sources are not bundled in this directory.

Links for the shipped binary, and the notice each one needs:
- mutsumi kernel (Cangjie): derived from the Clash.Meta lineage, so
  Clash-Meta-GPL-3.0.txt is very likely still applicable and the corresponding source of the
  kernel as built must be supplied with any distribution. Verify before shipping.
- OpenSSL in the QuicTLS flavour (libssl.so.4 / libcrypto.so.4): OpenSSL License plus the
  original SSLeay license; no copy is in this directory yet. Add it.
- Cangjie runtime and standard modules (SDK 1.0.6): notice ships with the SDK
  (Open_Source_Software_Notice.docx); record the exact SDK build that produced the binary.
- third_party/quictls/quic_tls_bridge.c: our own code, compiled into libquictlsbridge.so.
- OHOS build: DevEco native SDK sysroot and the HarmonyOS runtime; app-store distribution
  adds its own notice and installation-information obligations.

Retained from the previous Go-core build, kept for provenance rather than as live notices:
OHClash-GPL-3.0.txt, OpenHarmony-Go-BSD.txt, MetaCubeX-chacha-*.txt, go-lzo-GPL-2.0.txt,
go-lzo-README.txt, Hysteria-8960-MIT.txt, xtaci-tcpraw-MIT.txt. Those described the
OHClash/Go core that has been removed from this project. Re-check every one of them if any
of that code, or a dependency with the same license obligations, returns to the build.
