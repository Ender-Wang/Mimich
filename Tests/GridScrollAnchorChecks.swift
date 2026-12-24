// Offline hidden-window check. Does not launch or interact with the installed app.
// swiftc -parse-as-library ImmichGallery/Support/Formatters.swift ImmichGallery/App/TimelineGrouping.swift ImmichGallery/Views/Grid/GridCell.swift Tests/GridScrollAnchorChecks.swift -o build/check-grid-scroll-anchor && build/check-grid-scroll-anchor
import AppKit
import SwiftUI

private struct Key: Hashable { let section: Int; let index: Int }

@MainActor @Observable private final class Probe {
    var size: CGFloat = 80
    var firstAsset: Int?
    var loaded: Set<Int> = [0]
    var destination: Int?
    @ObservationIgnored var visible: [GridCellKey] = []
    @ObservationIgnored var target = Key(section: 0, index: 0)
    @ObservationIgnored var builds = 0
    @ObservationIgnored var scrolled = false
}

private let sections = 40, items = 300

/// The grid's shape: sections of cells keyed by section and index, zoomed by scrolling to the first visible cell
/// (`AssetGridView.grid`).
private struct AnchorGrid<Cell: View>: View {
    let probe: Probe
    @ViewBuilder let cell: (GridCellKey) -> Cell

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: probe.size, maximum: probe.size * 1.8), spacing: 2)],
                          spacing: 2, pinnedViews: [.sectionHeaders]) {
                    ForEach(0..<sections, id: \.self) { s in
                        Section {
                            let first = probe.firstAsset
                            ForEach((0..<items).map { index in
                                GridCellKey(section: String(s), index: index, asset: first.map { "\(s)-\($0 + index)" })
                            }) { key in
                                let _ = probe.builds += 1
                                cell(key).onTapGesture {}
                            }
                        } header: {
                            if s.isMultiple(of: 2) { Text("Section \(s)") }
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .onVisibleGridCells { probe.visible = $0 }
            .onChange(of: probe.size) {
                probe.builds = 0
                proxy.scrollTo(GridCellKey.ID.placeholder(String(probe.target.section), probe.target.index), anchor: .topLeading)
                probe.scrolled = true
            }
        }
    }
}

/// As the grid's cell: availability branches inside an optional asset's branch.
@MainActor @ViewBuilder private func content(_ key: GridCellKey) -> some View {
    if key.index.isMultiple(of: 7) {
        Color.gray.aspectRatio(1, contentMode: .fit)
    } else if #available(macOS 26, *) {
        Color.blue.aspectRatio(1, contentMode: .fit)
    } else {
        Color.green.aspectRatio(1, contentMode: .fit).opacity(0.9)
    }
}

// Match the cell's outer availability-based drag modifier, without starting an actual drag.
private extension View {
    @ViewBuilder func conditionalDrag() -> some View {
        if #available(macOS 26, *) { draggable("fixture") } else { self }
    }
}

@main private struct GridScrollAnchorChecks {
    /// An unloaded month has one header. When it loads, each day gets its own header and row break.
    @MainActor static func dateJumpsSkipInterveningMonths() {
        let probe = Probe()
        let grid = ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), pinnedViews: [.sectionHeaders]) {
                    ForEach(0..<35, id: \.self) { month in
                        let loaded = probe.loaded.contains(month)
                        let length = loaded ? 6 : 72
                        let days = stride(from: 0, to: 72, by: length).map { Key(section: month, index: $0) }
                        ForEach(days, id: \.self) { day in
                            let start = day.index
                            Section {
                                ForEach((start..<(start + length)).map { item in
                                    GridCellKey(section: String(month), index: item, asset: loaded ? "\(month)-\(item)" : nil)
                                }) { key in
                                    gridCell { Color.gray.aspectRatio(1, contentMode: .fit) }
                                        .modifier(GridCellVisibility(key: key))
                                        .onAppear {
                                            if !loaded { DispatchQueue.main.async { probe.loaded.insert(month) } }
                                        }
                                }
                            } header: {
                                Text("\(month)-\(start)").frame(height: 42)
                            }
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .onVisibleGridCells { probe.visible = $0 }
            .onChange(of: probe.destination) { _, month in
                if let month {
                    let id = "\(month)-0"
                    proxy.jumpToGridAsset(id, target: .asset(id), visible: probe.visible, animated: true)
                }
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: grid.frame(width: 800, height: 600))
        window.contentView = host
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        for month in [23, 2, 15, 0] {
            probe.loaded.insert(month)
            probe.destination = month
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            precondition(probe.visible.first?.asset == "\(month)-0", "First jump must land on the requested month")
        }
        precondition(probe.loaded.count < 12, "A jump should not load all the intervening months")
    }

    @MainActor static func visibleCellsFollowLoadedPhotos() {
        let probe = Probe()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AnchorGrid(probe: probe) { key in
            gridCell { content(key) }.modifier(GridCellVisibility(key: key))
        }.frame(width: 800, height: 600))
        window.contentView = host
        defer { window.orderOut(nil) }

        func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        settle()
        let placeholders = probe.visible
        precondition(!placeholders.isEmpty && placeholders.allSatisfy { $0.asset == nil })
        probe.firstAsset = 0
        settle()
        precondition(probe.visible.count == placeholders.count && probe.visible.allSatisfy { $0.asset != nil },
                     "Loaded photos must replace all visible placeholders")
        probe.firstAsset = 1
        settle()
        precondition(probe.visible.first == GridCellKey(section: "0", index: 0, asset: "0-1"),
                     "The next photo must move to index zero when the first is removed")
    }

    /// The cells built, and the seconds taken, by the zoom's scroll to `target`.
    @MainActor static func zoom<Cell: View>(to target: Key, @ViewBuilder cell: @escaping (GridCellKey) -> Cell) -> (Int, TimeInterval) {
        let probe = Probe()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AnchorGrid(probe: probe, cell: cell).frame(width: 800, height: 600))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        probe.target = target
        let start = Date()
        probe.size = 100
        let deadline = Date().addingTimeInterval(10)
        while !probe.scrolled, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(probe.scrolled, "The zoom must scroll to its anchor")
        let result = (probe.builds, Date().timeIntervalSince(start))
        window.orderOut(nil)
        return result
    }

    /// A date header can put the first tile below the viewport inset. A partial
    /// scroll can put it above. Neither position should snap to the inset.
    static func reflowPreservesRowPosition() {
        let viewport = CGRect(x: 0, y: 50, width: 920, height: 550)
        let key = GridCellKey(section: "a", index: 185, asset: "photo")
        let columns = GridColumns(width: viewport.width, size: 150, spacing: 6)
        let gallery = JustifiedGallery(width: columns.width, target: columns.tileSide, spacing: columns.spacing)
        var grouping = TimelineGrouping(mode: .days)
        grouping.appendBucket(section: 0, id: "a", title: "Date", count: 500)
        let group = grouping.layout(columns: columns.count, gallery: gallery) { _, i in i % 5 == 2 ? 1.333 : 0.75 }[0]
        let row = group.rows.first { $0.indices.contains(key.index) }!
        precondition(row.indices.lowerBound != key.index, "The same photo must land in a different column")
        for y: CGFloat in [-41, 24, 50, 106, 314] {
            var frame = CGRect(x: 0, y: y, width: columns.tileSide, height: columns.tileSide)
            let smaller = GridColumns(width: viewport.width, size: 119, spacing: columns.spacing)
            for height in [row.height, smaller.tileSide, columns.tileSide] {
                let change = GridReflow(origins: ["photo": frame], viewport: viewport)
                let point = change.alignment(for: key, rowHeight: height)
                let top = viewport.minY + point.y * viewport.height - point.y * height
                precondition(abs(top - y) < 0.01, "Changing thumbnail size or shape moved the reference photo")
                frame.origin.y = top
                frame.size.height = height
            }
        }

        // Deep in a timeline of shared date rows, the third switch revised the
        // estimated position by 59 pt after the first scroll request.
        let original = CGRect(x: 20, y: 97.5, width: 177.5, height: 177.5)
        let measured = CGRect(x: 20, y: 38.5, width: 129.5, height: 172.5)
        let change = GridReflow(origins: ["photo": original], viewport: viewport)
        func correction(_ frame: CGRect?) -> UnitPoint? {
            change.correction(for: key, frame: frame, scale: 2, estimatedHeight: row.height)
        }
        precondition(correction(original.offsetBy(dx: 0, dy: 0.5)) == nil)
        precondition(change.pass == .initial)
        precondition(correction(nil) == change.alignment(for: key, rowHeight: row.height))
        precondition(change.pass == .requested)
        precondition(correction(nil) == nil, "Never keep scrolling for a missing asset")
        let point = correction(measured)!
        let restored = viewport.minY + point.y * (viewport.height - measured.height)
        precondition(abs(restored - original.minY) < 0.01)
        precondition(change.pass == .corrected)
        precondition(correction(measured) == nil, "Never loop at a scroll boundary")
        precondition(correction(nil) == nil)
    }

    /// Sample the overlap halfway through a wrap. A tile moving to the previous
    /// row's end must stay visible even when the following row draws after it.
    @MainActor static func wrappingTileStaysAboveAdjacentRows() {
        let viewport = CGRect(x: 0, y: 0, width: 400, height: 200)
        let neighbor = CGRect(x: 150, y: 100, width: 100, height: 100)
        let midpoint = CGRect(x: 150, y: 50, width: 100, height: 100)
        for origin in [CGRect(x: 0, y: 100, width: 100, height: 100),
                       CGRect(x: 300, y: 0, width: 100, height: 100)] {
            let change = GridReflow(origins: ["A": origin, "B": neighbor], viewport: viewport)
            let tiles = change.layer(frames: ["A": midpoint, "B": neighbor]) { id in
                id == "A" ? Color.red : Color.blue
            }
            let host = NSHostingView(rootView: tiles.frame(width: viewport.width, height: viewport.height))
            let window = NSWindow(contentRect: viewport, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.orderOut(nil) }
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let sample = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh * 5 / 8)!.usingColorSpace(.sRGB)!
            precondition(sample.redComponent > sample.blueComponent, "The adjacent row covered the wrapping thumbnail")
        }
    }

    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        reflowPreservesRowPosition()
        wrappingTileStaysAboveAdjacentRows()
        visibleCellsFollowLoadedPhotos()
        dateJumpsSkipInterveningMonths()
        let deep = Key(section: sections - 1, index: items - 10), total = sections * items
        let (baseline, baselineTime) = zoom(to: deep) { key in Group { content(key) }.overlay { Color.clear }.conditionalDrag() }
        print(String(format: "Group cells, scroll to the last section: %d of %d cells built, %.3fs", baseline, total, baselineTime))
        precondition(baseline >= total * 9 / 10, "Baseline must reproduce building the cells before the anchor")
        for target in [Key(section: 0, index: 3), Key(section: sections / 2, index: items / 2), deep] {
            let (builds, time) = zoom(to: target) { key in
                gridCell { Group { content(key) }.overlay { Color.clear }.conditionalDrag() }
                    .modifier(GridCellVisibility(key: key))
            }
            print(String(format: "gridCell cells, scroll to section %d item %d: %d cells built, %.3fs", target.section, target.index, builds, time))
            precondition(builds < 1_000, "Scrolling to a cell must not build the cells before it")
        }
        let grid = try! String(contentsOfFile: "ImmichGallery/Views/Grid/AssetGridView.swift", encoding: .utf8)
        precondition(grid.contains("return gridCell {"), "AssetGridView's cell must be a gridCell")
        let cell = grid.components(separatedBy: "return gridCell {")[1].components(separatedBy: ".onAppear")[0]
        precondition(cell.contains("AssetGridTile(") && cell.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("}"),
                     "The tile and its conditional drag modifier must be inside gridCell")
        print("Grid scroll anchor checks passed")
    }
}
