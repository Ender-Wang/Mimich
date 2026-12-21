// Offline hidden-window check. Does not launch or interact with the installed app.
// swiftc -parse-as-library ImmichGallery/Views/Grid/GridCell.swift Tests/GridScrollAnchorChecks.swift -o build/check-grid-scroll-anchor && build/check-grid-scroll-anchor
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
                if let month { proxy.jumpToGridAsset("\(month)-0", visible: probe.visible, animated: true) }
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

    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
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
