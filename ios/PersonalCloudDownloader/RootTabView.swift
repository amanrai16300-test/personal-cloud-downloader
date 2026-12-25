import Foundation
import SwiftUI
import UIKit

struct RootTabView: View {
    /// The five top-level destinations, unchanged from the system tab bar this
    /// shell replaces. Order here is the on-screen order.
    enum Tab: String, CaseIterable, Identifiable {
        case home
        case downloader
        case videos
        case network
        case more

        var id: String { rawValue }

        var title: String {
            switch self {
            case .home: return "Home"
            case .downloader: return "Downloader"
            case .videos: return "Videos"
            case .network: return "Network"
            case .more: return "More"
            }
        }

        /// Shown by the large content viewer, which only takes symbols.
        var largeContentIcon: String {
            switch self {
            case .home: return "house.fill"
            case .downloader: return "arrow.down.to.line"
            case .videos: return "play.rectangle.fill"
            case .network: return "antenna.radiowaves.left.and.right"
            case .more: return "ellipsis.circle.fill"
            }
        }
    }

    @State private var selection: Tab = .home
    @StateObject private var reconnectCoordinator = ForegroundReconnectCoordinator()
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasInactive = false
    @State private var homeRefreshToken = 0
    @State private var videosRefreshToken = 0
    @State private var networkRefreshToken = 0
    /// Home's colour, taken from the film on it. The tab bar shares it.
    @State private var homeTone = HomeView.rememberedTone
    @State private var homeFolderIsOpen = false
    @State private var videosFolderIsOpen = false

    var body: some View {
        TabView(selection: $selection) {
            HomeView(
                selectedTab: $selection,
                reconnectCycle: reconnectCoordinator.cycle,
                reconnectRefreshToken: homeRefreshToken,
                roomTone: $homeTone
            )
                .environment(\.cloudBoxFolderIsOpen, $homeFolderIsOpen)
                .tint(homeFolderIsOpen ? Color.cloudBoxIce : Color.cloudBoxTint)
                .tag(Tab.home)
                .toolbar(.hidden, for: .tabBar)

            DownloaderView()
                .tag(Tab.downloader)
                .toolbar(.hidden, for: .tabBar)

            VideosView(
                reconnectCycle: reconnectCoordinator.cycle,
                reconnectRefreshToken: videosRefreshToken
            )
                .environment(\.cloudBoxFolderIsOpen, $videosFolderIsOpen)
                .tint(videosFolderIsOpen ? Color.cloudBoxIce : Color.cloudBoxTint)
                .tag(Tab.videos)
                .toolbar(.hidden, for: .tabBar)

            NetworkUsageView(
                reconnectCycle: reconnectCoordinator.cycle,
                reconnectRefreshToken: networkRefreshToken
            )
                .tag(Tab.network)
                .toolbar(.hidden, for: .tabBar)

            MoreView()
                .tag(Tab.more)
                .toolbar(.hidden, for: .tabBar)
        }
        // The custom bar lives in the bottom safe-area inset, so every tab's
        // content (scroll views and web views alike) is automatically laid out
        // above it — nothing hides behind the bar, and the bar itself sits
        // clear of the home indicator.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            CloudBoxTabBar(selection: $selection, ground: tabBarGround)
        }
        .overlay(alignment: .top) {
            ReconnectPill(status: reconnectCoordinator.status)
                .padding(.top, 8)
        }
        .tint(Color.cloudBoxTint)
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                guard wasInactive else { return }
                wasInactive = false
                reconnectCoordinator.start()
            } else {
                wasInactive = true
                reconnectCoordinator.cancel()
            }
        }
        .onChange(of: reconnectCoordinator.completedCycle) { _ in
            homeRefreshToken += 1
            videosRefreshToken += 1
            networkRefreshToken += 1
        }
    }

    private var tabBarGround: CloudBoxTabBar.Ground {
        switch selection {
        case .home: return homeFolderIsOpen ? .folder : .room(homeTone)
        case .videos: return videosFolderIsOpen ? .folder : .shell
        case .downloader, .network, .more: return .shell
        }
    }
}

/// Presents the coordinator's status without flicker. A reconnect that finishes
/// quickly shows nothing; a slow one appears, resolves to "Connected" and
/// leaves. Presentation only: probes and refreshes never wait for it.
private struct ReconnectPill: View {
    let status: ForegroundReconnectCoordinator.Status

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: ForegroundReconnectCoordinator.Status?

    var body: some View {
        ZStack {
            switch shown {
            case .reconnecting:
                Label("Reconnecting…", systemImage: "network")
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(transition)
            case .connected:
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(transition)
            case .unavailable:
                Link(destination: URL(string: "tailscale://")!) {
                    Label("Server unavailable · Open Tailscale", systemImage: "wifi.exclamationmark")
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.orange.opacity(0.88), in: Capsule())
                }
                .buttonStyle(CloudBoxPressStyle(size: .control, edgeRadius: 999))
                .transition(transition)
            case .idle, .none:
                EmptyView()
            }
        }
        .task(id: status) { await follow(status) }
    }

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8))
    }

    @MainActor
    private func follow(_ status: ForegroundReconnectCoordinator.Status) async {
        switch status {
        case .idle:
            show(nil)
        case .reconnecting:
            if shown == nil {
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { return }
            }
            show(.reconnecting)
        case .connected:
            // Only confirm a problem the user actually saw.
            guard shown != nil else { return }
            show(.connected)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            show(nil)
        case .unavailable:
            show(.unavailable)
        }
    }

    private func show(_ next: ForegroundReconnectCoordinator.Status?) {
        withAnimation(next == nil ? CloudBoxMotion.leave : CloudBoxMotion.arrive) {
            shown = next
        }
    }
}

@MainActor
final class ForegroundReconnectCoordinator: ObservableObject {
    enum Status {
        case idle
        case reconnecting
        case connected
        case unavailable
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var cycle = 0
    @Published private(set) var completedCycle = 0

    private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        cycle += 1
        let activeCycle = cycle
        status = .reconnecting

        task = Task {
            let delays: [UInt64] = [0, 750_000_000, 2_000_000_000]
            for delay in delays {
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: delay)
                }
                guard !Task.isCancelled else { return }

                if await probeHealth() {
                    guard !Task.isCancelled, activeCycle == cycle else { return }
                    status = .connected
                    completedCycle += 1
                    return
                }
            }

            guard !Task.isCancelled, activeCycle == cycle else { return }
            status = .unavailable

            while !Task.isCancelled, activeCycle == cycle {
                do {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled, activeCycle == cycle else { return }

                if await probeHealth() {
                    guard !Task.isCancelled, activeCycle == cycle else { return }
                    status = .connected
                    completedCycle += 1
                    return
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func probeHealth() async -> Bool {
        guard let url = URL(string: "\(CompletedFilesAPI.baseURL)/api/health") else {
            return false
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 9

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return (200..<300).contains(http.statusCode)
        } catch {
            return false
        }
    }
}

/// CloudBox's tab bar. It has no box: the page settles into a solid ground and
/// the row stands on it, with one bright line over the chosen tab. The bar takes
/// its colour from the screen above it, and is 74 points tall like the bar it
/// replaces, so no screen has to move.
private struct CloudBoxTabBar: View {
    enum Ground: Equatable {
        /// Home, lit by the film on it.
        case room(FilmTone)
        /// The folder view.
        case folder
        /// Every other screen: the app's own navy.
        case shell

        var color: Color {
            switch self {
            case .room(let tone): return tone.room
            case .folder: return Color(okLightness: 0.175, chroma: 0.006, hue: 262)
            case .shell: return Color(red: 0.008, green: 0.022, blue: 0.055)
            }
        }
    }

    @Binding var selection: RootTabView.Tab
    let ground: Ground

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var haptic = UISelectionFeedbackGenerator()
    /// The mark's last move. `beat` grows by one each time, see `TabMark`.
    @State private var from = 0
    @State private var to = 0
    @State private var beat = 0

    private let ink = Color(okLightness: 0.97, chroma: 0.008, hue: 80)

    private var quietInk: Color {
        selection == .home
            ? Color(okLightness: 0.80, chroma: 0.016, hue: 75)
            : Color(red: 0.62, green: 0.68, blue: 0.80)
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(RootTabView.Tab.allCases) { tab in
                tabButton(tab)
            }
        }
        .padding(.vertical, 6)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .background(alignment: .top) {
            TabMark(from: from, to: to, beat: beat, travel: CGFloat(beat), ink: ink)
                .animation(reduceMotion ? nil : .linear(duration: 0.42), value: beat)
        }
        .padding(.horizontal, 12)
        .background {
            ground.color
                .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        }
        .overlay(alignment: .top) {
            LinearGradient(
                colors: [ground.color.opacity(0), ground.color],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 12)
            .offset(y: -12)
            .ignoresSafeArea(.container, edges: .horizontal)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .animation(CloudBoxMotion.arrive, value: ground)
        // Shortcuts on Home switch tabs too, so the mark follows the selection
        // and not the tap.
        .onChange(of: selection) { tab in
            from = to
            to = RootTabView.Tab.allCases.firstIndex(of: tab) ?? 0
            beat += 1
        }
    }

    private func tabButton(_ tab: RootTabView.Tab) -> some View {
        let isSelected = selection == tab

        return Button {
            select(tab)
        } label: {
            VStack(spacing: 4) {
                TabGlyphView(glyph: .of(tab), isSelected: isSelected)
                    .frame(width: 27, height: 27)

                Text(tab.title)
                    .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(isSelected ? ink : quietInk)
            .frame(maxWidth: .infinity, minHeight: 52, maxHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(TabPressStyle { haptic.prepare() })
        .accessibilityShowsLargeContentViewer {
            Label(tab.title, systemImage: tab.largeContentIcon)
        }
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// Switch tabs with a light selection haptic. Reduce Motion drops the
    /// animation, never the switch.
    private func select(_ tab: RootTabView.Tab) {
        guard tab != selection else { return }
        haptic.selectionChanged()
        selection = tab
    }
}

/// Only the glyph sinks under a touch; `TabGlyphView` draws that.
private struct TabPressStyle: ButtonStyle {
    let onPress: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.cloudBoxIsPressed, configuration.isPressed)
            .onChange(of: configuration.isPressed) { pressed in
                if pressed { onPress() }
            }
    }
}

/// The line over the chosen tab and the light under it. On a change the line
/// reaches until it spans both tabs, then lets go of the old one, while the light
/// keeps to its middle. `travel` runs linearly up to `beat`; at `beat` it rests.
private struct TabMark: View, Animatable {
    let from: Int
    let to: Int
    let beat: Int
    var travel: CGFloat
    let ink: Color

    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }

    private static let width: CGFloat = 28
    private static let reach = TimingCurve(0.4, 0, 0.7, 0.6)
    private static let settle = TimingCurve(0.2, 0.6, 0.2, 1)

    var body: some View {
        GeometryReader { geo in
            let slot = geo.size.width / CGFloat(RootTabView.Tab.allCases.count)
            let phase = min(max(1 - (CGFloat(beat) - travel), 0), 1)
            let reach = Self.reach.value(at: min(phase / 0.4, 1))
            let settle = Self.settle.value(at: max((phase - 0.4) / 0.6, 0))
            let start = (CGFloat(from) + 0.5) * slot
            let end = (CGFloat(to) + 0.5) * slot
            // One end leaves first, the other follows.
            let first = start + (end - start) * reach
            let second = start + (end - start) * settle
            let middle = (first + second) / 2

            ZStack {
                EllipticalGradient(
                    colors: [ink.opacity(0.22), ink.opacity(0)],
                    center: .top,
                    startRadiusFraction: 0,
                    endRadiusFraction: 0.5
                )
                // The light is 52 points deep: half the frame, like its width.
                .frame(width: slot * 0.64, height: 104)
                .position(x: middle, y: 52)

                BottomRoundedBar()
                    .fill(ink)
                    .frame(width: Self.width + abs(first - second), height: 3)
                    .position(x: middle, y: 1.5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Square where it meets the top edge, round below.
private struct BottomRoundedBar: Shape {
    func path(in rect: CGRect) -> Path {
        Path(
            UIBezierPath(
                roundedRect: rect,
                byRoundingCorners: [.bottomLeft, .bottomRight],
                cornerRadii: CGSize(width: 3, height: 3)
            ).cgPath
        )
    }
}

/// A CSS-style cubic timing curve, evaluated by hand because the two halves of
/// one movement use different curves. (`UnitCurve` needs iOS 17.)
private struct TimingCurve {
    let x1, y1, x2, y2: CGFloat

    init(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
        (self.x1, self.y1, self.x2, self.y2) = (x1, y1, x2, y2)
    }

    func value(at x: CGFloat) -> CGFloat {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        func bezier(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
            let u = 1 - t
            return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
        }
        // x grows with t, so halving finds it.
        var low: CGFloat = 0
        var high: CGFloat = 1
        for _ in 0..<16 {
            let t = (low + high) / 2
            if bezier(t, x1, x2) < x { low = t } else { high = t }
        }
        return bezier((low + high) / 2, y1, y2)
    }
}

/// One drawn family on a 24-point grid: open when quiet, solid when chosen.
private struct TabGlyph {
    struct Part {
        let path: Path
        let isFilled: Bool
        let lineWidth: CGFloat
        /// The part that moves once when its tab is chosen.
        let moves: Bool

        init(_ data: String, isFilled: Bool = false, lineWidth: CGFloat = 1.65, moves: Bool = false) {
            path = Self.path(from: data)
            self.isFilled = isFilled
            self.lineWidth = lineWidth
            self.moves = moves
        }

        /// Reads absolute M, L, C and Z commands separated by spaces.
        private static func path(from data: String) -> Path {
            var path = Path()
            var tokens = data.split(separator: " ")[...]
            func point() -> CGPoint {
                let x = Double(tokens.popFirst() ?? "0") ?? 0
                let y = Double(tokens.popFirst() ?? "0") ?? 0
                return CGPoint(x: x, y: y)
            }
            while let command = tokens.popFirst() {
                switch command {
                case "M": path.move(to: point())
                case "L": path.addLine(to: point())
                case "C":
                    let control1 = point()
                    let control2 = point()
                    path.addCurve(to: point(), control1: control1, control2: control2)
                default: path.closeSubpath()
                }
            }
            return path
        }
    }

    /// Where the moving part starts from, on the 24-point grid.
    struct Arrival {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var scale: CGFloat = 1
    }

    let quiet: [Part]
    let chosen: [Part]
    let arrival: Arrival

    private static let all = Dictionary(
        uniqueKeysWithValues: RootTabView.Tab.allCases.map { ($0, drawing(for: $0)) }
    )

    static func of(_ tab: RootTabView.Tab) -> TabGlyph {
        all[tab] ?? drawing(for: tab)
    }

    private static func drawing(for tab: RootTabView.Tab) -> TabGlyph {
        switch tab {
        case .home: return TabGlyph(
            quiet: [
                TabGlyph.Part("M 4 10.7 L 12 4.2 L 20 10.7 L 20 18.5 C 20 19.33 19.33 20 18.5 20 L 5.5 20 C 4.67 20 4 19.33 4 18.5 Z"),
                TabGlyph.Part("M 9.7 20 L 9.7 14.9 C 9.7 14.35 10.15 13.9 10.7 13.9 L 13.3 13.9 C 13.85 13.9 14.3 14.35 14.3 14.9 L 14.3 20")
            ],
            chosen: [
                TabGlyph.Part("M 12.6 3.3 C 12.23 2.98 11.67 2.98 11.3 3.3 L 3.6 9.6 C 3.23 9.89 3.01 10.33 3 10.8 L 3 18.5 C 3 19.88 4.12 21 5.5 21 L 8.8 21 L 8.8 15.1 C 8.8 14.16 9.56 13.4 10.5 13.4 L 13.5 13.4 C 14.44 13.4 15.2 14.16 15.2 15.1 L 15.2 21 L 18.5 21 C 19.88 21 21 19.88 21 18.5 L 21 10.8 C 20.99 10.33 20.77 9.89 20.4 9.6 Z", isFilled: true, moves: true)
            ],
            arrival: TabGlyph.Arrival(y: 2)
        )
        case .downloader: return TabGlyph(
            quiet: [
                TabGlyph.Part("M 12 4 L 12 14.3 M 7.6 10.2 L 12 14.6 L 16.4 10.2"),
                TabGlyph.Part("M 4 15.2 L 4 18.1 C 4 19.15 4.85 20 5.9 20 L 18.1 20 C 19.15 20 20 19.15 20 18.1 L 20 15.2")
            ],
            chosen: [
                TabGlyph.Part("M 10.4 3.8 C 10.4 3.36 10.76 3 11.2 3 L 12.8 3 C 13.24 3 13.6 3.36 13.6 3.8 L 13.6 9.2 L 16.3 9.2 C 16.6 9.21 16.88 9.39 17 9.66 C 17.13 9.94 17.09 10.26 16.9 10.5 L 12.6 15.1 C 12.45 15.27 12.23 15.37 12 15.37 C 11.77 15.37 11.55 15.27 11.4 15.1 L 7.1 10.5 C 6.91 10.26 6.87 9.94 7 9.66 C 7.12 9.39 7.4 9.21 7.7 9.2 L 10.4 9.2 Z", isFilled: true, moves: true),
                TabGlyph.Part("M 3 15.3 C 3 14.69 3.49 14.2 4.1 14.2 C 4.71 14.2 5.2 14.69 5.2 15.3 L 5.2 17.8 C 5.2 18.4 5.6 18.8 6.2 18.8 L 17.8 18.8 C 18.4 18.8 18.8 18.4 18.8 17.8 L 18.8 15.3 C 18.8 14.69 19.29 14.2 19.9 14.2 C 20.51 14.2 21 14.69 21 15.3 L 21 18 C 21 19.66 19.66 21 18 21 L 6 21 C 4.34 21 3 19.66 3 18 Z", isFilled: true)
            ],
            arrival: TabGlyph.Arrival(y: -5)
        )
        case .videos: return TabGlyph(
            quiet: [
                TabGlyph.Part("M 6.5 5 L 17.5 5 C 19.16 5 20.5 6.34 20.5 8 L 20.5 16 C 20.5 17.66 19.16 19 17.5 19 L 6.5 19 C 4.84 19 3.5 17.66 3.5 16 L 3.5 8 C 3.5 6.34 4.84 5 6.5 5 Z"),
                TabGlyph.Part("M 10 8.7 L 10 15.3 L 15.4 12 Z")
            ],
            chosen: [
                TabGlyph.Part("M 6.5 4 C 4.57 4 3 5.57 3 7.5 L 3 16.5 C 3 18.43 4.57 20 6.5 20 L 17.5 20 C 19.43 20 21 18.43 21 16.5 L 21 7.5 C 21 5.57 19.43 4 17.5 4 Z M 9.5 8.7 L 9.5 15.3 C 9.5 16 10.3 16.4 10.9 16.1 L 16.2 12.8 C 16.8 12.4 16.8 11.6 16.2 11.2 L 10.9 7.9 C 10.3 7.6 9.5 8 9.5 8.7 Z", isFilled: true, moves: true)
            ],
            arrival: TabGlyph.Arrival(x: -3)
        )
        case .network: return TabGlyph(
            quiet: [
                TabGlyph.Part("M 10.3 12 C 10.3 11.06 11.06 10.3 12 10.3 C 12.94 10.3 13.7 11.06 13.7 12 C 13.7 12.94 12.94 13.7 12 13.7 C 11.06 13.7 10.3 12.94 10.3 12 Z", isFilled: true),
                TabGlyph.Part("M 8.75 8.75 C 6.96 10.55 6.96 13.45 8.75 15.25 M 15.25 8.75 C 17.04 10.55 17.04 13.45 15.25 15.25 M 6.2 6.2 C 4.66 7.74 3.8 9.82 3.8 12 C 3.8 14.18 4.66 16.26 6.2 17.8 M 17.8 6.2 C 19.34 7.74 20.2 9.82 20.2 12 C 20.2 14.18 19.34 16.26 17.8 17.8")
            ],
            chosen: [
                TabGlyph.Part("M 9.4 12 C 9.4 10.56 10.56 9.4 12 9.4 C 13.44 9.4 14.6 10.56 14.6 12 C 14.6 13.44 13.44 14.6 12 14.6 C 10.56 14.6 9.4 13.44 9.4 12 Z", isFilled: true),
                TabGlyph.Part("M 8.4 8.4 C 6.42 10.39 6.42 13.61 8.4 15.6 M 15.6 8.4 C 17.58 10.39 17.58 13.61 15.6 15.6 M 5.9 5.9 C 4.28 7.51 3.36 9.71 3.36 12 C 3.36 14.29 4.28 16.49 5.9 18.1 M 18.1 5.9 C 19.72 7.51 20.64 9.71 20.64 12 C 20.64 14.29 19.72 16.49 18.1 18.1", lineWidth: 2.3, moves: true)
            ],
            arrival: TabGlyph.Arrival(scale: 0.72)
        )
        case .more: return TabGlyph(
            quiet: [
                TabGlyph.Part("M 3.5 12 C 3.5 7.31 7.31 3.5 12 3.5 C 16.69 3.5 20.5 7.31 20.5 12 C 20.5 16.69 16.69 20.5 12 20.5 C 7.31 20.5 3.5 16.69 3.5 12 Z"),
                TabGlyph.Part("M 6.9 12 C 6.9 11.34 7.44 10.8 8.1 10.8 C 8.76 10.8 9.3 11.34 9.3 12 C 9.3 12.66 8.76 13.2 8.1 13.2 C 7.44 13.2 6.9 12.66 6.9 12 Z", isFilled: true),
                TabGlyph.Part("M 10.8 12 C 10.8 11.34 11.34 10.8 12 10.8 C 12.66 10.8 13.2 11.34 13.2 12 C 13.2 12.66 12.66 13.2 12 13.2 C 11.34 13.2 10.8 12.66 10.8 12 Z", isFilled: true),
                TabGlyph.Part("M 14.7 12 C 14.7 11.34 15.24 10.8 15.9 10.8 C 16.56 10.8 17.1 11.34 17.1 12 C 17.1 12.66 16.56 13.2 15.9 13.2 C 15.24 13.2 14.7 12.66 14.7 12 Z", isFilled: true)
            ],
            chosen: [
                TabGlyph.Part("M 12 2.7 C 6.86 2.7 2.7 6.86 2.7 12 C 2.7 17.14 6.86 21.3 12 21.3 C 17.14 21.3 21.3 17.14 21.3 12 C 21.3 6.86 17.14 2.7 12 2.7 Z M 7.9 10.5 C 8.73 10.5 9.4 11.17 9.4 12 C 9.4 12.83 8.73 13.5 7.9 13.5 C 7.07 13.5 6.4 12.83 6.4 12 C 6.4 11.17 7.07 10.5 7.9 10.5 Z M 12 10.5 C 12.83 10.5 13.5 11.17 13.5 12 C 13.5 12.83 12.83 13.5 12 13.5 C 11.17 13.5 10.5 12.83 10.5 12 C 10.5 11.17 11.17 10.5 12 10.5 Z M 16.1 10.5 C 16.93 10.5 17.6 11.17 17.6 12 C 17.6 12.83 16.93 13.5 16.1 13.5 C 15.27 13.5 14.6 12.83 14.6 12 C 14.6 11.17 15.27 10.5 16.1 10.5 Z", isFilled: true, moves: true)
            ],
            arrival: TabGlyph.Arrival(scale: 0.8)
        )
        }
    }
}

private struct TabGlyphView: View {
    let glyph: TabGlyph
    let isSelected: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cloudBoxIsPressed) private var isPressed

    var body: some View {
        ZStack {
            layer(glyph.quiet)
                .opacity(isSelected ? 0 : 1)
            layer(glyph.chosen)
                .opacity(isSelected ? 1 : 0)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isSelected)
        .scaleEffect(isPressed && !reduceMotion ? 0.88 : 1)
        .animation(isPressed ? CloudBoxMotion.press : CloudBoxMotion.release, value: isPressed)
        .accessibilityHidden(true)
    }

    private func layer(_ parts: [TabGlyph.Part]) -> some View {
        GeometryReader { geo in
            let unit = geo.size.width / 24
            ZStack {
                ForEach(parts.indices, id: \.self) { index in
                    let part = parts[index]
                    let isAway = part.moves && !isSelected && !reduceMotion
                    drawing(part, unit: unit)
                        .scaleEffect(isAway ? glyph.arrival.scale : 1)
                        .offset(
                            x: isAway ? glyph.arrival.x * unit : 0,
                            y: isAway ? glyph.arrival.y * unit : 0
                        )
                        .animation(part.moves ? movement : nil, value: isSelected)
                }
            }
        }
    }

    /// Arrives when chosen. When left, it resets once it has faded out.
    private var movement: Animation? {
        guard !reduceMotion else { return nil }
        return isSelected
            ? .timingCurve(0.22, 1, 0.36, 1, duration: 0.42)
            : .linear(duration: 0.01).delay(0.16)
    }

    @ViewBuilder
    private func drawing(_ part: TabGlyph.Part, unit: CGFloat) -> some View {
        let path = part.path.applying(CGAffineTransform(scaleX: unit, y: unit))
        if part.isFilled {
            path.fill(style: FillStyle(eoFill: true))
        } else {
            path.stroke(style: StrokeStyle(
                lineWidth: part.lineWidth * unit,
                lineCap: .round,
                lineJoin: .round
            ))
        }
    }
}

private struct MoreView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let background = Color(red: 0.015, green: 0.035, blue: 0.075)
    private let panel = Color(red: 0.025, green: 0.075, blue: 0.145)
    private let elevatedPanel = Color(red: 0.035, green: 0.105, blue: 0.205)
    private let stroke = Color(red: 0.20, green: 0.31, blue: 0.48)
    private let muted = Color(red: 0.62, green: 0.68, blue: 0.80)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    moreHero

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Server Tools")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(muted)
                            .textCase(.uppercase)
                            .tracking(1.0)
                            .padding(.horizontal, 2)
                            .accessibilityAddTraits(.isHeader)

                        VStack(spacing: 12) {
                            NavigationLink {
                                QBittorrentView()
                            } label: {
                                moreRow(
                                    title: "qBittorrent",
                                    subtitle: "Manage remote torrents",
                                    systemImage: "magnet",
                                    tint: .orange
                                )
                            }
                            .buttonStyle(CloudBoxPressStyle(edgeRadius: 22))

                            NavigationLink {
                                FilesView()
                            } label: {
                                moreRow(
                                    title: "Files",
                                    subtitle: "Browse CloudBox storage",
                                    systemImage: "folder.fill",
                                    tint: .blue
                                )
                            }
                            .buttonStyle(CloudBoxPressStyle(edgeRadius: 22))

                            NavigationLink {
                                TrendsView()
                            } label: {
                                moreRow(
                                    title: "Trends",
                                    subtitle: "TMDB movies and series",
                                    systemImage: "chart.line.uptrend.xyaxis",
                                    tint: .mint
                                )
                            }
                            .buttonStyle(CloudBoxPressStyle(edgeRadius: 22))

                            NavigationLink {
                                MarkdownConverterView()
                            } label: {
                                moreRow(
                                    title: "Markdown Converter",
                                    subtitle: "Convert documents to Markdown",
                                    systemImage: "doc.plaintext",
                                    tint: .cyan
                                )
                            }
                            .buttonStyle(CloudBoxPressStyle(edgeRadius: 22))

                            NavigationLink {
                                SettingsView()
                            } label: {
                                moreRow(
                                    title: "Settings",
                                    subtitle: "CloudBox app preferences",
                                    systemImage: "gearshape.fill",
                                    tint: .gray
                                )
                            }
                            .buttonStyle(CloudBoxPressStyle(edgeRadius: 22))
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 34)
            }
            .background(moreBackground)
            .navigationTitle("More")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }

    private var moreBackground: some View {
        ZStack {
            background.ignoresSafeArea()
            LinearGradient(
                colors: [
                    Color(red: 0.025, green: 0.10, blue: 0.20),
                    background,
                    Color(red: 0.0, green: 0.01, blue: 0.025)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
            RadialGradient(
                colors: [Color.blue.opacity(0.16), .clear],
                center: .topLeading,
                startRadius: 10,
                endRadius: 320
            )
            .ignoresSafeArea()
        }
    }

    private var moreHero: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 16) {
                    moreHeroIcon
                    moreHeroText
                }
            } else {
                HStack(spacing: 16) {
                    moreHeroIcon
                    moreHeroText
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color(red: 0.07, green: 0.18, blue: 0.38), panel.opacity(0.82)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.blue.opacity(0.52), lineWidth: 1.25)
        }
        .shadow(color: Color.blue.opacity(0.20), radius: 22, y: 12)
    }

    private var moreHeroIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.blue.opacity(0.34), elevatedPanel.opacity(0.72)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 72, height: 72)
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.blue.opacity(0.46), lineWidth: 1)
                }

            Image(systemName: "shippingbox.fill")
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(.white)
        }
        .accessibilityHidden(true)
    }

    private var moreHeroText: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("More")
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(2)

            Text("CloudBox controls and server tools")
                .font(.body.weight(.medium))
                .foregroundStyle(muted)
                .lineLimit(3)
        }
        .fixedSize(horizontal: false, vertical: true)
        .layoutPriority(1)
    }

    private func moreRow(title: String, subtitle: String, systemImage: String, tint: Color) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        moreRowIcon(systemImage, tint: tint)
                        Spacer(minLength: 8)
                        moreRowChevron
                    }
                    moreRowText(title: title, subtitle: subtitle)
                }
            } else {
                HStack(spacing: 15) {
                    moreRowIcon(systemImage, tint: tint)
                    moreRowText(title: title, subtitle: subtitle)
                    Spacer(minLength: 8)
                    moreRowChevron
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
        .background(
            LinearGradient(
                colors: [tint.opacity(0.18), elevatedPanel.opacity(0.86), panel.opacity(0.80)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(tint.opacity(0.40), lineWidth: 1.25)
        }
        .shadow(color: tint.opacity(0.12), radius: 14, y: 8)
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(subtitle)
        .accessibilityAddTraits(.isButton)
    }

    private func moreRowIcon(_ systemImage: String, tint: Color) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 23, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 56, height: 56)
            .background(tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(tint.opacity(0.38), lineWidth: 1)
            }
            .accessibilityHidden(true)
    }

    private func moreRowText(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(.headline, design: .rounded).weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(3)

            Text(subtitle)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(muted)
                .lineLimit(3)
        }
        .fixedSize(horizontal: false, vertical: true)
        .layoutPriority(1)
    }

    private var moreRowChevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(muted)
            .cloudBoxPressNudge()
            .frame(width: 34, height: 34)
            .background(elevatedPanel.opacity(0.60), in: Circle())
            .accessibilityHidden(true)
    }
}

#Preview {
    RootTabView()
}
