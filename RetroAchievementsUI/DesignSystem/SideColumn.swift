//
//  SideColumn.swift
//  RetroAchievementsUI
//
//  The iPhone Duo's column, and the layouts that use the room beside it.
//
//  Closed, the Duo keeps a column down the right of its outer screen for the
//  clock and the Wi-Fi ring. Open, the inner screen is wider than it is tall
//  (about 859 × 604 points) and keeps the same column at its right edge. An app
//  built with the iOS 27 SDK runs to the left of it, and the column reaches the
//  app as a trailing safe-area inset only.
//
//  Detected by shape, not by device name. The column is a wide inset on the
//  trailing edge alone. A regular iPhone has no trailing inset in portrait (and
//  this app is portrait-only on iPhone); an iPhone on its side would inset both
//  edges; an iPad has no side insets at all. So every one of them keeps today's
//  layout: `sideColumn` stays nil, and every reader of it falls through to the
//  code that was there before. Nothing here names the device or needs an iOS 27
//  API, so it compiles on Xcode 26 as well.
//
//  The same detection shipped in CardBoarding and was checked on a real Duo.
//

import SwiftUI

struct SideColumn: Equatable {
    /// The column's width: the inset the system leaves for its clock.
    var width: CGFloat
    /// The inner screen (wider than tall), or the outer one (taller than wide).
    var isOpen: Bool

    /// Narrower than this is a rounded corner or a sensor housing, not the
    /// column, which measures about 90 to 98 points.
    static let minimumWidth: CGFloat = 60
    /// More than this on the leading edge is a phone on its side, insetting
    /// both ends.
    static let leadingAllowance: CGFloat = 20

    static func detect(size: CGSize, insets: EdgeInsets) -> SideColumn? {
        #if DEBUG
        if let faked { return faked }
        #endif
        guard insets.trailing >= minimumWidth,
              insets.leading < leadingAllowance else { return nil }
        return SideColumn(width: insets.trailing, isOpen: size.width > size.height)
    }

    #if DEBUG
    /// Launch arguments for seeing the layouts without the device:
    /// `-fake-duo-open` lays out as the open screen (try it on an iPad in
    /// landscape, the nearest simulator shape), `-fake-duo-column` as the
    /// closed one. Debug builds only.
    static var faked: SideColumn? {
        let arguments = CommandLine.arguments
        if arguments.contains("-fake-duo-open") { return SideColumn(width: 90, isOpen: true) }
        if arguments.contains("-fake-duo-column") { return SideColumn(width: 98, isOpen: false) }
        return nil
    }
    #endif
}

extension EnvironmentValues {
    /// The Duo's column, where there is one. Nil everywhere else.
    @Entry var sideColumn: SideColumn? = nil
}

// MARK: - Measuring

/// Measures the column where it is laid out and hands it down as `sideColumn`.
///
/// A sheet is outside its presenter's environment, so each sheet measures its
/// own as well as the tab view at the root.
///
/// Once measured, the measurement wins over anything inherited: a sheet that
/// the system draws as a card, clear of the column, must not take on the
/// presenter's two-up layout.
struct MeasuresSideColumn: ViewModifier {
    @Environment(\.sideColumn) private var inherited
    @State private var measured: SideColumn??

    func body(content: Content) -> some View {
        content
            .environment(\.sideColumn, measured ?? inherited)
            .onGeometryChange(for: SideColumn?.self) { proxy in
                SideColumn.detect(size: proxy.size, insets: proxy.safeAreaInsets)
            } action: { measured = .some($0) }
    }
}

extension View {
    /// Measure the Duo's column here and hand it down.
    func measuresSideColumn() -> some View { modifier(MeasuresSideColumn()) }

    /// A readable width on the Duo's open screen: centred, never wider than
    /// `maxWidth`. A form stretched across 770 points reads as a stretched
    /// phone. Unchanged anywhere else.
    func duoReadableWidth(_ maxWidth: CGFloat = 600) -> some View {
        modifier(DuoReadableWidth(maxWidth: maxWidth))
    }
}

struct DuoReadableWidth: ViewModifier {
    let maxWidth: CGFloat
    @Environment(\.sideColumn) private var column

    func body(content: Content) -> some View {
        if column?.isOpen == true {
            content.frame(maxWidth: maxWidth).frame(maxWidth: .infinity)
        } else {
            content
        }
    }
}

// MARK: - Two-up

/// Two panes side by side on the Duo's open screen, and only there.
///
/// The leading pane is the screen's identity (a profile header, a game's title
/// card), at a phone's width; the trailing pane is the list it heads, given the
/// rest. Elsewhere `stacked` is drawn instead, which is the screen's own
/// iPhone layout, untouched.
struct DuoTwoUp<Leading: View, Trailing: View, Stacked: View>: View {
    var leadingWidth: CGFloat = DuoTwoUpMetrics.leadingWidth
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var stacked: () -> Stacked

    @Environment(\.sideColumn) private var column

    var body: some View {
        if column?.isOpen == true {
            HStack(spacing: 0) {
                leading()
                    .frame(width: leadingWidth)
                    .frame(maxHeight: .infinity, alignment: .top)
                Rectangle()
                    .fill(Color.raSeparator)
                    .frame(width: 0.5)
                    .ignoresSafeArea(edges: .vertical)
                trailing()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        } else {
            stacked()
        }
    }
}

enum DuoTwoUpMetrics {
    /// The narrowest iPhone this app lays out for (375), of the open screen's
    /// roughly 770 usable points: two phone-width panes side by side.
    static let leadingWidth: CGFloat = 375
}
