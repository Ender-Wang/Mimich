#!/usr/bin/env python3
"""Compile/run offline integration regressions without starting Mimich.
All clients use URLProtocol fixtures; credential access uses in-memory stubs.
"""
from pathlib import Path
import os
import subprocess
import concurrent.futures

repo = Path(__file__).resolve().parent.parent
out = repo / 'build/integration-checks'
out.mkdir(parents=True, exist_ok=True)
api = sorted(str(p.relative_to(repo)) for p in (repo / 'Mimich/API').glob('*.swift'))
models = [f'Mimich/API/{s}.swift' for s in ['Models', 'Models+Albums', 'Models+Assets', 'Models+People']]
app = lambda s: f'Mimich/App/{s}.swift'
support = lambda s: f'Mimich/Support/{s}.swift'
index_store = [app('LibraryIndexStore'), support('TransferLimit')]
hover = ['Mimich/Views/MimichControlStyle.swift', 'Mimich/Views/MimichHoverReveal.swift']
cases = {
    'photon': [f'Mimich/API/Photon{name}.swift' for name in ('Endpoint', 'PlaceLookup', 'Response')] + ['Tests/PhotonChecks.swift'],
    'storage-sizes': ['Shared/ImmichByteCount.swift', 'Tests/ImmichByteCountChecks.swift'],
    'storage-overview': [app('StorageFootprint'), 'Tests/StorageFootprintChecks.swift'],
    'password-banner': api + ['Tests/PasswordBannerChecks.swift'],
    'metadata-state': models + ['Mimich/API/Models+Metadata.swift', app('MetadataState'), 'scripts/verify-metadata-state.swift'],
    'admin-refresh': models + ['Mimich/API/Models+Admin.swift', 'Mimich/API/ImmichClient+Admin.swift', app('AdminModel'), 'scripts/check-admin-refresh.swift'],
    'browse-position': hover + ['Mimich/Views/BrowsePosition.swift', 'Mimich/Views/BrowseList.swift', 'Tests/BrowsePositionChecks.swift'],
    'collection-crossfade': ['Mimich/Views/MimichCollectionCrossfade.swift', 'Tests/CollectionCrossfadeChecks.swift'],
    'paging-and-services': api + ['Mimich/Views/BrowsePosition.swift', app('LibraryIndex'), app('PlaceSync'), *index_store, app('ManagedMediaStore'), app('ManagedMediaSync'), app('LibraryIndexSync'), app('LibraryCollections'), app('CatalogBrowser'), app('OfflineMaps')] + [app(s) for s in [
        'WindowBrowsing', 'AlbumsArrangement', 'PeopleArrangement', 'PlacesArrangement', 'SharedLinksArrangement', 'GridShow',
        'DownloadQueue', 'DownloadDelivery', 'DownloadPartial',
        'DuplicatesArrangement', 'ExploreClustering', 'AppModel', 'AssetGridModel', 'MemoryPlayback', 'GridArrangement', 'TimelineGrouping', 'AlbumsActions', 'LockedFolderMedia', 'LockedFolderTouchID', 'MetadataState', 'SharingModel', 'UploadQueue', 'FinderAccessModel']] + [support('MediaQuality'), support('ImagePipeline'), support('Formatters'), 'FileProviderShared/FinderAccessShared.swift', 'Mimich/Views/MimichPerformanceTrace.swift', 'scripts/check-search-paging.swift'],
    'managed-media-sync': api + [*index_store, support('MediaQuality'), app('ManagedMediaStore'), app('ManagedMediaSync'), 'Tests/MediaFixture.swift', 'Tests/ManagedMediaSyncChecks.swift'],
    'managed-media': [*index_store, support('MediaQuality'), app('ManagedMediaStore'), 'Tests/ManagedMediaChecks.swift'],
    'downloads': api + [*index_store, support('MediaQuality'), app('ManagedMediaStore'),
                        app('DownloadDelivery'), app('DownloadPartial'), app('DownloadQueue'), 'Tests/MediaFixture.swift', 'Tests/DownloadChecks.swift'],
    'library-index': [*index_store, 'Tests/LibraryIndexChecks.swift'],
    'offline-maps': [*index_store, app('OfflineMaps'), 'Tests/OfflineMapChecks.swift'],
    'navigation-scroll': ['Mimich/Views/NavigationScrollState.swift', 'Tests/NavigationScrollChecks.swift'],
    'timeline-rail': [support('Formatters'), app('TimelineGrouping'), 'Mimich/Views/Grid/GridCell.swift',
                      'Mimich/Views/Grid/TimelineRailStops.swift', 'Tests/TimelineRailChecks.swift'],
    'ui-trace': ['Mimich/Views/MimichUITrace.swift', 'Mimich/Views/MimichUITraceElements.swift',
                 'Mimich/Views/MimichUIAccessibility.swift', 'Tests/UITraceChecks.swift'],
    'sharing': api + [app('SharingModel'), 'scripts/checks/SharingModelCheck.swift'],
    'upload': api + [support('TransferLimit'), app('UploadQueue'), 'scripts/verify-upload.swift'],
    'map-annotation': api + hover + [support('MediaQuality'), support('ImagePipeline'), app('ExploreClustering'), 'Mimich/Views/MimichPerformanceTrace.swift', 'Mimich/Views/Albums/RemoteThumbnail.swift', 'Mimich/Views/Explore/ExploreMapAnnotation.swift', 'Tests/MapAnnotationChecks.swift'],
    'explore': api + [support('MediaQuality'), support('ImagePipeline'), app('ExploreClustering'), app('ExploreFolders'), 'Tests/ExploreChecks.swift'],
    'people-cache': api + [support('MediaQuality'), support('ImagePipeline'), 'scripts/checks/people-network.swift'],
    'search': api + ['scripts/check-search.swift'],
    'oauth': api + ['Tests/OAuthChecks.swift'],
    'cookie-isolation': api + ['Tests/CookieIsolationChecks.swift'],
    'server-proxy': api + [app('AccountVault'), support('Keychain'), 'FileProviderShared/FinderAccessShared.swift', 'Tests/ServerProxyChecks.swift'],
    'locked-folder-touch-id': api + [app('LockedFolderTouchID'), 'Tests/LockedFolderTouchIDChecks.swift'],
    'tag-picker': api + hover + ['Mimich/Views/Explore/ExploreTagPicker.swift', 'Tests/ExploreTagPickerChecks.swift'],
    'grid-context-menu': ['Mimich/Views/Grid/DeferredContextMenu.swift', 'Tests/GridContextMenuChecks.swift'],
    'grid-scroll-anchor': [support('Formatters'), app('TimelineGrouping'), 'Mimich/Views/Grid/GridCell.swift',
                           'Tests/GridScrollAnchorChecks.swift'],
    'viewer-scroll-pan': ['Mimich/Views/Viewer/ViewerScrollPan.swift', 'Tests/ViewerScrollPanChecks.swift'],
    'photo-sphere': api + [support('MediaQuality'), support('ImagePipeline'), 'Mimich/Views/Viewer/SphereCamera.swift',
                           'Mimich/Views/Viewer/SphereRenderer.swift',
                           'Mimich/Views/Viewer/ViewerZoomFit.swift', 'Tests/PhotoSphereChecks.swift'],
    'viewer-swipe': ['Mimich/Views/Viewer/ViewerSwipeNavigation.swift', 'Mimich/Views/Viewer/ViewerScrollPan.swift',
                     'Mimich/Views/Viewer/ViewerZoomFit.swift', 'Mimich/Views/Viewer/ViewerVideoViewport.swift',
                     'Tests/ViewerSwipeNavigationChecks.swift'],
    'sidebar-layout': [app('SidebarLayout'), 'Tests/SidebarLayoutChecks.swift'],
    'timeline-grouping': [app('TimelineGrouping'), support('Formatters'), 'Tests/TimelineGroupingChecks.swift'],
    'inspector-editing': models + hover + [app('AssetInspectorState'), 'Mimich/Views/InlineEditableText.swift', 'Tests/InspectorEditingChecks.swift'],
    'search-layout': hover + [app('GridShow'), 'Mimich/Views/Grid/GridHeaderLayout.swift', 'Mimich/Views/MimichChromeLayout.swift',
                      'Mimich/Views/MimichLayoutLog.swift',
                      'Mimich/Views/MimichPrimaryPlacement.swift',
                      'Tests/SearchLayoutChecks.swift'],
    'media-performance': api + [support('MediaQuality'), support('ImagePipeline'), support('ViewportThumbnailPrefetch'), 'Mimich/Views/MimichPerformanceTrace.swift',
                                'Tests/MediaPerformanceChecks.swift'],
    'search-landing': api + ['Mimich/Views/BrowsePosition.swift', 'Mimich/Views/Search/SearchLandingView.swift', 'Tests/SearchLandingChecks.swift'],
    'metadata': models + ['Mimich/API/Models+Metadata.swift', 'scripts/verify-metadata.swift'],
    'transfer-cache': api + ['scripts/check-mac-transfer-cache.swift'],
    'original-drag': api + ['Mimich/Views/Albums/AlbumAssetTransfer.swift', 'Mimich/Views/Upload/UploadDropPolicy.swift', 'Mimich/Views/MacIntegration/OriginalTransfer.swift', 'Tests/OriginalDragChecks.swift'],
    'album-review': api + [app('AlbumsActions'), 'Mimich/Views/Albums/AlbumAssetTransfer.swift', 'scripts/verify-album-review.swift'],
    'albums-arrangement': models + ['Mimich/API/Models+Metadata.swift', app('AlbumsArrangement'), app('CollapsedGroups'), support('Formatters'), 'Tests/AlbumsArrangementChecks.swift'],
    'grid-arrangement': api + [app('GridShow'), app('GridArrangement'), support('Formatters'), 'Tests/GridArrangementChecks.swift'],
    'map-timeline': api + [app('GridShow'), app('GridArrangement'), app('MapTimeline'), support('Formatters'), 'Tests/MapTimelineChecks.swift'],
    'shared-links-arrangement': api + [app('SharedLinksArrangement'), support('Formatters'), 'Tests/SharedLinksArrangementChecks.swift'],
    'places-arrangement': models + ['Mimich/API/Models+Metadata.swift', app('PlacesArrangement'), 'Tests/PlacesArrangementChecks.swift'],
    'people-arrangement': models + [app('PeopleArrangement'), 'Tests/PeopleArrangementChecks.swift'],
    'duplicates-arrangement': models + [app('DuplicatesArrangement'), 'Tests/DuplicatesArrangementChecks.swift'],
    'crosslink': [app('Crosslink'), 'Tests/CrosslinkChecks.swift'],
    # Finder access: the File Provider's model, replica, engine and requests, with the API files its target shares.
    'file-provider': [f'Mimich/API/{s}.swift' for s in ['ImmichClient', 'Models', 'Models+Albums', 'Models+Assets', 'Models+Upload',
                                                               'ImmichClient+Albums', 'ImmichClient+Upload']]
                     + sorted(str(p.relative_to(repo)) for p in (repo / 'MimichFileProvider/Core').glob('*.swift'))
                     + ['FileProviderShared/FinderAccessShared.swift', 'Tests/FileProviderChecks.swift'],
    # The extension's framework-facing parts: its XPC listener over real XPC, SDK-built errors, capability bits.
    'file-provider-framework': [f'Mimich/API/{s}.swift' for s in ['ImmichClient', 'Models', 'Models+Albums', 'Models+Assets', 'Models+Upload',
                                                                         'ImmichClient+Albums', 'ImmichClient+Upload']]
                               + sorted(str(p.relative_to(repo)) for p in (repo / 'MimichFileProvider/Core').glob('*.swift'))
                               + [f'MimichFileProvider/{name}.swift' for name in ['FinderAccessListener', 'FileProviderErrors', 'FileProviderItem']]
                               + ['FileProviderShared/FinderAccessShared.swift', 'Tests/FileProviderFrameworkChecks.swift'],
    'crosslink-navigation': [app('Crosslink'), app('CrosslinkNavigation'), 'Tests/CrosslinkNavigationChecks.swift'],
    'similar-photos': api + [app('SimilarPhotos'), app('SimilarPhotosAnalyzer'), app('SimilarPhotosModel'), app('AssetsStackMutation'), support('MediaQuality'), support('ImagePipeline'), support('Formatters'), 'Tests/SimilarPhotosChecks.swift'],
    'crosslink-page-navigation': [app('Crosslink'), app('CrosslinkNavigation'), 'Mimich/API/Models+Search.swift',
                                  'Mimich/Views/Search/SearchToolbar.swift', 'Mimich/Views/PageNavigation.swift',
                                  'Mimich/Views/PageNavigation+Crosslink.swift', 'Tests/CrosslinkPageNavigationChecks.swift'],
}

def check(item):
    name, sources = item
    binary = out / name
    log = out / (name + '.log')
    with log.open('w') as stream:
        flags = ['-DDEBUG'] if name in {'ui-trace', 'media-performance'} else []
        env = {**os.environ, 'MIMICH_TRACE_PERF': '1'} if name == 'media-performance' else None
        build = subprocess.run(['swiftc', '-parse-as-library', *flags, *sources, '-o', str(binary)], cwd=repo, stdout=stream, stderr=subprocess.STDOUT)
        result = build.returncode or subprocess.run([str(binary)], cwd=repo, env=env, stdout=stream, stderr=subprocess.STDOUT).returncode
    return name, result, log

with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
    results = list(pool.map(check, cases.items()))
for name, result, log in results:
    print(f'{"FAIL" if result else "PASS"} {name}: {log.relative_to(repo)}')
    if result:
        print(log.read_text())
raise SystemExit(any(result for _, result, _ in results))
