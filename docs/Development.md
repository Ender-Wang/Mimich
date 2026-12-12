# Local development app

Debug builds are a separate **Immich Gallery Dev** application, with a blue/teal icon and a DEV badge. Release builds keep the public app's name, icon, and identity.

The Dev app has its own bundle identifier (`dev.igol.ImmichGallery.Dev`), sandbox container, preferences, Keychain service, App Group, widget extension, File Provider extension (`dev.igol.ImmichGallery.Dev.FileProvider`, which accepts Finder keys only from the Dev app), `immichgallery-dev` URL scheme, and Crosslink scheme `immich-crosslink-dev` (it never registers or announces the public `immich-crosslink`). It does not migrate credentials from the public app. Sparkle updates are disabled in Dev so a published release cannot replace the local build.

## Build and install

Run from the repository root:

```sh
python3 scripts/dev-app.py
```

This builds Debug, validates the main, widget and File Provider identifiers (and the File Provider's signed App Group), signs using a local Developer ID Application identity, and installs `/Applications/Immich Gallery Dev.app`. A previous Dev process is stopped only after a successful build and staging copy. Accounts and preferences stay in Dev's separate container and Keychain. The public app is never replaced or stopped. A signing identity is required so rebuilds keep a stable code-signing identity for Keychain access.

The first login defaults to `https://demo.immich.app`. Use the public demo account, `demo@immich.app` / `demo`. Test only read operations on the public demo. A private development server can be selected in Dev without changing the daily-use application's account.

## Automatic local updates

```sh
python3 scripts/dev-app.py --install-watcher
```

This starts a detached watcher for this checkout using the development session’s existing filesystem access. The regular build/install command also starts it if needed. After source changes have settled for five seconds, it builds and replaces the Dev app. If Dev was running, it is reopened; a closed Dev app stays closed. Build failures preserve the installed version and are retried after another source change. The watcher keeps running when Dev closes. After rebooting the Mac, run the build/install command once to start it again. Keep this checkout mounted and Xcode plus the signing certificate available. No login agent or additional disk privacy permission is required.

Logs, update locks, the watcher PID, and the installed-source stamp are under `build/development/`, ignored by Git. To stop automatic updates:

```sh
python3 scripts/dev-app.py --stop-watcher
```

Use only one source watcher per installed Dev app. Re-run the install command if this checkout moves. Agents must run the install command after code changes, even when the watcher is enabled, to confirm the final build is available before handing back.

## Verification

Run `python3 Tests/DevelopmentAppChecks.py` for offline source-watcher, process-isolation and Dev/Release File Provider identity checks, plus the normal integration and localization checks.

Debug builds record tab changes, Search expansion, and viewer presentation in the macOS unified log. Set `MIMMICH_TRACE_LAYOUT=1` in the Xcode scheme’s Run environment to include view frames. Watch the trace while reproducing a layout issue:

```sh
log stream --style compact --predicate 'subsystem == "dev.igol.Mimmich" AND category == "Layout" AND process == "Mimmich"'
```

Frame coordinates are reported in points relative to the window content. Filter on `eventMessage CONTAINS "chromePush"` to follow a tab change by its window and push ID. Each push logs the source and destination tabs, the start of motion, the outcome, and geometry changes for the toolbar controls, grouping row, and date markers. The native toolbar sample identifies missing slots and includes a layer displacement when AppKit exposes one. Native samples run about every 25 ms during the push, log changes only, and collect the final layout after settling. The trace contains control names and state flags. It excludes asset identifiers, account details, and search text.

Set `MIMMICH_TRACE_UI=1` in the Xcode scheme’s Run environment for a more detailed local Debug trace. Add `category == "UITrace"` to the log filter in place of `category == "Layout"` to watch input, control actions, and idle snapshots. Scroll input is recorded as a single burst with total movement and momentum. Idle snapshots record changes to visible accessibility roles, frames, and enabled, selected, or focused states. A `limited=true` entry indicates the snapshot reached its discovery limit. Known Mimmich controls use fixed names. Labels, field values, file paths, and typed characters are excluded.

For a media performance comparison, run the Debug app with `MIMMICH_TRACE_PERF=1`, `MIMMICH_TRACE_UI=0`, and view-frame tracing disabled. Run without the debugger when measuring frame cadence. Filter the unified log on the `Performance` category.

```sh
log stream --style compact --predicate 'subsystem == "dev.igol.Mimmich" AND category == "Performance"'
```

Use the same window size, grouping, thumbnail size, and scroll path for both passes. Start with an unvisited date range, then repeat it. For a tab push, compare first entry and re-entry with the same viewport. The thumbnail counts distinguish decoded RAM hits from pipeline deliveries. Pipeline deliveries may use the HTTP cache. A request can outlast its measured interaction, so delivery counts may be lower than requests. There is no need to purge saved media.

Each measured grid scroll or tab push emits one summary. Compare `callbackGap` p95 and max, `lateCallbacks`, `memoryDelivery`, `pipelineDelivery`, and main-actor `sectionCommit` time and item count. `motionStartMs` measures layout preparation before a push. Display-link callback gaps indicate main-run-loop cadence. Use a compositor trace to confirm missed on-screen frames.

For a viewport-prefetch A/B run, set `MIMMICH_VIEWPORT_PREFETCH=0` in one Debug launch and use the default in the other. Compare equivalent first visits to a date range and repeat at the same scroll speed. `prefetchDelivered` counts speculative completions during the sample. Photos and Videos look ahead by up to two rows and 24 thumbnails from already loaded metadata. Prefetch uses one spare grid slot per session, leaves capacity for visible requests, and pauses during tab pushes.

For tab pushes, `destinationMountMs` and `destinationLayoutMs` measure from the navigation request to the destination's appearance callback and first window-sized layout respectively. Match `albumCovers` to the push by `trace`. It records memory and pipeline delivery for covers requested during the push, including covers that arrive after the motion ends.

Browsing thumbnails share one Nuke pipeline for grids, browse cards, album covers, person thumbnails, map pins, and filmstrips. Grid and card renditions use their displayed size in backing pixels. Full-size viewer and editor imagery uses its own path. For a Debug comparison, set `MIMMICH_DISPLAY_IMAGE_PIPELINE=imageIO` for one launch and leave it unset for Nuke in the other. Both use the same authenticated Immich transport, target decode size, and shared 128 MiB decoded display-cache budget per media pipeline. Match `imageMemory` and `timelineMemory` by `trace`. The timeline samples at scroll start, end, and after one quiet second report process footprint, heap and graphics memory, decoded-cache occupancy and cumulative evictions, explicit cache invalidations, HTTP memory-cache bytes, and each timeline's retained sections, rows, and index entries. Row bytes cover only inline storage. The held-image fields estimate the bitmap bytes referenced by views and can count the same bitmap more than once. `stillOriginalRequests` counts attempts through the still-image original path, including responses served by the HTTP cache.

The same Debug setting records `routeMemory` for tab pushes and `surfaceMemory` for viewer, player, and inspector lifecycle events. Join `mediaOwners` and `modelOwners` by `trace`, `window`, and `phase`. `mediaOwners` includes the legacy decoded cache used for detail images, ThumbHash placeholders, inactive account transport caches, and bitmap references held by view state, including offscreen state. `modelOwners` includes the current window's other grid models, retained map data, and transfer activity. View references can share bitmaps with one another and with a cache, so their byte counts overlap. The operating system footprint and VM ledgers are separate measurements. The trace contains counts and sizes and omits asset identifiers and account details.

Enable `MIMMICH_TRACE_FOCUS=1` alongside `MIMMICH_TRACE_PERF=1` for focused diagnostics. For a Map memory capture, let Map load, switch to Library, and leave it open for three seconds. `mapVM` records the transition and subsequent memory samples, including the kernel's graphics and media ledger counters. `mapCanvas` marks view appearance, disappearance, and marker and cluster publication. In separate fresh launches, use `MIMMICH_TRACE_MAP_BASE_ONLY=1` to hide the cluster annotations and heatmap, or `MIMMICH_TRACE_MAP_PLACEHOLDER=1` to replace the live MapKit canvas. The surrounding page and navigation remain available in either run.

For a Photos scroll capture, repeat the same path at the same window size and speed. `photosScrollFocus` summarizes geometry callbacks, visibility changes, and final bitmap assignments. It includes the synchronous app work recorded between the callbacks with the largest gap. It cannot time SwiftUI layout or GPU composition. Its pipeline timings are process-wide and include prefetch and transport cache hits. In separate launches, `MIMMICH_TRACE_PHOTOS_NO_FADE=1` isolates thumbnail fades and `MIMMICH_TRACE_PHOTOS_FIXED_CHROME=1` isolates scroll-driven toolbar docking. The standard behavior is active with both variables unset.

Finder access (see [FileProvider.md](FileProvider.md)) in Dev appears as its own Finder location and creates an “Immich Gallery Dev Finder” API key on the server it is turned on for. Don't turn it on for the public demo: its write operations are off limits. Build copies of the app under `build/` register their extensions with macOS too; delete side builds when done and check `pluginkit -m -A -v -i dev.igol.ImmichGallery.Dev.FileProvider` lists only `/Applications`. The installed Debug bundle and embedded widget are checked before each replacement; the installer refuses a destination with a different bundle identifier.
