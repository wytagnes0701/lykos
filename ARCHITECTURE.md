# Architecture

Lykos has one macOS app, two privileged service executables and a standalone display utility. [build.sh](build.sh) defines the targets, compiler flags, resource copying and signing order. The executable targets deliberately use different source lists.

## Application Architecture Diagram

```mermaid
flowchart TD
    app["Lykos.app<br/>SwiftUI · AppKit · SceneKit"]
    app --> scans["Store instances<br/>Clean · AI · Apps · Analyze"]
    app --> jobs["MaintenanceState<br/>Optimize"]
    app --> tools["Status and tools<br/>Hardware · Network · Awake"]

    scans --> action["User requests a change"]
    jobs --> action
    tools --> action
    action --> mode{"Dry-Run enabled?"}
    mode -->|Yes| preview["In-memory preview<br/>Estimates and protected items"]
    preview -.->|Optional export| report["JSON file"]
    mode -->|No| checks["Feature-specific checks<br/>Approvals and target validation"]
    checks -->|Local| localOps["Native APIs · ProcessRunner<br/>Dedicated child processes"]
    checks -->|Privileged XPC| helpers["CleanService · FanService<br/>Requires an authorized installation"]
```

[Lykos.swift](Sources/Lykos.swift) coordinates the main window and menu bar. Clean, AI, Analyze and the three Apps sections each keep their results in a separate [Store](Sources/Files.swift). Read-only scans and monitoring can return results directly to the UI. The lower half of the diagram follows a request to change something.

For example, when you review a cleanup, [Dry-Run](Sources/DryRun.swift) can show the estimated size and protected items without moving files. A live removal checks the reviewed selection and exclusions again. Eligible user files go to Trash by default.

[ProcessRunner](Sources/ProcessRunner.swift) handles ordinary commands. [Awake](Sources/Tools.swift) and [Speed Test](Sources/Network.swift) manage their own long-running processes. Privileged cleanup and fan control use [CleanClient](Sources/CleanClient.swift) and [FanClient](Sources/FanClient.swift) to contact separate services. The locally signed Personal Edition cannot register these helpers.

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
