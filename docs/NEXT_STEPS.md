# Mac Pulse continuation

## Release status — December 30, 2026 (1.0.4)

**Released and closed on December 31, 2026.** No work is pending. The closeout re-checked the public download, signature, notarization, Homebrew cask, live portfolio page and installed copy. Promotional posts are the owner's to publish. Older sections below describe earlier versions.

**1.0.4 (build 5)** fixes a launch crash on an Intel macOS 15 virtual machine, reduces background work and adds cleanup safeguards. SHA-256 `14aeb64f…3d0572`, built from `8d263fc`.

- **Crash:** Swift Charts aborted in Metal because the virtual machine's graphics device reports no architecture. Apple's Spotlight crashes the same way on those machines. The graphs are now plain shapes (`LineGraph`).
- **Tests:** 180 core checks, the widget sandbox probe and 11 UI tests pass on macOS 27 (Apple silicon), 26 (Apple silicon) and 15 (Apple silicon and Intel). On Intel macOS 26, everything except the UI tests runs; XCTest hangs there on macOS's icon service.
- **Clean installs:** the public download and Homebrew both passed on macOS 15 (both processors) and macOS 26 (Apple silicon), including the first-open prompt. On Intel macOS 26 the prompt often never appears, so that job may fail without failing the workflow.
- **Performance:** against 1.0.3 on one busy Mac, CPU use with Overview or Processes open is about the same. Window hidden, 0.3–1.6% of a core instead of 3.8–12%; Storage page, 0.6–1.6% instead of 3.5–12%; memory about 60 MB instead of 115–170 MB on Overview; scan peak about 430 MB instead of 1,080 MB. Idle use without an alert was not measured, because memory pressure stayed elevated.
- **Widgets:** medium and large seen in WidgetKit Simulator with the installed 1.0.4, next refresh 15 minutes later, no CPU between refreshes. After the app was replaced and its widget unregistered by hand, the widget stayed idle until the app was reopened and the widget registered again.
- **Installed copy:** `~/Applications` was updated from the public download with settings and history kept.
- **Not tested:** macOS 14 (GitHub no longer offers it), a real Intel Mac, and widgets on anything but macOS 27.

**Rollback:** mark v1.0.3 as latest on GitHub and revert the cask and portfolio commits.

---

## Release status — December 29, 2026 (1.0.3)

**1.0.3 (build 4)** corrects two messages. The Full Disk Access message said a scan reads only sizes and dates, but confirming duplicates also reads file contents. The Storage footer now mentions permanent commands. No behavior changed since 1.0.2. SHA-256 `99c970ff…f7e2d4`, built from `8553ac3`.

- **Published:** GitHub, Homebrew and the portfolio serve 1.0.3. The documented Homebrew steps were run in a separate, empty Homebrew setup: install, `brew audit` and uninstall passed, and the installed app matched the notarized build.
- **Tests:** 160 core checks, 9 UI tests and the widget sandbox probe.
- **Installed copy:** `~/Applications` was updated from the public download with settings and history kept (`brew` does not manage it). CPU and memory matched `top` and `vm_stat`, a full read-only scan finished, and the desktop widget took a new sample.
- **Open:** a paid app called MacPulse is sold on Setapp, and other projects use the name. The owner decided on December 29 to keep the name Mac Pulse.

**Rollback:** mark v1.0.2 as latest on GitHub and revert the cask and portfolio commits.

---

## Release status — December 29, 2026

**1.0.2 (build 3)** makes cleanup more conservative and fixes a missed check. SHA-256 `01d76757…986fd1`, built from `b929314`.

- **Defaults:** only folders that tools alone write to start ticked. On the development Mac that went from 73 items (56.6 GB) to 8 (3.5 GB). Build folders in projects, device symbols, app caches and logs start unticked.
- **Release files:** folders holding app packages, Xcode archives, installers, signing keys or (in build folders) compressed files are never preselected, even when reviewed alone.
- **Permanent commands:** the executor skips them unless they were confirmed separately.
- **Running tools:** npm, pip, Homebrew, CocoaPods and Yarn are recognized inside `node`, `python`, `ruby` and `bash`. Any running Java program blocks the Maven and Gradle caches.
- **Tests:** 160 core checks, 9 UI tests, widget sandbox probe.
- **Real cleanup, done once:** the release build moved one 311 MB DerivedData folder (2,705 files) to the Trash. It was moved back, and every file's contents, dates and permissions matched.

- **Published:** GitHub, Homebrew and the portfolio all serve 1.0.2. The public download, the Homebrew install and the tested build have the same code hash. The installed copy was updated with its settings and history kept.

**Open:** release files are recognized by type only, so a shipped `.app` or `.dSYM` in a build folder isn't. No permanent command has run on real data from the installed app. Intel and macOS 14–26 are untested. Window-open CPU use is unchanged.

**Rollback:** mark v1.0.1 as latest on GitHub, revert the cask and portfolio commits, and reinstall 1.0.1. Both versions read each other's history file.

---

## Release status — December 28, 2026

**1.0.1 (build 2)** fixes the problems found in the 1.0.0 review: permanent commands start unticked, the review separates Trash from permanent deletion, the unavailable-simulator estimate is correct, `KEEP` files protect at any depth, partly unreadable items are refused, uptime counts sleep, and available storage is read every 30 seconds.

- **Published:** GitHub release, Homebrew cask and portfolio all serve 1.0.1. The public ZIP matches the notarized build (SHA-256 `e8f415d3…03091b`), Gatekeeper accepts it, and the Homebrew install and `brew audit` succeeded. The downloaded build launched and opened its window. The first-open "downloaded from the internet" prompt needs a person to click **Open**.
- **Tests:** 124 core checks, 7 UI tests and the walkthrough (`scripts/capture-screenshots.sh`) pass. They cover cancelling, permission loss after review, partly failed commands, wrong estimates, and moving a disposable item to the real Trash and back.
- **Read-only check of the real system:** 6.1 million files in 32 seconds, 187 candidates, nothing outside the home folder, no permanent command preselected. 178 were refused because Xcode was running.
- **Readings against macOS tools:** CPU within 1 point of `top`; memory within about 0.02 GB of `vm_stat`; swap, pressure and free storage matched. A known busy process read 97–98% of one core.
- **Launch check, December 28 (evening):** the installed copy was updated from 1.0.0 to 1.0.1 with settings, history and widget registration kept, and no security prompt (the download had no quarantine flag). A throwaway home folder with 34 files was scanned and cleaned: only the 5 reviewed items moved and every other file stayed byte-identical. The real `npm cache clean` and `uv cache clean`, pointed at throwaway caches, removed only those and reported the exact size. Links swapped in after the review, a late `KEEP` file, a locked folder, odd file names and a tool opened mid-cleanup were all handled.
- **Overhead**, on a heavily loaded Mac, so noisy: 7–18% of one core with the window on screen, about 1–3% with it closed, 65–147 MB of memory.

**Open:**
- Reduce CPU use while the window is on screen. Most of it is SwiftUI redrawing. Measure on an idle Mac first.
- Cleanup can't detect an open file that hasn't changed in the last day.
- 1.0.1 doesn't notice npm, pip, Homebrew, CocoaPods, Yarn or Maven running (fixed in 1.0.2).
- An alert can stay in the menu bar for up to 30 seconds after pressure returns to Normal, so the panel can briefly show both.
- Untested: Intel, macOS 14–26, and a real cleanup command from the installed app.
- Launch post drafts are kept locally in `docs/LAUNCH.md` (not published).

### Real cleanup test — developer

1. Pick one small project in `~/Library/Developer/Xcode/DerivedData` that you haven't built for a day. Quit Xcode.
2. In Mac Pulse, choose Storage → Scan Storage → the Xcode build data suggestion → **Move to Trash…**. Under **Moves to the Trash**, untick everything except that project. Continue only if the button says **Move 1 Item to Trash**.
3. Confirm. Expected: the folder is in the Trash, and History records one item.
4. In the Trash, right-click it → **Put Back**. Expected: it returns to DerivedData. Open the project in Xcode and build it.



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

- Validation priority: macOS 14 and a real Intel Mac have not been checked. macOS 15 and 26 are checked on virtual machines (see the 1.0.4 status above).
- WidgetKit snapshots are scheduled by macOS. Requested 15-minute refresh is not guaranteed.
- Protected processes can be inaccessible; names can be truncated; resident memory differs from physical footprint and can include shared pages. Storage free excludes Finder's potentially purgeable space.
- Optional, low priority: measure energy impact before optimizing; consider slower process enumeration with all panels hidden while keeping system readings timely. No evidence yet requires this optimization.
- No long-term history, exports, network/disk throughput, temperature sensors, per-app energy, or process control in this version. Alerts run only while the app is open.
