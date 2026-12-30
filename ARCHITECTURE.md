# Architecture

Lykos has one macOS app, two privileged service executables and a standalone display utility. [build.sh](build.sh) defines the targets, compiler flags, resource copying and signing order. The executable targets deliberately use different source lists.

## Following an action

1. [Lykos.swift](Sources/Lykos.swift) owns the app lifecycle and tab shell. [InterfaceNavigation.swift](Sources/InterfaceNavigation.swift) handles tab movement, focus and accessibility.
2. [Files.swift](Sources/Files.swift) defines Item and Store. Store.scan starts a utility worker. The worker checks cancellation, gathers results and publishes batches at roughly 0.25-second intervals and at completion. Keep the worker and UI updates in order.
3. [ResultsFilter.swift](Sources/ResultsFilter.swift) filters and orders rows. [ResultRows.swift](Sources/ResultRows.swift) renders app, startup and update entries. Sorting a view must not change target identity.
4. For a removal, [CleanupConfirmation.swift](Sources/CleanupConfirmation.swift) presents the review. [DryRun.swift](Sources/DryRun.swift) can produce a report instead of executing. Live removal stays in Store.remove in Files.swift, which compares reviewed targets and dispatches to the relevant backend. See [Safety](SAFETY.md) for the approval boundary.

## Module map

| Area | Implementation and responsibility |
| --- | --- |
| Clean and AI | [CleanScan](Sources/CleanScan.swift) gathers candidates. [Catalog](Sources/Catalog.swift) handles exclusions. [AI retention](Sources/AIRetention.swift) and [AI scanning](Sources/AIScan.swift) classify provider data. |
| Analyze | [Disk](Sources/Disk.swift) coordinates sizing and grouping, [Probe](Sources/Probe.c) supplies native probes and [Explorer](Sources/Explorer.swift) renders the map. Analysis does not authorize a removal. |
| Apps | [AppInventory](Sources/AppInventory.swift) handles ordering. [UninstallRecovery](Sources/UninstallRecovery.swift) tracks interrupted moves. [StartupScanData](Sources/StartupScanData.swift) separates current permissions from historical entries. [UpdateScanData](Sources/UpdateScanData.swift) projects releases and [AppInstall](Sources/AppInstall.swift) handles installation. |
| Optimize | [Maintenance](Sources/Maintenance.swift), [Repairs](Sources/Repairs.swift) and [OptimizeRecovery](Sources/OptimizeRecovery.swift) separate job selection, repair work and recovery. |
| Menu and Awake | [Menu](Sources/Menu.swift) samples the status item. [MenuStrip](Sources/MenuStrip.swift) renders a template plus network markers. [Tools](Sources/Tools.swift) manages the child process using [Awake](Sources/Awake.swift) modes and durations. |
| Network | [NetworkSampling](Sources/NetworkSampling.swift) collects per-process readings. [TrafficCounters](Sources/TrafficCounters.swift), [TrafficBuckets](Sources/TrafficBuckets.swift) and [TrafficArchive](Sources/TrafficArchive.swift) handle deltas, aggregation and local retention. [Network](Sources/Network.swift) owns the model and SpeedCheck. |
| Hardware | [HardwareStatus](Sources/HardwareStatus.swift) supplies readings. [DeviceControls](Sources/DeviceControls.swift) integrates supported external utilities. [HelperProtocol](Sources/HelperProtocol.swift) defines fan lease behavior. |

## Process and trust boundaries

[ProcessRunner](Sources/ProcessRunner.swift) is the injectable transport for ordinary commands. [ProcessEvidence](Sources/ProcessEvidence.swift) records failures, incomplete output and exit status. Callers use different idle policies. Long-lived processes such as Awake and SpeedCheck own their own cancellation logic.

[CleanClient](Sources/CleanClient.swift) and [FanClient](Sources/FanClient.swift) communicate with [CleanService](Sources/CleanService) and [FanService](Sources/FanService). A disabled control in the UI is never sufficient authorization. The clients and services independently check identities. The [m1ddc utility](Sources/ThirdParty/m1ddc/README.md) is a separate unprivileged executable.
