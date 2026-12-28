# Mac Pulse continuation

## Release status — December 28, 2026

- 1.0.0 is public (December 14, 2026): GitHub release, Homebrew cask, and the portfolio (`/projects/mac-pulse`, `/software`, homepage Selected Work). The public ZIP was downloaded again and checked: checksum matches the cask, Developer ID signature valid, Gatekeeper accepts it as notarized, staple valid, universal.
- Checks on 1.0.0's code: 113 core checks and the widget sandbox probe pass. UI tests: 5 of 6 passed, twice. `testStorageAlertShowsMenuBarAndOpensStorage` failed because the app reopened in full screen, which hides the menu bar item it clicks. With a normal window (test fix in `fix/1.0.1`), all 6 pass.
- Readings compared with macOS tools: CPU within 1 point of `top`; app, wired and compressed memory within about 0.02 GB of `vm_stat`; swap and pressure matched `sysctl`; free storage matched `df`. **Uptime is wrong**: 3d 16h shown when `uptime` said 5d 5h, because sleep is excluded.
- Overhead at the 2-second interval with memory pressure elevated, on a heavily loaded Mac, so totals are noisy. Window on screen: 1.0.0 used 6.7–17.9% of one core. Window closed: 0.9–1.7% (45-second averages). Memory footprint 65–147 MB. `SystemSampler.readDisk()` costs 27–39 ms of CPU per call and runs on every sample; the rest of the system sample costs about 0.005 ms.
- Cleanup on disposable folders: symbolic links, linked parents, paths outside home, missing items and recently changed files were refused. A folder moved to the real Trash and back was intact, and the target of a link inside it was untouched. Gaps: a nested `KEEP`, an unreadable subfolder and an open file with an old date were all allowed.
- Seven fixed cleanup commands delete permanently instead of using the Trash.

### 1.0.1 — fixes ready on the local branch `fix/1.0.1`; not pushed or released

Done, with 117 core checks and all 6 UI tests passing:

- Available storage is read every 30 seconds instead of on every sample.
- Uptime counts sleep.
- Cleanup refuses an item with a `KEEP` file at any depth, or one it can't fully read.
- The guide describes confirmed cleanup correctly.

The storage change removed that call from the profile, but total CPU stayed in the same noisy range (window on screen 7.1–10.6%, closed 0.7–3.2%). What remains is mostly SwiftUI redrawing. Measure again on an idle Mac before changing it.

Open: whether permanent commands should start unselected, and open files with old dates, which cleanup still can't detect. To release: merge, set the version to 1.0.1 in `project.yml`, regenerate the project, add release notes, remove the fixed items from README's known issues, run `scripts/release.sh`, then update the Homebrew cask and the portfolio's download links.

### Real cleanup test — developer

1. Pick one small project in `~/Library/Developer/Xcode/DerivedData` that you haven't built for a day. Quit Xcode.
2. In Mac Pulse, choose Storage → Scan Storage → the Xcode build data suggestion → **Move to Trash…**. Untick everything except that project. Continue only if the button says **Move 1 Item to Trash**.
3. Confirm. Expected: the folder is in the Trash, and History records one item.
4. In the Trash, right-click it → **Put Back**. Expected: it returns to DerivedData. Open the project in Xcode and build it.

- README now shows a real screenshot and no longer says distribution is unconfigured. Launch post drafts are kept locally in `docs/LAUNCH.md` (not published).
- **Open:** the current screenshot was taken seconds after launch, so its charts are nearly empty. Take a better one after five minutes of running, plus Storage and widget images (see [images/README.md](images/README.md)); `screencapture` failed in the December 28 session. Then update the portfolio images. A real Move to Trash, macOS 14 and Intel remain untested.


## Storage cleanup — November 30, 2026

Storage can now act, within tight limits (README → *Cleaning up*). Files: `StorageCleanup.swift` (allowlisted planner, `CleanupGuard` revalidation, executor, fixed commands), `StorageCleanupView.swift` (review, progress, results, History tab), `StorageHistory.swift` (cleanup log, tracked-folder growth), `AppSettings.swift` (test-only preferences suite), UI tests in `Tests/UITests/`.

UI-test failures found and fixed (causes, not weakened assertions):
- Scan offered no cleanup: the fixture's DerivedData (6 MB) was under the scanner's 10 MB itemization threshold. Fixture issue; the fixture is now 220 MB.
- Confirm button never enabled: the guard correctly refused DerivedData because `xcodebuild` (the test harness) counts as Xcode running. Fixture mode now uses a simulated process list; a new test proves a running `xcodebuild` blocks cleanup.
- Settings picker not found: grouped-form pickers reached accessibility unlabeled (a VoiceOver bug). All four Settings pickers now carry labels.
- History tab reverted to Suggestions: the `-storageTab` launch argument overrode every write. Removed; fixture runs use an isolated settings suite instead, which also stops tests changing the installed app's settings (the Debug and installed builds share a bundle ID).
- Menu bar alert test: passed in every run this session; the one earlier failure did not recur.

App fixes found during review: cleanup was offered for amounts too small to have a suggestion (tiles said "Safe to clear: Zero KB" while the banner offered a cleanup; review headings fell back to raw IDs). Candidates are now limited to shown suggestions. "Review 1 items" plural. A stop that arrived just before a command launched could let it run to completion.

Verified: 113 core checks (including fixture cleanup with a fake Trash, cancellation, timeouts, symlinks, KEEP files, changed-since-review refusals); 6 UI tests, twice in a row; Debug and Release builds; widget sandbox probe; installed copy signature and widget registration; Release binary contains no fixture or test hooks. A read-only live dry run (scan, plan, pre-action checks; no executor) measured 682 GB in 5.5 M files in 30 s at 172 MB peak memory. It offered 153 items across DerivedData, project builds, package and app caches. 144 were correctly refused while Xcode was open, and one app cache while its app was running. No candidate was a personal file or outside the home folder.

Not done, deliberately: no cleanup was run on real data. Unverified: a real Move to Trash and a real cleanup command from the installed app (try one small DerivedData project with Xcode quit), Finder-launched first scan privacy prompts, and Full Disk Access results. Running the UI tests writes AppKit window positions to the shared `com.local.MacPulse` domain (cosmetic).

## App Store viability — November 19, 2026

Keep the current direct distribution. A signed App Sandbox probe could sample
its own PID and a known peer PID and could read the aggregate widget metrics.
The same sandbox stopped `proc_listallpids` from enumerating processes. The
unsandboxed probe enumerated hundreds and read task records and paths. A test
file outside the app container was readable only in the unsandboxed run,
confirming that the sandbox was active. Process discovery is required for the
current app’s process search and CPU rankings.

## Current state

Native macOS 14+ SwiftUI app with live dashboard charts, process search/sorting, guidance, settings, menu bar monitoring, and a WidgetKit extension in three sizes. Python prototype and historical workspace records remain unchanged.

Installed local development copy: `~/Applications/Mac Pulse.app`.

## Storage — November 25, 2026

A Storage page (sidebar, `macpulse://storage`, `macpulse://storage/scan`, the dashboard's storage card, and storage alerts) measures disk use read-only and turns it into ranked suggestions. Files: `StorageScanner.swift` (parallel `fts` walk, allocated bytes, hard links counted once, cloud placeholders not entered), `StorageInventory.swift` (simctl runtimes/devices, `tmutil` snapshot count, Spotlight last-opened, duplicate hashing with APFS private-size clone detection), `StorageAdvisor.swift` (deterministic rules and areas), `StorageStore.swift`, `StorageView.swift`. The storage alert now uses available space including purgeable, with a 5/10/20/50 GB threshold in Settings (default 10 GB, unchanged).

Verified: 87 core checks, including a disposable fixture with a hard link, an APFS clone, duplicates, an installer, and `node_modules`, plus a live comparison with `du`; Debug and Release builds; installed signature. A full scan of this Mac measured 733 GB in 6.1 M files in 35 s with about 200 MB peak memory (`du` alone took 5½ minutes on `~/Library/Developer`). Suggestions found about 330 GB that can be acted on; the largest were project build output, `~/Library/Developer/XCTestDevices` test clones, old device-support symbols, and package caches. The installed app scanned and rendered results when launched from Terminal (whose folder permissions it inherits). The other tabs were checked with an offscreen render of the real results.

Unverified: the first scan from a Finder-launched copy, which shows macOS folder-permission prompts; results with Full Disk Access granted; a storage notification firing (it needs available space under the threshold, or a temporarily raised threshold); clicking a storage notification to open Storage.

Ideas: remember the last scan across launches (sizes only) and per-project grouping of build output. (Move to Trash for safe items shipped November 30.)

## Background task audit — November 22, 2026

The Background Tasks page scans user and machine-wide LaunchAgents and the current login session. The page shows sampled launch status, looks up resource use for reported PIDs, and explains the triggers configured in each available plist. The Processes sheet reads Python script or module names for accessible processes owned by the current account. Readings and settings for other processes stay local. Activity Monitor and Login Items & Extensions handle quitting and future background permissions.

The 60 core checks and app and widget builds passed. The installed build passed signature verification. A live check found running and idle launch agents, matched a Python script and module to running PIDs, and read resident memory. In the installed app, searching by script, opening job details, and opening Login Items from the audit all worked. Opening `macpulse://background` routed to the audit.

For widget-host validation, click **Background Tasks** on a medium or large Mac Pulse widget. Expect the app to open on its Background Tasks page and scan the launch session. If the link is missing, check whether WidgetKit has refreshed the installed extension before testing again.

## Completed and validated

- Included generated `MacPulse.xcodeproj` and `project.yml`; no runtime dependencies.
- Built app + embedded widget with Xcode 27.2 on macOS 27.2.1, Apple silicon.
- Verified installed signing with `codesign --verify --deep --strict`.
- Confirmed extension registration using `pluginkit -m -v -i com.local.MacPulse.Widget`.
- Passed 25 core checks: CPU rollover/timebase, process CPU versus `getrusage`, VM page math, failure/baseline behavior, summary priorities, and live read-only sampling.
- Passed a separate signed App Sandbox probe using the widget entitlement: aggregate CPU, memory, pressure, and swap APIs are accessible. This is separate from WidgetKit hosting/rendering validation.
- Observed real dashboard/charts, successful process search, pause/resume, and Settings through native UI.
- Fixed segmented control label wrapping found during inspection.
- Documented install/start, architecture, metric definitions, widget expectations, signing, and troubleshooting.

Scratch build log: `/tmp/macpulse-build.log` (disposable). Reusable build output: `build/DerivedData-mac` (ignored). No simulator data or result bundles were created.

## Alerts (November 18, 2026)

Added sustained-condition alerts (`MacPulse/App/Alerts.swift`, deterministic checks in `Tests/main.swift`), local notifications (`AlertNotifier.swift`, logged under subsystem `com.local.MacPulse`, category `alerts`), a menu bar mode (default: only while an alert is active; replaces the old `showMenuBar` toggle), and an open-at-login toggle (`SMAppService`).

Verified on the installed Release build (macOS 27.2.1, Apple silicon):
- 52 core checks, Debug and Release builds, widget sandbox probe `PASS`, `codesign --verify --deep --strict`, widget registration.
- The desktop widget renders live readings in the widget host.
- Notification authorization is granted. A memory-pressure alert posted 30 s after launch and appeared as a banner. A CPU alert posted immediately once a lowered threshold was met by a full minute of samples.
- With no alert active, no menu bar item was inserted; during an alert it was (`NSStatusItem VisibleCC` preference).
- `macpulse://processes` switches the open dashboard to Processes.

Fixed during verification: reused notification identifiers made macOS update the old record silently with no banner; identifiers are now unique per post. `run.sh` merged into the old bundle with `ditto`, leaving stale Debug dylibs that broke the widget's signature seal; it now replaces the bundle.

Unverified (no Accessibility access for UI scripting; menu bar auto-hidden): menu bar item appearance and panel layout, notification click reopening a *closed* dashboard window, and login-item approval for the ad hoc signed build. If the Mac often sits at Elevated pressure, consider notifying for memory only on High.

## Remaining manual checks — developer

Computer-use access timed out while inspecting Notification Center and the final updated window. Widget-gallery hosting and final screenshot/layout checks remain unverified. The app and extension are build-verified.

1. Open the app:

   ```sh
   open "$HOME/Applications/Mac Pulse.app"
   ```

   Expected: changing readings and charts filling from the right. Search Processes for `Mac Pulse`; switch CPU/Memory sorting. Compare plausible process CPU with Activity Monitor, accounting for different intervals and protected processes.

2. Desktop → Edit Widgets → search **Mac Pulse**. Place a medium widget. Expected: actual CPU/memory values and a sample time. Click it to open the live dashboard. Check small/large sizes and light/dark appearances. Quit the app and confirm the widget remains; future updates are scheduled by macOS. Registration alone does not prove these behaviors.

   If missing:

   ```sh
   pluginkit -m -v -i com.local.MacPulse.Widget
   pluginkit -a "$HOME/Applications/Mac Pulse.app/Contents/PlugIns/MacPulseWidget.appex"
   ```

   Reopen Edit Widgets. If registration exists but hosting fails, return the visible error and OS version to Codex. Developer-team signing may be needed; do not weaken system security.

3. Close the window. Expected: with Settings → Show in the menu bar → Always, the CPU item remains and Open Dashboard brings it back; with the default, the item appears only during alerts. Command-Q stops app sampling. Confirm interval/menu bar preferences survive relaunch and the smallest supported window fits.

4. Self-overhead (November 17, 2026): `run.sh` now installs a Release build; rank-rise fades are 0.3 s; the dashboard skips process sampling and redraws while its window is closed, minimized, covered, or on another Space. Measured: Debug build on the Processes page 27–42% CPU; new build with window off screen 2.2% (20 s average). Unverified: visible-window CPU. Open the dashboard in front, confirm readings and process rows update every interval, check Mac Pulse CPU in Activity Monitor on Overview and Processes, then cover the window and confirm it drops.

5. Capture real screenshots following [images/README.md](images/README.md), then embed the dashboard near the top of README.

## Exact next Codex action

Review the widget-host/manual-check result and fix a concrete issue if present. If the gallery works, inspect final dashboard/widget captures, add real images to README, and mark the manual checks complete here. Do not rewrite historical external task records or expand into a backend.

For a code change, use the cheapest relevant check:

```sh
./scripts/test.sh
./scripts/build.sh
./scripts/test-widget-sandbox.sh
```

Expected: 113 passing core checks, `BUILD SUCCEEDED`, then a sandbox probe `PASS`. For UI or Storage changes also run `./scripts/test-ui.sh` (6 tests). Quit the running app before `./scripts/run.sh` to replace it.

## Known limitations and priorities

- Validation priority: macOS 14 and Intel runtime/builds have not been checked; only this Apple silicon host is verified.
- WidgetKit snapshots are scheduled by macOS. Requested 15-minute refresh is not guaranteed.
- Protected processes can be inaccessible; names can be truncated; resident memory differs from physical footprint and can include shared pages. Storage free excludes Finder's potentially purgeable space.
- Optional, low priority: measure energy impact before optimizing; consider slower process enumeration with all panels hidden while keeping system readings timely. No evidence yet requires this optimization.
- No long-term history, exports, network/disk throughput, temperature sensors, per-app energy, or process control in this version. Alerts run only while the app is open.
