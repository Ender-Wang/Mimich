"""Run offline macOS view checks, or stage the same fixture for XCUITest with --prepare."""
import argparse
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
ui = root / "Tests/UI"
out = root / "build/ui"
views = root / "Mimich/Views"


def section(source, start, end):
    """Select complete declarations from files that also depend on the signed-in app."""
    first = source.index(start)
    return source[first:source.index(end, first)]


def fixture():
    yield (views.parent / "App/GridShow.swift").read_text()
    for file in sorted((views.parent / "API").glob("Photon*.swift")):
        yield file.read_text()
    for name in ["MimichControlStyle", "MimichHoverReveal", "MimichChromeLayout",
                 "MimichLayoutLog", "MimichPrimaryPlacement", "MimichUITraceElements",
                 "Settings/PhotonSettingsView", "Account/AccountPreferencesView"]:
        yield (views / (name + ".swift")).read_text()
    yield (views.parent / "App/AccountOperation.swift").read_text()
    models = (views.parent / "API/Models+Account.swift").read_text()
    yield models[models.index("struct AccountPreferences:"):]
    nav = (views / "MimichNavigationBar.swift").read_text()
    yield section(nav, "enum MimichTab:", "    var traceElement:")
    yield section(nav, "    var title: LocalizedStringResource", "extension EnvironmentValues")
    yield section(nav, "private extension MimichTabStyle", "private enum SearchSlotMetrics")
    yield section(nav, "struct MimichTabStrip", "struct MimichSecondaryPicker")
    account = (views / "Account/AccountSettingsView.swift").read_text()
    yield section(account, "struct AccountOperationStatus", "struct AccountSwitcherView")
    general = (views / "Settings/SettingsView.swift").read_text()
    yield general[:general.index("struct StorageSettingsView:")]
    yield (views.parent / "App/StorageFootprint.swift").read_text()
    progress = (views / "Settings/LibraryIndexProgress.swift").read_text()
    yield section(progress, "struct StorageBarCaption", "struct StorageProgressHeader")
    for name, start in [("ManagedMediaSettings", "struct StorageBar<"), ("StorageOverview", "struct StorageOverviewBar:")]:
        source = (views / f"Settings/{name}.swift").read_text()
        yield source[source.index(start):]
    yield from paging(nav)
    yield from browsing()
    for file in sorted((ui / "Fixture").glob("*.swift")):
        yield file.read_text()


def paging(nav):
    yield (views / "Viewer/ViewerSwipeNavigation.swift").read_text()
    yield (views / "PageSwipeNavigation.swift").read_text()
    routes = (views / "PageNavigation.swift").read_text()
    yield routes[:routes.index("extension View {")]
    links = (views.parent / "App/CrosslinkNavigation.swift").read_text()
    yield links[:links.index("\n}") + 2]
    yield "extension MimichTab {"
    yield section(nav, "    init(item: SidebarItem)", "    var title: LocalizedStringResource")
    yield "}"
    yield "extension TabPreview {"
    yield section(nav, "    private func tabs(searchWidth:", "    private func searchSlot(")
    yield "}"
    viewer = (views / "Viewer/AssetViewer.swift").read_text()
    yield "extension ViewerPreview { var stage: some View {"
    yield section(viewer, "            GeometryReader { geometry in\n                let width = geometry.size.width\n                let travel",
                  "            .scaleEffect(pull.wrappedValue.scale)")
    yield "}"
    yield section(viewer, "    private var filmstrip: some View", "    private var videoPlaying:")
    yield "}"


def browsing():
    for name in ["BrowsePosition", "Search/SearchLandingView", "Grid/TimelineRailStops"]:
        yield (views / (name + ".swift")).read_text()
    columns = (views / "Grid/GridCell.swift").read_text()
    yield section(columns, "struct GridColumns", "/// Exactly one view")
    grid = (views / "Grid/AssetGridView.swift").read_text()
    yield grid[:grid.index("struct AssetGridContainer")]
    grouping = (views.parent / "App/TimelineGrouping.swift").read_text()
    yield "enum JustifiedGallery {"
    yield section(grouping, "    static func aspect(", "\n    /// A shared header")
    yield "}"
    yield "extension CropPreview { @ViewBuilder var body: some View { let corner: CGFloat = fit ? 6 : 0"
    yield section(grid[grid.index("struct ThumbnailCell<"):], "        Color.clear\n            .aspectRatio(",
                  "            .onScrollVisibilityChange")
    yield "} }"
    thumbnails = (views / "Albums/RemoteThumbnail.swift").read_text()
    yield section(thumbnails, "struct TimelineTilePlaceholder:", "/// Square, cropped thumbnail")
    cards = (views / "MimichBrowseRows.swift").read_text()
    yield cards[:cards.index("@MainActor\nstruct MimichBrowsePreview")]
    yield section(cards, "private struct MimichPersonCard", "struct MimichMemoriesRow")
    albums = (views / "Albums/AlbumsView.swift").read_text()
    yield albums[albums.index("private struct AlbumCell:"):]


def main():
    checks = sorted((ui / "Checks").glob("*.swift"))
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prepare", action="store_true", help="stage the fixture only")
    parser.add_argument("case", nargs="?", choices=[p.stem for p in checks])
    args = parser.parse_args()
    out.mkdir(parents=True, exist_ok=True)
    source = "\n".join(fixture())
    (out / "Fixture.swift").write_text(source)
    if args.prepare:
        return
    # Supply pointer events and the read-only system motion preference in the
    # hidden window. The native XCUITest build uses the original inputs.
    source = source.replace(".onHover {", ".fixtureHover {")
    source = source.replace(r"\.accessibilityReduceMotion", r"\.fixtureReduceMotion")
    selected = [p for p in checks if not args.case or p.stem == args.case]
    runner = out / "main.swift"
    runner.write_text("\n".join([
        source, (ui / "Offscreen.swift").read_text(),
        *(p.read_text() for p in selected),
        "NSApplication.shared.setActivationPolicy(.prohibited)",
        *(f'check{p.stem}(); print("PASS {p.stem}")' for p in selected)
    ]))
    subprocess.run(["swift", "-swift-version", "6", "-D", "OFFSCREEN", str(runner)],
                   cwd=out, check=True)


if __name__ == "__main__":
    main()
