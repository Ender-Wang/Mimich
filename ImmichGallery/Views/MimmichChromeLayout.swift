import SwiftUI

enum MimmichChromeMetrics {
    static let titlebarHeight: CGFloat = 52
    static let primaryRowHeight: CGFloat = 54
    static let secondaryRowHeight: CGFloat = 42
}

struct MimmichWindowSurface<Page: View, Controls: View>: View {
    var sharesNativeTitlebar = false
    @ViewBuilder let page: (CGFloat) -> Page
    @ViewBuilder let controls: () -> Controls
    @State private var nativeInset = MimmichChromeMetrics.titlebarHeight

    private var controlsTop: CGFloat {
        if sharesNativeTitlebar, nativeInset <= MimmichChromeMetrics.titlebarHeight { return 0 }
        return max(MimmichChromeMetrics.titlebarHeight, nativeInset)
    }

    var body: some View {
        ZStack(alignment: .top) {
            page(controlsTop).frame(maxWidth: .infinity, maxHeight: .infinity)
            controls().padding(.top, controlsTop).zIndex(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.container, edges: .top)
        .background {
            // Read the system safe area outside the shell so a native tab strip still has room.
            Color.clear.onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top }
                action: { nativeInset = $0 }
        }
    }
}

extension EnvironmentValues {
    @Entry var mimmichTimelineChromeTop: CGFloat?
    @Entry var mimmichSharesWindowControls = false
    @Entry var mimmichNativePrimaryToolbar = false
}

@ToolbarContentBuilder
func mimmichPrincipalItem<Content: View>(id: String, @ViewBuilder content: () -> Content) -> some CustomizableToolbarContent {
    let view = content()
    if #available(macOS 26, *) {
        ToolbarItem(id: id, placement: .principal) { view }
            .sharedBackgroundVisibility(.hidden)
            .customizationBehavior(.disabled)
    } else {
        ToolbarItem(id: id, placement: .principal) { view }
            .customizationBehavior(.disabled)
    }
}

struct MimmichNavigationInset<Bar: View>: ViewModifier {
    var overlayTop: CGFloat? = nil
    @ViewBuilder let bar: () -> Bar

    @ViewBuilder
    func body(content: Content) -> some View {
        if let overlayTop {
            content.overlay(alignment: .top) {
                bar().traceMimmichFrame("pageControls").padding(.top, overlayTop)
            }
        } else {
            VStack(spacing: 0) {
                bar().traceMimmichFrame("pageControls").zIndex(1)
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
