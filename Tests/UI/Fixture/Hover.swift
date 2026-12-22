import SwiftUI

@Observable @MainActor final class HoverState {
    var selected = false
    var enabled = true
    var suppress = false
    var taps = 0
    var order = 0
}

struct HoverPage: View {
    @Bindable var model: HoverState

    var body: some View {
        VStack(spacing: 20) {
            HStack(spacing: 20) {
                Button { model.taps += 1 } label: {
                    Text("Photos").frame(width: 100, height: 32).contentShape(Capsule())
                }
                .buttonStyle(MimmichControlStyle(selected: model.selected))
                .accessibilityIdentifier("tab")
                Button(role: .destructive) {} label: {
                    Text("Remove").frame(width: 100, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(MimmichControlStyle(row: true))
                .accessibilityIdentifier("row")
                Button("Edit") {}
                    .buttonStyle(.plain)
                    .frame(width: 100, height: 32)
                    .contentShape(Rectangle())
                    .mimmichLabelHover()
                    .accessibilityIdentifier("label")
            }
            Picker("Order", selection: $model.order) {
                Text("Day").tag(0)
                Text("Year").tag(1)
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 160, height: 24)
            .mimmichPickerHover()
            .accessibilityIdentifier("order")
            HStack(spacing: 20) {
                Color.black.frame(width: 100, height: 80)
                    .overlay { Color.yellow.frame(width: 60, height: 32) }
                    .mimmichMediaZoom(selected: model.selected)
                    .clipped()
                    .overlay(alignment: .topLeading) {
                        MimmichHoverReveal(alwaysVisible: false) {
                            Image(systemName: "heart").foregroundStyle(.white)
                                .accessibilityLabel("Favorite")
                        }
                    }
                    .overlay(alignment: .bottomTrailing) { Color.red.frame(width: 12, height: 12) }
                    .contentShape(Rectangle())
                    .mimmichMediaTarget()
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Photo")
                    .accessibilityIdentifier("asset")
                ForEach(["Album", "Memory", "Person"], id: \.self) { title in
                    VStack {
                        let art = Color.black.frame(width: 80, height: 60)
                            .overlay { Color.yellow.frame(width: 60, height: 32) }
                        if title == "Person" {
                            art.mimmichHoverCover(in: Circle())
                        } else {
                            art.mimmichHoverCover(in: .rect(cornerRadius: 8))
                        }
                        Text(title)
                    }
                    .contentShape(Rectangle())
                    .mimmichMediaTarget()
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(title)
                }
            }
        }
        .disabled(!model.enabled)
        .environment(\.mimmichHoverSuppressed, model.suppress)
        .frame(width: 480, height: 260)
        .background(.white)
        .environment(\.colorScheme, .light)
    }
}
