# Mac Pulse

A native macOS app that helps you understand what your CPU, memory, and storage are doing, with a live dashboard, storage advisor, menu bar monitor, and desktop widget.

![Mac Pulse overview showing live CPU and memory use, memory pressure, swap, available storage and uptime](docs/images/mac-pulse-overview.png)

| Storage suggestions (sample data) | Cleanup review (sample data) |
| --- | --- |
| ![Storage page with cleanup suggestions grouped by how safe they are](docs/images/mac-pulse-storage.png) | ![Cleanup review separating items that move to the Trash from permanent deletion](docs/images/mac-pulse-cleanup-review.png) |

Built with SwiftUI and WidgetKit. No Python installation, accounts, third-party runtime dependencies, or network service required.

## Install

Mac Pulse is free. Requires macOS 14 Sonoma or later (Apple silicon or Intel). [What has been tested](#validation).

- **Download:** [MacPulse-1.0.4.zip](https://github.com/ZSturman/Mac-Pulse/releases/download/v1.0.4/MacPulse-1.0.4.zip) from [Releases](https://github.com/ZSturman/Mac-Pulse/releases) — signed with Developer ID and notarized by Apple. Unzip and move **Mac Pulse** to Applications.
- **Homebrew:**

  ```sh
  brew trust --tap zsturman/tap        # once; Homebrew 7+ asks you to trust third-party taps
  brew install --cask zsturman/tap/mac-pulse
  ```

The first time you open it, macOS says it was downloaded from the Internet and that Apple found no malicious software. Click **Open**.

No account, network service, analytics or tracking.

| Menu bar panel, while memory pressure is elevated | Small desktop widget |
| --- | --- |
| ![Menu bar panel showing CPU, memory and elevated memory pressure](docs/images/mac-pulse-menu-bar.png) | ![Small desktop widget showing CPU, memory and its sample time](docs/images/mac-pulse-widget.png) |

## Is this the right app for you?

Mac Pulse is for understanding what your Mac is doing and whether you need to act. It puts CPU, memory pressure, background tasks and a storage review in one window, with plain-language explanations.

It does not show fan speeds, temperatures, network traffic, GPU use or battery health. If you want those, or a detailed always-visible menu bar readout, [Stats](https://github.com/exelban/stats) (free, open source) and [iStat Menus](https://bjango.com/mac/istatmenus/) (paid) cover them. Activity Monitor, included with macOS, also shows memory pressure and can quit processes, which Mac Pulse can't.

Other apps have similar names, including MacPulse on Setapp. This project is separate and not affiliated with them.

## Features

- Live CPU activity across all logical cores, user/system breakdown, and headroom.
- Memory usage and pressure, with app, wired, and compressed RAM explained.
- Five-minute charts of actual readings collected while the app runs.
- Processes searchable by process name, app name, or PID, sortable by CPU or resident memory.
- Background task audit with launch agent status, live resource use, Python script or module, and configured triggers.
- Fading highlights for processes that climb into or within the top five.
- Swap, available storage, uptime, and thermal state for context.
- Storage page: what fills the disk (including what System Settings calls System Data), ranked cleanup suggestions with steps, large and old files, confirmed duplicates, and confirmed cleanup of regenerable developer data and caches (Move to Trash, or the tool's own cleanup command). Nothing is removed without your review and confirmation.
- Alerts for sustained high CPU, memory pressure, thermal pressure, and low storage: a notification plus a menu bar item that appears only while something needs attention.
- Optional always-on menu bar readout and open-at-login.
- Small, medium, and large desktop widgets showing their sample time.
- Settings for 1-, 2-, or 5-second app updates, pause/resume, and a built-in guide.

The summary prioritizes memory pressure over RAM percentage: macOS using most of your RAM does not, by itself, indicate a problem.

## Build from source

Requires **macOS 14 Sonoma or later** and **full Xcode 15 or later**. Open Xcode once to complete setup. Compiled on macOS 27.2.1 with Xcode 27.2 on Apple silicon; see [Validation](#validation) for other versions.

From this folder:

```sh
./scripts/run.sh
```

This builds the app and embedded widget, signs them locally, installs **Mac Pulse.app** in `~/Applications`, registers the widget extension, and opens the dashboard. No Apple Developer account is needed for this local build. Quit an earlier running copy with **Command-Q** before rerunning.

To open it later, use Finder → your home folder → Applications, or:

```sh
open "$HOME/Applications/Mac Pulse.app"
```

## Add the widget

1. Run Mac Pulse at least once.
2. Right-click the desktop → **Edit Widgets**, or open Notification Center → Edit Widgets.
3. Search for **Mac Pulse**.
4. Drag a small, medium, or large widget onto the desktop or into Notification Center.
5. Click the widget to open the live dashboard. On medium and large widgets, click **Background Tasks** to open the audit directly.

**Widgets are snapshots.** Each independently measures this Mac when WidgetKit requests an update, including when the app is quit. It requests its next update after 15 minutes; macOS may defer it. The sample time is visible. The app's interval does not affect widgets. See Apple's [widget refresh guidance](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date).

The extension is compiled, embedded, signed, and registered. Its sampling APIs also passed a separate signed App Sandbox probe. All three sizes have been seen rendering live readings on macOS 27, matching `top` and `vm_stat`.

## Usage

**Overview** explains current activity and shows rolling CPU/memory charts. The chart starts empty and fills with observed readings. The first CPU reading needs two samples. A dash indicates an unavailable reading or a needed baseline.

**Processes** lists accessible individual processes, including helpers. Switch CPU/Memory sorting to find the largest consumers. Search filters the rows while keeping their rank in the full list. In Processes and Overview, a mint highlight and an upward arrow show when a process climbs into or within the top five between live samples.

Select a row to see its app, parent process, PID, and executable path when available. For accessible Python processes owned by your account, the detail can also show the script or module, with inline code and additional arguments omitted. App attribution uses the executable’s app bundle first, then walks the live parent process chain for helpers outside the bundle. A process can be unattributed if it has no identifiable app bundle or its original parent has exited.

**Background Tasks** scans when opened and when you click **Refresh**. It checks launch agent files in `~/Library/LaunchAgents` and `/Library/LaunchAgents` and reads services visible in the current login session. **Running** means a PID was present when scanned. **Loaded · idle** means a service was loaded and had no PID. **Plist only** means a configuration file exists and the login session did not report that label. For running jobs, CPU and resident memory update from the process sampler and describe the listed PID. Select a row to see its executable, Python target, launch triggers, and configuration path, where available.

Use **Open Login Items & Extensions** to review macOS background permissions, including items outside this audit. To stop a running process, use its PID in **Activity Monitor** and choose **Quit**. Jobs configured to stay alive can restart after quitting. Use the owning app’s settings or Login Items & Extensions when you want to change future background activity. Mac Pulse doesn't stop or change processes. [Apple’s Activity Monitor guide](https://support.apple.com/guide/activity-monitor/quit-a-process-actmntr1002/mac)

**Storage** shows available space the way Finder counts it (free plus purgeable) and, after you click **Scan Storage**, measures your home folder, apps, `/Library`, caches and logs, swap, Homebrew, macOS asset downloads, and your temporary-items folder. A scan reads file sizes and dates with `fts` (as `du` does); it does not open cloud placeholders, so nothing is downloaded from iCloud. To confirm duplicates, it then reads the contents of same-size files of 20 MB or more in your own folders, on this Mac only. On an Apple silicon Mac with about 6 million files it takes under a minute. Results stay in memory until you quit.

- **Suggestions** groups specific cleanups by care level: *Safe to clear* (rebuilt or downloaded again automatically: Xcode DerivedData, simulator clones left by parallel tests, package-manager caches, app caches, logs, installers), *Review first* (build output inside your projects, old device symbols, unused simulators and runtimes, idle `node_modules`/virtual environments, AI models, container disks, apps not opened in 6 months, large app data), *Your files* (duplicates, large files untouched for a year, old downloads, Messages/Mail/Photos settings), and *Managed by macOS* (purgeable space, swap, temporary items, Time Machine snapshots). Expand one for steps, the items involved, **Show in Finder**, and the tool's own cleanup command where one exists (copied for you to paste into Terminal).
- **History** shows cleanups you ran (what moved to the Trash, what a command removed, what was skipped and why) and folders that tend to grow, measured once a day without a full scan.
- **Breakdown** groups everything measured into areas labelled with the System Settings category they usually count toward, then lets you browse into any folder. "Not itemized" is the used space a scan can't attribute: the macOS volume, snapshots, protected folders, other users, and clone sharing.
- **Large & Old** lists files of 100 MB or more with last-changed and Spotlight last-opened dates.
- **Duplicates** confirms identical files of 20 MB or more in your own folders by content (SHA-256; files over 2 GB by sampled blocks) and counts APFS clones as freeing almost nothing.

macOS may ask to let Mac Pulse read Desktop, Documents, Downloads, and other apps’ data during the first scan. Mail, Messages, Safari, the Trash, and device backups need **Full Disk Access**; without it they are listed as not measured. Sizes are allocated bytes, so the totals can differ slightly from System Settings, which also counts snapshots and the system volume. `macpulse://storage/scan` opens the page and starts a scan.

### Cleaning up

Only a fixed list of regenerable locations in your home folder can be cleaned from Mac Pulse: Xcode DerivedData projects, build output inside projects (`build`/`DerivedData*`, `.build`, Rust `target`, Gradle `build`, `.xcresult` bundles), superseded device-support symbols, preview, playground and simulator caches, package-manager caches, app caches in folders named by bundle identifier, and logs. Cleanup is offered only for suggestions that are shown, so small amounts aren't pushed. Personal files, duplicates, downloads, AI models, app data, apps, and backups stay manual: Mac Pulse shows them and opens Finder, nothing more.

1. **Review Cleanup…** (everything offered) or a suggestion's **Move to Trash…** opens a review with two sections: what moves to the Trash, and what is deleted permanently. Each item shows its exact path, estimated size and what happens afterwards. Only folders that tools alone write to start ticked: Xcode's own DerivedData, simulator caches and most package-manager caches. Build folders inside your projects, device symbols, app caches and logs start unticked, and so does anything holding release files (app packages such as `.apk`, `.aab` and `.ipa`, Xcode archives, installers, signing keys, and compressed files in build folders), even when you review it alone. Permanent commands always start unticked.
2. Items are refused (and can't be selected) when the owning tool is running (for example Xcode or `xcodebuild` for build data, Simulator for simulator caches, the app for its cache, npm or Homebrew for theirs), when build data or logs changed in the last day (so active projects are protected), when a `KEEP` file is beside them or anywhere inside, when part of them can't be read, or when they are symbolic links, sit under a linked folder, are on another volume, are owned by another user, are locked in Finder, or can't be moved. Folders directly in your home folder, such as Documents, and anything in `Library` outside caches, logs and developer data are always refused.
3. After you confirm, every item is checked again immediately before it is acted on; anything that changed since the review is skipped. Folders go to the **Trash**, so they are recoverable until you empty it — Mac Pulse never empties the Trash.
4. **Cleanup commands** (`xcrun simctl --set testing delete all`, `--set previews delete all`, `delete unavailable`, `brew cleanup --prune=all`, `npm cache clean --force`, `uv cache clean`, `go clean -cache`) are permanent and skip the Trash. They are marked orange, start unticked, need a second confirmation that lists each location and estimate, run without a shell with fixed arguments, are found only in standard locations, and stop after 20 minutes or when you click Stop.

Space moved to the Trash is freed only when the Trash is emptied. APFS clones and hard links can free less than their listed size. Results and skipped items are recorded under **History** (stored in `~/Library/Application Support/Mac Pulse/storage-history.json`, readable only by you).

**How to read your Mac** explains the metrics and widget setup. **Settings** changes the requested app interval, menu bar visibility, alerts, and open-at-login; choices persist locally.

**Alerts.** While Mac Pulse is open (window closed is fine), it watches for:

| Alert | Raised when | Clears when |
| --- | --- | --- |
| CPU | Overall CPU averages at least 85% over a minute (75% or 95% in Settings) | The one-minute average falls 10 points below the threshold |
| Memory | macOS memory pressure is Elevated for 30 seconds, or High (immediately) | Pressure is Normal for 30 seconds |
| Heat | macOS thermal state is Serious or Critical | It stays below Serious for 30 seconds |
| Storage | Less than 10 GB available, counting purgeable space as Finder does (5, 20, or 50 GB in Settings); critical below a fifth of that | Available space is 1.5× the threshold |

Each new alert posts one notification. A kind does not notify again for 30 minutes unless it becomes critical. Click the notification to open the dashboard (Processes for CPU, memory, and heat; Storage for low storage). By default the menu bar item appears only while an alert is active. It shows the most important alert (for example `CPU 93%`), and its panel explains each alert, lists the top three processes, and links to the dashboard. While a CPU, memory, or heat alert is active, Mac Pulse samples processes about every 10 seconds even with the window closed, so it can show what is responsible. macOS exposes a thermal *category*, not temperatures or per-app energy, so "heat" means macOS-reported thermal pressure. macOS asks for notification permission on first launch.

Close the window to keep monitoring. Open it again from the Dock, from an alert, or from the menu bar (if set to Always). While the dashboard window is closed, minimized, or covered, Mac Pulse skips process enumeration and stops redrawing, which reduces its own CPU use; graph history keeps recording. Quit with **Command-Q** to stop app sampling. Turn on **Settings → Open at login** to monitor all the time; macOS may ask you to approve it under General → Login Items.

| Action | Shortcut |
| --- | --- |
| Pause/resume | Command-Shift-P |
| Settings | Command-comma |
| Quit | Command-Q |

## How the readings work

| Reading | Source and interpretation |
| --- | --- |
| Overall CPU | Deltas of Mach `HOST_CPU_LOAD_INFO` counters; all logical cores combined range from 0–100%. |
| Process CPU | `proc_pidinfo` task CPU deltas, converted from Mach ticks with the native timebase, divided by monotonic elapsed time. 100% means one logical core, so a process can exceed 100%. Start times detect reused PIDs. |
| Memory used | Anonymous/internal pages minus purgeable pages, plus wired and compressor pages, multiplied by the kernel page size. Reclaimable file cache is excluded. |
| Memory pressure | macOS `kern.memorystatus_vm_pressure_level`. Unavailable if the OS denies or does not provide it. |
| Process memory | Resident RAM, potentially including shared pages. Different from Activity Monitor's physical-footprint column; rows should not be summed to match system memory. |
| Swap | `vm.swapusage`; allocated swap may remain after pressure subsides. |
| Storage | Available = free + purgeable on the home volume (`volumeAvailableCapacityForImportantUsage`), matching Finder. Read every 30 seconds. Disk sizes use decimal units like Finder; memory uses binary units. |
| Thermal state / uptime | `ProcessInfo`; thermal state is a category, not a temperature sensor. Uptime includes time asleep, like the `uptime` command. |

Readings may differ from Activity Monitor due to sampling times, rounding, and definitions. Protected or exited processes are omitted and counted. Kernel-provided process names can be shortened. System CPU includes work from processes the app cannot inspect.

Live sampling uses platform APIs. The background audit runs `launchctl list` once per scan and reads local launch agent configurations, with no privileged helper. [Apple’s process CPU accounting implementation](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/bsd_kern.c)

## Architecture and privacy

`MacPulse/App` owns the SwiftUI window, menu bar, settings, and serial background sampling queue. The main thread publishes readings and renders views. CPU baselines restart after pause, interval changes, or wake. Chart history is limited to five minutes and 301 points, held in memory, and cleared on quit.

`MacPulse/Core` contains shared calculations and sampling, compiled into both targets. `MacPulse/Widget` independently samples aggregate statistics and provides one real timeline entry. This avoids shared files, App Groups, a running helper, and developer-account setup for local use.

The app is unsandboxed to inspect accessible processes. The sandboxed widget shows aggregate readings and links to the app for task details. Neither uses network access, root privileges, Accessibility access, or stored process logs. Full Disk Access is optional; Mac Pulse uses it to measure protected folders such as Mail and Messages, where it reads only sizes and dates. Scans never delete, move, or upload anything; only a cleanup you confirm moves items to the Trash or runs a listed cleanup command. WidgetKit manages its rendered snapshots separately.

## Known limitations

- With its window on Overview or Processes, Mac Pulse used about 6–11% of one core in tests on a busy Apple silicon Mac at the default 2-second interval, and about 60–70 MB of memory. With the window hidden it used under 2%. Close the window or choose a 5-second interval in Settings to reduce it. A storage scan uses several cores for a minute or so.
- Cleanup can't tell that a file is open if it hasn't changed in the last day. It does check whether the related app or tool is running.
- Release files are recognized by file type. A signed app or debug symbols (`.app`, `.dSYM`) in a build folder look the same as any other build output, so check folders you shipped from.
- Sizes are estimates. A cleanup command can remove more or less than shown; the results report what was measured afterwards.

## Development

The generated project is included. Open `MacPulse.xcodeproj` and select the **MacPulse** scheme, or:

```sh
# Build app + embedded widget without installing or launching.
./scripts/build.sh

# Metric checks and bounded, read-only live sampling checks.
./scripts/test.sh

# Check aggregate APIs with the widget's App Sandbox entitlement.
./scripts/test-widget-sandbox.sh

# UI tests of the Debug app (takes mouse and keyboard focus for about four minutes).
./scripts/test-ui.sh

# Walk through the app and capture screenshots (about seven minutes; takes focus).
./scripts/capture-screenshots.sh
```

Expected output includes `BUILD SUCCEEDED`, `PASS: 180 core checks`, a sandbox probe `PASS`, and `Executed 12 tests, with 1 test skipped and 0 failures`. Cleanup checks in both suites run only on disposable folders in the temporary directory with a fake Trash inside them. UI tests pass `-MacPulseStorageFixture <folder>` (Debug builds only; the Release binary contains none of this): the app then scans and cleans only that folder, uses a simulated process list (`-MacPulseFixtureRunning name,…`), runs no commands, and keeps settings in a separate `com.local.MacPulse.uitest` preferences suite cleared at each launch. The CPU check performs about 0.2 seconds of bounded work in the test process and compares with `getrusage`. The sandbox probe uses a temporary signed test app under `build/`. Neither controls other processes or replaces UI/widget-host validation.

Builds reuse `build/DerivedData-mac`. App output: `build/DerivedData-mac/Build/Products/Debug/Mac Pulse.app` (`CONFIGURATION=Release ./scripts/build.sh` builds the optimized copy that `run.sh` installs). Test output: `build/CoreChecks`. Both are ignored by Git.

`project.yml` is the configuration source. After changing target membership, build settings, or generated Info.plist values, regenerate with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
xcodegen generate
```

XcodeGen is only needed to regenerate the included project. Keep the configuration, generated plists/entitlements, and project together. Regenerate the code-drawn icon with:

```sh
swift scripts/make-icon.swift
```

Releases are signed with Developer ID, notarized and stapled by `scripts/release.sh` (see the comments at its top). To distribute your own build, choose your own bundle identifiers and signing team for **both** targets. Mac Pulse is not on the Mac App Store: the App Sandbox blocks the process list it depends on.

## Troubleshooting

| Symptom | Next step |
| --- | --- |
| Xcode tools error | Confirm full Xcode is selected with `xcode-select -p` and complete its setup. If needed: `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`. |
| App already running during install | Quit with Command-Q, then rerun `./scripts/run.sh`. |
| Widget missing | Open the installed copy, reopen Edit Widgets, and search again. Check `pluginkit -m -v -i com.local.MacPulse.Widget`. If necessary: `pluginkit -a "$HOME/Applications/Mac Pulse.app/Contents/PlugIns/MacPulseWidget.appex"`. If the host rejects ad hoc widget hosting, select your development team and sign both targets in Xcode. |
| Stale widget | Check its sample time. macOS controls refresh; click it for the live app. |
| Missing process or CPU dash | Wait for the next sample. New processes need a baseline; macOS restricts some processes. |
| High RAM percentage | Check pressure and responsiveness together. Normal pressure with high RAM use is expected. |

## Validation

| | Apple silicon | Intel |
| --- | --- | --- |
| macOS 27 | Used daily on a real Mac; all tests | Not tested |
| macOS 26 | All tests, on a virtual machine | Opens, shows live readings and quits, on a virtual machine; UI tests can't run there |
| macOS 15 | All tests, on a virtual machine | All tests, on a virtual machine |
| macOS 14 | Not tested; the app is built to support it | Not tested; the app is built to support it |

"All tests" means the core checks, the widget's sandbox check and the UI tests, run by [GitHub Actions](https://github.com/ZSturman/Mac-Pulse/actions) on every code change. A second workflow installs each release from the public download and from Homebrew on clean virtual machines, answers the first-open prompt, and opens it. Version 1.0.4 passed both ways on macOS 15 (Apple silicon and Intel) and macOS 26 (Apple silicon). The Intel macOS 26 machine doesn't show the prompt reliably, so its result isn't counted. Widgets have only been seen on macOS 27, and no real Intel Mac has been tested. Reports are welcome in [Issues](https://github.com/ZSturman/Mac-Pulse/issues).

Current evidence and remaining checks: [docs/NEXT_STEPS.md](docs/NEXT_STEPS.md). Screenshot instructions: [docs/images/README.md](docs/images/README.md).

## Original prototype

`main.py` and its pinned `psutil` requirement are preserved as historical reference. The native app is the primary startup path. Run the separate terminal prototype with:

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python main.py
```

It prints CPU/memory bars until Control-C and is not used by Mac Pulse.

## License

[MIT](LICENSE)
