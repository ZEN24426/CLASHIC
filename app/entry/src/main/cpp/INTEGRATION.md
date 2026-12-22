# Native core integration

The HarmonyOS VPN extension loads the source-built OpenHarmony ARM64 Go core
through `libclashic_core_info.so` after process network protection is established.
[RestrictedSessionFactory.ets](../ets/runtime/RestrictedSessionFactory.ets)
connects the production N-API bridge to the TUN session, startup health checking
and checked stop. The separate configuration inspection bridge loads the same
Go library lazily for offline configuration inspection.

The extension passes the published native epoch as a canonical decimal uint64
string. Cancellation and checked stop use N-API workers. A checked-stop result
of `0` verifies core quiescence. Any other result keeps the session's cleanup
obligation in place. The session stops the core before it destroys the system
TUN it owns. A timeout reports that the stop is still pending. The system
`onDestroy()` callback requests cleanup, and the platform can terminate the
process before that asynchronous cleanup finishes.

## Build on Windows

Start from the repository root and follow the [Windows build instructions](../../../../../README.md#windows-构建).
After modifying the Go core, run `app/tools/build-integration-core.ps1` with
the pinned OpenHarmony Go toolchain, the SDK Native path and local dependency
caches. The script builds offline, retains the raw diagnostic library and
stages the verified ARM64 library and generated C header for the entry module.

Run `.\build.cmd --no-incremental` to assemble the default HAP. For the Release
build, run `.\build.cmd -p buildMode=release --no-incremental`. Both use the
project's configured signing identity.

## Verification

The [VPN bridge host tests](../../../../tools/vpn-bridge/README.md) exercise
lifecycle ordering and failure handling with injected adapters. The
[1.0 checklist](../../../../research/1.0-CHECKLIST.md) records device verification
and its remaining limits.

The HAP includes upstream license texts under `resources/rawfile/licenses`.
The [license review](../../../../research/LICENSE-REVIEW.md) tracks dependency
notices and corresponding-source requirements before distribution.
