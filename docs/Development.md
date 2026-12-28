# Local development app

Debug and Release use the same **Mimich** name and icon. The widget and Finder extension inherit the app’s display name in both configurations.

Release uses `io.github.ender-wang.mimich` and the `mimich://` widget scheme. Both configurations append `.Widget` and `.FileProvider` to their own app ID for the extensions. To change an identifier, edit `MIMICH_APP_BUNDLE_ID` in the project build settings. The app, both extensions and the App Group derive their values from it.

The first build with the new identifiers starts with separate local data. Sign in again and reconfigure widgets and Finder access as needed. If an older build occupies `/Applications/Mimich.app`, move it aside before running the development installer.

The Debug build has its own bundle identifier (`io.github.ender-wang.mimich.dev`), sandbox container, preferences, Keychain service, App Group, widget extension, and File Provider extension (`io.github.ender-wang.mimich.dev.FileProvider`). It registers `mimich-dev` and `immich-crosslink-dev` and keeps its credentials separate from Release. Sparkle updates are disabled in Debug so a published release cannot replace the local build.

## Sign Debug builds in Xcode

With “Sign to Run Locally”, macOS ties Keychain approval to a particular build. To keep a stable identity across rebuilds, use an Apple Development certificate installed on this Mac. Create `Config/DebugSigning.local.xcconfig` with the team ID from Xcode’s Apple Accounts settings.

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
CODE_SIGN_IDENTITY = Apple Development
```

Git ignores this file. The app, widget and Finder extension share these settings in Debug only. Without the file, Xcode uses ad hoc signing.

The first signed launch may ask for access to an existing Keychain item. Choose **Always Allow** for your trusted local build to remember the approval. Signing adds the team prefix to the widget and Finder App Group, so their shared data may need to refresh.

## Build and install

Run from the repository root:

```sh
python3 scripts/dev-app.py
```

This builds Debug, validates the app and extension names and identifiers, checks the File Provider's signed App Group, and installs `/Applications/Mimich.app`. A local Developer ID Application identity keeps code signing stable for Keychain access. The installer stops a running Debug build only after a successful build and staging copy. It refuses to replace an app with a different bundle identifier at the destination.

The first login defaults to `https://demo.immich.app`. Use the public demo account, `demo@immich.app` / `demo`. Test only read operations on the public demo. You can select a private server in Debug without changing the Release account.

## Automatic local updates

```sh
python3 scripts/dev-app.py --install-watcher
```

This starts a detached watcher for this checkout using the development session’s existing filesystem access. The regular build/install command also starts it if needed. After source changes have settled for five seconds, it updates the Debug build and reopens it if it was running. Build failures preserve the installed version and are retried after another source change. The watcher keeps running when Mimich closes. After rebooting the Mac, run the build/install command once to start it again. Keep this checkout mounted and Xcode plus the signing certificate available. No login agent or additional disk privacy permission is required.

Logs, update locks, the watcher PID, and the installed-source stamp are under `build/development/`, ignored by Git. To stop automatic updates:

```sh
python3 scripts/dev-app.py --stop-watcher
```

Use only one source watcher per installed Debug build. Re-run the install command if this checkout moves. Agents must run the install command after code changes, even when the watcher is enabled, to confirm the final build is available before handing back.

## Verification

To diagnose place lookup failures in a Debug build, set `MIMICH_TRACE_PHOTON=1` in the Xcode scheme’s Run environment and filter for the `Photon` category. Logs include only the source and a fixed failure reason or network error code. Place sync logs the first failure in a retry sequence. Successful requests, empty results and cancellations stay silent.

Run `python3 Tests/DevelopmentAppChecks.py` to check source watching, process isolation, display names and File Provider identities in Debug and Release. Also run the normal integration and localization checks.

Set `MIMICH_TRACE_LAYOUT=1` in the Xcode scheme’s Run environment to record tab changes, Search expansion, viewer presentation and view frames in the macOS unified log during a Debug run. Watch the trace while reproducing a layout issue.

```sh
log stream --style compact --predicate 'subsystem == "io.github.ender-wang.Mimich" AND category == "Layout" AND process == "Mimich"'
```

Frame coordinates are reported in points relative to the window content. Filter on `eventMessage CONTAINS "chromePush"` to follow a tab change by its window and push ID. Each push logs the source and destination tabs, the start of motion, the outcome, and geometry changes for the toolbar controls, grouping row, and date markers. The native toolbar sample identifies missing slots and includes a layer displacement when AppKit exposes one. Native samples run about every 25 ms during the push, log changes only, and collect the final layout after settling. The trace contains control names and state flags. It excludes asset identifiers, account details, and search text.

Set `MIMICH_TRACE_UI=1` in the Xcode scheme’s Run environment for a more detailed local Debug trace. Add `category == "UITrace"` to the log filter in place of `category == "Layout"` to watch input, control actions, and idle snapshots. Scroll input is recorded as a single burst with total movement and momentum. Idle snapshots record changes to visible accessibility roles, frames, and enabled, selected, or focused states. A `limited=true` entry indicates the snapshot reached its discovery limit. Known Mimich controls use fixed names. Labels, field values, file paths, and typed characters are excluded.

For a media performance comparison, run the Debug app with `MIMICH_TRACE_PERF=1`, `MIMICH_TRACE_UI=0`, and view-frame tracing disabled. Run without the debugger when measuring frame cadence. Filter the unified log on the `Performance` category.

```sh
log stream --style compact --predicate 'subsystem == "io.github.ender-wang.Mimich" AND category == "Performance"'
```

Use the same window size, grouping, thumbnail size, and scroll path for both passes. Start with an unvisited date range, then repeat it. For a tab push, compare first entry and re-entry with the same viewport. The thumbnail counts distinguish decoded RAM hits from pipeline deliveries. Pipeline deliveries may use the HTTP cache. A request can outlast its measured interaction, so delivery counts may be lower than requests. There is no need to purge saved media.

Each measured grid scroll or tab push emits one summary. Compare `callbackGap` p95 and max, `lateCallbacks`, `memoryDelivery`, `pipelineDelivery`, and main-actor `sectionCommit` time and item count. `motionStartMs` measures layout preparation before a push. Display-link callback gaps indicate main-run-loop cadence. Use a compositor trace to confirm missed on-screen frames.

For a viewport-prefetch A/B run, set `MIMICH_VIEWPORT_PREFETCH=0` in one Debug launch and use the default in the other. Compare equivalent first visits to a date range and repeat at the same scroll speed. `prefetchDelivered` counts speculative completions during the sample. Photos and Videos look ahead by up to two rows and 24 thumbnails from already loaded metadata. Prefetch uses one spare grid slot per session, leaves capacity for visible requests, and pauses during tab pushes.

For tab pushes, `destinationMountMs` and `destinationLayoutMs` measure from the navigation request to the destination's appearance callback and first window-sized layout respectively. Match `albumCovers` to the push by `trace`. It records memory and pipeline delivery for covers requested during the push, including covers that arrive after the motion ends.

Browsing thumbnails share one Nuke pipeline for grids, browse cards, album covers, person thumbnails, map pins, and filmstrips. Grid and card renditions use their displayed size in backing pixels. Full-size viewer and editor imagery uses its own path. For a Debug comparison, set `MIMICH_DISPLAY_IMAGE_PIPELINE=imageIO` for one launch and leave it unset for Nuke in the other. Both use the same authenticated Immich transport, target decode size, and shared 128 MiB decoded display-cache budget per media pipeline. Match `imageMemory` and `timelineMemory` by `trace`. The timeline samples at scroll start, end, and after one quiet second report process footprint, heap and graphics memory, decoded-cache occupancy and cumulative evictions, explicit cache invalidations, HTTP memory-cache bytes, and each timeline's retained sections, rows, and index entries. Row bytes cover only inline storage. The held-image fields estimate the bitmap bytes referenced by views and can count the same bitmap more than once. `stillOriginalRequests` counts attempts through the still-image original path, including responses served by the HTTP cache.

The same Debug setting records `routeMemory` for tab pushes and `surfaceMemory` for viewer, player, and inspector lifecycle events. Join `mediaOwners` and `modelOwners` by `trace`, `window`, and `phase`. `mediaOwners` includes the legacy decoded cache used for detail images, ThumbHash placeholders, inactive account transport caches, and bitmap references held by view state, including offscreen state. `modelOwners` includes the current window's other grid models, retained map data, and transfer activity. View references can share bitmaps with one another and with a cache, so their byte counts overlap. The operating system footprint and VM ledgers are separate measurements. The trace contains counts and sizes and omits asset identifiers and account details.

Enable `MIMICH_TRACE_FOCUS=1` alongside `MIMICH_TRACE_PERF=1` for focused diagnostics. For a Map memory capture, let Map load, switch to Library, and leave it open for three seconds. `mapVM` records the transition and subsequent memory samples, including the kernel's graphics and media ledger counters. `mapCanvas` marks view appearance, disappearance, and marker and cluster publication. In separate fresh launches, use `MIMICH_TRACE_MAP_BASE_ONLY=1` to hide the cluster annotations and heatmap, or `MIMICH_TRACE_MAP_PLACEHOLDER=1` to replace the live MapKit canvas. The surrounding page and navigation remain available in either run.

For a Photos scroll capture, repeat the same path at the same window size and speed. `photosScrollFocus` summarizes geometry callbacks, visibility changes, and final bitmap assignments. It includes the synchronous app work recorded between the callbacks with the largest gap. It cannot time SwiftUI layout or GPU composition. Its pipeline timings are process-wide and include prefetch and transport cache hits. In separate launches, `MIMICH_TRACE_PHOTOS_NO_FADE=1` isolates thumbnail fades and `MIMICH_TRACE_PHOTOS_FIXED_CHROME=1` isolates scroll-driven toolbar docking. The standard behavior is active with both variables unset.

The Debug build registers its own [Finder location](FileProvider.md) and names new API keys “Mimich Finder” followed by the Mac’s name when available. Leave Finder access off for the public demo because it requires write permissions. Build copies under `build/` register their extensions with macOS too. Remove side builds when done and check that `pluginkit -m -A -v -i io.github.ender-wang.mimich.dev.FileProvider` lists only `/Applications`.
