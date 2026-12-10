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

// MARK: - Sheets

/// A sheet on the Duo (Mike's photo of the first build, 2026-12-08: the game
/// sheet's corner looked broken where it met the clock, and "These sheets
/// should have a close (X) button on the side bar").
///
/// The system draws the sheet across the whole screen, column included, but
/// lays its content out to the left of the column. So the content's top-right
/// corner was square, cut off at the column, while the sheet's own rounded
/// corner sat out beyond it over the clock. Here the content gets the same
/// rounded corner as the sheet, the strip under the clock is painted the
/// app's surface, and the close button goes in that strip under the clock.
/// Without a column, nothing changes.
struct DuoSheet: ViewModifier {
    func body(content: Content) -> some View {
        content
            .modifier(DuoSheetChrome())
            .measuresSideColumn()
    }
}

/// Reads the column `DuoSheet` measured, so it sits inside the measurement.
private struct DuoSheetChrome: ViewModifier {
    @Environment(\.sideColumn) private var column

    func body(content: Content) -> some View {
        if let column {
            content
                // A mask, not `clipShape`: a clip stops at the safe area, which
                // cut the list off short of the sheet's bottom edge.
                .mask {
                    // Both corners beside the column: the sheet itself only
                    // rounds the two on the far side.
                    UnevenRoundedRectangle(bottomTrailingRadius: DuoSheetMetrics.cornerRadius,
                                           topTrailingRadius: DuoSheetMetrics.cornerRadius,
                                           style: .continuous)
                        .ignoresSafeArea(edges: [.top, .bottom, .leading])
                }
                .overlay { DuoSheetCloseRail(column: column) }
                .presentationCornerRadius(DuoSheetMetrics.cornerRadius)
                .presentationBackground(Color.raSurface)
        } else {
            content
        }
    }
}

enum DuoSheetMetrics {
    /// The sheet's own corner, set explicitly on the Duo so the content's
    /// rounded corner beside the column matches it exactly.
    static let cornerRadius: CGFloat = 32
    /// Where the close button's top sits on screen, clear of the clock and the
    /// Wi-Fi ring. Measured off the Duo by CardBoarding: closed, the ring ends
    /// about 150 points down; open, about 90.
    static func buttonTop(isOpen: Bool) -> CGFloat { isOpen ? 108 : 172 }
    static let buttonSize: CGFloat = 44
}

/// The close button, in the column under the clock.
private struct DuoSheetCloseRail: View {
    let column: SideColumn
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GeometryReader { proxy in
            // The sheet starts part-way down the screen, so the button's place
            // on screen is converted to the sheet's own coordinates.
            let top = max(12, DuoSheetMetrics.buttonTop(isOpen: column.isOpen)
                          - proxy.frame(in: .global).minY)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.raTextPrimary)
                    .frame(width: DuoSheetMetrics.buttonSize, height: DuoSheetMetrics.buttonSize)
                    .background(Color.raSurfaceRaised, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .frame(width: column.width)
            .padding(.top, top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .ignoresSafeArea()
    }
}

/// A sheet's Done button, which the Duo's close button replaces.
struct SheetDoneButton: View {
    @Environment(\.sideColumn) private var column
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if column == nil {
            Button("Done") { dismiss() }
        }
    }
}

extension View {
    /// A sheet's root: measures the Duo's column and, where there is one,
    /// rounds the content beside it and puts a close button under the clock.
    func duoSheet() -> some View { modifier(DuoSheet()) }
}

// MARK: - Keeping clear of the column

/// Stops a tab's content at the column's edge (Mike's photo of the first Duo
/// build: the profile's card carousels ran on under the clock and behind the
/// tab bar, which iOS stands upright in the column on the open screen).
///
/// Horizontal carousels deliberately scroll edge to edge, into the safe area,
/// which on a phone is only the screen's rounded corner. Beside the column
/// that edge is the clock. The mask still reaches over the top, bottom and
/// leading safe areas, so bars and backgrounds there are untouched. The column
/// itself is painted the page's own surface; unpainted, it showed the window's
/// white (or black) beside it. Without a column, nothing changes.
struct DuoClearOfColumn: ViewModifier {
    @Environment(\.sideColumn) private var column

    func body(content: Content) -> some View {
        if column != nil {
            content.mask {
                Rectangle().ignoresSafeArea(edges: [.top, .bottom, .leading])
            }
            .background { Color.raSurface.ignoresSafeArea() }
        } else {
            content
        }
    }
}

extension View {
    /// Keep this tab's content out of the Duo's column (`DuoClearOfColumn`).
    func duoClearOfColumn() -> some View { modifier(DuoClearOfColumn()) }
}

// MARK: - List margins

/// An inset-grouped list takes the larger of its own margin and the safe area,
/// so beside the column its rows ran right up to the clock's strip. This adds
/// the margin back, on that side only. Zero without a column.
struct DuoListMargin: ViewModifier {
    /// False for a list that isn't beside the column on the open screen: the
    /// left pane of two, or one centred at a readable width.
    let whenOpen: Bool
    @Environment(\.sideColumn) private var column

    /// The margin the system gives the same rows on their leading side.
    static let margin: CGFloat = 20

    func body(content: Content) -> some View {
        content.safeAreaPadding(.trailing, Self.trailing(column: column, whenOpen: whenOpen))
    }

    static func trailing(column: SideColumn?, whenOpen: Bool) -> CGFloat {
        guard let column, !column.isOpen || whenOpen else { return 0 }
        return margin
    }
}

extension View {
    /// Keep an inset-grouped list's rows off the Duo's column.
    func duoListMargin(whenOpen: Bool = true) -> some View {
        modifier(DuoListMargin(whenOpen: whenOpen))
    }
}
