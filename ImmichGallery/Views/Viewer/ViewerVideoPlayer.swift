import AVKit
import SwiftUI

struct VideoOptionsPresented: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct ViewerVideoOptions: View {
    @State private var showing = false
    @AppStorage("viewer.videoLoop") private var loop = false
    @AppStorage("viewer.videoSpeed") private var speed = 1.0
    var body: some View {
        Button { showing.toggle() } label: {
            Label("Video Options", systemImage: MimmichSymbol.viewOptions)
                .labelStyle(MimmichIconLabelStyle())
        }
        .popover(isPresented: $showing, arrowEdge: .top) {
            ViewOptionsPanel(title: "Video Options") {
                ViewOptionsGroup("Playback Speed", symbol: "speedometer") {
                    Picker("Playback Speed", selection: $speed) {
                        ForEach([0.5, 0.75, 1, 1.25, 1.5, 2], id: \.self) { Text("\($0.formatted())×").tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                Divider()
                Toggle("Loop Video", isOn: $loop).mimmichRowHover()
            }
        }
        .fixedSize()
        .preference(key: VideoOptionsPresented.self, value: showing)
    }
}
