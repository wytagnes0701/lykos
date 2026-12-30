# Safety contracts

Use this checklist when reviewing a change to a scan, a confirmation dialog or an execution backend. For confidential reporting see [SECURITY.md](SECURITY.md).

## Before a write

1. Separate discovery from consent. A scan estimate, a visible row or a historical snapshot never authorizes a write.
2. Preserve exclusions from preferences and the optional local Mole whitelist. Recheck the path, file identity, scope and relevant activity probes at the action boundary. A changed target must not inherit approval for its predecessor.
3. Preserve the reviewed target set. Reject stale selections and keep Cancel as the safe default. Keep the red warning and second confirmation for permanent cache removal, administrator cleanup and simulator runtime removal.
4. Move eligible files to Trash by default. Keep permanent removal limited to supported cases. Keep Unified Logs read-only. Never treat inaccessible directories, zero allocated blocks or an uncertain idle probe as permission to delete.
5. If the user stops a batch, let the current operation finish and skip pending items. Do not promise that cancellation reverses completed operations.

## Preview boundaries

Start with `LYKOS_SIMULATE=1 ./Lykos.app/Contents/MacOS/Lykos` from the project directory with other copies closed. Confirm that the orange banner is visible. A scan can still request macOS access or use a network lookup. Exporting a report writes a user-selected file that may include personal paths.

[DryRun](Sources/DryRun.swift) guards transactions and keeps preview preferences in memory. Do not bypass it with direct file APIs, privilege requests, service changes, installs or device commands. Preserve the busy-state guard when changing modes. Test both switching directions, denied operations and separation from live history with [DryRunTests](Tests/DryRunTests.swift).

## Failure and recovery

| Area | Required behavior | Automated evidence |
| --- | --- | --- |
| Clean and AI | Preserve cache boundaries, file identity, exclusion ancestry, provider retention and active sessions. | [Protection](Tests/ProtectionTests.swift), [AI](Tests/AITests.swift) |
| Uninstall and updates | Validate ownership and reviewed items. Retain recovery records through interruption. Refuse restore conflicts and reject unexpected packages or identities. | [App transactions](Tests/AppTransactions.swift) |
| Optimize | Keep interrupted work distinguishable from completed jobs. Exercise error recovery with injected jobs. | [Optimize and AI](Tests/OptimizeAITests.swift) |
| Startup | Historical entries cannot renew permission. Keep managed or unreadable state distinct from a confirmed disabled state. | [Hardware and Startup](Tests/HardwareStartupTests.swift) |
| Awake | Keep `/usr/bin/caffeinate`, `-w` parent binding, the original deadline across mode changes and process identity checks. Never terminate another app's assertion. | [Awake and approval](Tests/ProtectionTests.swift) |
| Speed test | Bound runtime and keep ownership until exit. Escalate only against the same stalled child, then close pipes. | [Network](Tests/NetworkTests.swift) |

## Privileged controls

The Personal Edition uses local signing. CleanService and FanService require a suitable signed installation. Preserve the independent signature, location and peer checks. Do not remove a check to make a local test pass.

Only a journaled fan lease authorizes manual control. Preserve the ten-second renewal deadline, ten-minute limit, disconnect and sleep handling, and recovery on restart. The four-second spin-up allowance does not excuse missing telemetry. Repeated low readings must trigger recovery. Read back automatic mode before clearing the ownership marker. An unconfirmed restoration must remain visible.

Use simulated fan readings and anonymous XPC fixtures. A passing mock cannot certify a physical fan, battery or display. Do not alter live hardware, system time, login services or another process to test these paths.
