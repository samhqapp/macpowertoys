import SamUI
import SwiftUI

extension SamWindowCanvas {
    /// The v15 form of a sidebar tool window: the same size, the Linear sidebar, and the lights on the 44 pt toolbar centerline.
    // shortcut: `isApplet` is the only SamUI 2.4.7 way to center the lights on C = 22; use a v15 canvas flag when SamUI adds one.
    var linear: Self { Self(width: size.width, height: size.height, sidebarWidth: SamLinearMetrics.sidebarWidth, density: density, isApplet: true) }
}

/// A v15 sidebar tool window: the Linear sidebar and one pane on the window surface, no texture,
/// the Quiet Raised control look, and Quiet motion. `editorial` gives the pane and its sheets the main-window
/// language instead: editorial groups and tables, and raised keys.
struct LinearToolWindow<Sidebar: View, Content: View>: View {
    let canvas: SamWindowCanvas
    var editorial = false
    @ViewBuilder let sidebar: Sidebar
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) {
            if !DemoMode.hidesToolSidebar { sidebar.frame(maxHeight: .infinity).clipped() }
            pane.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
        }
        .background(SamLinearColor.window)
        .ignoresSafeArea()
        .samFixedCanvas(canvas.linear)
        .samNeutralControls()
        .environment(\.samLinearControlLook, editorial ? .raisedKeys : .quietRaised)
        .samLinearMotion(.quiet)
    }

    @ViewBuilder private var pane: some View {
        if editorial { content.samLinearEditorialPage() } else { content }
    }
}

/// The v15 pane: the 44 pt toolbar with back, forward, the page title, and trailing actions, then the page.
/// Back and forward walk the pages this window showed.
struct LinearToolPane<Page: Hashable, Trailing: View, Content: View>: View {
    @Binding var page: Page
    let title: String
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let content: Content
    @State private var back: [Page] = []
    @State private var forward: [Page] = []
    @State private var traversing = false
    @Environment(\.samZoomTrailingX) private var zoomTrailingX

    init(page: Binding<Page>, title: String, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        _page = page; self.title = title; self.trailing = trailing(); self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            SamLinearPaneToolbar(title: title, canGoBack: !back.isEmpty, canGoForward: !forward.isEmpty,
                                     back: goBack, forward: goForward) {
                HStack(spacing: SamLinearMetrics.appletActionGap) { trailing }
            }
            .padding(.leading, DemoMode.hidesToolSidebar
                     ? zoomTrailingX + SamMetrics.sidebarTitleGapAfterZoom - SamLinearMetrics.toolbarLeading : 0)
            .background(alignment: .bottom) { if DemoMode.hidesToolSidebar { SamLinearColor.line.frame(height: 1) } }
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onChange(of: page) { old, _ in
            if traversing { traversing = false; return }
            back.append(old)
            if back.count > MainPageHistory.limit { back.removeFirst() }
            forward.removeAll()
        }
    }

    private func goBack() {
        guard let previous = back.popLast() else { return }
        forward.append(page)
        traversing = true
        page = previous
    }

    private func goForward() {
        guard let next = forward.popLast() else { return }
        back.append(page)
        traversing = true
        page = next
    }
}

extension View {
    /// The window name beside the traffic lights: on their centerline, 14 pt after the zoom button.
    func linearSidebarTitle(_ title: String) -> some View {
        overlay(alignment: .topLeading) { SamSidebarTitle(title, height: SamLinearMetrics.sidebarTop) }
    }
}

/// Quiet status or metadata text for a pane toolbar or a group row.
struct LinearCaption: View {
    let text: String
    var monospaced = false

    init(_ text: String, monospaced: Bool = false) { self.text = text; self.monospaced = monospaced }

    var body: some View {
        label.lineLimit(1).truncationMode(.middle).help(text)
    }

    @ViewBuilder private var label: some View {
        if monospaced {
            Text(text).font(.system(size: SamLinearMetrics.control, design: .monospaced)).foregroundStyle(SamLinearColor.muted)
        } else {
            Text(text).linearText(SamLinearMetrics.control, color: SamLinearColor.muted)
        }
    }
}

/// A fixed row under a pane body, such as the Scroll device row, on the pane gutter.
struct LinearPaneFooter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.horizontal, SamLinearMetrics.gutter)
            .padding(.top, SamLinearMetrics.sectionGap / 2)
            .padding(.bottom, SamLinearMetrics.gutter)
    }
}
