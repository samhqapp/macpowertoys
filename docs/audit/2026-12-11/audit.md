# Mac Power Toys: deep audit

Status: code reading only at 088c842 (v2.2.0). Nothing was built or run. Open issues for each finding are listed in [README.md](README.md).

Date: 2026-12-11. Repo: samhqapp/macpowertoys. Commit: 088c842 (merge of PR 89). Version file: 2.2.0.

Read only. Nothing in the repo was changed, pushed or opened.

## Result in one line

The app is in good shape overall and most applets are finished, but Dev Sync has real data loss paths, there is one easy crash in RSync UI, and the "no cost until opened" promise is not true at launch.

## How this audit was done

| Item | Detail |
|---|---|
| Method | Code reading of about 72,000 lines of app Swift plus tests, scripts and build files, with the top findings rechecked by hand |
| Build | NOT built and NOT run. This box is Linux with no Xcode and no Swift |
| Tests | NOT run. Counted only: about 1,092 unit tests, 20 UI tests, about 103 property tests |

Each finding below is marked one of three ways.

| Mark | Meaning |
|---|---|
| Rechecked | I opened the cited lines myself and the code does what the finding says |
| Reader confirmed | Traced in code but not every branch. I checked the cited lines match |
| Suspected | Depends on macOS or tool behavior nobody could run here |

## Repo map

| Area | What is there |
|---|---|
| Language | Swift 5 mode, default actor isolation MainActor, SwiftUI plus AppKit, SwiftData for logs and transfer records |
| Target OS | macOS 26.2 or later |
| Targets | App (MacPowerToys), root helper (MacPowerToysNetHelper, fan control over XPC), unit tests, UI tests |
| Packages | sam-ui 2.4.36 (exact pin), indiecrumb-swift 0.3.8, sam-permissions 0.3.2, PermissionFlow 2.11.4 |
| Build | Makefile wraps xcodebuild. Default signing is Developer ID for team GF57JXJF5A. ADHOC=1 is the fallback |
| Sandbox | Off. Hardened runtime on. Notarized DMG and a Homebrew cask |
| Applet registry | `ToolRegistry.builtInTools` in powertoys/Models/Tool.swift, plus `ProPackage.tools`, plus Marketplace tools |
| Pro gate | `ProPackage` stub in powertoys/Core/ProPackage.swift. Real code comes from a private sibling checkout with the MPT_PRO flag. Only RSync UI and Portman are gated |
| Extras | Raycast extension (11 commands), marketing site, demo build (MPT_DEMO), PropertyTests package with symlinked sources |
| CI | One workflow, manual start only, on a custom runner named xcode-27. Nothing runs on push or pull request |

Adding a new applet takes 14 to 18 edits. Seven of them are separate lists or switches on the same tool id string with nothing tying them together. The list is in Appendix F.

## Applet status

| Applet | Status | Top problem | Mark |
|---|---|---|---|
| RSync UI (rclone) | Done | "List uploaded" crashes when the destination has two files with the same name, which Google Drive allows. Views/Rclone/TransferFileTreeView.swift:551 | Rechecked |
| Dev Sync (inside RSync UI) | Partial | Resolving a conflict only records the choice and nothing applies it. Several paths can lose files quietly. Services/DevSync/DevSyncPairEngine.swift:458 | Rechecked |
| Portman | Done | Cleanup marks any server older than the day limit, even one with live connections. Portman/PortmanService.swift:152. Also `ps` runs without `-ww` at lines 373 and 396, which may cut long paths | Reader confirmed, second part Suspected |
| Event Viewer | Done | The system log read has no timeout and cannot be cancelled. Clear Logs does not clear saved rows, so they come back at next launch. Views/Logs/LogsWindowView.swift:116 and 628 | Reader confirmed |
| Ruler | Done | The live mouse tick can stay off after the first ruler opens until you switch apps and back. FreeRuler/MouseTickTimerPolicy.swift:18 | Reader confirmed |
| Awake | Partial | Deep link parameters are always dropped, so timed and until links ignore the value given. Core/ToolActionRouter.swift:229 with Services/AwakeService.swift:39 | Rechecked |
| Color Picker | Done | Default shortcut Shift Cmd 3 takes over the macOS screenshot shortcut, through a keyboard event tap. Core/GlobalShortcutManager.swift:127 | Reader confirmed |
| Text Extractor | Done | The display list is read once at launch. A monitor plugged in later fails with "display no longer available". Services/TextExtractorService.swift:120 | Reader confirmed |
| Input Devices | Done | Mouse or trackpad is guessed from scroll event fields, so a Magic Mouse likely gets trackpad settings. Core/InputDevicesManager.swift:206 | Suspected |
| Mac Tweaks | Partial | Only 25 of 78 settings and 1 of 20 helpers have code behind them. The rest are hidden dead data. MacTweaks/TweakCatalog.swift | Reader confirmed |
| Fan (not in the registry) | Done, with bugs | If the Mac sleeps while a preset change is running, fan control stays locked until the app restarts. Core/FanControlService.swift:380 | Rechecked |
| System monitor (menu panel) | Done | Samples every 5 s for as long as the menu bar icon exists. Network totals use 32 bit counters that wrap at 4 GiB. Core/SystemMonitorService.swift:528 | Reader confirmed |
| Marketplace | Partial | Add source, install, update, uninstall and launch are wired end to end. The uninstall dialog promises to remove tool data that it does not touch. Core/MarketplaceInstaller.swift:174 | Reader confirmed |
| Stage Manager (brief) | Partial | Restore at quit moves every window of an app to one parked window's old spot and unminimizes all of them. Not Pro gated anywhere. StageManager/StageParkingEngine.swift:159 | Rechecked |

## Top problems across the app

### 1. Dev Sync can lose files quietly (High)

All in powertoys/Services/DevSync.

| # | Where | What happens | Mark |
|---|---|---|---|
| a | DevSyncPairEngine.swift:458 to 465 | Conflict resolution saves the choice. No planner or runner code reads `resolution`. The conflict comes straight back | Rechecked |
| b | DevSyncResidency.swift:486 to 517 and 159 to 166 | Move to External copies only files the sync rules include, then retires the whole internal project into 30 day history. Untracked folders such as .venv and build output are gone after 30 days | Reader confirmed |
| c | DevSyncPlanner.swift:512 to 530 and 640 | Delete records get an expiry date that is never checked. A file you restore from backup with the same size and time is deleted again | Rechecked |
| d | DevSyncOperationRunner.swift:376 to 392 with DevSyncSafety.swift:344 | Deleting a folder that has files moves the folder first, then each child fails as missing. The delete never finishes | Reader confirmed |
| e | DevSyncPlanner.swift:214 to 235, DevSyncPairEngine.swift:1088 to 1103 | If git fails once (missing, Xcode license not accepted), the rules change and tracked vendor or build folders are mass moved to history on the drive | Reader confirmed |

What is good here: every delete or overwrite goes to history first, there is no rsync `--delete`, the drive is checked by volume UUID before each run, and rsync runs with no shell.

### 2. One line crash in RSync UI (High)

```swift
// Views/Rclone/TransferFileTreeView.swift:551
destinationEntries = Dictionary(
  uniqueKeysWithValues: entries.map { ($0.path, $0) })
```

`uniqueKeysWithValues` traps on a duplicate key. Use `Dictionary(_:uniquingKeysWith:)`.

### 3. Fan control locks up after sleep (Medium)

`pauseForSleep` bumps `commandRevision` and calls `applyPreset` directly. The in flight `send` then returns at its revision guard without clearing `isChanging`. The picker stays disabled, the saved mode is not restored on wake, and two wait loops at lines 442 and 474 never end. Core/FanControlService.swift:380 to 389 and 643. Rechecked.

The root helper itself looks safe. It only accepts the team signed app, only writes fan keys inside each fan's own range, and returns fans to Auto if the app stops writing for 15 s.

### 4. "No cost until opened" is not true at launch (High for the product promise)

| Cost | Where | Mark |
|---|---|---|
| Every tool is on by default, so all background work starts for every user | Core/SettingsManager.swift:27 | Rechecked |
| Every UserDefaults write anywhere runs a full menu bar refresh on the main thread, and creates AwakeService and RcloneJobManager even when off | Core/IndividualMenuBarController.swift:168 to 175 | Rechecked |
| Fan sensors, about 135 SMC keys, are read every 5 s forever. Fan has no off switch | Core/FanMonitor.swift:23 to 33, started at Core/AppInitializer.swift:110 | Rechecked |
| Portman rescans every 30 s with its panel closed, 4 child processes each time | Portman/PortmanService.swift:793 to 801 | Rechecked |
| System monitor samples every 5 s whenever the menu bar icon exists | Views/MenuPanels/MainPanelHome.swift:153 to 162 | Reader confirmed |
| Vision OCR warm up on a dummy image at every launch | Services/TextExtractorService.swift:112 to 121 | Reader confirmed |
| SwiftData store opens and all saved logs load at every launch | Core/AppInitializer.swift:129 to 132 | Rechecked |
| Transfer history and transfers.json are decoded at launch even with RSync UI off | Core/AppInitializer.swift:111 to 116 | Reader confirmed |

### 5. iCloud settings sync does nothing in Makefile builds (Medium)

The Makefile signs every build, release included, with powertoys/Local.entitlements. That file has no iCloud key value entitlement. The code then falls back to a local only store (Core/SettingsSyncManager.swift:28 to 33). The toggle in Settings still shows and reports success (Views/Main/MainSettingsView.swift:109 to 116). Rechecked in code. Not checked on a shipped DMG.

### 6. Awake deep links ignore their values (Medium, one line fix)

```swift
// Core/ToolActionRouter.swift:228
var userInfo: [String: Any] = request.parameters
userInfo["activateApp"] = request.activateApp   // a Bool

// Services/AwakeService.swift:39
let parameters =
  note.userInfo as? [String: String] ?? [:]     // always [:]
```

The Bool makes the cast fail every time. Rechecked.

### 7. Stage Manager is free and has a restore bug

It is a plain built in tool (Models/Tool.swift:333 and 394). There are zero `ProPackage.gate` or `ProPackage.allows` calls for it. Rechecked by grep. The restore at quit bug is in the status table. The 100% CPU class of loop can come back, since each move, resize or title change in any app reschedules a full window scan, and each scan rewrites `displayStates` even when nothing changed (StageManager/StageManagerService.swift:637). Detail in Appendix F.

### 8. Nothing checks the code automatically (Medium)

CI is manual only on a custom runner (.github/workflows/macos-tests.yml:5). Its sam-ui job tests ref 1.0.1 while the app pins 2.4.36.

### 9. Privacy wording and behavior do not fully match (Medium)

* ActivationDiagnostics runs in release builds and records which app was in front, kept 14 days (Core/ActivationDiagnostics.swift:24 to 103).
* The update check runs at launch and daily with no off switch, and the README privacy section leaves it out (Core/HostUpdateChecker.swift:44 to 53).
* The last 50 OCR results are kept as plain text in UserDefaults with no off switch (Services/TextExtractorService.swift:123 to 128).
* `make release` includes the closed Pro code whenever the sibling checkout exists, while the README says free and open source (Makefile:45).

Some security hardening items were found and are tracked privately.

### Smaller but worth knowing

* RSync UI: a job can be submitted twice if paused and resumed during start (RcloneJobManager.swift:1574 to 1605). rclone can keep running after a failed quit step. Clean Up by Ignore Rules matches folders as well as files and purges them behind one dialog (RcloneModels.swift:626 to 633).
* Portman: remote scan fails on hosts whose login shell is fish (PortmanService.swift:596 to 604).
* A refused quit leaves fans on Auto and never puts the saved preset back (AppInitializer.swift:161 to 172).
* The appearance setting is split across two keys, `appTheme` and `app.appearance`, and iCloud sync carries the dead one (AppInitializer.swift:202, SettingsSyncManager.swift:53).
* Old `-wal` and `-shm` store files from the PowerToys name may be copied beside the live store (AppDataLocation.swift:70 to 76). Suspected.
* Info.plist has no folder access usage strings and the Screen Recording string names only Text Extractor, though Stage Manager uses it too.

## What to fix first, in order

| # | Fix | Size | Why first |
|---|---|---|---|
| 1 | TransferFileTreeView.swift:551 duplicate key crash | 1 line | A real crash for Google Drive users |
| 2 | Awake deep link parameters | 1 line | Feature is silently wrong |
| 3 | Fan `isChanging` stuck after sleep | Small | Needs an app restart to recover |
| 4 | Dev Sync: stop the quiet loss paths (b, c, e above), then make conflict resolution real (a) and fix folder deletes (d). Until then, consider hiding Two Way and Move to External | Large | Only place user files can be lost |
| 5 | Launch cost: narrow the UserDefaults observers, gate FanMonitor, Portman and the system sampler on a visible panel, drop the OCR warm up | Medium | Battery and the product promise |
| 6 | iCloud sync: sign with the right entitlement or hide the toggle | Small | UI claims a feature that does nothing |
| 7 | Stage Manager: Pro gate and the restore at quit bug | Medium | Quit can move and unminimize user windows |
| 8 | Turn CI on for pull requests | Small | Nothing guards regressions today |
| 9 | Align README privacy text with behavior | Small | Trust |

## What I could not check

* Whether the app builds, launches or passes its tests. No Xcode here.
* Whether the three samhqapp packages (sam-ui, indiecrumb-swift, sam-permissions) are public. A plain web request from this box got 403 for all three, which may be this box's network limits. If they are private, a public clone cannot build at all.
* Anything inside the private Pro package or SamUI. Their source is not in this repo.
* Real hardware behavior: SMC keys, fan timing, Magic Mouse scroll events, display sizes that report zero.
* macOS tool behavior: whether `ps` cuts lines with no terminal, how OpenSSH `ControlMaster` affects tunnels, how the system rsync behaves on macOS 26.
* What IndieCrumb sends and whether it honors the opt out for every request.
* Whether shipped DMGs really carry Local.entitlements. The Makefile says yes.

## Appendices

The appendices are the full notes, one per group of applets, with file and line for every finding.


---

# Appendix A: RSync UI (rclone)

## RSync UI (rclone)

Scope: tool id `rclone`. Dev Sync excluded. Read only audit, nothing was built or run.
Paths below are relative to `powertoys/` unless they start with `powertoysTests/`.

### Purpose

RSync UI is a GUI over the rclone binary for copying, syncing and moving files between local folders and cloud remotes.

| Piece | File | Role |
|---|---|---|
| Daemon | Services/RcloneDaemon.swift | Finds the rclone binary (130 to 235), launches `rclone rcd` on 127.0.0.1 with a random port and random basic auth, health checks it, keeps a pid registry to reap strays after a crash (101 to 126) |
| RC client | Services/RcloneRCClient.swift | Swift `actor` that POSTs JSON to the rc API (115 to 151): sync/copy/move jobs, single file jobs, listings, mkdir, delete, purge, stats, bwlimit, remote config create/update/delete |
| Job manager | Services/RcloneJobManager.swift | `@Observable` singleton. Queue with priorities and a concurrency cap (1522 to 1611), polling loop (1279 to 1335), retries with backoff (1395 to 1416), pause/resume/cancel, external drive unmount and remount handling (1126 to 1239), continuous sync from FSEvents (932 to 1042), remote add and OAuth flow (620 to 869), preview download (508 to 560), cleanup delete (1775 to 1800), lifecycle and quit (242 to 424) |
| Rules | Services/RcloneJobRules.swift | Pure helpers: queue order, fs string parsing, drive fingerprint checks |
| Persistence | transfers.json via OrderedAtomicFileWriter (RcloneJobManager 1443 to 1500), SwiftData `TransferRecord` history pruned to 500 (1504 to 1520), LocalChangeHistory JSON (100 changes per job) |
| File watching | Core/FileWatcher.swift | FSEvents stream per local source folder, events mapped off main then hopped to main |
| UI | Views/Rclone/*, Views/MenuPanels/MainPanelCloudSync.swift | Window with transfers list, remote browser with Quick Look and drag upload, cleanup by ignore rules, activity table, settings, add remote sheet, menu bar panel |

Startup: `AppInitializer.restoreServices` starts the manager at launch only if "Start at launch" is on or a continuous job exists, and only if the tool is enabled and `ProPackage.allows("rclone")` (Core/AppInitializer.swift 113 to 120). Otherwise the window `.task` starts it on open (Views/Rclone/RcloneWindowView.swift 53 to 60) and `windowDidClose` shuts it down when nothing needs it (RcloneJobManager 248 to 251, 415 to 424). In the free build `ProPackage.allows` returns true and `gate` passes content through (Core/ProPackage.swift).

### Status

**done**. Every UI action has backing code, there are no TODO, FIXME or stub bodies in scope, and the engine path (start, queue, poll, retry, persist, quit) is complete. It is not bug free: there is one crash path, one job duplication race, and orphan daemon cases listed below.

Minor gaps, not stubs:
* "Retry interrupted transfers" row is a fixed label "On" with no setting behind it (Views/Rclone/RcloneSettingsView.swift 56).
* `isGloballyPaused` is not persisted and silently holds new transfers in Queued (RcloneJobManager 1107 to 1122, 1523).
* Changing the binary path setting does nothing until the engine is restarted (RcloneSettingsView.swift 117 to 121, read only at RcloneJobManager 277).
* `RetryPolicy.maxRetries` and `TransferStats.retryError` are parsed or built but never read (Models/RcloneModels.swift 286, 268).

### Findings

| Sev | Conf | file:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| High | CONFIRMED | Views/Rclone/TransferFileTreeView.swift:551 | `Dictionary(uniqueKeysWithValues:)` over a remote listing | Traps on any duplicate path. Google Drive allows two files with the same name in one folder and rclone lists both, so turning on "List uploaded" crashes the app | `Dictionary(entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })` |
| Medium | CONFIRMED | Services/RcloneJobManager.swift:1574 to 1605 with 1734 to 1741 | Submit sets `state = .running` before the async `startJob` returns. `restartTransferQuietly` (pause then resume) during that window submits again. The first task sees `state == .running` and stores its job id, then the second overwrites it | The first rclone job keeps running and is never stopped. Two copies of the same sync run on one destination and share one stats group. Triggered by settings change (1743), ignore file (1772), fast pause and resume, Pause all then Resume all | Give each submit a token (UUID) stored on the job and only adopt the job id if the token still matches, else `stopJob` |
| Medium | CONFIRMED | Services/RcloneJobManager.swift:347 to 410, Core/AppInitializer.swift:153, Core/QuitDecision.swift:18 | `daemon.stop()` is the last step of `shutdownForTermination`, after saves and a 10 s DevSync stop. If the 30 s stage times out or a save throws during logout/restart, the decision is `.terminate` and the app exits without stopping rclone | `rclone rcd` is a separate process and survives the parent. Running transfers continue unattended. It is only reaped the next time RSync UI starts (RcloneDaemon.swift:146), which may be never if the tool stays closed | Send SIGTERM to the daemon in a `defer` or in an `applicationWillTerminate` hook regardless of save outcome. Also reap strays at app launch, not only at engine start |
| Medium | CONFIRMED | Models/RcloneModels.swift:626 to 633, Views/Rclone/CleanupRemoteSheet.swift:320 to 332, Services/RcloneJobManager.swift:1787 to 1788 | `IgnoreMatcher` applies `*.ext` and `prefix*` rules to folders as well as files. Cleanup pre-selects every match and purges matched folders with all contents | A folder named `backup.tmp` or `._old` on the remote is deleted recursively, though rclone's own filter would not treat it as ignored. One confirmation dialog only | Apply `*.x` and `x*` to files only, or only purge folders matched by explicit `dir/**` rules. Do not pre-check folders |
| Medium | CONFIRMED | Views/Rclone/TransferFileTreeView.swift:17, 578 to 582 | "Add to ignore patterns" in one transfer's file tree appends that transfer's relative path to the GLOBAL ignore list | Pollutes every future transfer and feeds Cleanup on every remote (CleanupRemoteSheet.swift:319), which can then select same named paths elsewhere for deletion | Store the rule on the job's `extraExcludes`, or anchor it with a leading `/` and confirm before adding globally |
| Medium | CONFIRMED | Views/Rclone/TransferFileTreeView.swift:528 to 532, 550 and Views/Rclone/CleanupRemoteSheet.swift:317 to 326, 356 to 365 | Full recursive `operations/list` of source and destination is loaded into memory before any cap. The 5000 cap is applied after. Cleanup filters, `topMostMatches` (O(n times folders)) and grouping run on the main actor | On a remote with hundreds of thousands of objects this costs large memory and can freeze the UI for seconds | Use `operations/list` with `opt.filesOnly` or a max depth, cap while streaming, and run matching in a detached task |
| Low | CONFIRMED | Services/RcloneJobManager.swift:242 to 246, 263, 415 to 424 | Idle shutdown starts immediately when the window closes. If the window reopens while that shutdown is awaiting saves, `start()` returns early because `isShuttingDown` is true, and nothing starts it after | Window shows "engine not responding" until the user presses Reconnect | After `shutdown()` finishes, re-check `runtimeIsNeeded` and call `start()` |
| Low | CONFIRMED | Services/RcloneDaemon.swift:101 to 124 | Stray reaper only checks that the stale pid's executable is named `rclone` | After a crash and pid reuse it can SIGTERM the user's own `rclone mount` or CLI job | Store the daemon's start time (like `ownerIdentity`) in the marker and compare it |
| Low | CONFIRMED | Services/RcloneJobManager.swift:673 to 687 | `rclone config reconnect` child is not registered for reaping and has no timeout | If the user never finishes the browser sign in, it waits forever, and survives an app crash holding port 53682 | Register it like the daemon and add a timeout |
| Low | SUSPECTED | Models/RcloneModels.swift:957, fed by 554 | `Int(seconds)` traps for values above Int.max. `displayEta = remaining / speed` with a tiny non zero average speed can exceed it | Crash in the row or menu panel ETA text. The client already has a safe `whole` helper for this (RcloneRCClient.swift:424) | Clamp: `guard seconds < 1e9` or use `Int(exactly:)` |
| Low | CONFIRMED | Services/RcloneJobManager.swift:1756 to 1773 | "Ignore this file" on a single file job adds an exclude that file jobs never send (`startFileJob` ignores excludes) and then restarts the same upload. On a paused job it also resumes it | Button looks like it works but does not, and can resume a job the user paused | Hide the action for `.file` jobs. Only restart if the job was running |
| Low | CONFIRMED | Services/RcloneJobManager.swift:932 to 956, 1022 to 1042, Views/Rclone/RcloneJobRowView.swift:195 to 198 | Continuous sync can be turned on for Sync and Move jobs with no extra warning. Each source change re-runs the destructive operation after 30 s | A local delete is mirrored to the cloud automatically. The source watcher also sees the files that Move itself deletes and re-queues work (959, 994 to 1019) | Confirm when enabling for Sync or Move, and ignore events while the job is running |
| Low | SUSPECTED | Services/RcloneDaemon.swift:169 to 183 | No `standardInput` set and no `RCLONE_CONFIG_PASS` support | An encrypted rclone.conf makes rcd fail to read a password, shown as a generic start failure | Set stdin to null and surface a clear "encrypted config" message |
| Low | CONFIRMED | Views/Rclone/RemoteBrowserView.swift:381 to 388 | Quick Look download task is not cancelled when the view goes away | Preview job keeps downloading up to 900 s (RcloneJobManager.swift:535) | Keep the task and cancel it in `onDisappear` |

Short code for the top findings:

```swift
// TransferFileTreeView.swift:550-551
let entries = try await manager.listDirectory(fs: destinationFs, path: "", recurse: true)
destinationEntries = Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0) })
```

```swift
// RcloneJobManager.swift:1600-1605 (inside the submit Task)
if job.state != .running {
    try? await client.stopJob(jobid: jobid)
    await client.deleteStats(group: group)
} else {
    job.rcJobId = jobid   // a second submit for the same job also lands here
}
```

```swift
// RcloneModels.swift:626-633
if pattern.hasPrefix("*.") {
    let suffix = String(pattern.dropFirst(1))
    return name.hasSuffix(suffix)          // folders too
}
if pattern.hasSuffix("*"), !pattern.contains("/") {
    let prefix = String(pattern.dropLast())
    return name.hasPrefix(prefix)          // folders too
```

```swift
// TransferFileTreeView.swift:578-582 (patternsText is the GLOBAL ignore list key)
let pattern = entry.isDir ? entry.path + "/**" : entry.path
if !patterns.contains(pattern) {
    patternsText = patternsText + "\n" + pattern
}
```

Checked and fine:
* Continuations: `runReconnectFlow` resumes once from `terminationHandler` or once from the `run()` catch (RcloneJobManager.swift:680 to 687). `AppShutdownStage` clears the waiter before resuming (AppInitializer.swift:249 to 255).
* Pipes: daemon stdout goes to /dev/null and stderr is drained by a `readabilityHandler` (RcloneDaemon.swift:181 to 196), so no pipe deadlock. The login shell probe reads to EOF before `waitUntilExit` with stderr to /dev/null (50 to 72).
* Force unwraps: `URL(string: "http://127.0.0.1:\(port)")!` (RcloneRCClient.swift:102) and `recordDetails!` (TransferInfoSheet.swift:32) are safe by construction.
* Numeric parsing of rc JSON clamps doubles safely (RcloneRCClient.swift:424 to 426).
* Daemon death is detected each tick and running jobs are re-queued (RcloneJobManager.swift:1296 to 1351).

### Performance notes

Timers and loops:

| What | Interval | When it runs | Where |
|---|---|---|---|
| Poll loop | 700 ms with queued, running or retrying jobs, 5 s otherwise | Whenever the engine is started: window open, background start on, any active job, or any continuous job | RcloneJobManager.swift:122 to 123, 1279 to 1291 |
| Per running job per tick | 2 HTTP calls (`core/stats`, `job/status`) | Running jobs only | 1309 to 1324 |
| Daemon health check | 200 ms, up to 60 tries | Engine start | RcloneDaemon.swift:245 to 252 |
| Login shell probe kill timer | 5 s | Only when no binary is found in fixed paths. Not cached, repeats on each start and reconnect | RcloneDaemon.swift:64 to 66, RcloneJobManager.swift:663 |
| Engine retry | 2, 4, 8, 16, 30 s | After a start failure while runtime is needed | 300 to 312 |
| Preview download poll | 300 ms, up to 900 s | Quick Look | 543 |
| Recalculate poll | 500 ms, up to 600 s | User presses Recalculate | 1683 |
| Persist debounce | 500 ms | Any job change. Also LocalChangeHistory | 1472, LocalChangeHistory.swift:117 |
| Settings apply debounce | 1.2 s | Per job settings change | 1747 |
| Continuous sync debounce | 30 s | After a source change | 124, 1027 |
| FSEvents | 1 s latency, file level events | One stream per local directory job that is not finished or is continuous | 974, FileWatcher.swift:86 to 90 |
| Retry countdown `TimelineView` | 1 s | Rows in Retrying state | RcloneJobRowView.swift:110 |

Main actor work that can block:
* Full projection rebuild of up to 5000 rows plus a `RelativeDateTimeFormatter` per rebuild, on every expand, debounced search and every keystroke in the pattern editor (TransferFileTreeView.swift:98 to 107, 393 to 486).
* Cleanup match filtering and quadratic `topMostMatches` on the full recursive listing (CleanupRemoteSheet.swift:319 to 332, 356 to 365).
* `VolumeIdentity.fingerprint` (resource values on a mount point) and `fileExists` checks on main at create and at every submit (RcloneJobManager.swift:922 to 923, 1547 to 1556, RcloneJobRules.swift:28 to 49). Slow on a sleeping external disk or network volume.
* SwiftData `save()` on main after every finished job (1504 to 1508) and a fetch with offset at each engine start (1510 to 1520). Small with a 500 row cap.
* JSON parsing of rc responses runs inside the `RcloneRCClient` actor, not on main. transfers.json and history encode and decode run in detached tasks. Good.

Re-rendering: each tick replaces `job.stats` for every running job even when unchanged, so `TransferJobRow`, `CloudSyncTiles` and `RcloneTransferActions` (which sums `aggregateSpeed` over all jobs) redraw about every 700 ms (RcloneJobManager.swift:1355, RcloneTransferListView.swift:107 to 113). Acceptable, could compare before assigning.

Lazy rule: the engine itself is lazy. But at every app launch, even with the tool disabled, `LocalChangeHistory.shared.restore()` reads its file and `hasPersistedContinuousJobs()` decodes all of transfers.json before the enabled check (Core/AppInitializer.swift:111 to 116). Closing the window kills the daemon at once with no grace period (RcloneJobManager.swift:415 to 424), so each reopen pays a full process launch and health check.

FileWatcher cost: one FSEvents stream per watched job with per file events and `NoDefer`. Each event is stat'ed on the watcher queue, then every change runs `IgnoreMatcher` against all patterns on main (RcloneJobManager.swift:994 to 1012). A build or `npm install` inside a watched folder sends thousands of events per second to main. Patterns are matched only after the hop.

### Security notes

* RC server: bound to `127.0.0.1:<random free port>` (RcloneDaemon.swift:171 to 176). Web GUI off. Basic auth always on: user `macpowertoys`, password is 32 bytes from `SecRandomCopyBytes` in hex, new per start attempt (237 to 242). Passed through environment variables `RCLONE_RC_USER` and `RCLONE_RC_PASS`, not argv (177 to 180), so not visible in `ps` arguments. Plain HTTP over loopback.
* Binary resolution: user setting first, then fixed paths `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin`, `/opt/local/bin`, then `$SHELL -lc "command -v rclone"` (24 to 72). No inherited PATH search in process, so no classic PATH hijack.
* Shell and argument building: all `Process` calls use argument arrays. The only shell string is the fixed `command -v rclone`. Reconnect passes `"\(remoteName):"` as one argument from rclone's own remote list (RcloneJobManager.swift:675). Paths and patterns go into JSON bodies, not command lines. No injection found.
* rclone.conf: the daemon uses the user's default rclone config. Adding, removing and reconnecting remotes edit the same file the rclone CLI uses. Secrets typed in Add Remote go only to `config/create` over the authenticated loopback and are not logged (RcloneJobManager.swift:634 logs the name only).
* Destructive operations: Sync and Move show an inline warning only, no confirm dialog (Views/Rclone/NewTransferSheet.swift:83 to 100). Default operation can be set to Sync globally (RcloneSettingsView.swift:73 to 80), which preselects it in New Transfer. Drag and drop upload always uses Copy (RcloneJobManager.swift:587). Sync of a single file is blocked (NewTransferSheet.swift:29). Same source and destination string is blocked (28), and rclone itself rejects overlapping sync. No `--backup-dir` or `--max-delete` guard is set (1629 to 1648). Cleanup has a confirm dialog and refuses non remote prefixes (1776 to 1781), but see the folder over-match finding. Remove remote has a confirm and only edits config.

### Missing permissions or entitlements

* Not sandboxed (powertoys.entitlements), so no file or network entitlements are needed. Spawning rclone is allowed under hardened runtime.
* Info.plist has no `NSDocumentsFolderUsageDescription`, `NSDesktopFolderUsageDescription`, `NSDownloadsFolderUsageDescription`, `NSRemovableVolumesUsageDescription` or `NSNetworkVolumesUsageDescription` (powertoys/Info.plist has only screen capture, local network and microphone). rclone and the FSEvents watcher touch those locations, and TCC charges the access to the app. Prompts will show with no explanation, and folders under Full Disk Access (Mail, Messages, other apps' containers) will fail with plain rclone permission errors and no guidance.
* `NSLocalNetworkUsageDescription` is not needed for 127.0.0.1.

### Test coverage

Covered: rc client request bodies and response decoding including odd numbers (powertoysTests/RcloneRCClientTests.swift), job model math and snapshot round trips (RcloneModelTests.swift, CloudSyncStateTests.swift), queue order and fs parsing (RcloneJobManagerLogicTests.swift), change history persistence (LocalChangeHistoryTests.swift), plus a few end to end engine tests that need a real rclone (RcloneEngineTests.swift).
Not covered: submit and pause races, daemon crash recovery, quit with a stuck save, stray reaping, volume unmount and remount, continuous sync scheduling, Cleanup deletion selection (IgnoreMatcher tests only check files, never folders matched by `*.x`), duplicate keys in the file tree comparison, OAuth add remote flow.

### Could not verify

* SamUI controls (`SamNativeTable`, `SamLinearSheet` and others) are not in the repo, so their render cost and environment passing into sheets were not checked.
* Exact rclone semantics: whether `operations/list` paths include the `remote` prefix (cleanup deletes depend on it), how rclone lists Drive duplicates in rc output, and what rcd does on an encrypted config with stdin inherited.
* `DevSyncService.start/stop` cost, which RSync UI start and stop always call (RcloneJobManager.swift:267, 381 to 383). Out of scope.
* `AppDataLocation` in tests: `RcloneEngineTests.setUp` deletes `AppDataLocation.transfersURL` (powertoysTests/RcloneEngineTests.swift:27). If tests ever run against the real data folder this wipes saved transfers.
* Whether `ProPackage.gate` and `allows` in the Pro build block the menu panel Retry, which calls `manager.start()` with no enabled or license check (MainPanelCloudSync.swift:20).

---

# Appendix B: Dev Sync

## Dev Sync

**TLDR.** Status is **PARTIAL**. The copy engine is careful and well guarded. Two way conflicts are broken end to end. Several paths can lose data quietly through history retention. Nothing was built or run (Linux, no Swift toolchain). All line numbers refer to files under `powertoys/` unless a test path is given.

### Purpose

Dev Sync keeps developer projects on the internal disk in step with a copy on an external drive. It can also move a project to the drive and leave a managed symlink behind.

| Piece | File | Role |
|---|---|---|
| Service | Services/DevSync/DevSyncService.swift | Owns one engine actor per pair, the volume monitor, and the update stream to the MainActor UI |
| Pair engine | DevSyncPairEngine.swift | Start, recovery, FSEvents, scheduler loop, plan and run |
| Discovery and catalog | DevSyncDiscovery.swift, DevSyncPlanner.swift | Finds git repos and sets residency. A "root unit" with empty path holds loose content |
| Scheduler | DevSyncPairEngine.swift | Quiet 10 s, checkpoint 300 s, min interval 20 s, full reconcile 6 h, backoff up to 300 s |
| Scanner and policy | DevSyncScanner.swift, DevSyncPolicy.swift, DevSyncGit.swift | Scans both sides. Builds include and exclude rules from git ls-files |
| Planner | DevSyncPlanner.swift | Three way plan against a stored baseline with tombstones, renames and conflicts |
| Runner | DevSyncOperationRunner.swift | Validate, preflight space, persist, stage old copies into history, rsync, verify, commit baseline |
| Safety store | DevSyncSafety.swift, DevSyncStateStore.swift | History, conflicts, staging and partial folders under `.cloudsync-system/<pairID>`. Retention 30 days |
| Rsync wrapper | DevSyncRsync.swift | Self test, NUL manifest, `--partial-dir`, no `--delete`, PATH limited to /usr/bin:/bin |
| Residency | DevSyncResidency.swift | Move to External, Bring Internal, managed links |
| UI | Views/Rclone/DevSync/*.swift | DevSyncPage, ProjectRow, ConflictCard, SetupSheet, PairSettingsPage |

### Status

**PARTIAL.** One way mirroring of simple file changes looks complete and well tested. These parts are broken or unfinished.

* Conflict resolution buttons have no effect (finding 1).
* Conflicts that are the only item in a plan never show a card (finding 2).
* Deleting a non-empty folder never converges (finding 3).
* Six settings are stored but never read.
* Recovery that needs the user has no UI path.

### Findings

| # | Severity | Mark | file:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|---|
| 1 | High | CONFIRMED | DevSyncPairEngine.swift:458 to 465 | resolveConflict only sets `resolution` and `resolvedAt`. Nothing applies keepInternal, keepExternal, keepBoth, markSame or excludePath | The planner recreates the same conflict with the same stable id (Planner:668). The runner commit (OperationRunner:671 to 676) overwrites the stored copy with an unresolved one. The user can never clear a conflict | Turn a resolution into planned actions (copy, keep both copy, baseline update, exclude rule) and run them through the runner |
| 2 | High | CONFIRMED | DevSyncPairEngine.swift:897, 911 to 921, Models:1093 | hasExecutablePlan ignores createConflict. The else branch never merges `output.newConflicts` | Project shows state conflict and a notification, but no card exists to act on | Merge newConflicts in both branches |
| 3 | High | CONFIRMED | DevSyncOperationRunner.swift:376 to 392 with DevSyncSafety.swift:344 and Planner:159 to 161, 619 to 629 | Deletes stage parent first, then each child. The child source is already gone, so validateSource throws sourceMissing | Every delete of a non-empty folder fails into recoveryRequired. Next start rolls it back (OperationRunner:901 to 923). Never converges | Stage only the topmost deleted directory, or skip children whose ancestor was staged |
| 4 | High | CONFIRMED | DevSyncResidency.swift:486 to 517 and 159 to 166 | Move to External copies only policy included files, then moves the whole internal project into history with delete retention | Untracked vendor, .venv, build output, explicit excludes and large sensitive files are deleted by retention after 30 days. The user is not told | Copy the full tree for residency moves, or keep the retired project out of timed retention and show what was not copied |
| 5 | High | CONFIRMED | DevSyncPlanner.swift:512 to 530 | Tombstones never expire (expiresAt is never checked, only set at Planner:246 and PairEngine:955). A file matching the old size and mtime is deleted again on either side | A user who restores a deleted file from history or Time Machine sees it vanish again | Expire tombstones, check the side, and drop a tombstone once the path reappears by user action |
| 6 | High | CONFIRMED path | DevSyncPlanner.swift:214 to 235, PairEngine.swift:1051 | When a folder synced by the root unit later becomes its own project, the root scan marks it excluded and processPolicyExclusions moves the external copy to history | The new project then has no external folder, its scan returns nil and it waits forever. The backup expires silently | Treat separateProject as a hand-off. Transfer baseline ownership instead of deleting |
| 7 | Medium | CONFIRMED path | DevSyncPairEngine.swift:1088 to 1103, Planner:214 to 235 | If git fails (missing, Xcode license not accepted) policy falls back to no git. Tracked vendor, Pods or build folders become excluded and the external copy is moved to history | Mass delete from the backup on a transient tool failure | Never delete on policy change. Block deletes when git is unavailable |
| 8 | Medium | CONFIRMED | DevSyncOperationRunner.swift:151 to 177, 192 to 222 | Cancel, partial or vanished runs leave staged destinations in history with no rollback | Next plan sees changed vs absent and raises a modifyDelete conflict, which cannot be resolved (finding 1) | Roll back staged items on terminal failure |
| 9 | Medium | CONFIRMED | DevSyncOperationRunner.swift:911 to 913, PairEngine.swift:610 to 611 | leaveForUser recovery has no UI. Operation stays open forever. Retention skips its records | Unplugging mid overwrite can leave a pair stuck with no way out | Add a recovery view with restore and discard actions |
| 10 | Medium | CONFIRMED | DevSyncSafety.swift:343 | validateSource rejects symlinks, so staging a symlink for overwrite or delete fails the whole operation | Any project with a changed or deleted symlink stops syncing | Allow staging a link itself with rename, without following it |
| 11 | Medium | CONFIRMED | DevSyncOperationRunner.swift:332 to 338, Planner:349 to 356, 587 to 589 | Renamed folder plus a modified child stages a target under a path that does not exist yet | Operation fails validation and retries forever | Order the rename before child stages, or validate against the post rename tree |
| 12 | Medium | CONFIRMED | Models (wholeProjectDeleteRequiresConfirmation unused) | No mass delete guard. An empty root unit side propagates deletion of all loose content | One bad mount or wiped folder empties the other side into history | Gate plans that delete more than a set share of files |
| 13 | Medium | CONFIRMED | DevSyncPairEngine.swift:867, 1117, 223 to 235 | Reentrancy: activeRunner is set only inside run(). Two Tasks from syncNow or syncProject can pass the guard across awaits | Two runs at once on one pair. Pause and unmount cancel only the last runner | Set a running flag before the first await |
| 14 | Medium | SUSPECTED | DevSyncRsync.swift:782 to 790, 1207, DevSyncGit.swift:96 to 176 | waitUntilExit and blocking scans run on cooperative pool threads while reader Tasks also need pool threads | Possible stall or deadlock with many pairs | Use terminationHandler with a continuation, or a dedicated thread |
| 15 | Medium | CONFIRMED | DevSyncOperationRunner.swift:451 to 457, PairEngine.swift:504 to 511 | Self event ledger stores project relative paths but noteEvents checks root relative paths | Own writes queue extra work for every non-root project. Test at powertoysTests/DevSyncPairEngineTests.swift:73 likely passes for another reason | Use one key form on both sides |
| 16 | Medium | CONFIRMED | DevSyncService.swift:215 | projectsToMirror is used only at pair creation. Projects found later as internalOnlyPendingMirror never get an external folder | Silently never backed up | Create the mirror in the engine catalog refresh |
| 17 | Medium | CONFIRMED | DevSyncPairEngine.swift:1012 to 1041, Planner:131 to 140 | Any *.db or *.sqlite file forces a 60 s stable wait on every plan. One unstable file disables deletes for the whole project | Slow syncs and deletes that never apply | Scope the wait and the delete block to the unstable paths |
| 18 | Low | CONFIRMED | OperationRunner:387 and others | Settings with no effect: retainOverwritesDays, protectDestinationDrift, largeTransfersRequirePower, maxConcurrentTransfersPerVolume, largeFileWarningBytes, wholeProjectDeleteRequiresConfirmation | UI promises behaviour that does not exist | Wire them up or hide them |
| 19 | Low | CONFIRMED | DevSyncSafety.swift:307, OperationRunner:434 | cleanStalePartials is never called. rsync backup-dir folders are never recorded or cleaned | Disk use grows on the drive | Call cleanup at start and record backup dirs |
| 20 | Low | CONFIRMED | PairEngine:546, 768, 1237, 1253 | saveProjects runs in unordered Tasks | An older state can overwrite a newer one | Await saves in order |
| 21 | Low | CONFIRMED | PairEngine:1120 to 1122 | One Task per itemized rsync line | Floods the UI stream on large transfers | Throttle progress |
| 22 | Low | CONFIRMED | Models:1457 vs Rsync:776 | isCloudSyncSystemPath is case sensitive in one place and lowercased in another | Case variants of the system folder may sync on case insensitive volumes | Use one helper |
| 23 | Low | CONFIRMED | DevSyncService.swift:49 | Missing rsync returns silently | User sees nothing happen | Surface an error state |
| 24 | Low | CONFIRMED | DevSyncStateStore.swift:217 to 221 | A corrupt safety-records.json drops old records | History items lose their index and may never be restorable or cleaned | Keep a backup and refuse to overwrite |
| 25 | Low | CONFIRMED | PairEngine preview path | Preview leaves pair state at .planning | UI shows planning forever after a preview | Reset state after preview |

#### Key snippets

Finding 1, resolution only records a choice (PairEngine.swift:458 to 465, paraphrased shape):
```swift
conflicts[index].resolution = resolution
conflicts[index].resolvedAt = Date()
try await stateStore.saveConflicts(...)
// no action is planned or run
```

Finding 3, child staging after parent move (DevSyncSafety.swift:344):
```swift
guard pathExists(source) else { throw DevSafetyError.sourceMissing(...) }
```

Finding 4, retire after a filtered copy (DevSyncResidency.swift:159 to 166 calls retain with retainDeletesDays on the whole internal project after transferInput copied only included files).

### Data safety notes

* Good: there is no `--delete`. Every delete or overwrite goes through a move into history first. Preconditions compare signatures before any change. Volume UUID identity is checked before every run.
* Risk: history is timed. Anything that wrongly lands in history (findings 4, 5, 6, 7, 12) is permanently lost after 30 days with no prompt.
* Risk: the conflict path is a dead end (findings 1, 2, 8). Users will see stuck projects and may fix things by hand, which raises the chance of mistakes.
* Risk: tombstones fight user restores (finding 5).

### Performance notes

* Full scans run on start, mount, Sync Now, every 6 h, on event storms and dropped events. Each entry costs two lstat calls, xattr reads and a resource id lookup.
* Quadratic spots: limited scan merge (PairEngine:1064 to 1066), isManagedOrSystemExcluded (Planner:724 to 731), matchRenames (Planner:72 to 96), affected() (Planner:547 to 551), linear tombstoneFor.
* appendSafetyRecord rewrites the whole JSON per staged file (StateStore:217). saveOperation writes the whole plan twice per stage (OperationRunner:378, 391). A large delete becomes O(n squared) disk writes.
* Baseline is one JSON blob in SQLite, decoded on every plan.
* The event AsyncStream is unbounded.
* The 60 s volatile file wait (finding 17).

### Security notes

* No shell. Arguments are arrays. NUL manifest plus `--` makes dash names and newline names safe.
* Logs redact paths to the last component, mark sensitive names, and strip credentials from remote URLs.
* Safety store is plaintext on the drive with 0700 and 0600 permissions.

### Test coverage

24 DevSync test files exist. Good coverage of single file deletes, partial transfers, cancel, recovery commit and rollback, symlinked parents, root unit, links, storms, git manifest and locks, drift, verify, unmount, wrong volume, free space, retention, volatile files, low power and preview. Residency tests cover move, overwrite backup, round trip and refusing a real folder at a link path.

Gaps:
* No test deletes a non-empty folder.
* No test runs a conflict resolution.
* No test for tombstones against a restored file.
* No test that Move to External keeps untracked or excluded content.
* No test for git failure changing policy.
* testOwnDestinationWritesDoNotQueueWork (powertoysTests/DevSyncPairEngineTests.swift:73) uses mismatched path forms and may pass because the project was clean.

### What is well built

The safety pipeline (stage to history, signature preconditions, volume identity, symlink parent checks, atomic stores with backups) is solid. Planning is a true three way merge against a baseline, so clock skew cannot cause newer wins mistakes. The rsync self test and collision checks for case and Unicode forms are thorough.

### Could not verify

* Real rsync or openrsync behaviour on macOS 26 and whether /usr/bin/rsync passes the self test.
* Unicode normalization across HFS+, APFS and exFAT.
* FSEvents latency and history replay correctness.
* That the tests compile and pass.
* SamUI behaviour.
* Parts of DevSyncDiscovery, DevSyncLinks, DevSyncRoots and deep verification code that I read only in part.

---

# Appendix C: Portman and Event Viewer

## Audit: Portman and Event Viewer

Read only audit of the repo. Nothing was built or run (Linux machine, no Swift toolchain). Every finding points at a line. CONFIRMED means the code path was read end to end. SUSPECTED means it depends on runtime or OS behavior that could not be checked here.

---

## Portman (tool id `portman`)

### Purpose

Portman lists local TCP listeners, shows which app or project started each one, lets the user stop, force kill, kill the parent of, or restart a listener, and forwards ports from SSH hosts. It also watches CPU, memory, disk and network of saved SSH hosts.

How the pieces fit:

| Piece | File | Role |
|---|---|---|
| Scanner | powertoys/Portman/PortmanService.swift:256 to 751 | Runs `lsof`, `ps`, `git`, `ssh`, parses output, sends signals |
| Service | powertoys/Portman/PortmanService.swift:753 to 1222 | MainActor state, polling loop, tunnels, cleanup, restart |
| Kill keys | powertoys/Portman/PortmanKill.swift | Stop, Force Kill, Kill Parent with block reasons |
| Restart | powertoys/Portman/PortmanRestart.swift | Reads argv and env with `KERN_PROCARGS2`, stops, relaunches |
| Origin hints | powertoys/Portman/PortmanLaunchEnvironment.swift, PortmanDevTools.swift | Allow listed env keys and a dev tool catalog for icons and "Started by" |
| Hosts | powertoys/Portman/PortmanHosts.swift | Saved SSH host list in UserDefaults (no `/etc/hosts` editing at all) |
| Server monitor | powertoys/Portman/PortmanServerMonitor.swift, PortmanServerMetrics.swift | SSH `sh -s` script every 2 s (Forward tab open) or 45 s |
| Sessions, GitHub | PortmanSessions.swift, PortmanGitHubLinks.swift | Opt in links to Claude Code or Codex sessions and public GitHub PRs |
| SSH runner | powertoys/Core/SSHProcessRunner.swift | Bounded child runner, askpass FIFO, ssh config reader |
| UI | powertoys/Views/Portman/*.swift | Panel, settings, `PortmanMenuController` (PortmanPanelView.swift:1715), App Intent in powertoys/powertoysApp.swift:397 |

### Status: done

All screens are backed by working code. No stubs, no TODO or FIXME. Two acknowledged shortcuts leave real gaps:

* A saved host `port` is used only by the monitor. Scans and tunnels ignore it (PortmanHosts.swift:30). Migrated System Monitor hosts on a custom port can be watched but not scanned or forwarded.
* The relaunch log is capped only at each relaunch, not while the server writes (PortmanRestart.swift:129).
* `configurationFile` parameters on `refreshRemote` and `forward` are a test seam only (PortmanService.swift:607, 1041). No dead UI found.

### Findings

| Sev | Conf | File:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Medium | SUSPECTED | PortmanService.swift:373, 396 | `ps` runs without `-ww` and with no tty. BSD `ps` then cuts each line to about 79 columns, so `command=` and `comm=` (the last column) get cut | `launchCommand` feeds `isDevelopmentListener` (line 449 to 452, the `.app/contents/macos/` test) and the shown Command. Cut `comm` paths break the protected name check on child kill (line 507), so a protected child such as a long Homebrew `postgres` path can be sent SIGTERM | Add `-ww` to both `ps` calls |
| Medium | SUSPECTED | PortmanService.swift:735 to 750, 1092 to 1115 | Tunnels do not pass `ControlMaster=no` and `ControlPath=none`. With `ControlMaster auto` in the user's `~/.ssh/config`, the listener lives in the master process, not in the `ssh` pid that Portman tracks | The readiness check (`tunnelIsListening(pid:)`) fails, the tunnel shows failed after 10 s and the client is killed, while the forward may stay alive in the master. Stop Tunnel then does not stop forwarding | Add `-o ControlMaster=no -o ControlPath=none`. Or test the port with any pid |
| Medium | CONFIRMED | PortmanService.swift:596 to 604 | The remote scan string is run by the remote login shell and uses `{ ...; exit 2; }` grouping | fish is not POSIX and rejects `{ }` grouping, so the scan fails on hosts whose login shell is fish. The monitor already avoids this by sending its script to `sh -s` (PortmanServerMetrics.swift:62) | Send the scan as stdin to `sh -s`, like the monitor |
| Medium | CONFIRMED | PortmanService.swift:151 to 155 | In Automatic cleanup, any server older than `runningDays` (default 3) is stopped even if it has live connections. `hasConnections` is checked only after the long running rule | A busy, in use dev server is sent SIGTERM then SIGKILL every time it passes 3 days, with the panel closed (status item polls every 30 s) | Skip `isLongRunning` when `port.hasConnections` is true, or require idle time too |
| Medium | SUSPECTED | PortmanService.swift:722, 724 and PortmanGitHubLinks.swift:68, 85 | Runs `/usr/bin/git` for every listener's folder. On a Mac without Command Line Tools, `/usr/bin/git` is the xcrun shim that pops the "install developer tools" dialog | With cleanup mode Ask (the default) metadata loads for every stoppable listener (line 861 to 875), and every visible row loads it (PortmanPanelView.swift:676). The dialog can appear again and again | Check `xcode-select -p` or the presence of a real git once, and skip git when it is missing |
| Low | CONFIRMED | PortmanService.swift:785 to 803 and PortmanPanelView.swift:1899 | The status item holds one monitoring owner for as long as the tool is enabled, so the scan runs every 30 s with no panel open | Each scan forks 4 children (2 `lsof`, 2 `ps`) plus `proc_pidinfo` per descendant. Allowed by "until opened or enabled", but it never stops while enabled | Accept, or pause when the status item count is hidden or on Low Power Mode |
| Low | CONFIRMED | PortmanServerMonitor.swift:201, 22, 61 to 62 | Slow cadence is 45 s and `ControlPersist` is 60 s, so a monitored host keeps a permanent SSH master connection while the app runs | A long lived background `ssh` per host, even with the panel closed | Use a persist time shorter than the slow interval, or close masters when the panel closes |
| Low | CONFIRMED | PortmanService.swift:599, 602 | The remote scan runs `sudo -n ss` and `sudo -n docker ps` on every scan | On hosts without passwordless sudo this writes a failed sudo line to the remote auth log each time, which can trip alerts. | Make the sudo step opt in |
| Low | SUSPECTED | SSHProcessRunner.swift:201, 219 to 247 | The askpass script blocks in `open()` on the FIFO if ssh asks a second question (for example an OTP prompt). Only one write ever happens | After the timeout kills `ssh`, the blocked `sh` askpass child can stay forever, since unlinking a FIFO does not wake a blocked open | Open the FIFO with a timeout in the script, or kill the process group on timeout |
| Low | CONFIRMED | PortmanHosts.swift:30 | Saved host port ignored by scans and tunnels | See Status | Pass `-p` in `remotePorts`, `remoteProcessDetails`, `tunnelArguments` |
| Low | CONFIRMED | PortmanRestart.swift:118 to 121, 129 | Restart replays the full captured environment and sends server output to `~/Library/Logs/MacPowerToys/Portman/port-N.log`, kept 14 days, size uncapped while running | Dev servers often print secrets and URLs with tokens. They land in a plain file that grows without limit during one run | Pipe through a bounded writer, and mention the log in the confirmation (it is mentioned, PortmanPanelView.swift:511) |
| Low | CONFIRMED | SSHProcessRunner.swift:27 to 35 vs PortmanService.swift:621 | The monitor uses a reduced env (`PATH=/usr/bin:/bin`), scans and tunnels use the full app env | A `ProxyCommand` that needs Homebrew tools works for scans but fails in the monitor | Use one environment policy |
| Low | CONFIRMED | SSHProcessRunner.swift:265 to 305 | The `~/.ssh/config` reader ignores `Include` | Aliases defined in included files never appear in the host picker | Follow `Include` lines |
| Low | CONFIRMED | PortmanPanelView.swift:1773 to 1782 | `OpenPortmanIntent` calls `show()`. If the tool is disabled there is no status item, and `show()` retries for 10 s then gives up silently | Shortcut or Siri does nothing with no message | Enable check and an error result in the intent |

#### Top finding snippets

`ps` without `-ww` (PortmanService.swift:373 and 396):

```swift
let ps = (try? run("/bin/ps", ["-p", pids.sorted().map(String.init).joined(separator: ","),
                                "-o", "pid=,rss=,%cpu=,etime=,command="])) ?? ""
...
let table = (try? run("/bin/ps", ["-A", "-o", "pid=,ppid=,rss=,%cpu=,comm="])) ?? ""
```

Tunnel arguments with no ControlMaster override (PortmanService.swift:745 to 749):

```swift
+ ["-o", "ConnectTimeout=5",
    "-o", "ExitOnForwardFailure=yes",
    ...
    "-o", "ServerAliveCountMax=2", "-N", "-L",
    "127.0.0.1:\(localPort):localhost:\(remotePort)", "--", host]
```

Long running beats live connections (PortmanService.swift:152 to 155):

```swift
if includeDeletedFolders, let folder, deleted(folder) { return true }
if port.isLongRunning(at: now, days: runningDays) { return true }
guard !port.hasConnections, let lastConnectionAt else { return false }
```

Scan string uses a brace group run by the login shell (PortmanService.swift:596 to 597):

```swift
static let remoteScanCommand = "command -v ss >/dev/null 2>&1 || command -v lsof >/dev/null 2>&1 "
        + "|| { printf 'Port scanning requires ss or lsof on this host.\\n' >&2; exit 2; }; "
```

### Things checked and found sound

* Pipe deadlocks: `PortmanScanner.run` merges stderr into one pipe and drains it with `poll` plus a deadline before waiting (PortmanService.swift:281 to 312). `SSHProcessRunner` drains stdout and stderr on two threads with deadlines (SSHProcessRunner.swift:97 to 133). No `waitUntilExit` on a full pipe.
* Child leaks: both runners SIGKILL on timeout (PortmanService.swift:287, SSHProcessRunner.swift:120 to 126). Tunnels are terminated in `applicationWillTerminate` (AppDelegate.swift:268). A crash would orphan `ssh -N` children (not fixable cheaply).
* Parsing: lsof `-F` field output handles names with spaces and IPv6 `[::1]:3000` because the port is taken after the last colon (line 347). `ps` lines split with `maxSplits: 4`, so spaces in the command survive (line 331, 490).
* SSH host injection: `PortmanSSHHost.isValid` allows only `[A-Za-z0-9._:-]` and an optional user, rejects a leading `-` (line 43 to 60), and every ssh call puts `--` before the host (lines 620, 684, 749, PortmanServerMonitor.swift:71). A host like `-oProxyCommand=x` is rejected and tested (PortmanTests.swift:541, PortmanHostStoreTests.swift:45).
* Forward binding: always `127.0.0.1:<local>` (line 749), never `0.0.0.0`.
* Kill safety: every signal path rechecks pid plus start time plus uid with `proc_pidinfo` right before `kill` (line 532 to 543, MainPanelProcessActions.swift:85). Other users, pid 1, launchd, WindowServer, loginwindow and the app itself are blocked (PortmanKill.swift:20 to 38). Rows with no start time are blocked (PortmanKill.swift:35). Every manual key has a confirmation dialog (PortmanPanelView.swift:499 to 512). Automatic cleanup needs a confirmation to turn on (PortmanPanelView.swift:1560). The remaining PID reuse window is the microseconds between the check and `kill`.
* Restart: no shell. `Process` gets the exec path and argv from `KERN_PROCARGS2` (PortmanRestart.swift:48 to 62, 114 to 122), so no shell injection. The captured env is held in memory only and is not logged or stored. The origin reader copies only allow listed keys and zeroes its buffer (PortmanLaunchEnvironment.swift:44, 77 to 85).
* Password: never in argv, delivered once through a 0600 FIFO in a 0700 temp dir (SSHProcessRunner.swift:188 to 247), not persisted, cleared when leaving Forward (PortmanPanelView.swift:427, 451).
* GitHub: off by default, ephemeral session with no cookies or credentials, only `owner/repo` and branch leave the Mac, https and github.com checked on the returned PR link (PortmanGitHubLinks.swift:19 to 26, 82).
* Force unwraps: only `buffer.baseAddress!` on a non empty array (SSHProcessRunner.swift:237) and `URLComponents(string:)!` on a fixed https string (PortmanGitHubLinks.swift:119). Both safe.

### Performance notes

* Discovery: `lsof -nP -iTCP -sTCP:LISTEN -Fpcn`, then `ps -p <pids>`, `proc_pidinfo` and `proc_pidpath` per listener, `lsof -sTCP:ESTABLISHED -Fp`, `ps -A`, then `proc_pidinfo` per descendant (PortmanService.swift:367 to 441). 4 child processes per scan. Runs in `Task.detached(priority: .utility)` (line 841), so the main actor is not blocked.
* Cadence: every `scanInterval` (2 s default, 2 to 60) while the panel shows Servers, every 30 s while only the status item owns monitoring (line 800, 808). Stops fully only when the tool is disabled.
* Metadata: one `lsof -d cwd` plus two `git` per new listener (line 717 to 733), cached per id.
* History: 10 minutes and at most 300 samples per port (line 911 to 914). Bounded.
* Server monitor: one SSH run per host, 2 s with Forward open, 45 s otherwise, off in Low Power Mode, exponential backoff to 30 s or 600 s (PortmanServerMonitor.swift:200 to 203, 284 to 297). A shared ControlMaster avoids a new login each time. History is 60 samples per host.
* Tunnel keepalive: `ServerAliveInterval=15`, `ServerAliveCountMax=2` (line 747 to 748). Readiness is polled with `lsof` every 400 ms for up to 10 s (line 1093 to 1109).
* Blocking calls on cooperative threads: `PortmanScanner.run` uses `poll` and `usleep` and is called inside the `PortmanGitHubLookup` actor (PortmanGitHubLinks.swift:68, 85) and inside async `PortmanRestart.run` (PortmanRestart.swift:157). Each can hold a cooperative thread for up to 5 s.
* Codex session index walks all of `~/.codex/sessions` at most once a minute when a detail page opens with the option on (PortmanSessions.swift:56 to 82). Cost grows with the number of session files.
* `canStop` reads and splits a UserDefaults string on every call (PortmanService.swift:34, 133 to 139), and it is called per row in view bodies. Small but repeated.

### Security notes

* Signals: SIGTERM, then SIGKILL after `forceQuitSeconds` (default 3) for the process tree (PortmanService.swift:500 to 530, 1190 to 1198). Non dev listeners get the AppKit quit or SIGTERM, and Force Kill sends SIGKILL (MainPanelProcessQuit.send). Only same uid processes can be signaled.
* Kill Parent can target a shell, Terminal, VS Code or an agent session. It is confirmed and verified by start time, but it is a wide hammer.
* Hosts file: none. PortmanHosts.swift is a saved SSH host list in UserDefaults key `portman.hosts`. No root, no helper.
* ssh config: read only, to list aliases (PortmanPanelView.swift:390 to 411). ssh itself also reads it, so user options such as `ControlMaster` apply (see findings).
* Data stored: host destinations and forward specs in UserDefaults. Relaunch logs in `~/Library/Logs/MacPowerToys/Portman` for 14 days. Monitor control sockets in the app data dir with 0700 (PortmanServerMonitor.swift:32 to 41).
* Portman never writes to the Event Viewer log. Errors only show in the panel banner (`controlError`, `localError`, `forwardingError`).

### Test coverage

Strong for pure logic: parsing, SSH argument safety, loopback binding, kill block rules, pid reuse rejection, history bounds, cleanup policy, host store migration, server metrics (about 150 tests over 7 files plus 4 UI tests). Nothing covers `ps` column truncation, ControlMaster user configs, fish login shells, or askpass with two prompts.

### Could not verify

* Whether macOS `ps` truncates at 79 columns when no tty is attached (BSD behavior, not run here).
* How OpenSSH behaves with a user `ControlMaster auto` plus `ControlPersist` for `ssh -N -L`.
* Whether `/usr/bin/git` shows the Command Line Tools prompt on the target Macs.
* SamUI behavior and the Pro gate (`ProPackage.gate`) in a Pro build.

---

## Event Viewer (tool id `logs`)

### Purpose

Shows the app's own logs (LogManager, persisted with SwiftData for 2 days) with level and source filters, search, sort, copy, export and a detail sheet. A second page reads recent macOS errors and faults on demand through a short lived child copy of the app binary, so OSLogStore memory is returned when the child exits.

How the pieces fit:

| Piece | File | Role |
|---|---|---|
| LogManager | powertoys/Core/LogManager.swift | MainActor in memory list (max 1000), batches writes every 2 s, prunes hourly |
| LogPersistence | powertoys/Core/LogPersistence.swift | `@ModelActor` insert, prune, load, history purge |
| LogEntry | powertoys/Core/Models/LogEntry.swift | SwiftData model |
| SystemLogReader | powertoys/Views/Logs/LogsWindowView.swift:55 to 163 | Spawns `<app binary> --read-system-log <seconds>`, decodes JSON |
| Child entry | powertoys/powertoysApp.swift:19 | `runChildReadIfRequested()` exits before the app starts |
| Window | LogsWindowView.swift:293 to 852 | Sidebar, table, export, settings |
| Diagnostics | DiagnosticsRouter.swift, ActivationDiagnostics.swift, ResourceDiagnostics.swift | Deep link test routes, activation trail file, resource counts file |

### Status: done

Every control is backed. Two gaps: "Clear Logs" clears memory only, and the system read cannot be cancelled once the child starts. No stubs or TODOs.

### Findings

| Sev | Conf | File:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Medium | CONFIRMED | LogsWindowView.swift:107 to 124 | The child read blocks in `readToEnd()` then `waitUntilExit()` with no timeout and no cancel path. `Task.checkCancellation()` runs only before and after | Changing range or page cancels the Swift task but the child keeps scanning up to 24 h of system logs, and its blocked thread stays on the cooperative pool. Quick range changes start several heavy children at once. A hung OSLogStore read never ends | Keep the `Process`, terminate it in the cancellation handler, and add a deadline, like `SSHProcessRunner` |
| Medium | CONFIRMED | LogsWindowView.swift:594, 628 to 632 and LogManager.swift:154 to 156 | "Clear all internal logs?" only empties the in memory array. Rows stay in SwiftData and come back on the next launch (`loadPersistedLogs`, LogManager.swift:179 to 187, AppInitializer.swift:131) | Users expect cleared logs to be gone. Paths and remote names in logs stay on disk for up to 2 days | Also delete from `LogPersistence` and drop `pendingPersist` |
| Medium | CONFIRMED | powertoysTests/SystemLogReaderTests.swift:57 to 85 | The cancel test injects a fake reader that polls `Task.isCancelled`. The real child reader never does | The test passes while the real cancel is broken (finding above) | Test `readEntriesInChild` with a slow stand in binary |
| Low | CONFIRMED | LogsWindowView.swift:127 to 133 | The child uses `try?` and `exit(1)` on any error | Permission errors, decode errors and OSLogStore failures all show as "Could not read the system log." | Write the error text to stderr or JSON and show it |
| Low | SUSPECTED | LogsWindowView.swift:138 | `OSLogStore(scope: .system)` usually needs an admin user | Standard users likely always get the generic error | Say "needs an administrator account" when the store throws a permission error |
| Low | SUSPECTED | LogManager.swift:86 to 88, 158 | `LogPersistence` is created on the main actor. A `@ModelActor` made on the main thread is known to run its context on the main queue, and the comment at line 158 talks about prune cost "on the main thread" | Insert and save every 2 s while logging, plus hourly prune and history delete, may run on the main thread | Create the persistence actor from a detached task |
| Low | CONFIRMED | LogManager.swift:90 to 107 | Debug level entries are persisted in release builds | Store churn, and debug lines such as every deep link path (DeepLinkHandler.swift:41 to 44) are kept 2 days | Do not persist `.debug` outside DEBUG builds |
| Low | CONFIRMED | ActivationDiagnostics.swift:24 to 49, 80 to 103, 141 to 150 | Installed on every launch in release (AppDelegate.swift:152). On each activation it records the frontmost app bundle id and pid, the last deep link path and a stack, kept 14 days in `diagnostics/activations.log` | A hidden trail of which apps were in front, not shown in Event Viewer. Also a full file read and rewrite of up to 256 KB per activation | Limit to debug builds or an opt in, or show it in Event Viewer |
| Low | CONFIRMED | LogPersistence.swift and LogEntry.swift:5 to 11 | No index on `timestamp`, which every load, prune and history delete filters on | Full scans as the store grows | Add `#Index<LogEntry>([\.timestamp])` |
| Low | CONFIRMED | LogsWindowView.swift:616, 660 to 709 | Every new log line rebuilds all rows and makes three new `DateFormatter`s, off main | Chatty logging means constant background work while the window is open | Debounce, and cache formatters per revision |

#### Top finding snippets

No cancel and no timeout on the child (LogsWindowView.swift:116 to 119):

```swift
try child.run()
let data = try output.fileHandleForReading.readToEnd() ?? Data()
child.waitUntilExit()
try Task.checkCancellation()
```

Clear only clears memory (LogsWindowView.swift:628 to 632):

```swift
.confirmationDialog("Clear all internal logs?", isPresented: $confirmClear) {
    Button("Clear Logs", role: .destructive) { logManager.clearMemoryLogs() }
    Button("Cancel", role: .cancel) {}
} message: {
    Text("This clears the in-memory internal log list.")
}
```

### Performance notes

* Writes are batched: one SwiftData insert and save per 2 s flush, not per line (LogManager.swift:109 to 132). Pending rows capped at 1000 on failure.
* Memory list capped at 1000 (LogManager.swift:95 to 97). Prune at most once an hour (line 158 to 164), plus once at launch (AppInitializer.swift:132). Persistent history is purged with the same cutoff (LogPersistence.swift:28 to 33).
* No row cap in the store. A burst logger can persist about 500 rows per second for 2 days.
* System read: on demand only, 500 entries max, child process so the 15 MB OSLogStore cost is returned (LogsWindowView.swift:105 to 124, 148 to 160). The child stdout pipe is drained before waiting, so no pipe deadlock, and stderr goes to null.
* Nothing in Event Viewer polls or runs timers while its window is closed.

### Security notes

* Internal logs hold file paths, rclone remote names, raw error text (for example RcloneJobManager.swift:295, 1428, 1795), kept 2 days in an unencrypted SwiftData store in the app data folder.
* System issues are read only when asked, not stored (LogsWindowView.swift:522, 848), but can be copied and exported as plain text. Messages come from all processes, though macOS redacts private fields.
* The child read re-executes the app's own signed binary with a fixed flag and an enum checked range (LogsWindowView.swift:110 to 112, 127 to 130). No user input reaches its arguments.
* "Reveal Source" only acts when the source string is an existing path (LogsWindowView.swift:207 to 210).
* Activation and resource diagnostics files live outside the Event Viewer and are not visible to the user.

### Test coverage

Filters, merge on startup, persistence round trip with the retention edge, sort restore and page fallback are tested (6 tests). The real child read, its cancel, Clear Logs persistence, and the diagnostics routes are not tested.

### Could not verify

* Whether `@NSApplicationDelegateAdaptor` creates `AppDelegate` before `runChildReadIfRequested()` runs in `App.init` (powertoysApp.swift:13, 19). If it does, its stored properties (for example `HotkeyBezel()`) are built in every child read.
* Whether `OSLogStore(scope: .system)` works for non admin users on macOS 26.
* Which thread the `@ModelActor` context runs on in practice.

---

## Permissions, entitlements, Info.plist

* Not sandboxed (powertoys.entitlements). Launching `/usr/bin/ssh`, `/usr/sbin/lsof`, `/bin/ps`, `/usr/bin/git` and the child log read needs no extra entitlement.
* `NSLocalNetworkUsageDescription` is present for Portman SSH (Info.plist:14 to 15). Nothing missing for either applet that could be pinned to a line.
* `KERN_PROCARGS2` and `proc_pidinfo` work only for same user processes, which matches the code's own uid checks.

---

# Appendix D: Ruler, Color Picker, Text Extractor, Awake

## Audit: Ruler, Color Picker, Text Extractor, Awake

Read only audit of the repo. Nothing was built or run (Linux, no Swift toolchain). Every finding points at a line. CONFIRMED means I read the code path end to end. SUSPECTED means it depends on runtime or framework behavior I could not check here.

---

### A) Ruler (tool id "ruler")

#### Purpose
On screen L shaped rulers (top wing and side wing) in px, mm or inches. Vendored from Free Ruler.
* `AppDelegate+FreeRuler.swift` wires tool actions, prefs KVO, hotkeys, the mouse tick timer and save on quit.
* `RulerManager` (RulerWindow.swift:1649) owns one `RulerController` (NSWindowController) per ruler. Each controller owns one `RulerWindow` (NSPanel, RulerWindow.swift:265) that holds both wings.
* `HorizontalRule` / `VerticalRule` draw ticks. `ScreenScale.swift` turns the display's EDID size into dots per mm.
* State is JSON in UserDefaults key `rulerSetState` (Prefs.swift:325). Global defaults live in `Prefs` (KVO bridge over UserDefaults).

#### Status: done, with gaps
Works as a full feature set (multi ruler, grouping, zero corner flip, settings panel, hotkeys from the manual). Gaps:
* Mouse tick can stay off after first open while the app is already active (first finding below).
* Disabling the tool may not close rulers (fifth finding).
* Legacy `MainMenu.strings` in 5 lproj folders with no MainMenu nib (dead files). Ruler UI ships German, Spanish, Finnish, Japanese, Chinese strings while the rest of the app is English only and `knownRegions` is only `en, Base` (project.pbxproj:304).
* TODO leftovers: HorizontalRule.swift:51, VerticalRule.swift:57, Prefs.swift:10-11.
* `UITestSupport.current` is always nil, `writeCursorState` is empty (AppDelegate+FreeRuler.swift:52-57).

#### Findings

| Sev | Type | File:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Medium | CONFIRMED | FreeRuler/MouseTickTimerPolicy.swift:18, AppDelegate+FreeRuler.swift:192-225 | `desiredInterval` is nil until `hasApplicationState` is set, and that is only set from `updateFreeRulerForApplicationActivation`, which returns early while `freeRulerDidInitialize` is false. `initializeFreeRulerIfNeeded` never seeds the policy. | If the app is already active when the first ruler opens (opened from the main window), no activation change fires, so the timer never starts and the live mouse tick does not move until the user switches apps and back. | In `initializeFreeRulerIfNeeded` call `NSApp.isActive ? policy.applicationDidBecomeActive() : policy.applicationDidResignActive()` (same for `rulerCursorController`). |
| Medium | CONFIRMED | RulerWindow.swift:1491-1496, 1474-1476, AppDelegate.swift:84-88, Prefs.swift:325-343 | Every `windowDidMove` runs `captureStateFromWindow`, which fires `onStateChanged`, which runs `saveRulerSetState`: JSON encode of all rulers plus `UserDefaults.set` on each drag event. Also on every live resize end, settings slider change. | Dozens of encodes and defaults writes per second while dragging, on the main thread. | Debounce the save (for example 0.5 s after the last change) and always save in `prepareFreeRulerForTermination` (already done). |
| Medium | CONFIRMED | AppDelegate+FreeRuler.swift:353-365, RulerWindow.swift:1429-1449, Ruler.swift:661-664 | Restored rulers are placed at their saved screen coordinates with no check that the point is on any connected display. Borderless windows are not constrained by AppKit. | After unplugging an external display a ruler restores off screen. The only way back is the "O" or reset hotkeys, which need the invisible ruler to be key. | On restore (and on `didChangeScreenParametersNotification`) move any ruler whose frame does not intersect `NSScreen.screens` onto the main screen. |
| Medium | SUSPECTED | HorizontalRule.swift:55, VerticalRule.swift:61, ScreenScale.swift:12-17 | `for i in 1...Int((width - 2) / tickLayout.tickScale)` traps when the upper bound is below 1. `dpmm` divides by `CGDisplayScreenSize`, which returns zero size for an invalid display id (display just removed, some virtual or AirPlay displays). Then `tickScale` is infinite, the bound is 0, and `1...0` crashes. | Crash in `draw` in mm or inch mode. | Guard `physicalSize.width > 0` in `dpmm` (fall back to `defaultDpmm`) and use `stride` or `guard upper >= 1` before the loop. |
| Medium | SUSPECTED | SettingsManager.swift:61-88, AppDelegate+FreeRuler.swift:551-558 | `applyLifecycle` has no "ruler" case. Nothing calls `closeFreeRulerToolWindows` when the tool is turned off (only Quit command and a deep link do). | Visible rulers and their 60 Hz timer keep running after the user disables the tool. I could not find a generic window closer elsewhere. | Add a "ruler" case that calls `closeFreeRulerToolWindows()` on disable. |
| Low | SUSPECTED | AppDelegate+FreeRuler.swift:402-412 | `legacyAutosavedFrame` makes a plain `NSWindow` (default `isReleasedWhenClosed = true`) and calls `close()` while Swift still holds it. | Known over release crash pattern under ARC. Only runs once on the legacy migration path. | Set `window.isReleasedWhenClosed = false`, or read the frame string with `NSWindow.Frame` parsing instead of a window. |
| Low | CONFIRMED | RuleView.swift:523-528 | `screen` picks the first screen that intersects the ruler, not the one with most overlap. `getMouseNumberLabel` and tick spacing call `dpmm` (and `CGDisplayScreenSize`) on every draw. | A ruler across two displays with different density shows wrong mm or inch ticks on one part. Extra work per redraw. | Use the screen with the largest intersection, cache dpmm per display id. |
| Low | CONFIRMED | RulerWindow.swift:311, 386, 1356 | Window level comes only from `isFloatingPanel` (`.floating`). No `collectionBehavior`. | Rulers do not follow to other Spaces or over full screen apps. Users measuring a full screen app cannot. | Offer `.canJoinAllSpaces, .fullScreenAuxiliary` when floating. |
| Low | CONFIRMED | FreeRuler/de.lproj/MainMenu.strings (and es, fi, ja, zh-hans) | No `MainMenu.xib` exists in this app. | Dead localization files ship in the bundle. | Delete them. Decide whether the ruler should be localized when the app is not. |
| Low | CONFIRMED | AppDelegate+FreeRuler.swift:188 | `NSApp.activate(ignoringOtherApps:)` is deprecated since macOS 14. | Activation may be ignored under cooperative activation. | Use `NSApp.activate()`. |

Key snippet for the first finding:
```swift
var desiredInterval: TimeInterval? {
    guard hasApplicationState, hasVisibleRulers, !hasSuspendedOwners else { return nil }
```
```swift
func updateFreeRulerForApplicationActivation(_ isActive: Bool) {
    guard freeRulerDidInitialize else { return }
```

#### Performance notes
* Mouse tick timer: `Timer.scheduledTimer` at 1/60 s when the app is active, 1/30 s when in background (AppDelegate.swift:101-102, AppDelegate+FreeRuler.swift:800-813). It runs only while a ruler is visible, on the active Space and not occluded (AppDelegate+FreeRuler.swift:425-430). It stops when no ruler is visible. It still wakes the CPU 30 to 60 times a second while the mouse is still. A `mouseMoved` global plus local event monitor would be event driven instead.
* Each mouse tick change sets `needsDisplay = true` on the whole rule (HorizontalRule.swift:20-27), so the full tick loop (up to 4000 ticks plus labels) redraws per move.
* Mouse tick resume timer: one shot (RulerMouseInteractionState.swift:121), invalidated properly.
* HotkeyBezel uses a 1.2 s `asyncAfter` (HotkeyBezel.swift:66).
* Installed at app launch even if the tool is never used: 4 NotificationCenter observers on all windows and a local keyDown monitor for the app's life (AppDelegate+FreeRuler.swift:74-107). Cheap, but not "zero until opened".
* Ruler windows are created lazily (rulerManager is lazy, AppDelegate.swift:69), good.

#### Security and permissions notes
* No permissions needed. `CGDisplayScreenSize` and `NSEvent.mouseLocation` need none.
* Settings and positions in UserDefaults only.

#### Test coverage
Good for the core: FreeRulerCoreTests has 131 tests (layout, zero corner, timer policy, prefs). Render and locale tests have 1 each. The timer policy test (FreeRulerCoreTests.swift:3052) never covers the "already active at first open" case.

#### Could not verify
* Whether `CGDisplayScreenSize` really returns zero for the displays users have (the tick loop crash).
* Whether xib outlets in Base.lproj all still connect (needs Interface Builder).
* Whether a generic path closes tool windows on disable.

---

### B) Color Picker (tool id "color-picker")

#### Purpose
Pick any screen pixel, copy it as HEX (or RGB, HSL, CSS var, SwiftUI, NSColor), keep a searchable history grouped into palettes and projects.
* `ColorPickerService` (Services/ColorPickerService.swift) holds history, palettes (`ColorProject`) and projects (`CPWorkspace`), saves JSON to UserDefaults on every change.
* Free build picks with `NSColorSampler` (ColorPickerService.swift:51, 97). `ProPackage.pickColorWithLoupe` returns false in the free build (ProPackage.swift:31).
* `ColorHistoryView` shows History and Projects tabs and builds rows off the main thread (ColorHistoryView.swift:171-189).
* Global shortcut and router post `.toolActionRequested` and the service listens (ColorPickerService.swift:76-86).

#### Status: done (free build)
Pick, copy, history, palettes, CSS export, undo all have backing code. Pro hooks return nil or false (quick panel, loupe, settings rows, format row, per app text) and the free UI falls back correctly. The Projects tab lists every palette (`service.projects`) while creation checks names only in the current project (`currentProjects`, ColorPickerService.swift:248-254), harmless in the free build.

#### Findings

| Sev | Type | File:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Medium | CONFIRMED | Core/GlobalShortcutManager.swift:127-132, 71 | Default Pick Color shortcut is Shift Cmd 3, which is the macOS "screenshot of the whole screen" shortcut. The code treats 3, 4, 5 as reserved and takes them with a keyboard `CGEvent` tap that needs Accessibility (GlobalShortcutManager.swift:419-456). | Out of the box it shadows a system shortcut and needs a key tap that sees every key press. Users lose their screenshot key. | Ship a non reserved default (for example Shift Cmd C or Ctrl Opt C) and keep reserved chords opt in. |
| Medium | SUSPECTED | ColorPickerService.swift:106-114, Models/ColorPickerModels.swift:106-113 | `addPicked` stores the converted color without `sanitized`. If a component ever lands outside 0...1 (extended range from a wide gamut sample) `"%02X"` prints 3 hex digits, and a NaN traps in `Int(...)`. Imports go through `sanitized`, picks do not. | A malformed HEX like `#10CFF00` or a crash. | Pass picks through `ColorSample.sanitized` (clamp) like imports. |
| Low | CONFIRMED | ColorPickerService.swift:107 | Picks are converted to sRGB only. Display P3 colors outside sRGB get clipped. No option to keep display P3 values. | Designers on P3 screens get a different value from Digital Color Meter in native mode. Correct for web HEX, but not stated. | Document it, or add a "Display P3" copy option (`color(display-p3 ...)`). |
| Low | CONFIRMED | Core/AppInitializer.swift:73 | `ColorPickerService.shared` is created at every launch even when the tool is off. It decodes the whole history and palettes JSON and registers an observer. | Breaks "no memory until enabled". Cost grows with saved palettes (100 per palette, no global cap, ColorPickerService.swift:473-485). | Create it only when the tool is enabled or first used. |
| Low | CONFIRMED | ColorPickerService.swift:498-514 | Every change re-encodes history, palettes and projects and writes all three keys, including each slider step in `setColor` (line 424-425). | Main thread JSON work proportional to the library on every edit. | Debounce saves, keep `flushPersistence` for quit. |
| Low | SUSPECTED | Views/ColorPicker/ColorHistoryView.swift:104-111 | The task id tracks only id, palette and pin of each color. `setColor` (Pro editor) changes the value in place with the same id. | Free history rows show the old value after a Pro edit until something else changes. | Include the color components (or a revision counter) in the request. |
| Low | CONFIRMED | ColorPickerService.swift:136-140, 168-172 | Clipboard gets plain `.string` only. A pick always replaces the clipboard. | Expected for this tool. Noted for completeness. | None needed. |

Key snippet:
```swift
private func addPicked(_ color: NSColor) {
    guard let converted = color.usingColorSpace(.sRGB) else { return }
    add(ColorSample(red: converted.redComponent, ...
```

#### Performance notes
* No timers, monitors or polling. `NSColorSampler` is system UI and runs only during a pick.
* History view filtering runs in `Task.detached` and is cancelled on change (ColorHistoryView.swift:171-189). Good.
* Persistence: synchronous JSON to UserDefaults on main on every change. `flushPersistence` runs again on quit (AppInitializer.swift:150-152).

#### Security and permissions notes
* `NSColorSampler` needs no Screen Recording permission. Good.
* The default shortcut path needs Accessibility for the event tap (see first finding).
* CSS export writes only where the user picks in a save panel (ColorPickerService.swift:368-392).

#### Test coverage
ColorPickerTests has 11 tests (picking guard, projects, persistence, CSS, migration, undo). UtilityModelTests covers formats and HSL. No test for out of range components on pick.

#### Could not verify
* Whether `NSColor.usingColorSpace(.sRGB)` can return components outside 0...1 for P3 samples on macOS 26.
* Pro package behavior (not in repo).

---

### C) Text Extractor (tool id "text-extractor")

#### Purpose
Drag a box on screen, OCR it with Vision, copy the text.
* `TextExtractorService.begin` checks Screen Recording, shows one borderless overlay `NSPanel` per screen (`TextRegionSelector`, TextExtractorService.swift:410-470), then captures only the selected rect with `SCScreenshotManager.captureImage` (line 215) and runs `VNRecognizeTextRequest` plus optional `VNDetectBarcodesRequest` on a detached task.
* History of the last 50 texts is saved in UserDefaults (lines 23, 387-389).
* `prewarm()` at launch runs Vision on a dummy image and prefetches `SCShareableContent` (lines 112-121, AppInitializer.swift:75).

#### Status: done, with gaps
Capture uses ScreenCaptureKit (no deprecated CGWindowList calls). Permission denied path shows a banner with a Fix button (TextExtractorView.swift:117-120). Gaps: a selection cannot span two displays. Preferred languages field silently drops unsupported codes. The manual promises the image is deleted, and it is (the `CGImage` is a local), but the text is kept in history with no off switch.

#### Findings

| Sev | Type | File:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Medium | CONFIRMED | TextExtractorService.swift:120, 376-381, 189-201 | `prewarm` at launch fetches `SCShareableContent` and keeps the task. The first capture, maybe hours later, uses that old snapshot. If a display was plugged in since launch, `content.displays` lacks it and the capture throws "The selected display is no longer available" with no retry. | First extraction on a newly connected display fails. The snapshot (all on screen windows) also sits in memory while idle. | Do not prefetch at launch. Or on display miss, fetch fresh content once before failing. |
| Medium | CONFIRMED | TextExtractorService.swift:112-121, 313-324, AppInitializer.swift:75 | When the tool is enabled, launch runs Vision text recognition (fast and accurate, plus barcode) on a 512x128 image in a detached task. | Loads Vision models at every launch whether or not the user extracts text. CPU spike and resident memory while idle. Conflicts with "no CPU or memory until opened". | Prewarm when the overlay opens (selection time hides it) or on first hotkey press. |
| Medium | CONFIRMED | TextExtractorService.swift:123-128, 387-389 | Every OCR result is saved as plain text in UserDefaults (50 entries). There is no setting to turn history off. Clipboard writes are not marked transient or concealed. | Captured text can include passwords, tokens or private messages. It persists in the app's plist and clipboard managers record it. | Add a "Keep history" toggle (default on is fine), mark clipboard with `org.nspasteboard.TransientType` or `ConcealedType` when history is off. |
| Low | SUSPECTED | TextExtractorService.swift:307-309, Models/TextExtractorModels.swift:11 | Default speed is `.fast`, and with no languages set the code relies on `automaticallyDetectsLanguage`. Vision documents automatic detection for the accurate level. | Non English text on the default setting may be read as English. Fallback to accurate only happens when fast finds nothing (line 260). | Default to accurate, or pass the user's preferred languages when fast is used. |
| Low | CONFIRMED | TextExtractorService.swift:307, TextExtractorView.swift:208-211 | Typed languages not in Vision's supported list are dropped silently (for example "en" instead of "en-US"). | User thinks a language is set but recognition stays automatic. | Show which codes were ignored, or offer a picker from `supportedRecognitionLanguages`. |
| Low | CONFIRMED | TextExtractorService.swift:245-248 | If any barcode is found, only its payload is returned and all text is dropped. | A region with text and a small QR code copies only the URL. | Return text plus payload, or only use the payload when no text is found. |
| Low | CONFIRMED | TextExtractorService.swift:426-446, 552 | One overlay per screen. A drag is limited to the screen it started on. | Cannot grab text that spans two displays. Mixed scale factors are handled correctly per screen (line 210-211). | Accept as a limit, or document it. |
| Low | CONFIRMED | TextExtractorService.swift:447 | `NSApp.activate(ignoringOtherApps:)` is deprecated on macOS 14 and later. If activation is refused the overlay cannot take Escape (the code has a hotkey re press fallback, line 80-82). | Escape may not cancel. | Use `NSApp.activate()`. |
| Low | CONFIRMED | Core/AppInitializer.swift:74, SettingsManager.swift:61-88 | The service is created at launch even when disabled, and disabling the tool does not drop the prewarm task or cached content (no lifecycle case). | Memory held while off. | Add a lifecycle case that clears `shareableContentTask` and warm state. |

Key snippet:
```swift
if let task = shareableContentTask {
    shareableContentTask = nil
    do { content = try await task.value } catch { ... }
...
let display = content.displays.first(where: { $0.displayID == displayID })
else { throw ExtractorError.displayUnavailable }
```

#### Performance notes
* No timers or polling. Overlay panels exist only during selection and are closed and released (lines 464-469, NSPanel is not released when closed by default and the array drops them).
* Observers in the selector are removed on finish or cancel (line 465).
* Launch cost: Vision prewarm plus `SCShareableContent` fetch (see findings).
* Low density displays get a Lanczos upscale plus contrast and sharpen through a shared `CIContext` (lines 348-369), only when scale is below 2.

#### Security and permissions notes
* Screen Recording asked through `SamPermissions.shared.request(.screenRecording)` (line 182). Denied and cancelled paths are handled (lines 85-95). Permission change notification clears the banner (lines 59-61, 72-75).
* `NSScreenCaptureUsageDescription` is present in Info.plist (line 12). Not used by macOS for this permission, harmless.
* Overlay panels use `sharingType = .none` so they never appear in captures (line 431).
* Captured image never written to disk. Text is (see finding).

#### Test coverage
CoreModelTests has about 19 tests here (denied and cancelled permission, recognition, QR payload, 1x small text, prewarm image). Nothing covers the stale shareable content path or multi display selection.

#### Could not verify
* Vision automatic language behavior at the fast level on macOS 26.
* Whether launch time `SCShareableContent` calls count toward macOS's periodic "still allow screen recording" prompt.

---

### D) Awake (tool id "awake")

#### Purpose
Keep the Mac awake indefinitely, for an interval, until a time, or until a process exits. Includes a Sleep Timer that puts the Mac to sleep after N minutes.
* `AwakeService` holds one IOKit power assertion (`IOPMAssertionCreateWithName`, AwakeService.swift:151-156). Type is `PreventUserIdleDisplaySleep` when "Keep Display On" is set, else `PreventUserIdleSystemSleep`.
* A 1 s `Timer` checks deadlines and the attached PID (lines 173-215).
* `SleepTimerService` uses a `DispatchSourceTimer` on wall clock, warns 1 minute early with a notification, then calls `IOPMSleepSystem`, falling back to `/usr/bin/pmset sleepnow` (SleepTimerService.swift:103-116).
* Config persists as JSON in UserDefaults `awake.configuration.v1`.

#### Status: partial
Assertion handling is sound. "While an app runs" exists only as a raw process ID field (AwakeView.swift:229-245, AwakeService.swift:86-94), there is no app picker. The manual (Models/Tool.swift:170-181) does not mention the process option or the sleep timer. No AppleScript and no privileges are used.

#### Findings

| Sev | Type | File:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Medium | CONFIRMED | AwakeService.swift:91, 163, 29-46, 194-198 | `attachedProcessID` is saved and restored at launch. After a reboot or long gap the PID can belong to a different process, and `kill(pid, 0)` succeeds, so Awake keeps the Mac awake for an unrelated process. | Mac never sleeps with no visible reason. | Do not persist the PID, or persist PID plus process start time and check both. Use `DispatchSource.makeProcessSource(.exit)` instead of polling. |
| Low | CONFIRMED | Core/DeepLinkHandler.swift:219-221, AwakeService.swift:189-192 | `--use-parent-pid` attaches to `getppid()`. A GUI launch via `open` or launchd has parent PID 1. `kill(1, 0)` gives EPERM, which counts as running. | Awake never ends for that mode unless launched straight from a shell. | Reject PID 1, or resolve the real requesting process. |
| Low | CONFIRMED | AwakeService.swift:173-187 | 1 s repeating timer whenever mode is timed, until, or a PID is attached, even with no UI open. | 3,600 wakeups an hour while active, mainly to refresh a countdown nobody sees. | One shot timer at the deadline, a process exit source for PIDs, and a UI side `TimelineView` for the countdown. |
| Low | CONFIRMED | AwakeService.swift:29-46, 231-233 | Indefinite mode survives relaunch and reboot: the next launch recreates the assertion. | A Mac can stay awake days later after the user forgot. Possibly intended (PowerToys does this). | State it in the UI, or offer "turn off at quit". |
| Low | CONFIRMED | SleepTimerService.swift:66-76, 112-115 | If the Mac is asleep past the deadline plus 5 s, the timer reports `.missed` and clears itself with no notice. The `pmset` fallback ignores errors (`try? process.run()`). | User is not told the timer did nothing. | Post a short notice on missed or failed sleep. |

Key snippet:
```swift
static func processIsRunning(_ processID: Int32) -> Bool {
    guard processID > 0 else { return false }
    return kill(processID, 0) == 0 || errno == EPERM
}
```

#### Assertion lifecycle (checked)
* Released on quit: AppDelegate.swift:539 calls `shutdown()` (AwakeService.swift:106-110).
* Released on disable: SettingsManager.swift:64.
* Released on timer end and PID exit: `setMode(.passive)` then `applyConfiguration` releases first (line 117).
* On crash: IOKit assertions are dropped by the kernel when the process dies.
* External actions are refused while the tool is off (AwakeService.swift:237). The CLI path checks the tool too (DeepLinkHandler.swift:206).

#### Timer accuracy across sleep
Timed mode uses `ContinuousClock`, which keeps counting during system sleep (lines 19, 66, 202). "Until" uses wall clock `Date`. Sleep timer uses `wallDeadline` (SleepTimerService.swift:94). All correct across sleep. A timed session resumed after relaunch is rebuilt from the saved wall clock `expiresAt` (line 34-36).

#### Performance notes
* Awake: 1 s timer with 0.2 s tolerance only while a deadline or PID exists (lines 177-181). None in indefinite mode without a PID. None when off.
* Sleep Timer: one DispatchSource, fires twice (warning, then deadline). None when idle.
* AwakeView countdown uses `TimelineView(.periodic(by: 1))` only while visible (AwakeView.swift:83).

#### Security and permissions notes
* No entitlements needed. `IOPMSleepSystem` and `pmset sleepnow` work for the console user without root.
* Notifications permission is requested at warning time (SleepTimerService.swift:123), a minute before sleep. Asking earlier (when the timer starts) would be clearer.
* No AppleScript, no helper.

#### Test coverage
AwakeProcessTests (3) covers duration validation, PID check and refusing actions when off. SleepTimerTests (8) covers warn, sleep and missed. UtilityToolsTests covers formatting and when the timer runs. No test for a restored stale PID.

#### Could not verify
* Whether the UI path in MacTweaksWindowView or MainPanelHome can call `setMode` while the tool is disabled (only the router and CLI were checked).

---

# Appendix E: Fan, System monitor, Input Devices, Mac Tweaks

## Audit: Fan control, System monitor, Input Devices, Mac Tweaks

Read only audit of the repo on 2026-12-11. Nothing was built or run (Linux machine, no Swift toolchain). Every finding points at a line. CONFIRMED means I read the code path end to end. SUSPECTED means it depends on runtime or OS behavior I could not see.

---

### A) Fan control and the privileged helper

#### Purpose

* The app reads SMC keys directly as the user (`SMCSession`, powertoys/Core/NativeFanReader.swift:218). Reads need no root.
* Writes go to a root daemon installed with SMJobBless (powertoys/Core/FanHelperService.swift:100 to 134). It listens on Mach service `com.surajmandal.macpowertoys.helper` (NetToysHelper/FanHelperDaemon.swift:14).
* The XPC interface has three methods (powertoys/Core/MacPowerToysHelperXPC.swift:23 to 33): `neighborSnapshot` (version only), `writeFanKey(key, value)`, `restartAudio`.
* All preset logic (Quiet, Balanced, Cool, Custom curve, Hold, Fixed, Max) lives in the app in `FanDriver` (powertoys/Core/FanDriver.swift). It runs a 1 s tick on `FanCommand.controlQueue` and writes one key at a time through the helper.
* The helper keeps a lease (`FanManualLease`, NativeFanReader.swift:137). When the owning connection ends, or nothing is written for 15 s, it puts every fan back on Auto.
* `FanMonitor` (powertoys/Core/FanMonitor.swift) runs a 5 s heat check for the alert, the Max boost and the menu bar temperature.

#### Status: done (with a few real bugs)

* The helper is small and tightly scoped. Caller check, key allowlist, range checks, lease and watchdog are all present and unit tested.
* Partial items:
  * Fan page controls (preset cards, Hold, Fixed sliders) only save UserDefaults. They never switch the fan mode to Curve (FanPageView.swift:186 to 191, 270 to 276). On Auto, dragging a Fixed slider does nothing, although the manual says "Drag a fan's slider to run it at one fixed speed" (FanPageView.swift:30).
  * Curve and Hold need `Tp`, `Te` or `Tg` keys of type `flt ` (CPUHeat.swift:214, 222). Those are Apple Silicon only. On an Intel Mac, Curve throws "No CPU temperature sensor" (FanDriver.swift:394) and gives up to Auto after the backoff. Only Max and Auto really work there.
* No TODOs. One `fatalError` after `RunLoop.run()` returns, which is unreachable in practice (FanHelperDaemon.swift:19).
* The legacy SMAppService plist is still copied into the bundle only so `retireLegacyRegistrations` can unregister it (MacPowerToysHelperXPC.swift:14 to 16, FanHelperService.swift:139 to 150). That is correct and harmless.

#### Findings

| Sev | Conf | File:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Medium | CONFIRMED | powertoys/Core/FanControlService.swift:380 to 389 with 635 to 657 | `pauseForSleep` bumps `commandRevision` but never clears `isChanging`. If a `send` is in flight when sleep starts, its completion sees a stale revision and returns early (line 643), so `isChanging` stays true forever. | The preset picker stays disabled (`canSelect` needs `!isChanging`, line 245). `restoreSavedPreset` refuses to run after wake (line 421). `selectFromLink` and `restoreSavedPreset` spin on `while isChanging` (lines 442, 474) forever. Only an app restart fixes it. | In `pauseForSleep` set `isChanging = false` and `hasPendingManualCommand = false`, or route it through `send(.auto)`. |
| Medium | CONFIRMED | powertoys/Core/FanMonitor.swift:23 to 33, powertoys/Core/AppInitializer.swift:110 | `FanMonitor` starts at launch for every Mac with fans and never stops. Each 5 s tick reads about 135 SMC keys. The first tick also lists every SMC key once (CPUHeat.swift:222, `keyNames()` makes one IOKit call per key). There is no tool switch for Fan. | Goes against "no CPU until opened or enabled". The cost is small, but it never ends, even for users who never touch Fan or alerts. | Start the monitor only when the alert, the boost or the menu bar temperature is actually on. |
| Medium | CONFIRMED | powertoys/Views/Main/FanPageView.swift:186 to 191, 270 to 276 | Fan page picks and sliders only write UserDefaults. Nothing calls `service.select(.curve)`. | A user on Auto drags a Fixed slider or picks Cool and nothing happens. The page gives no hint that the mode is set in the menu bar panel. | When a pick is made and the saved mode is Auto, switch to Curve, or show a clear "fans are on Auto" note. |
| Low | CONFIRMED | powertoys/Core/CPUHeat.swift:18 to 20, powertoys/Core/FanCurve.swift:306 to 308 | Die readings of 110 °C or more are dropped as "not live". If every core reads 110 or more, `hottest` is nil and `FanInput.update` returns before it updates `hotFor`, so the 90 °C safety cannot fire. | This is the very case the safety exists for. Whether dies ever report 110 or more is SUSPECTED. | Keep high readings for the safety check. Filter only known dropout values and values under 20. |
| Low | CONFIRMED | powertoys/Core/FanCurve.swift:305, 317 to 318, 329 to 333 | A picked sensor (palm rest, SSD, ambient) fully replaces the CPU and GPU averages in Curve. Only the 90 °C hottest core rule and the 80 °C locked end (checked against the picked sensor) remain. | A cold sensor keeps fans at minimum while the CPU average climbs, until one core sits at 90 °C for 10 s. | Also take max with the CPU curve request, or keep the locked end on the CPU average. |
| Low | CONFIRMED | powertoys/Core/NativeFanReader.swift:166 to 173, 126 to 131 | Lease ownership is cleared only by `Ftst = 0`. On Macs with no `Ftst` key (Intel), `restoreAutomatic` writes only mode keys, so the lease keeps an owner after Auto. | The daemon stays alive (`keepAlive` uses `hasOwner`, FanHelperDaemon.swift:8) and the watchdog writes Auto again after 15 s. Harmless but wasteful. | Clear the owner when every mode key is 0 after a write. |
| Low | CONFIRMED | NetToysHelper/FanHelperDaemon.swift:35 to 44, powertoys/Core/NativeFanReader.swift:186 to 203 | The helper has no thermal guard of its own. It trusts the app for every target in Mn to Mx. `restoreLocked` also holds the lock while it sleeps up to 1 s. | If the app keeps writing a low target due to an app bug, nothing in root code reacts to heat. Only the lease (app stops writing) and macOS throttling protect the chip. | Optional: in the watchdog, read the hottest die and force Auto above a hard limit (for example 100 °C). |
| Low | CONFIRMED | powertoys/Core/smctl-LICENSE.txt:1 to 3 | The vendored smctl MIT license has no copyright line. MIT requires the copyright notice to be kept. | License hygiene for the code adapted at NativeFanReader.swift:216. | Add the original "Copyright (c) ..." line from smctl. |

Short code for the top finding:

```swift
private func pauseForSleep() {
    guard ownsManualControl, !isRestoringOnExit else { return }
    pausedForSleep = true
    ownsManualControl = false
    commandRevision &+= 1          // isChanging is never cleared
    applyPreset(.auto) { message in ...
```

```swift
guard let self, currentCommand == self.commandRevision else { done?.resume(returning: false); return }
```

#### What is good (checked)

* Caller check: `listener.setConnectionCodeSigningRequirement(mainAppRequirement)` (FanHelperDaemon.swift:15). This uses the audit token internally, so any other local process is refused. The client also pins the helper with `setCodeSigningRequirement` (FanControlService.swift:111).
* Input validation: `FanKeyPolicy.refusal` (NativeFanReader.swift:94 to 114) allows only `Ftst` (0 or 1), `F<n>Md` or `F<n>md` (0 or 1), and `F<n>Tg` or `F<n>tg` inside that fan's own `Mn` to `Mx`. `n` is one digit below `FNum` (capped at 8). Values must be finite. `SMCSession.write` also checks the key's data size and type (lines 297 to 300). No raw SMC key or command can be sent.
* `restartAudio` takes no input and runs a fixed `/usr/bin/killall coreaudiod` (FanHelperDaemon.swift:58 to 74).
* Crash or force quit: the lease restores Auto on interruption or invalidation (NativeFanReader.swift:205 to 213), and the 5 s watchdog restores Auto after 15 s of silence (lines 186 to 192). This covers SIGKILL and a hung app.
* `FanHoldGuard` (FanHoldGuard.swift:176 to 194) retries for about 23 ticks with writes in between, longer than the 15 s lease, then gives up to Auto.
* Quit and logout: `restoreAutomaticOnExit` runs first in shutdown with a 20 s cap (AppInitializer.swift:147 to 149). Sleep pauses to Auto and wake reapplies after 3 s (FanControlService.swift:365 to 375).
* Version mismatch: running version lower than bundled shows `.outdated` and reinstalls only on user action (FanHelperService.swift:70 to 78). The helper Info.plist is embedded with `CREATE_INFOPLIST_SECTION_IN_BINARY = YES` (pbxproj:446) so the version reply works.
* launchd plist: on demand Mach service, no `KeepAlive`, `ProcessType Background` (NetToysHelper/launchd.plist). The daemon exits after 30 s idle unless it still owns the fans (FanHelperDaemon.swift:80 to 110).

#### Performance notes

| Item | Interval | When it runs |
|---|---|---|
| `FanMonitor` tick (FanMonitor.swift:11, 26 to 31) | 5 s, about 135 SMC reads | Always, from launch, on Macs with fans |
| `FanControlService` poll (FanControlService.swift:517 to 522) | 5 s, full snapshot plus about 330 temperature keys | While the Fan page or the menu Fan row is visible |
| `FanDriver` hold timer (FanDriver.swift:303 to 309) | 1 s, about 135 SMC reads plus one XPC write per fan, new IOKit connection each tick | Only while Curve or Max is active |
| Helper watchdog (FanHelperDaemon.swift:41 to 43) | 5 s | While the daemon is alive |
| Helper idle exit (FanHelperDaemon.swift:87 to 108) | 30 s after last connection | Always in the daemon |
| SMC key list (CPUHeat.swift:222) | once per process | First temperature read |
| Display coalescing (FanControlService.swift:691 to 732) | at most every 250 ms | While an owner is visible |
| FanControlView pill reset (FanControlView.swift:158 to 163) | 3 s one shot | After a click |

#### Security and permissions notes

* SMPrivilegedExecutables (powertoys/Info.plist:7 to 11) and SMAuthorizedClients (NetToysHelper/Info.plist:15 to 18) match, and a test checks it.
* SMJobBless is deprecated but still works. The install shows the standard admin prompt (FanHelperService.swift:117 to 124).
* `retireLegacyRegistrations` runs off the main actor and only unregisters the old daemon and login item (FanHelperService.swift:139 to 150).
* No usage strings are needed for SMC reads.

#### Test coverage

Good: FanControlTests (32 tests) cover the helper key allowlist and range, lease restore on lost or silent client, curves, Hold PI loop, safety timing, exit restore and polling ownership. PropertyTests cover FanHoldGuard. Not covered: sleep pause with a command in flight, readings at 110 °C, Intel without `Ftst`.

#### Could not verify

* Real SMC behavior on Apple Silicon (key types, `Ftst` unlock timing, whether dies report 110 °C or more).
* Whether `SecCodeCheckValidity` with default flags (FanHelperService.swift:86) is slow on a large bundle.

---

### B) System monitor

#### Purpose

* `SystemMonitorService` (powertoys/Core/SystemMonitorService.swift:654 to 752) samples CPU, memory, GPU, disk, network, battery and thermal state on a utility queue for named owners, at the fastest interval any owner asks.
* Home asks every 1 s while visible. A background owner asks every 5 s whenever the menu bar item exists (MainPanelHome.swift:153 to 162, MainMenuBarController.swift:18).
* Top processes come from `SystemMonitorProcessSampler` (SystemMonitorProcesses.swift:27) using libproc, with a `ps` fallback for protected processes. They refresh every 2 s while Home is visible (MainPanelHome.swift:500 to 527).
* Quit Process sends AppKit terminate or SIGTERM, or SIGKILL when forced, after an NSAlert (MainPanelProcessActions.swift:34 to 82).

#### Status: done

No stubs or TODOs. One "shortcut" comment about Task Manager Pro licensing (MainPanelProcessActions.swift:6). "Open in Task Manager" opens the app only, with no PID (line 16).

#### Findings

| Sev | Conf | File:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Medium | CONFIRMED | powertoys/Views/MenuPanels/MainPanelHome.swift:153 to 162, powertoys/Core/MainMenuBarController.swift:18 | The background owner samples every 5 s for as long as the menu bar icon exists, panel open or closed. Each sample walks all block storage drivers, reads the full AppleSmartBattery property dictionary, per core CPU and getifaddrs. | Sampling never stops when the panel is closed. Small but permanent cost, against the "no CPU until opened" goal. | Start the background owner on first panel open and stop it some minutes after close, or keep history only while open. |
| Medium | CONFIRMED | powertoys/Core/SystemMonitorService.swift:528 to 533 | Network totals use `if_data.ifi_ibytes` and `ifi_obytes`, which are 32 bit counters in Darwin. | Each interface wraps at 4 GiB. Totals shown as "received" and "sent" are wrong after 4 GiB. A wrap on one interface can give a wrong (too low) rate when another interface grew in the same tick. | Read 64 bit counters with `sysctl` `NET_RT_IFLIST2` (`if_data64`). |
| Medium | SUSPECTED | powertoys/Core/SystemMonitorProcesses.swift:44 to 49, 112 to 119, 152 to 160 | `ps -A` is spawned whenever a new protected PID shows up, and at least every 15 s. Processes of root and other users are almost always present and new ones start often. | While Home is visible, `ps` may spawn on most 2 s cycles. Process spawn is the costliest part of the panel. | Refresh `ps` only on the 15 s age rule, and show protected rows without CPU in between. |
| Low | CONFIRMED | powertoys/Views/MenuPanels/MainPanelProcessActions.swift:85 to 86 | `isSameProcess` returns true when `started == 0`, which is every protected row (SystemMonitorProcesses.swift:83). | PID reuse is not checked for protected rows, so Quit could signal a new process with the same PID. Usually it fails with EPERM, so the risk is low. | For protected rows, compare the name from `proc_name` before sending a signal. |
| Low | CONFIRMED | powertoys/Core/SystemMonitorProcesses.swift:128 to 142 | Protected rows show `%cpu` from `ps`, which is a decayed average, mixed with exact libproc deltas for other rows. | Sorting by CPU mixes two different measures. | Label or exclude protected CPU values from the sort. |
| Low | CONFIRMED | powertoys/Core/SystemMonitorService.swift:252 to 254 | GPU usage reads only the first `IOAccelerator` service. | On Macs with two GPUs the number can come from the idle one. | Take the max over all accelerators. |

#### Performance notes

| Item | Interval | When it runs |
|---|---|---|
| Sampler timer (SystemMonitorService.swift:719 to 732) | 1 s with 150 ms leeway | Home visible |
| Background owner (MainPanelHome.swift:154) | 5 s | Always while the menu bar item exists |
| Top processes (MainPanelHome.swift:500 to 513) | 0.5 s then 2 s | Home visible, cancelled on hide |
| `ps` spawn (SystemMonitorProcesses.swift:152) | at most every 15 s, or on a new protected PID | During process refresh |
| Wake observer (SystemMonitorService.swift:675 to 681) | event | Always (resets baselines) |

All sampling is off the main thread. Only the merge of a sample and the history append (120 entries max) run on main (lines 735 to 740).

#### Security and permissions notes

* Kill actions ask first and only signal processes the user may signal (EPERM is reported, line 79). No privilege escalation.
* `ps` output is bounded to 2 MB with a 5 s timeout (SystemMonitorProcesses.swift:153 to 158).

#### Test coverage

Good: SystemMonitorTests (22 tests) cover deltas, counter wraps of CPU ticks, owner lifecycle, process sort and the `ps` fallback parser. Not covered: 32 bit network wrap, background owner cost, Quit Process.

#### Could not verify

* How often new protected PIDs appear on a real Mac, which decides how often `ps` runs.

---

### C) Input Devices (tool id "input-devices")

#### Purpose

* One active CGEventTap at `.cgSessionEventTap`, `.headInsertEventTap`, `.defaultTap`, mask `scrollWheel` only (InputDevicesManager.swift:412 to 419). It changes direction, speed, Shift to horizontal, and smoothing separately for mouse and trackpad profiles.
* The tap runs on a dedicated thread `EventTapThread` (EventTapThread.swift:6 to 26), not on main.
* Smoothing uses per screen `CADisplayLink`s on the tap thread that are paused unless a notch is animating (InputDevicesManager.swift:715 to 775). Frames are posted as tagged synthetic events.
* The device list (IOHIDManager scan) is for display only.

#### Status: done

The tap exists only when the tool is enabled, `scrollControlEnabled` is on (default off) and Accessibility is granted (lines 383 to 400). Teardown is complete: `stopInterception` disables, invalidates and removes the source, drops display links and the screen observer (lines 473 to 489). On quit `disableScrollTap` runs first (AppInitializer.swift:146). On tool disable `stop()` is called (SettingsManager.swift:65 to 66).

#### Findings

| Sev | Conf | File:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Medium | SUSPECTED | powertoys/Core/InputDevicesManager.swift:206 to 207, 190 to 196 | Mouse vs trackpad is decided only from event fields: continuous and phased means trackpad. A Magic Mouse sends continuous phased scrolls, so it gets the trackpad profile. The only override (`eventOverride`) is global and forces both to one profile. | The tool's main promise, separate settings for mouse and trackpad, cannot work for a Magic Mouse plus trackpad user. | Read the sending device from the event (for example `kCGScrollWheelEventSenderID` or IOHID service matching) or allow a per device override. |
| Low | CONFIRMED | powertoys/Core/InputDevicesManager.swift:620 to 623 | Scroll events posted by other processes (source PID not 0 and not this app) pass through untouched. | Scrolls from tools like Logitech Options+ or remote control apps get no reverse or speed change. Done on purpose to avoid stacking, but not explained in the UI. | Mention it in the manual, or make it a setting. |
| Low | CONFIRMED | powertoys/Core/InputDevicesManager.swift:368 to 374 | Every slider change calls `update`, which JSON encodes and writes UserDefaults and re runs `applyInterceptionState` (permission watch, tap enable). | Many writes per second while dragging a speed slider. | Write on drag end, or debounce. |

#### What is good (checked)

* Disabled by timeout or user input: the callback re enables at once when `AXIsProcessTrusted()` is true, otherwise leaves it off and the main actor stops the tap (InputDevicesManager.swift:606 to 614, 491 to 501). No dead tap.
* Accessibility revoked while live: PermissionCenter listens to the `com.apple.accessibility.api` distributed notification (PermissionCenter.swift:52) and posts `permissionsChanged`, which calls `followPermission` and tears the tap down (InputDevicesManager.swift:335 to 346). Because the mask is scroll only, a stuck tap could affect only scrolling, not keys or clicks.
* Callback work per event: a lock copy of settings, a few field reads and writes, and for smoothing one animator step. No allocation of note, no main thread hop except on disable.
* Synthetic events carry a tag and skip the tap (line 615 to 617), so there is no feedback loop.
* Manual claim "never records keys, clicks, or where the pointer goes" (powertoys/Models/Tool.swift:259) matches the scroll only mask. The tap reads the Shift flag and the pointer location only to post the frame, and nothing is stored.

#### Performance notes

| Item | Interval | When it runs |
|---|---|---|
| Event tap callback | per scroll event | Only with scroll control on and Accessibility granted |
| Display link (InputDevicesManager.swift:729 to 761) | screen refresh (60 or 120 Hz) | Only while a smoothed notch is animating, paused otherwise |
| Permission watch (line 395) | 2 s | Only while scroll control is wanted and Accessibility is missing |
| Tap create retry (lines 444 to 456) | 1 s, 30 tries | Only after a failed create |
| Device scan (lines 503 to 551) | on refresh | Window open, panel visible or Refresh |

#### Security and permissions notes

* Needs Accessibility for an active tap, which the app handles with a Fix flow (AttentionBell.swift:23 to 25). No usage string is required for Accessibility.
* Device scan uses IOHIDManager without opening devices, so no Input Monitoring prompt.

#### Test coverage

Good: InputDevicesTests (18 tests) cover profile transform, smoothing math, Shift conversion, speed bounds and permission gating. Not covered: the live tap path, tap disable handling, Magic Mouse classification.

#### Could not verify

* That hardware scroll events always report source PID 0 on macOS 26.
* How a Magic Mouse sets the continuous and phase fields on macOS 26.

---

### D) Mac Tweaks (tool id "mac-tweaks")

#### Purpose

* Hidden settings with undo: `TweakPreferenceStore` writes with `CFPreferencesSetValue` and `CFPreferencesSynchronize` (TweakPreferences.swift:387 to 401), no `defaults` command. The original value is saved as a property list blob, with `nil` meaning "key absent" (lines 183 to 197, 304).
* Restart Dock or Finder uses `NSRunningApplication.terminate()` then `NSWorkspace.openApplication` (MacTweaksWindowView.swift:759 to 789). No `killall`.
* Mic Lock: CoreAudio listeners on the device list and the default input. It writes the default input back to the saved microphone (MicLockService.swift:64 to 83, 205 to 233).
* Mic level meter: AVAudioEngine input tap (MicInputLevelMonitor.swift).
* Revive Audio: helper `restartAudio` when the helper is ready, else `osascript` with `do shell script "/usr/bin/killall coreaudiod" with administrator privileges` (AudioReviveService.swift:164 to 176).

#### Status: partial

* The catalog lists 130 items (TweakCatalog.swift rows). 78 are setting kinds (P, V, C, A) but only 25 have fields. 53 setting items have no backing code, for example `dock.spacers`, `finder.restrict-eject`, `security.sudo-touchid`, `launchpad.grid`, `power.schedule` (TweakPreferences.swift:82 to 130 has no case for them). All 20 "H" helper items have no code except `helper.keep-awake`, which maps to Awake. These rows are hidden by `shouldShow` (MacTweaksWindowView.swift:637 to 642), so they are dead catalog data, not broken UI.
* Version gating: writes are allowed only on macOS 15, 26 and 27 (TweakPreferences.swift:73 to 80). With a 26.2 deployment target, the macOS 15 only items `finder.column-sizing` and `apps.automatic-termination` (lines 76 to 78) can never be written. Dead code. Every tweak disappears on macOS 28 by design.

#### Findings

| Sev | Conf | File:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Medium | SUSPECTED | powertoys/Views/MacTweaks/MacTweaksWindowView.swift:135 to 141, 677 to 683 with powertoys/MacTweaks/TweakPreferences.swift:419 to 450 | Every reload builds a second `TweakPreferenceStore()` on a background thread. Its `reconcilePendingWrite` can `persist` its own copy of the backup dictionary while `TweakPreferenceStore.shared` keeps a different in memory copy. The class has no lock. | Two copies write the same backup key. A reload that overlaps an apply, or a later `shared.persist` with a stale copy, can drop or resurrect an undo record. Losing the "original" record means Reset can no longer restore the real old value. | Use one store behind an actor or lock. Make the background read path read only (no persist). |
| Low | SUSPECTED | powertoys/MacTweaks/TweakPreferences.swift:287, 362 | Managed check uses `defaults.objectIsForced(forKey:inDomain:)` with the literal domain ".GlobalPreferences". UserDefaults names the global domain `NSGlobalDomain`. | A profile managed global key may not be detected, so a write would silently not stick (then `synchronizeAndCheck` reports a generic failure). | Map ".GlobalPreferences" to `UserDefaults.globalDomain`, or use `CFPreferencesAppValueIsForced` with `kCFPreferencesAnyApplication`. |
| Low | SUSPECTED | powertoys/MacTweaks/MicInputLevelMonitor.swift:22 to 40 | The meter's AVAudioEngine follows the default input. When Mic Lock or the user changes the default input, the engine stops on a configuration change and nothing restarts it. | The meter freezes at the last level until the user leaves and re enters the Input page. | Observe `AVAudioEngineConfigurationChange` and restart. |
| Low | CONFIRMED | powertoys/Views/MacTweaks/MacTweaksWindowView.swift:221 to 229, 925 to 928 | The meter starts on its own whenever the Input page is visible and permission is granted. | Opening a Bluetooth headset microphone switches it to the low quality call profile while the page is open. | Start the meter only on the Test button. |
| Low | CONFIRMED | powertoys/MacTweaks/MicInputLevelMonitor.swift:58 to 67 | The realtime audio tap creates a `Task` 10 times a second. | Allocation and scheduling on the audio realtime thread. Small risk of glitches. | Publish through a lock or atomic value read by a main thread timer. |

#### What is good (checked)

* Undo restores "key absent": `record.original` is `nil` when the key was missing, and restore writes `nil`, which removes the key with CFPreferences (TweakPreferences.swift:301, 369, 387 to 389). A test covers it (MacTweaksCatalogTests `testExactPreferenceUndoRestoresAbsentAndExistingValues`).
* Changes made outside the app are detected before a write or a reset (lines 298 to 300, 365 to 367). Failed writes roll back (lines 329 to 338).
* Mic Lock listeners are added once and removed with the same block object (MicLockService.swift:67 to 75, 102 to 108). A fight with another app is bounded: after Mic Lock writes, it will not write the same target again within 2 s (lines 216 to 217, 236 to 239) and it shows "Another app keeps changing the microphone." So there is no tight loop.
* Mic level meter opens the mic only while the window is open, the Input page is selected and visible (MacTweaksWindowView.swift:221 to 229, 925 to 928) and it stops on disappear (line 213). This matches the Info.plist text (powertoys/Info.plist:16 to 17).
* Revive Audio: the command is a constant string, no user input is mixed in, so there is no injection. It runs with a 60 s deadline and can be cancelled (AudioReviveService.swift:205 to 207). With the helper ready it needs no password.

#### Performance notes

| Item | Interval | When it runs |
|---|---|---|
| Mic Lock CoreAudio listeners (MicLockService.swift:72 to 75) | event, refresh debounced 200 ms | While Mic Lock is on, or the window is open, and the tool is enabled |
| Mic Lock wake observer (line 76) | event | Same as above |
| Volume and mute poll (MacTweaksWindowView.swift:224 to 228) | 500 ms | Input page visible |
| Level meter tap (MicInputLevelMonitor.swift:31, 43) | about 47 buffers a second, published at 10 Hz | Input page visible and mic authorized |
| Preference reload (MacTweaksWindowView.swift:127 to 129, 216 to 219) | on app activation and after each change | Window open |
| Audio revive deadline (AudioReviveService.swift:205) | 60 s one shot | During a restart |

#### Security and permissions notes

* Microphone: `NSMicrophoneUsageDescription` present and the `com.apple.security.device.audio-input` entitlement is set (powertoys/powertoys.entitlements). OK for hardened runtime.
* `osascript` "with administrator privileges" runs the shell inside osascript itself, so no Apple Events usage string is needed. The command string is fixed.
* The helper's `restartAudio` lets the signed app restart coreaudiod as root without a password at any time. Acceptable because only the team signed app can call it.
* Privacy prompt domains (Music, Safari and others) are read only after the user changes that tweak (TweakPreferences.swift:35 to 42, 231).

#### Test coverage

Fair: MacTweaksCatalogTests (7 tests) cover catalog, defaults, undo of absent and existing values, managed and external change checks and an unreadable backup. MicLockResolverTests (2) cover the resolver and the 2 s guard. AudioReviveServiceTests (1) covers only the stderr cap. Not covered: two store instances, Mic Lock listeners, the meter, Restart Dock or Finder.

#### Could not verify

* Whether `objectIsForced(forKey:inDomain:)` accepts ".GlobalPreferences".
* Whether the sandboxed Apple apps in the list (for example Music) read the plain `~/Library/Preferences` domain that CFPreferences writes from outside.
* Whether `NSRunningApplication.terminate()` on Dock and Finder ever asks for Automation consent on macOS 26.

---

# Appendix F: App shell and Stage Manager

## MacPowerToys audit: app shell and Stage Manager

Read only audit of the checkout (HEAD 088c842). Nothing was built or run. Every line number below is from the current files. CONFIRMED means I followed the code path end to end. SUSPECTED means it depends on code or OS behavior I could not see.

## App shell

### Architecture map

**Start order**

1. `MacPowerToysApp.init` (powertoys/powertoysApp.swift:18-34). Runs `SystemLogReader.runChildReadIfRequested`, creates `AppInstanceCoordinator.shared` (AppDelegate.swift:642-672: compares launch dates of running copies of both bundle IDs, then takes a `lockf` lock in the temp folder). A second copy returns early. The first copy runs `AppIdentity.migrateLegacyPreferences` (sync, with an NSLog) and `PortmanShortcuts.updateAppShortcutParameters`.
2. First `Scene.body` evaluation calls `configureApplication()` through `let _ =` (powertoysApp.swift:165). It creates the main status item (`MainMenuBarController.configure`, MainMenuBarController.swift:16-39) before `applicationDidFinishLaunching`, applies `AppAppearance`, and hands a startup closure to `AppDelegate.configureApplication` (AppDelegate.swift:53-63).
3. `applicationWillFinishLaunching` (AppDelegate.swift:133-142) swizzles `terminate:` (QuitWithSheets.swift:15-28) and reads `ownsInstance`.
4. `applicationDidFinishLaunching` (AppDelegate.swift:144-192). A non owner calls `NSApp.terminate`. Otherwise: quit Apple Event handler, FreeRuler routing, `ActivationDiagnostics.install`, `DailyCounts`, `HostUpdateChecker.startAutomaticChecks`, appearance KVO, a global `didBecomeKey` observer, `SamFocusPolicy.install`, a local mouse down monitor, then `startApplicationIfReady` starts a Task that runs `AppInitializer.initialize`, and `beginLaunchMainWindow` opens Main after a 400 ms link grace if macOS activated the launch.
5. `AppInitializer.initialize` (Core/AppInitializer.swift:47-99) touches services (list below), marks `.ready`, calls `routesReady` (gives `openWindow` to DeepLinkHandler which configures ToolActionRouter), starts `restoreServices` as a Task, then opens SwiftData (`openStorage`, 124-133) which also loads and prunes persisted logs.
6. `restoreServices` (101-122): marketplace restore, iCloud settings sync, login item status, fan helper cleanup, fan preset restore, `FanMonitor.start`, local change history, optional RSync engine.

**Applet registry and lifecycle**

* Registry: `ToolRegistry.builtInTools` (Models/Tool.swift:384-395) is 10 built in tools plus `ProPackage.tools`. `allTools` adds marketplace tools. Fan and "Apps by Sam" are not tools. They are hard coded main window pages.
* Enabled state: `SettingsManager.disabledToolIDs` (Core/SettingsManager.swift:20-29). Everything is enabled by default. `setToolEnabled` posts `.toolEnablementChanged` and runs a per tool `switch` in `applyLifecycle` (61-89). Unknown ids go to `ProPackage.setEnabled`.
* Opening: `ToolActionRouter.open(toolID:)` resolves an `OpenTarget` (ToolActionRouter.swift:76-90): ruler goes to a FreeRuler action, awake and stage-manager go to a page in Main, Pro tools go to Pro window or Main page, portman shows its status item panel, ids in `windowIDs` (73-74) open a SwiftUI `Window` scene through `openWindow`, anything else is treated as a marketplace tool. If the app is not active, `presentSingleWindow` builds a `BackgroundToolWindow` through `MacPowerToysApp.makeBackgroundWindow` (powertoysApp.swift:75-93) that hosts the same `windowContent(id:)` view. These background windows are kept in `backgroundWindows` (ToolActionRouter.swift:27) for the app's life, but their SwiftUI content is freed on close (powertoysApp.swift:279-297).
* Pages: `ToolPageRouter` stores one pending page per tool and posts `.openToolPage` (ToolPageRouter.swift:21-43). Views pick it up with `.onOpenToolPage`.
* Actions: `ToolActionRouter.execute` (180-248) handles Portman and Stage Manager inline and posts `.toolActionRequested` for the rest. Each service (AwakeService, ColorPickerService, FreeRuler) listens for that notification.

**Menu bar items**

* One main item owned by `MainMenuBarController` (native NSStatusItem, keeps a ~3 MB hosting controller alive while the item exists, MainMenuBarController.swift:11-13).
* Per tool items from `IndividualMenuBarController` for 6 tools (`IndividualMenuBarTool`, IndividualMenuBarController.swift:35-42), shown when the tool's mode is `.separate`.
* Portman has its own controller and item (Views/Portman/PortmanPanelView.swift:1716 onward). FanMonitor adds an optional temperature item (Core/FanMonitor.swift:103-120).

**Quit flow**

`Cmd Q` goes through `AppCommands` to `AppDelegate.handleQuitCommand` (AppDelegate.swift:325-346): closes the front tool's windows, or needs a second press within 2 s on Main. `terminate:` is swizzled to end sheets first (QuitWithSheets.swift:37-60). `applicationShouldTerminate` (AppDelegate.swift:527-562) returns `.terminateLater` and runs a Task: wait up to 2 s for web link handoffs, then `AppInitializer.shutdown` (AppInitializer.swift:135-180) runs four stages with timeouts: fan 20 s, Color Picker 10 s, RSync 30 s, logs 10 s. `QuitDecision.after` (QuitDecision.swift:17-21) refuses the quit only for Color Picker and RSync failures, and never on logout or shutdown. On success it stops the menu bar controllers, MicLock, Stage Manager (restores parked windows) and FanMonitor, then AppDelegate shuts down Ruler, Awake and shortcuts, saves window frames and replies true.

### Findings

| # | Severity | Status | file:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|---|
| 1 | High | CONFIRMED | Core/IndividualMenuBarController.swift:168-175, 225-245 | Started at every launch (AppInitializer.swift:78). It observes `UserDefaults.didChangeNotification` for the whole process and runs `refresh()` on every write to any key. `refresh` rebuilds the item plan and calls `updateAwakeIcon` and `updateCloudIcon`, which invalidate and recreate timers and touch `AwakeService.shared` and `RcloneJobManager.shared` (248, 364, 385). | Every `@AppStorage` write, window move save (WindowStateManager.swift:177), tray tab change etc. costs main thread work. It also instantiates Awake and RSync services at launch even when those tools are off, against the "no cost until opened" promise. The same process wide observer exists in SettingsSyncManager.swift:168-174, MainPanelShell.swift:108-110 (kept alive by the cached hosting controller even while the panel is closed) and ToolSettingsContent.swift:73. | Observe only the keys you need (KVO on `UserDefaults` key paths or `@AppStorage` in a model), and skip Awake or RSync work when those tools are disabled. |
| 2 | High | CONFIRMED | Core/AppInitializer.swift:72-89, 110, 129-132 | Launch touches services for every user: `ColorPickerService.shared` (decodes history JSON), `TextExtractorService.shared`, `PermissionCenter.shared` (AX, screen capture, mic reads, 2 global observers, fan helper refresh), `GlobalShortcutManager.shared`, `PortmanMenuController.start` (status item, `lsof` every 30 s, PortmanService.swift:793-801, plus server monitor), `StageManagerService.shared` (display scan, journal read), `FanMonitor.start` (SMC read of about 135 keys every 5 s, FanMonitor.swift:26-31), SwiftData container plus full log load. | Tools are enabled by default, so in practice every tool and the Fan monitor run from launch for every user. Fan cannot be turned off at all because it is not a tool. | Start a tool's background work only when it has a visible surface (menu item, window, active feature). Make Fan a real tool with an enabled flag. Open SwiftData lazily when Event Viewer or RSync opens. |
| 3 | Medium | CONFIRMED | Services/AwakeService.swift:39 with Core/ToolActionRouter.swift:228-229 | The router adds `"activateApp": Bool` to the notification `userInfo`, then Awake casts `note.userInfo as? [String: String]`. The cast fails because one value is a Bool, so parameters are always empty. | `macpowertoys://run/awake.timed?seconds=600` always runs 30 min (AwakeService.swift:242), and `awake.until?date=` always ignores the date. The unit test only checks parsing (ToolActionRouterTests.swift:150-155), not delivery. | Read `note.userInfo?["seconds"] as? String` per key, or pass `ToolActionRequest` itself as the notification object. |
| 4 | Medium | CONFIRMED | Makefile:25-28 with Core/SettingsSyncManager.swift:28-33, Views/Main/MainSettingsView.swift:112-114 | Every Makefile build (including the release DMG path) signs with `Local.entitlements`, which has no `ubiquity-kvstore-identifier`. `platformStore` then returns an in memory `LocalOnlyCloudStore`. The Settings toggle still shows and `enable()` reports success. | iCloud settings sync silently does nothing in shipped builds. Nothing is saved and no conflict is ever found. | Hide or disable the toggle when `platformStore` is local, or sign release builds with the iCloud entitlement plus a Developer ID provisioning profile. |
| 5 | Medium | CONFIRMED | Core/AppInitializer.swift:202-213, Core/SettingsSyncManager.swift:53, Core/AppAppearance.swift:6 | Two appearance systems. `applyStoredTheme` reads legacy key `appTheme` (default Automatic) and sets `NSApp.appearance`, while the real setting is `app.appearance` (default dark). At launch the order is apply dark, then Automatic, then dark again (powertoysApp.swift:53, AppInitializer.swift:91, powertoysApp.swift:67). Settings sync syncs the dead `appTheme` key, not `app.appearance`. | Possible appearance flash at launch and theme never syncs. | Delete `applyStoredTheme` and sync `app.appearance`. |
| 6 | Medium | CONFIRMED | Core/AppInitializer.swift:147-149, 161-172, 102 | If a later quit stage fails and quit is refused, the fan stage has already put fans on Auto (`restoreAutomaticOnExit` sets `selectedPreset = .auto`, FanControlService.swift:661-683). The recovery Task calls `restoreServices`, which returns at once when `restorationFinished` is true, so the saved fan preset is never put back. | User keeps the app running with fans silently on Auto. | In the catch path call `FanControlService.shared.restoreSavedPreset()` directly. |
| 7 | Medium | CONFIRMED | Core/GlobalShortcutManager.swift:127-132, 440-459 | The default Color Picker shortcut is `Shift Cmd 3`, which replaces the system screenshot shortcut. That needs an active `CGEventTap` on every key down in the session (with Accessibility). | The app swallows a system shortcut by default and installs a system wide keyboard filter for everyone who has granted Accessibility (for any tool). The per key cost is small (lock plus scan of at most 9 entries on its own thread, EventTapThread.swift:14-23), but it is a privacy and trust cost. | Default to a Carbon hotkey chord that does not clash, and only use the tap when the user picks a reserved chord. |
| 8 | Medium | CONFIRMED | Core/ActivationDiagnostics.swift:24-49, 80-101, 141-151 | Debug instrumentation runs in release: observes every app activation system wide, and on each activation of this app symbolicates a stack and rewrites a log file of up to 256 KB (read whole file, rewrite atomically). | Disk and CPU per activation, records other apps' bundle IDs on disk. | Gate behind `#if DEBUG` or a hidden default. |
| 9 | Medium | SUSPECTED | Core/AppInitializer.swift:147-160, AppDelegate.swift:531-543 | On logout or shutdown the stages can take up to 70 s in total before `reply(toApplicationShouldTerminate:)`. | macOS may report that MacPowerToys stopped logout. Depends on loginwindow timeout behavior I cannot check here. | Use much shorter timeouts when `systemQuit` is true. |
| 10 | Low | CONFIRMED | powertoysApp.swift:165 | `configureApplication()` runs inside `Scene.body`, so it reruns every time `showTray` or `appearance` changes. Side effects are guarded, but status item creation depends on body re-evaluation. | Fragile ordering and hidden coupling. | Move to `AppDelegate` and observe the two defaults explicitly. |
| 11 | Low | CONFIRMED | Core/AppInitializer.swift:56-58, 165-166 | `initializationWaiter` is only resumed on a failed shutdown. If shutdown succeeds while `initialize` waits, the continuation leaks (runtime warning). Practically unreachable because initialize runs once at launch. No double resume path exists. `AppShutdownStage` (216-257) is safe: `finish` clears `waiter` before resuming, all on MainActor, so the deadline and the operation cannot both resume it. | Low. | Resume the waiter at the end of a successful shutdown too, or drop the wait. |
| 12 | Low | CONFIRMED | AppDelegate.swift:467-488 | `application(_:open:)` is not gated on `ownsInstance`. A second copy launched with a URL (`open -n`, legacy bundle) handles the link and then quits. The link is never forwarded to the first copy. | Lost link. | Forward to the running instance (distributed notification) or ignore when not owner. |
| 13 | Low | SUSPECTED | Services/TextExtractorService.swift:422-424 | Observer with `queue: nil` then `MainActor.assumeIsolated`. Safe only because AppKit posts these two notifications on main. | Would crash if posted off main. | Use `queue: .main`. |
| 14 | Low | CONFIRMED | Core/WindowStateManager.swift:29-33 | `deinit` uses `MainActor.assumeIsolated`. Singleton, so it never runs, but it would trap if it ran off main. | None today. | Remove the deinit. |

Snippet for #3:

```swift
// ToolActionRouter.swift:228-229
var userInfo: [String: Any] = request.parameters
userInfo["activateApp"] = request.activateApp
// AwakeService.swift:39
let parameters = note.userInfo as? [String: String] ?? [:]
```

Snippet for #1:

```swift
// IndividualMenuBarController.swift:169-175
center.addObserver(
    forName: UserDefaults.didChangeNotification,
    object: defaults, queue: .main
) { [weak self] _ in
    MainActor.assumeIsolated { self?.refresh() }
},
```

Snippet for #6:

```swift
// AppInitializer.swift:167-171 (catch path after a refused quit)
restorationTask = Task {
    await restoration?.value
    guard state == .ready, !isShuttingDown else { return }
    await openStorage()
    await restoreServices()   // returns at once if restorationFinished
}
```

Snippet for #4:

```swift
// SettingsSyncManager.swift:28-33
static var platformStore: KeyValueCloudStore {
    guard let task = SecTaskCreateFromSelf(nil),
          SecTaskCopyValueForEntitlement(task, "com.apple.developer.ubiquity-kvstore-identifier" as CFString, nil) != nil
    else { return LocalOnlyCloudStore() }
    return NSUbiquitousKeyValueStore.default
}
```

**Tool ids missing from `windowContent`** (powertoysApp.swift:96-161 has main, rclone, logs, color-picker, text-extractor, input-devices, mac-tweaks only). This is by design and opening works:

* stage-manager and awake: `openTarget` maps them to `.mainPage("tool/<id>")` (ToolActionRouter.swift:83-84), which opens Main and posts a page request. UI lives in Main via `ToolAboutView` and `ToolSettingsContent` (ToolSettingsContent.swift:13, 20) plus tray tabs (MainPanelShell.swift:122-123). The launch tile calls the service directly (MainToolControls.swift:86-87).
* portman: `.portmanPanel` shows the status item panel (ToolActionRouter.swift:86, 128-130). Its settings page is in Main.
* ruler: `.ruler` executes `.rulerOpen`, handled by FreeRuler code in AppDelegate (ToolActionRouter.swift:82, 119-120).
* fan: not in ToolRegistry. Hard coded in ToolSidebarView.swift:23-28, HomeView.swift:100-101, MainCatalog.swift:27 and ToolActionRouter.swift:78. The README lists it as a tool, but it has no enabled flag, no `ToolSettingsContent` entry and its monitor always runs (finding #2).
* Drift risk: `open-with` is in `AppDelegate.nativeSceneToolIDs` (AppDelegate.swift:47-50), `dockIconAssets` and `WindowStateManager.knownWindowIdentifiers` (WindowStateManager.swift:136-146), but not in `ToolActionRouter.windowIDs`. It works only because Pro intercepts via `ProPackage.openWindow`.

### Adding a new applet: places to edit

At least 14 places for a windowed tool, up to 19 with a menu bar item and shortcut:

1. Models/Tool.swift: new struct and the `builtInTools` array (384-395).
2. Models/ToolGlyph.swift enum case.
3. Models/SidebarGlyph.swift switch.
4. powertoysApp.swift: `windowContent` switch (96-161) and a `Window` scene in `body` (167-240).
5. Core/ToolActionRouter.swift: `windowIDs` (73-74), and `openTarget` (76-90) or the special case at 50 and `mainPageSettingsToolIDs` (59) for windowless tools.
6. AppDelegate.swift: `nativeSceneToolIDs` (47-50) and `dockIconAssets` (117-131).
7. Core/WindowStateManager.swift: `knownWindowIdentifiers` (136-146).
8. Core/ToolWindowCanvas.swift: `appTool` (46-54), plus a SamUI canvas.
9. Core/SettingsManager.swift: `applyLifecycle` switch (61-89).
10. Core/AppInitializer.swift: start in `initialize` (72-89) and stop in `shutdown` (175-179).
11. Views/Components/ToolSettingsContent.swift switch (10-24).
12. Views/Main/MainToolControls.swift: `MainLaunchTile.action` (59-67) and special cases (78-88).
13. Core/IndividualMenuBarController.swift: `IndividualMenuBarTool` and its 5 switches (35-118), if it has a menu bar item.
14. Views/MenuPanels/MainPanelShell.swift: `TrayTab` (4-39) and `tabContent` (114-127), plus TrayPopoverLayout.swift `homeToolIDs` or `defaultComplexTabs` (13-16).
15. Core/GlobalShortcutManager.swift: `GlobalShortcutAction` and its 4 switches (86-162), if it has a shortcut.
16. Core/DeepLinkRoutes.swift: `ToolActionID` cases and `windowAliases`.
17. Core/AppCommands.swift: Utilities menu (346-366), if it has a command.
18. Demo/DemoDirector.swift scene map.

Seven of these are string sets or switches on the same id (items 4 to 9 and 11) with no compile time link between them.

### Launch work list (main thread unless noted)

* App.init: lock file, running app scan, preference migration, App Shortcuts update.
* Status item creation, appearance apply (twice more later, finding #5).
* didFinishLaunching: Apple Event handler, FreeRuler routing, ActivationDiagnostics observers, DailyCounts, update checker, KVO, observers, mouse monitor.
* initialize: SettingsManager, AwakeService (if enabled), ColorPickerService (JSON decode), TextExtractorService plus prewarm, PermissionCenter (AX, screen capture, mic, notification settings async, fan helper status), GlobalShortcutManager (Carbon registration, maybe CGEventTap), IndividualMenuBarController.start, PortmanMenuController.start (status item, starts lsof loop off main), InputDevicesManager.refresh (device scan off main), MicLockService.startIfNeeded, StageManagerService.startIfNeeded (display enumeration, journal read), ProPackage.start.
* openStorage: SwiftData container created off main (`Task.detached`, AppInitializer.swift:280), then log load and prune.
* restoreServices: marketplace restore, settings sync start, login item status (off main, LoginItemStatus.swift:13), fan helper cleanup, fan preset restore, FanMonitor.start, change history restore, rclone checks.

### Timers and polling

| Where | Interval | When it runs |
|---|---|---|
| FanMonitor.swift:26-31 | 5 s, SMC read off main | Always from launch on Macs with fans |
| FanControlService.swift:514-522 | 5 s | While a Fan view owner is registered |
| PortmanService.swift:793-801 | max(scanInterval, 30) s, spawns /usr/sbin/lsof | Always while Portman is enabled (default), 2 s while its panel is open |
| PortmanServerMonitor.swift:361-379 | per host cadence | While any SSH host has monitoring on |
| PermissionCenter.swift:146-161 | 2 s | Only while a visible row shows a missing permission |
| PermissionCenter.swift:47-58 | on app activation and AX list change | Always |
| WindowStateManager.swift:50-61 | 0.5 s debounce | After window move or resize |
| IndividualMenuBarController.swift:282, 288, 397 | one shot, end of attention window | While an icon animates |
| MenuPanelRelease.swift:16-24 | 60 s one shot | After a menu panel closes |
| AppDelegate.swift:566-573 | 50 ms loop, max 2 s | During quit with pending web links |
| QuitWithSheets.swift:52-60 | 0.1 s, max 20 tries | During quit with open sheets |
| LogManager.swift:109-112 | 2 s one shot flush | After a log entry |
| StageManagerService.swift:335-356 | 3 s ScreenCaptureKit capture | While Stage Manager runs with live thumbnails |

Status item redraw: Awake and RSync icons redraw on every UserDefaults write (finding #1) plus their own state changes. Animations are Core Animation layers bounded by `MenuBarAttentionBudget`. The FanMonitor item redraws at most every 5 s and only when the text changes (FanMonitor.swift:88).

Global shortcuts: Carbon `RegisterEventHotKey` for normal chords (GlobalShortcutManager.swift:376-389). The handler (529-546) only hops to MainActor, cost per press is trivial. Reserved screenshot chords use a `CGEventTap` on a dedicated thread (440-459, 548-585).

### Unsafe concurrency list (whole powertoys folder, 45 uses)

| Location | Kind | Risk |
|---|---|---|
| MacTweaks/TweakPreferences.swift:4, 9 | @unchecked Sendable structs | Low if fields are immutable |
| MacTweaks/TweakPreferences.swift:456 | nonisolated(unsafe) static var demoSelections | Demo only, unguarded mutable static |
| MacTweaks/AudioReviveService.swift:46 | @unchecked class | Depends on internal lock, not reviewed |
| Portman/PortmanServerMonitor.swift:404 | nonisolated(unsafe) ByteCountFormatter | Formatter used from many threads is not thread safe |
| Portman/PortmanService.swift:211 | @unchecked error buffer | Needs its own lock, not reviewed |
| Demo/DemoSafety.swift:23, DemoMenuPanel.swift:14, DemoFan.swift:16-17 | nonisolated(unsafe) statics | Demo build only |
| Services/DevSync/DevSyncRsync.swift:737, 993, 1107 | @unchecked classes | Process capture objects, check locks |
| Services/DevSync/DevSyncService.swift:4 | @unchecked engine | Whole service unchecked, highest risk in this list |
| Services/DevSync/DevSyncStateStore.swift:11 | @unchecked formatter wrapper | Formatter thread safety |
| Services/DevSync/DevSyncEvents.swift:58, DevSyncGit.swift:9, DevSyncEngine.swift:272 | @unchecked | Not reviewed |
| Views/Portman/PortmanOverviewParts.swift:245 | nonisolated(unsafe) static NSImage | NSImage shared across threads, low |
| Core/SystemMonitorService.swift:247, 270 | @unchecked readers | Not reviewed |
| Core/MarketplaceInstaller.swift:74 | @unchecked process state | Not reviewed |
| Core/FanSensorCatalog.swift:134 | @unchecked key set | Not reviewed |
| Core/FanControlService.swift:8 | @unchecked HelperReply | Not reviewed |
| Core/NativeFanReader.swift:137 | @unchecked FanManualLease | Not reviewed |
| Core/CPUHeat.swift:216 | nonisolated(unsafe) static var keys | Unguarded cache, race if read from two queues |
| Core/FanDriver.swift:29-39 | 11 nonisolated(unsafe) statics | Safe only if every access stays on `FanCommand.controlQueue` as the doc comment says (FanDriver.swift:4). `onManualLost` is set from the MainActor side (FanControlService.swift:362) |
| Core/FanDriver.swift:281 | @unchecked HelperFanKeys | Same queue rule |
| Core/FileWatcher.swift:47 | @unchecked | Not reviewed |
| Core/SSHProcessRunner.swift:145, 154, 182 | @unchecked | Not reviewed |
| Core/EventTapThread.swift:6 | @unchecked | Fine, immutable run loop ref |
| Core/InputDevicesManager.swift:579 | @unchecked ScrollEventTap | Tap thread object, not reviewed |
| Core/InputDevicesManager.swift:765 | nonisolated(unsafe) let | Local capture, low |

`MainActor.assumeIsolated` in shell files is always inside `queue: .main` observers or main run loop timers, so it is safe (IndividualMenuBarController.swift:174-199, SettingsSyncManager.swift:164-189, WindowStateManager.swift:84-120, AppInitializer.swift:39). Observers on singletons are never removed except in IndividualMenuBarController.stop and SettingsSyncManager.disable. This is acceptable for app lifetime singletons.

### Permissions and entitlements

| Permission | How it is read | Info.plist string | Entitlement | Notes |
|---|---|---|---|---|
| Accessibility | `AXIsProcessTrusted` (PermissionCenter.swift:177), refresh on activation and `com.apple.accessibility.api` notification, 2 s poll only while a row watches | Not needed | Not needed (not sandboxed) | Used by shortcuts tap, Input Devices, Stage Manager |
| Screen Recording | `CGPreflightScreenCaptureAccess` (181) | NSScreenCaptureUsageDescription present | Not needed | The string mentions only Text Extractor, but Stage Manager also captures window thumbnails |
| Microphone | `AVCaptureDevice.authorizationStatus` (129, 182) | NSMicrophoneUsageDescription present | `device.audio-input` in both entitlement files | OK under hardened runtime |
| Notifications | `UNUserNotificationCenter` (164-173, 186-190) | Not needed | Not needed | Asked on first notification |
| Local network | system prompt | NSLocalNetworkUsageDescription present | Not needed | Portman SSH |
| iCloud KVS | `SecTaskCopyValueForEntitlement` (SettingsSyncManager.swift:28-33) | n/a | Only in powertoys.entitlements | Makefile signs with Local.entitlements (Makefile:12, 25-28), so sync cannot work in Makefile builds (finding #4). The Xcode app target uses powertoys.entitlements (project.pbxproj:617, 655), the helper target uses Local.entitlements (439, 467), which oddly grants the helper audio input |

### Stubs, dead code, debug leftovers

* ProPackage stub (Core/ProPackage.swift:4-38) is complete for the free build. `allows` returns true for everything.
* Dead legacy theme path `applyStoredTheme` and the synced `appTheme` key (finding #5).
* `#if MPT_DEMO return #endif` before reachable code in `shutdown` (AppInitializer.swift:142-144) gives an unreachable code warning in demo builds.
* NSLog in release paths: powertoysApp.swift:31, AppInitializer.swift:295 and 306 (startup timing logs every launch), ActivationDiagnostics.swift:149. `print` in LogManager.swift:105 is inside `#if DEBUG`, fine.
* A "ponytail" note marks a known size workaround (ToolWindowCanvas.swift:5).
* ActivationDiagnostics runs in release (finding #8).
* No TODO or FIXME markers in scope files.

### Could not verify

* SamUI behavior (SamMenuPresenter, SamPanelTimings, SamFocusPolicy, `samLiveUpdates`, SamPermissions) since its source is not here.
* Whether SwiftUI delivers `onReceive` to a cached but off screen hosting controller (MainPanelShell.swift:108).
* loginwindow timeout for `.terminateLater` during logout (finding #9).
* Pro package behavior under `MPT_PRO`, including whether Pro's `ProPackage.gate` or `allows` handles `stage-manager`.
* Whether `Local.entitlements` is what release DMGs actually ship with (Makefile strongly suggests yes, Makefile:155-166).

## Stage Manager (brief)

**What it does.** A per monitor replacement for macOS Stage Manager. It groups windows into sets per display, parks inactive sets (hides the app, tucks windows into a corner, or minimizes them) and shows a floating strip of ScreenCaptureKit thumbnails on a chosen screen edge. It uses AXObservers per app, NSWorkspace notifications and a global mouse monitor.

**Status: partial, works but rough.** The engine, rules, strip, persistence and crash journal exist and are wired to tray, settings and shortcuts. Risky spots below.

**Registration and Pro gating.** Registered as a free built in tool: `StageManagerTool` (Models/Tool.swift:333) in `ToolRegistry.builtInTools` (Tool.swift:394). No `ProPackage.gate` or `ProPackage.allows` call covers it anywhere (the only calls are for rclone and portman). It is started for everyone in AppInitializer.swift:86-88, toggled in SettingsManager.swift:69-70 without `ProPackage.setEnabled`, executed in ToolActionRouter.swift:201-212 and through shortcuts (GlobalShortcutManager.swift:95-96), and its tray tab and settings are ungated (MainPanelShell.swift:122-123, ToolSettingsContent.swift:20). It is not Pro gated today.

**Top risks**

1. High, CONFIRMED. Quit restore moves or unminimizes every window of an app, not just the parked one. `restoreAllSynchronouslyForTermination` loops all `kAXWindowsAttribute` windows and sets each to one record's origin (StageParkingEngine.swift:159-183). All windows of that app stack on one point and windows the user minimized come back. It also runs sync AX calls on main with 0.15 s timeouts per window, so a hung app can stall quit for seconds.
2. Medium, CONFIRMED. Crash recovery only runs from `startIfNeeded` (StageManagerService.swift:75), which AppInitializer calls only when the tool is enabled. If the user disables Stage Manager after a crash, hidden or tucked windows from the journal are never restored. Recovery also runs in parallel with the first reconcile (80 ms later, line 267), so a recovered window can be parked again.
3. Medium, CONFIRMED. Observation load. Every app's AXObserver sends moved, resized, title changed events. Each hops to MainActor and reschedules a full AX snapshot of all windows of all apps (StageManagerService.swift:359-370, 537-556). An app that changes its title every 300 ms keeps reconcile running forever. The circuit breaker only raises the delay to 500 ms after 15 events per second. Reconcile also writes `displayStates` every pass even when unchanged (line 637), which invalidates SwiftUI strip and tray views. Last commit's fix (2aefa25) only marked caches `@ObservationIgnored`, so this class of loop (state written during reconcile feeds Observation, and AX events from our own parking feed reconcile) can come back. The global mouse monitor creates a Task per mouse move before throttling (311-318).
4. Medium, CONFIRMED. Screen Recording use: live thumbnails call `SCShareableContent` for all windows every 3 s while running (335-356), plus captures on every park. Accessibility granted after launch is not picked up: `startObserving` returns early without AX and nothing reattaches observers for already running apps (StageAXBridge.swift:89-95). AX calls themselves run off main with 0.25 s timeouts (StageAXBridge.swift:50, 155-310), which is good. AXObservers are kept in a dictionary and removed from the main run loop on detach (121-124), lifetimes look fine.

Also SUSPECTED: `disableAppleStageManager` writes another app's preferences and posts a guessed distributed notification name (StageAXBridge.swift:76-84), which may not take effect.

---

# Appendix G: Marketplace, privacy, deep links, build, CI, tests

## MacPowerToys platform audit

Read only audit of the repo (HEAD 088c842). Nothing was built or run. Linux host, no Swift toolchain, no zsh, no network.
CONFIRMED means the code path was read end to end. SUSPECTED means it depends on something outside the repo or on runtime behavior that could not be checked.

---

### Marketplace

**Status: partial.** Add source, refresh, install, update, uninstall and launch are all wired end to end and the install checks are real (sha256, codesign verify, team ID, spctl notarization, bundle ID, architecture, escaping symlink check). Per tool settings sync is dead in shipped builds (see S1).

What an installed tool is: a full signed and notarized `.app` bundle with its own executable. It is moved to `~/Library/Application Support/MacPowerToys/Marketplace/Installed/<toolID>/Tool.app` and launched out of process with `NSWorkspace.openApplication` (MarketplaceManager.swift:398-405). No code is loaded into the host.

What `restore()` does at launch (MarketplaceManager.swift:235-270, called from AppInitializer.swift:103): disk reads only. It reads `Sources/sources.json`, every `Installed/*/receipt.json`, checks cached icon files, and decodes cached catalogs. No network call. Network only happens when the Marketplace settings page opens (it refreshes every source and fetches icons, MarketplaceSettingsView.swift:28-36 and 298-302), on user actions, and at launch only when iCloud sync is enabled and the cloud list has a URL this Mac lacks (SettingsSyncManager.swift:116 into MarketplaceManager.swift:299-303).

| Severity | Status | file:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Low | CONFIRMED | MarketplaceInstaller.swift:174-177, MarketplaceSettingsView.swift:44 | A `Data` folder is created per tool but never passed to the tool. The uninstall dialog says it removes the tool's local data, but real tool data in the tool's own Library folders stays. | Misleading uninstall promise. | Pass the folder to the tool (env or launch argument) or change the dialog text. |
| Low | CONFIRMED | marketplace.schema.json (top description), MarketplaceModels.swift:214-216 | Schema and host disagree. Schema lists reserved IDs including `cc-history` and lacks `portman`, `mac-tweaks`, `stage-manager`. Schema caps name at 100 and summary at 70, host only checks non empty. Schema says raw GitHub URLs, host takes any https host. | Catalog authors get wrong rules. Long summaries break layout. | Generate the reserved list from code, enforce the length caps in `validate()`. |
| Low | CONFIRMED | MarketplaceManager.swift:421-425, MarketplaceInstaller.swift:162-163 | Uninstall and update ask the running tool to quit and then move or delete its bundle at once, without waiting for it to exit. | The tool may still be running from a deleted bundle or write into its folder during removal. | Wait for termination with a timeout before moving files. |
| Low | CONFIRMED | MarketplaceManager.swift:146-155 | Icon cache is keyed only by tool ID, not by source. | Two sources with the same tool ID share one cached icon. | Key the cache by source and tool ID. |

Positive checks seen: https only for catalog, icon and artifact URLs (MarketplaceModels.swift:217, 227), no ATS exceptions in Info.plist so a redirect to plain http fails, identifier regex blocks path characters in tool IDs, `codesign --verify --deep --strict=all`, `spctl` requires `Notarized Developer ID`, staging is removed on any error, previous app is restored if the move fails.

---

### Network and privacy

Every network endpoint found in powertoys/ (Demo code excluded):

| Endpoint | Code | When | What is sent | Stopped by "Share anonymous usage" |
|---|---|---|---|---|
| https://crumb.samhq.app (IndieCrumb usage) | DailyCounts.swift:12-30, AppDelegate.swift:153 | Once a day while running, plus activation counting | Per UI text: app version, macOS version, chip. Pro builds also a "bought Pro" flag (DailyCounts.swift:25-27). Exact payload is in the IndieCrumb package, not in repo | Yes in app code (MainSettingsView.swift:28, 43 into `core.isEnabled`). Whether the package honors it for every send could not be verified |
| https://crumb.samhq.app (crash report) | DailyCounts.swift:34-44, AppDelegate.swift:154 | Only after a crash and the user presses Send | Crash report plus source commit | Not needed, user initiated |
| https://crumb.samhq.app (feedback) | DailyCounts.swift:49, PermissionCenter.swift:121 | Only when user presses Send in a report alert | Report text | Not needed, user initiated |
| https://api.github.com/repos/samhqapp/macpowertoys/releases/latest | HostUpdateChecker.swift:44-53, 73-82, AppDelegate.swift:155 | At launch, every 24 h, and on Check for Updates | Plain GET, IP address | No. No setting stops it (comment at HostUpdateChecker.swift:44) |
| https://api.github.com/repos/{owner}/{repo}/pulls, /deployments, /deployments/{id}/statuses | PortmanGitHubLinks.swift:73-110, PortmanService.swift:942-955 | When Portman shows a local server and `portman.publicGitHubLinksEnabled` is on (off by default) | Repo owner, repo name, branch, HEAD sha of local projects | No, separate opt in |
| Marketplace catalog URLs (any https host) | MarketplaceManager.swift:216-231 | On add, manual refresh, every time the Marketplace settings page opens, and on iCloud sync apply | GET with If-None-Match ETag | No |
| Marketplace icon URLs (any https host, from catalog) | MarketplaceManager.swift:495-504, MarketplaceSettingsView.swift:298-302 | When a tool row is shown and no cached icon exists | GET | No |
| Marketplace artifact URLs (any https host, from catalog) | MarketplaceInstaller.swift:29-38 | On Install or Update click | GET | No |
| http://127.0.0.1:{port} rclone RC | RcloneRCClient.swift:94-116 | While RSync UI runs | Local only | Not applicable |
| iCloud key value store (Apple) | SettingsSyncManager.swift:28-33 | Only if sync is on and the entitlement exists (it does not in Makefile builds, see S1) | Synced keys listed in Settings section | Separate toggle |
| Subprocesses: rclone, ssh, git | Services, Portman | User configured | User data to user chosen hosts | Not applicable |
| Packages SamUI, SamPermissions, PermissionFlow | not in repo | Unknown | Unknown | Could not verify |

Links that only open in the browser (About page, Apps by Sam) are not app network calls.

| Severity | Status | file:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Medium | CONFIRMED | HostUpdateChecker.swift:44-53, AppDelegate.swift:155, README.md:140 | The update check runs at launch and daily with no way to turn it off. The README privacy section lists only the daily counts. The site privacy policy does mention it. | README reads as if daily counts are the only automatic traffic. | Add the update check to the README privacy text, consider a toggle. |
| Low | CONFIRMED | PrivacyInfo.xcprivacy:9-11, DailyCounts.swift:12-29 | `NSPrivacyCollectedDataTypes` is empty while the app sends usage counts with device info by default and user sent crash data. | Manifest does not describe what the app collects. | Declare product interaction or diagnostics data, not linked, not tracking. |
| Low | CONFIRMED | PrivacyInfo.xcprivacy:12-37, AppDelegate.swift:329, FanMonitor.swift:61, WindowStateManager.swift:47 | `ProcessInfo.systemUptime` (SystemBootTime category) is used but not declared. `CFPreferencesCopyAppValue` on other apps' domains (SettingsSyncManager.swift:93) is outside reason CA92.1. FileTimestamp and DiskSpace are declared and used (DevSyncRoots.swift:116, 190). | Manifest is incomplete. Low impact outside the App Store. | Add SystemBootTime with reason 35F9.1 and review the UserDefaults reason. |
| Low | SUSPECTED | MainSettingsView.swift:142, DailyCounts.swift:24-27 | Help text promises only version, macOS and chip. Pro builds add a license flag and `countActivations()` runs. The payload lives in the package. "No IP address" can only be a server side retention promise since HTTPS reveals it. | Disclosure may not match the payload. | List the exact fields from the package in the help text and README. |
| Low | CONFIRMED | DailyCounts.swift:12-14 | The owner's endpoint and public key are hard coded and on by default, so forks and source builds report into the owner's counts. | Skews counts, surprises forkers. | Disable when `MPTSourceCommit` is empty or for ad hoc signed builds. |
| Low | CONFIRMED | MarketplaceSettingsView.swift:28-36 | Opening the Marketplace settings page contacts every source host and icon host. | Third party hosts learn the user IP each time the page opens. | Refresh on a timer or on button press only. |

---

### Deep links and Raycast

Schemes: `macpowertoys` and `powertoys` (Info.plist:17-27). Demo builds add a `.demo` suffix and block all deep links (DeepLinkHandler.swift:40). Pro builds also take `http`, `https`, `mailto` and HTML files (Makefile:59-61, AppDelegate.swift:467-487).

Raycast mapping (raycast/package.json commands, raycast/src/*.ts):

| Command | URL | Route exists |
|---|---|---|
| macpowertoys | open/main | Yes |
| cloud-sync | open/rclone | Yes |
| logs | open/logs | Yes |
| ruler | open/ruler | Yes |
| awake | open/awake | Yes (main window Awake page) |
| color-picker | run/color-picker.pick?activate=1 | Yes |
| text-extractor | run/text-extractor.capture?activate=1 | Yes |
| input-devices | open/input-devices | Yes |
| portman | open/portman | Yes |
| open-with | open/open-with, only if `Contents/Helpers/MacPowerToys Pro.app` exists | Free build: Raycast shows the HUD "Open With needs MacPowerToys Pro" and sends nothing (run.ts:30-38). If the link is opened by hand in the free build it falls to the marketplace branch and logs "Unknown tool ID" |
| notes | open/notes, same Pro check | Same as open-with |

No Raycast command exists for Mac Tweaks or Stage Manager. That is a gap, not a bug.

Input validation is good: tool IDs are restricted to `[a-z0-9-]`, length capped, `.` `..` `/` `\` and control characters rejected (DeepLinkRoutes.swift:26-46, DiagnosticsRouter.swift:16-47).

---

### Settings and storage

Data lives in `~/Library/Application Support/MacPowerToys/` (AppDataLocation.swift:10-16, 53-78): `MacPowerToys.store` (SwiftData), `transfers.json`, `local-changes.json`, `Marketplace/`, `Diagnostics/`, `daemons/`, `ssh/` (0700, PortmanServerMonitor.swift:33-36), DevSync state (0600 and 0700, DevSyncStateStore.swift:408, 572-583). Preferences are in the standard UserDefaults domain. Nothing sensitive is stored by the files audited here. rclone keeps its own credentials.

iCloud synced keys (SettingsSyncManager.swift:52-63): `appTheme`, `app.showTray`, `cchistory.autoRefresh`, `cchistory.deepSearchDefault`, `logs.fontSize`, `marketplace.sourceURLs`, a seed marker, and per marketplace tool keys `tool.<bundleID>/<key>` declared by the catalog. No secrets or paths in the fixed list. Conflict handling: on first enable, if a seed marker exists the user chooses cloud or local (enable() and resolveConflict, 120-140). After that it is last writer wins per key, no merge.

Top snippet (S1): the platform store silently falls back to a local only store when the entitlement is missing, and every Makefile build drops that entitlement.

```swift
guard let task = SecTaskCreateFromSelf(nil),
      SecTaskCopyValueForEntitlement(task, "com.apple.developer.ubiquity-kvstore-identifier" as CFString, nil) != nil
else { return LocalOnlyCloudStore() }
```
(SettingsSyncManager.swift:29-31, with Makefile:12 and 25 `CODE_SIGN_ENTITLEMENTS=$(LOCAL_ENTITLEMENTS)`)

| Severity | Status | file:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| High | CONFIRMED | Makefile:12, 25, 28, SettingsSyncManager.swift:28-33, MainSettingsView.swift:109-116, powertoys/Local.entitlements | Every Makefile build, including `make release`, signs with Local.entitlements, which has no `ubiquity-kvstore-identifier`, and sets no provisioning profile. The app then uses `LocalOnlyCloudStore`, so iCloud sync does nothing. The toggle still shows and says it syncs, and README.md:140 advertises it. Marketplace tool settings sync is dead too. | A shipped feature silently does nothing. | Either sign releases with powertoys.entitlements plus a Developer ID provisioning profile that has iCloud KVS, or hide the toggle when `platformStore` is local only. |
| Medium | CONFIRMED | SettingsSyncManager.swift:88-90, 224-229, 259-269, MarketplaceManager.swift:295, 299-307 | Applying the synced source list runs in a detached `Task`, so `isApplyingRemote` is already false when each `addSource` posts `marketplaceSourcesChanged`. `pushSourceList` then writes the partial local list back to iCloud. If one add fails (offline, 404, invalid catalog) that URL is dropped from the cloud for every Mac, and other Macs receive the partial lists and remove their own sources. | Sync can erase sources across Macs. | Await the apply inside the flag, suppress pushes until it ends, and never treat a failed add as a removal. |
| Medium | SUSPECTED | AppDataLocation.swift:70-76 | For each of `""`, `-shm`, `-wal` separately, a legacy `PowerToys.store*` file is copied to `MacPowerToys.store*` whenever the new file is missing. This runs on every access of `AppDataLocation.directory`, and the legacy files are never removed. Once SQLite deletes the live `-wal` on a clean close, the next start can place an old WAL next to the current database. SQLite does not check that a WAL belongs to its database. | Possible silent corruption or rollback of the SwiftData store for users who came from the PowerToys name. Depends on legacy sidecars existing and on Core Data WAL behavior. | Migrate the three files once as a set behind a marker, then delete or rename the legacy files. |
| Low | SUSPECTED | AppDataLocation.swift:35-50 | `migrateLegacyStoreIfNeeded` copies `~/Library/Application Support/default.store`, the default SwiftData store path of any unsandboxed app, whenever `MacPowerToys.store` is missing. | Another app's database could be copied in and opened. | Gate behind a one time marker and check the model, or drop this path. |
| Low | CONFIRMED | AppDataLocation.swift:10-16, 53-78 | `directory` is a computed property that runs file checks, a possible folder copy, and `createDirectory` on every access, from many call sites. | Small repeated cost, and the copy logic above re-runs every time. | Compute once in a `static let`. |
| Low | CONFIRMED | AppDataLocation.swift:65-67 | If the user deletes the MacPowerToys folder to reset, the legacy PowerToys folder is copied back. | Reset does not reset. | Run the folder migration once behind a marker. |
| Low | CONFIRMED | SettingsSyncManager.swift:55-56, Tool.swift:384-395 | `cchistory.*` keys still sync but no cc-history tool exists. | Dead keys. | Remove them. |
| Low | CONFIRMED | MarketplaceSettingsView.swift:226-227, SettingsSyncManager.swift:224-229 | Source URLs sync as typed. User and password are rejected, but a token in the query string (private raw GitHub URLs use `?token=`) would sync to iCloud. | Contradicts "credentials stay on this Mac". | Strip or reject query strings, or warn. |

Positive: preferences migration (AppDataLocation.swift:91-97) is one time behind `app.identityMigratedFromPowerToys`, only fills missing keys, cheap. `OrderedAtomicFileWriter` drops stale revisions and writes atomically. Marketplace JSON writes use `.atomic`.

---

### Build signing release and CI

Targets (project.pbxproj:176-272): `powertoys` app (product MacPowerToys.app) depends on `MacPowerToysNetHelper` (a command line tool, product `com.surajmandal.macpowertoys.helper`, copied to Contents/Library/LaunchServices), `powertoysTests` (hosted by the app), `powertoysUITests`. App links SamUI, IndieCrumb (Core, Usage, Crash, CrashUI, Feedback) and SamPermissions. PermissionFlow 2.11.4 comes in transitively (Package.resolved). Files are picked up by synchronized folders. Explicit file references all exist (MacPowerToysHelperXPC.swift, NativeFanReader.swift, com.surajmandal.macpowertoys.nettoys-neighbor.plist). Membership exceptions only exclude Info.plist and launchd.plist. No missing files found. No broken symlinks.

Entitlements by configuration: the project file gives the app powertoys.entitlements (with iCloud KVS) in Debug and Release (pbxproj:617, 655) and gives the helper Local.entitlements (439, 467). The Makefile overrides every build, test and demo to Local.entitlements (Makefile:12, 25, 26, 28). So only Xcode IDE builds carry the iCloud KVS entitlement, and those need team GF57JXJF5A automatic signing. Lost in every Makefile build: `com.apple.developer.ubiquity-kvstore-identifier`, which kills settings sync (S1).

Top snippet (B1):

```make
SIGNING := CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=GF57JXJF5A CODE_SIGN_ENTITLEMENTS=$(LOCAL_ENTITLEMENTS) ...
```
(Makefile:25)

| Severity | Status | file:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| High | SUSPECTED | project.pbxproj:821-841 | All three direct packages are on github.com/samhqapp (sam-ui, indiecrumb-swift, sam-permissions). If any is private, package resolution fails and nothing builds. Could not check access from here. | A public clone may not build at all. | Make the packages public or vendor them, and say so in CONTRIBUTING. |
| High | CONFIRMED | Makefile:25, docs/DEVELOPMENT.md:10 | Default `make build` needs the owner's Developer ID identity and team GF57JXJF5A. DEVELOPMENT.md says it uses Apple Development, which is wrong. Strangers must pass `ADHOC=1`. | First build fails for everyone else with a confusing doc. | Make ADHOC the default when the identity is missing, fix the doc. |
| Medium | CONFIRMED | Info.plist:7-10, NetToysHelper/Info.plist (SMAuthorizedClients), FanHelperDaemon.swift:15 | The privileged fan helper and the app trust each other only with certificate OU GF57JXJF5A. | In ad hoc or any non owner build the helper cannot be blessed or connected, so fan control fails for source builders. | Document it, or derive the requirement from the signing team at build time. |
| Medium | CONFIRMED | .github/workflows/macos-tests.yml:5, 9, 61-72 | CI is `workflow_dispatch` only on a custom runner label `xcode-27`, so nothing runs on push or pull request. The sam-ui job checks out ref 1.0.1 while the app pins 2.4.36, and checking out another repo with the default token fails if it is private. `make props` and the marketplace fixture validator never run in CI. | No automatic gate on contributions, and the sam-ui job tests the wrong version. | Add a push and PR trigger on a hosted runner for at least `make props` and the Python validator, align the sam-ui ref with the pin. |
| Medium | SUSPECTED | Makefile:42-45, 63-67, 151, README.md:14 | `make release` includes Pro when its sources are available under `PRO_ROOT` and adds http, https, mailto and HTML handlers (Makefile:59-61). The README says "Free and open source". | The shipped DMG may contain closed code that the public source does not show. | State it in the README, or make the release target name the edition explicitly. |
| Low | CONFIRMED | VERSION, project.pbxproj:620, 635, 658, 673 | VERSION is 2.2.0 and CHANGELOG top is 2.2.0, but the project says MARKETING_VERSION 2.0.0 and CURRENT_PROJECT_VERSION 20. The Makefile overrides both (Makefile:9-11), Xcode IDE builds do not. Helper CFBundleVersion 3 is separate by design. | IDE builds report 2.0.0 (20): the update checker offers an update and marketplace minimum version checks use the wrong numbers. | Set the project values from VERSION or an xcconfig. |
| Low | CONFIRMED | Makefile:33, 173, 177, 182-187 | Paths on the owner's machine: a notary key file and a symbol upload key file under the home folder, and scripts in a sibling backend checkout. | Without them `release-preflight` and `NOTARIZE=1` fail, symbol upload and publishing are skipped. `make build` is not affected. | Move to env vars with clear errors. |
| Low | CONFIRMED | .gitignore (line `*.xcodeproj/project.xcworkspace/`), project.pbxproj:829-832 | Package.resolved is tracked but its folder is ignored, so later updates are not staged by `git add`. indiecrumb-swift is pinned `upToNextMinor 0.3.7`, so a stale or missing resolved file picks a different 0.3.x. | Dependency drift between machines. | Unignore Package.resolved, pin indiecrumb exactly like the others. |
| Low | CONFIRMED | Makefile:135, scripts/check-prebuilt-install.sh:7-12, scripts/live-transfers.sh:9-10 | `make install` requires npm and a Raycast install (raycast-install). check-prebuilt-install.sh uses `rg`, which stock macOS lacks, and is not called by the Makefile. live-transfers.sh needs `jq` (present only on macOS 15 and later). | Install fails on machines without Node or Raycast. | Make the Raycast step optional. |
| Low | SUSPECTED | project.pbxproj:346, com.surajmandal.macpowertoys.nettoys-neighbor.plist | The legacy daemon plist is still copied into Contents/Library/LaunchDaemons and points at `Contents/Library/LoginItems/MacPowerToysNetHelper.app`, which is no longer built. It appears kept only to unregister old installs (MacPowerToysHelperXPC.swift:17). | A dangling daemon definition ships in the bundle. | Confirm it is needed for retirement, otherwise remove. |

Secrets scan (git grep over tracked files including site/ and raycast/): no `.p8`, `.p12`, `.pem`, private keys, GitHub tokens or cloud keys. Found only the IndieCrumb publishable key `ic_pub_...` (DailyCounts.swift:13, public by design), the Google Analytics ID in site/public/ga.js:3 (public by design), and a fake key string inside a redaction test (DevSyncRedactionTests.swift:29).

Shell scripts: no zsh on this host, so `zsh -n` could not run. `sh -n` errors are only zsh syntax. Reading them found no real bugs beyond the tool dependencies above. swap-installed-app.sh uses an atomic `renamex_np` swap, stop-installed-app.sh waits up to 45 s, demo-safety.sh audits writer call sites.

Demo code: all 15 files in powertoys/Demo are wrapped in `#if MPT_DEMO` (guard at line 6 to 11 of each, `#endif` at the last line). `MPT_DEMO` is set only by `make demo` (Makefile:89), and `verify-app` refuses a binary that contains `macpowertoys.demo` (Makefile:121).

site/: static pages, a Cloudflare worker that fetches GitHub release facts server side (site/worker/src/index.js:26-58, validates tag format and that the DMG link is on github.com), and a local preview server bound to 127.0.0.1 (site/preview.py:16). The site loads Google Analytics, which the privacy page discloses. No issues found.

---

### Tests

| Area | Files | Approx test functions |
|---|---|---|
| powertoysTests (unit and integration, app hosted) | 90 | about 1092 (`func test` plus `@Test` lines) |
| Marketplace (Installer 15, Manager 13, Models 12) | 3 | 40 |
| SettingsSyncManager | 1 | 9 |
| ToolActionRouter 13, ToolOpenRouting 5, ToolPageRouter | 3 | about 20 |
| HostUpdateChecker 1, AppIdentityMigration 3, SettingsManager 1, OrderedAtomicFileWriter 2 | 4 | 7 |
| DevSync | 24 | the bulk of the suite |
| powertoysUITests | 7 | 20 (Portman 4, MainAppBehavior 4, MacTweaks 2, TrayFan 1, ColorPicker 1, template 8) |
| PropertyTests (`make props`) | 18 test files | about 103 |

PropertyTests is a SwiftPM package (PropertyTests/Package.swift, tools 6.2, default MainActor isolation and the same upcoming features the app turns on through `SWIFT_APPROACHABLE_CONCURRENCY`). `Sources/MPTLogic` holds 33 symlinks into powertoys/ plus four small stub files (Stubs.swift, StubsShell.swift, StubsSync.swift, StubsDevSync.swift). `find -xtype l` found no broken links. `DevSyncModels.swift` in MPTLogic is a symlink to `../../../powertoys/Models/DevSyncModels.swift`, not a copy, so it cannot drift. The stub `DemoMode.blocks` always returns true so the linked AwakeService never takes a real assertion.

`make test` refuses to run unless `TEST_SESSION=isolated` (Makefile:77-79) because the tests launch the app on the desktop. It always skips UI tests. `make build-for-testing` only compiles.

Source with no tests found (by file and type name): DeepLinkHandler (its pure parsers are covered by PropertyTests RouteProps and ToolPageRouterTests), OpenWithBrowsers, DailyCounts, LoginItemStatus, FileWatcher, EventTapThread, InputDevicesManager, SystemMonitorProcesses, RcloneDaemon, MarketplaceSettingsView, most of StageManager (StageManagerService, StageParkingEngine, StageAXBridge, StageStripPanel, settings and tray views, only StageManagerTests with 10 tests exists), MacTweaks AudioReviveService and MicInputLevelMonitor, and the NetToysHelper daemon itself (FanHelperDaemon). No test covers the source list sync race (S2) or legacy sidecar copy (S3).

| Severity | Status | file:line | Problem | Why it matters | Suggested fix |
|---|---|---|---|---|---|
| Medium | CONFIRMED | .github/workflows/macos-tests.yml:5 | Tests never run automatically. | Regressions land unseen. | Run `make props` on every push. |
| Low | CONFIRMED | powertoysTests/SettingsSyncManagerTests.swift | Sync tests inject a synchronous `applySourceURLs`, so the real async path in S2 is not exercised. | The bug is invisible to tests. | Add a test that uses the default async apply with a failing add. |

---

### Could not verify

- Whether github.com/samhqapp/sam-ui, indiecrumb-swift and sam-permissions are public. This decides whether a clean clone resolves packages.
- What the IndieCrumb package sends, whether it honors `isEnabled` for every request, and whether `countActivations()` sends anything by itself.
- Whether SamUI, SamPermissions or PermissionFlow make network calls.
- Whether Core Data leaves `-wal` and `-shm` files after a clean quit (S3).
- Whether `xcodebuild` accepts `ADHOC=1` with `CODE_SIGN_STYLE=Automatic` and a foreign `DEVELOPMENT_TEAM` on a Mac without that team.
- The contents of the private Pro package and what it adds to release builds.
- Script syntax under real zsh (no zsh on this host).
- Anything at runtime: no build, no launch, no network.
