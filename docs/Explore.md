# Explore implementation and review verification

## Map stability

The map uses an explicit camera position and fits the original markers once on the first nonempty load, unless the user has already moved the map. Reclustering and filter changes preserve the camera. This avoids a feedback loop between automatic framing and viewport-dependent clusters. Grid steps change only at power-of-two zoom boundaries, so groups can be coarser than before; sorted asset IDs provide stable annotation identities and cover photos. Unchanged cluster results do not replace map content.

`Tests/ExploreChecks.swift` covers small camera-span changes, reordered markers, identity across zoom levels, and initial bounds for empty, invalid, single-location and date-line data. Visual confirmation of issue #3 is left to the maintainer in the installed Dev app.

Targets Immich v3.3.5 and macOS 26. This review pass never launched the app, read Keychain credentials, contacted the user's server, used a live demo session, or pushed the branch.

## Review findings

| Finding | Result |
| --- | --- |
| 1 | Fixed. Ordinary media keeps its original client and disk cache; pipeline creation no longer purges it. Per-ID eviction covers thumbnail, preview, fullsize and original requests. Move-to-locked repeats eviction after two seconds; revision checks also reject and purge requests completing after eviction. Locked Folder owns one ephemeral client per appearance with matching User-Agent, connection limit and timeout, invalidated when done. |
| 2 | Fixed. Memories sends `for` for today's date. The v3.3.5 OpenAPI and `MemorySearchDto` require an ISO **date**, so this uses YYYY-MM-DD rather than the review's suggested full timestamp. |
| 3 | Fixed. Include Archived sends `isArchived=true`; disabling it omits the parameter. |
| 4 | Fixed. Duplicate additions and not-found removals succeed. Permission/unknown failures still surface. The grid refreshes after partial failures too. |
| 5 | Fixed. Map cluster navigation now uses timeline buckets with a compact bounding-box source, no per-asset detail requests or ID-array hashing. Bounding boxes use `west,south,east,north`. Favorite, archive and partner filters carry through. Date limits filter months before fetching and assets inside fetched months because these timeline endpoints have no date-range parameters. |
| 6 | Fixed. Lock returns early unless unlocked. Locked views clear their own state and never purge the shared image cache. Pending unlocks use a generation check to relock if the view left. |
| 7 | Fixed. API-key users have no Locked Folder sidebar item, and a directly restored route explains the session-login requirement. The API method also rejects API-key PIN setup before issuing a request. |
| 8 | Fixed. Auth status decodes `pinExpiresAt`; unlocking schedules automatic locking at that deadline, with a conservative 15-minute fallback. Media 401/403 responses clear the locked UI and explain that access expired. |
| 9 | Fixed. Delete Memory uses a confirmation and says photos are kept. |
| 10 | Fixed. Tag timeline queries omit visibility so archived tagged photos are included. |
| 11 | Fixed. Move to Locked Folder is available in the grid context menu, Image menu and viewer context menu. The locked viewer and its toolbar menu offer removal, as does the locked grid context menu. |
| 12 | Fixed. Tags form a disclosure tree using parent IDs. The editor accepts only #RRGGBB or empty, matching rendering. |
| 13 | Fixed. On-this-day titles use localized singular/plural years-ago strings. Load More is hidden until an initial batch has loaded and is disabled while loading. |
| 14 | Fixed. Locked metadata filtering remains. Counts use visible appended items; pages containing only locked results or empty pages with a continuation advance without depending on a visible cell. |

The session caches tags and preferences outside context menus and refreshes them after tag edits. Map date controls live in a popover, and the map reclusters after the initial markers load.

## Memories

The Photos and Library rows, the Memories grid and widget links use the [inline asset viewer](Viewer.md). Its filmstrip follows the memory’s order and skips locked, hidden and trashed items. Photos advance at the account’s memory duration. Videos advance when playback ends. Space pauses or resumes, and Back or Escape returns to the source page. The More menu lets you save a memory on supported servers or remove an item from the memory while keeping it in the library.

## Grid tag actions

The grid's Tags menu offers Add Tag… and Remove Tag… commands. Each opens a searchable list of full tag paths for the photos captured when the command was chosen. The sheet stays open and reports failures; affected grids refresh after partial failures too. Tag rows and their actions are no longer materialized as nested context-menu items. A sample of the installed Dev app captured the slow path inside `ContextMenuResponder.items` and the tag `ForEach` before the root menu appeared.

`Tests/ExploreTagPickerChecks.swift` covers search by full path, case and accents, whitespace, empty results, and a source guard against rebuilding the tag catalog in the context menu. The integration runner includes this check and the deferred-menu regression. The maintainer confirmed responsive context menus in the updated Dev app. Tag mutations remain unverified interactively; no demo-server writes are used by these checks.

## Photon place names

Mimich uses Immich’s location metadata by default. To enable Photon for the current account, turn on **Use Photon for Place Names** in **Settings → Connections → Maps & Places**. Turning it off stops viewer and map lookups and hides the Photon controls. Turning it back on restores the account’s saved server, language and map preferences.

To use a custom server, enter its base URL. **Test & Save** checks a fixed sample near the Eiffel Tower. An empty set of matches is valid for a regional server. On failure the previous settings remain active. **Reset to Default** restores public Photon and turns off automatic map lookups. It keeps your saved language choices.

When the active account uses an HTTP CONNECT or SOCKS5 proxy, all Photon requests use it, including **Test & Save** and follow-up lookups for local names and parks. If the proxy fails, Mimich never retries directly. Use an HTTPS hostname for a custom server in this mode. HTTP, IP addresses and localhost are blocked because macOS can bypass the proxy.

Open a photo or video from the timeline to see its saved place above the date, even offline. Info uses the same result for the full address. A cache hit appears directly. During a live lookup, the viewer shows Immich’s city or “Locating…”. A newly resolved name rolls into that line while the date stays still. With Reduce Motion, the name fades in. If there’s no match, the viewer keeps the city or shows “Location unavailable”. Assets without a city or coordinates show the date alone.

**Place-name Language** defaults to English. Click the language to search by name. Choose **Add Country** to use local names for the entire address in that country. Choose **Default** in a country’s menu to remove the override. Language changes save immediately for the active account. When a country is unknown, Photon can identify it before a second request for local names.

Public Photon receives coordinates rounded to four decimal places when you open an eligible asset or explicitly request a Map lookup. Custom instances receive exact coordinates. Automatic Map lookups require a custom server and a separate opt-in. These settings leave Immich’s map tiles unchanged.

Requests omit photos, asset identifiers and Immich credentials. Mimich rejects cross-origin redirects and keeps using Immich labels on failure. Public results stay in memory. Scrolling the timeline, browsing Places, searching and refreshing offline photos do not trigger lookups. Hidden, locked and trashed assets and slideshow playback skip viewer lookups.

### Place Cache

With a custom Photon server, choose **Settings → Storage → Place Cache → Sync Now** to look up all indexed library assets with GPS. Turn on **Automatically Cache Place Names** to include newly indexed photos and videos on future passes. Both options send exact coordinates to that server. Switching servers requires a fresh opt-in. Pause and resume independently of Keep Offline.

Photos and videos at the same coordinates share a name for each server and language within an account. Choosing **Local** for Japan only changes lookups for Japan. Switching back reuses the earlier language when available. You can quit during a sync. Mimich reads saved names in place and resumes unfinished work on relaunch if sync is enabled and unpaused. No library rebuild is needed.

Mimich keeps the last successful name available offline. After 90 days it becomes due for refresh on the next automatic or manual pass. A failed or empty lookup leaves the saved name in place. Empty results wait 24 hours before another sync attempt.

Choose **Rebuild Place Cache** to apply the latest rules to every indexed GPS location now, including older names and previous **No Match** results. Mimich sends each distinct location to your custom Photon server using your current language settings. You can pause and resume, even after quitting. Existing names stay visible until replacements arrive. Manual corrections, library details and cached media stay intact.

The bar counts checked GPS assets, including shared coordinates and empty matches. Resolved includes saved names that are due for refresh. There’s no entry limit. Places, Map and Search cards reuse saved city names. Places can match either a saved name or the original Immich name. Opening a city still uses Immich’s original query.

**Clear Cached Details and Places** in Storage pauses place sync and removes saved labels and asset details. It leaves media files intact.

### Adjust a place name

Mimich checks up to five results for a named landmark, even when Photon lists a business first. A museum can take precedence over a nearby café, and an airport terminal can take precedence over the airport. Mimich also recognizes places of worship, historic sites, botanical gardens, national parks, beaches, resorts and other destinations. It prefers the smallest qualifying area containing the capture. These mapped boundaries are approximate.

Your custom server can supply up to five more candidates in a filtered lookup. If that lookup fails, Mimich keeps the best result from the first response. A shopping complex can supply the name when the server has no listing for a venue inside it.

With a custom Photon server enabled, open **Info → Adjust Place Name…** under the map. For a group, select indexed photos and videos with GPS and choose **Image → Adjust Place Name…** or right-click and choose **Edit → Adjust Place Name…**. Review the thumbnails and count before applying. Every selected item needs indexed coordinates.

The picker requests up to five fresh suggestions from your custom server. For a batch it uses the capture nearest the selection’s center. Search sends the text you submit and that reference location to the same server. The alternatives disappear when you close the sheet. Only the chosen name and address are saved for each selected item on this Mac. The GPS coordinates, Immich metadata, city grouping and other photos at the same location stay unchanged.

Choose **Reset to Automatic** to remove a correction, including offline. Corrections survive automatic refreshes, index rebuilds and **Clear Cached Details and Places**. They stop applying when an item’s coordinates change. Removing the account’s offline authorization deletes its corrections.

Once coverage is complete, **Sync Now** also rechecks results classified as general areas. Choose **Rebuild Place Cache** to include previously accepted landmarks and older names without a classification, or use the picker to correct one name immediately.

## Local storage

Open **Settings → Storage** to see how much space Mimich uses across accounts. Hover over a segment or focus its label for the size and percentage. Click the segment or label to jump to the corresponding section. Its heading lights up briefly, which helps distinguish **Offline Access** and **Other** when both fit at the bottom of the window.

The **Library Index** total already includes asset details and cached place names. **Other** includes manual place corrections, widgets, Finder data and remaining app support files. Cache actions apply to the current account.

## Privacy and limits

Ordinary media uses the existing 4 GB HTTP disk cache and 512 MB decoded-image cache. Locked media uses only the view's ephemeral session and SwiftUI image state. Per-ID eviction removes ordinary cached media when moving it into Locked Folder, including stale in-flight completions. Other cached assets are retained.

Touch ID unlocking is described in [MacIntegration.md](MacIntegration.md#locked-folder). Locked videos and Live Photos still use preview images. The map grid represents the cluster's geographic bounds, so co-located photos inside those bounds can also appear. Date-filtered timeline counts for boundary months become exact as those buckets load.

## Source evidence

- [Immich v3.3.5 OpenAPI](https://raw.githubusercontent.com/immich-app/immich/v3.3.5/open-api/immich-openapi-specs.json): timeline bbox syntax and supported parameters, memories `for` date format, optional auth PIN expiry, tag bulk results.
- [Memory DTO](https://github.com/immich-app/immich/blob/v3.3.5/server/src/dtos/memory.dto.ts): `for: isoDateToDate.optional()`.
- [Memory repository](https://github.com/immich-app/immich/blob/v3.3.5/server/src/repositories/memory.repository.ts): `for` limits showAt/hideAt.
- [Map repository](https://github.com/immich-app/immich/blob/v3.3.5/server/src/repositories/map.repository.ts): `isArchived=true` includes timeline/archive; absent/false selects timeline.

No finding was rejected. Finding 2 follows the versioned contract's date-only representation.

## Verification

```
xcodebuild -project Mimich.xcodeproj -scheme Mimich -configuration Debug -derivedDataPath build/DerivedData build

swiftc -parse-as-library Mimich/API/ImmichClient.swift Mimich/API/ImmichClient+Explore.swift Mimich/API/Models.swift Mimich/API/Models+Explore.swift Mimich/Support/ImagePipeline.swift Mimich/App/ExploreClustering.swift Mimich/App/ExploreFolders.swift Tests/ExploreChecks.swift -o build/explore/review-checks
build/explore/review-checks
```

Build succeeded with no Swift compiler warnings. Xcode emits its existing AppIntents metadata-extraction warning because there is no AppIntents.framework dependency.

Standalone checks run production client/model/cache code with a URLProtocol stub, without live requests. They cover memory/archive query parameters, optional PIN expiry, API-key PIN rejection before transport, idempotent bulk-tag outcomes, hierarchy, bbox/date/month filtering, private-client configuration, selective HTTP/decoded cache eviction, and rejection of in-flight image responses invalidated during transport. Existing checks cover preferences, folder deduplication, 50,000-marker clustering and the date line.

UI interaction, real PIN setup/unlock/expiry and live asset mutations remain unverified. No shared demo data or settings were changed.

## Shared files changed in this review pass

- API/ImmichClient.swift: optional timeline bbox and parameter encoding.
- App/AssetGridModel.swift: tag/map timeline routing, local date bounds, continuation after filtered pages, shared move-to-locked action.
- App/AppModel.swift: session tag/preference cache and bootstrap load.
- App/MimichApp.swift: Image menu move action.
- Views/Viewer/AssetViewer.swift: viewer context-menu move action.
- Support/ImagePipeline.swift: restore ordinary cache and add selective eviction with in-flight protection.

MainView, AssetGridView, AssetInspector and Models.swift were not changed by this review pass. Remaining changes are confined to Explore files, these checks and this document. Local build products and logs are ignored and excluded from the commit.
