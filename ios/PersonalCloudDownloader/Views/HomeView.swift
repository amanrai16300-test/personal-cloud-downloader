import CryptoKit
import Foundation
import SwiftUI
import UIKit

/// CloudBox Home. The film you left lights the room: its still fills the top of
/// the page and gives every surface below it one colour. Under it, one deck holds
/// every server fact, then the Library shows every title in one row.
///
/// Data layer: one aggregated `GET /api/home-dashboard` request feeds server,
/// downloads, network, storage and Continue Watching. Request round-trip time is
/// measured client-side. The Library is the complete `GET /api/completed-files`
/// list, grouped by the same `VideoGrouping` the Videos tab uses. Media taps reuse
/// the existing FolderVideosView and PlayerView: a Continue Watching item is
/// matched to the real `CompletedFile` (for the correct stream URL + AVPlayer/VLC
/// routing) and its saved-resume position is seeded before pushing the player.
struct HomeView: View {
    /// Top-level tab selection, injected by RootTabView so the "View Network"
    /// shortcut can switch to the existing Network tab. Optional so the view
    /// still previews standalone.
    var selectedTab: Binding<RootTabView.Tab>?
    var reconnectCycle: Int = 0
    var reconnectRefreshToken: Int = 0
    /// The page colour, owned by RootTabView because the tab bar shares it.
    var roomTone: Binding<FilmTone>?

    private let backendBaseURL = CompletedFilesAPI.baseURL
    private let refreshInterval: UInt64 = 12_000_000_000

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 1 at the default text size. Pictures that carry text grow with it.
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    @State private var dashboard = HomeDashboardState()
    @State private var refreshTask: Task<Void, Never>?
    @State private var refreshGeneration = 0
    /// When the current refresh loop was started — dedupes overlapping
    /// onAppear/foreground/reconnect-token triggers.
    @State private var lastRefreshStart: Date?
    /// Whether Home is the visible tab; foreground restarts only apply then.
    @State private var isVisible = false
    /// Pushed when a media card is tapped — the matched real `CompletedFile`,
    /// which drives PlayerView's stream URL and AVPlayer/VLC routing.
    @State private var selectedVideo: CompletedFile?
    @State private var completedVideosCache: [CompletedFile]?
    @State private var lastProcessedRecentlyAddedSet: Set<String>?
    // TEMPORARY: in-memory artwork diagnostics. Remove after root cause is proven.
    @State private var artworkDiagnosticPath: String?
    @State private var artworkDiagnosticLines: [String] = []
    @State private var showsArtworkDiagnostics = false
    @State private var isCardMatchInFlight = false
    @State private var showMediaUnavailableAlert = false
    @State private var provisioningExpirationDate: Date?
    @State private var speedHistory = SpeedHistory()
    /// The Library: every title, newest first.
    @State private var library: [LibraryTitle] = []
    /// What `library` is built from. Starts as the last saved snapshot.
    @State private var libraryFiles: [CompletedFile] = []
    @State private var progressByPath: [String: VideoProgress] = [:]
    @State private var libraryRevision = 0
    @State private var hasRestoredLibrary = false
    /// Raised by every visit, lowered once the file list and the watch progress
    /// have both arrived. Until then the next refresh asks again.
    @State private var needsLibraryPass = false
    /// The server's last progress answer, so only what changed is handed on.
    @State private var receivedProgress: [String: VideoProgress] = [:]
    @State private var stageStill: FilmStill?
    /// What `stageStill` was loaded from, and the film it belongs to.
    @State private var stageLoaded: ArtworkRequest?
    @State private var stageFilm: String?
    @State private var isScrolled = false
    @State private var isPullRefreshing = false

    private var tone: FilmTone { roomTone?.wrappedValue ?? .neutral }

    /// Drives the player push (iOS 16-compatible). Clearing on pop releases the
    /// matched file so a later tap re-matches fresh.
    private var playerPresented: Binding<Bool> {
        Binding(
            get: { selectedVideo != nil },
            set: { presented in if !presented { selectedVideo = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                page(
                    width: geo.size.width,
                    top: geo.safeAreaInsets.top,
                    bottom: geo.safeAreaInsets.bottom,
                    screenHeight: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
                )
            }
            .background(tone.room.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            // A tapped media card pushes the existing fullscreen player, exactly
            // as the Videos list does (same CompletedFile destination + flow).
            // Programmatic push via a binding (iOS 16-compatible: no
            // `navigationDestination(item:)`, which is iOS 17+).
            .navigationDestination(isPresented: playerPresented) {
                if let video = selectedVideo {
                    PlayerView(video: video, startsFullscreen: true)
                        .tint(Color.cloudBoxTint)
                }
            }
            // FolderVideosView rows navigate with CompletedFile values. Register
            // the same destination as VideosView so Home-launched series episodes
            // open the existing player flow.
            .navigationDestination(for: CompletedFile.self) { video in
                PlayerView(video: video, startsFullscreen: true)
                    .tint(Color.cloudBoxTint)
            }
            // A tapped grouped-series card pushes the exact same folder/episode
            // picker the Videos tab uses (FolderVideosView), where the user
            // selects an episode. No second episode list is built in Home.
            .navigationDestination(for: VideoFolder.self) { folder in
                FolderVideosView(folder: folder, progressByPath: progressByPath)
            }
            .onAppear {
                isVisible = true
                refreshProvisioningExpiration()
                loadCachedDashboardIfNeeded()
                restoreLibraryIfNeeded()
                applyLocalProgress()
                startRefreshLoop()
            }
            .onDisappear {
                isVisible = false
                stopRefreshLoop()
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active {
                    refreshProvisioningExpiration()
                    restoreRememberedArtworkInRenderedState(stage: "foreground-memory-restore")
                } else {
                    stopRefreshLoop()
                }
            }
            .onChange(of: reconnectCycle) { _ in
                // Foreground: restart immediately — the dashboard fetch itself
                // is Home's health check, so it never waits on the /api/health
                // probe gate. Hidden tabs stay stopped (onDisappear already did).
                if isVisible {
                    startRefreshLoop()
                }
            }
            .onChange(of: reconnectRefreshToken) { _ in
                // Under the player or another tab this waits for `onAppear`.
                guard isVisible else { return }
                startRefreshLoop(force: true)
            }
            .task(id: stageArtwork) {
                await loadStage()
            }
            .alert(
                "Video unavailable",
                isPresented: $showMediaUnavailableAlert
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Refresh Home or check the connection.")
            }
        }
        .sheet(isPresented: $showsArtworkDiagnostics) {
            artworkDiagnosticsViewer
        }
    }

    // MARK: Page

    private func page(width: CGFloat, top: CGFloat, bottom: CGFloat, screenHeight: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                stage(width: width, top: top, screenHeight: screenHeight)
                deck(width: width)
                librarySection(width: width)
                footer
            }
            // The tab bar's inset normally keeps the last row clear of it. Where
            // that inset does not arrive, the page clears the bar itself.
            .padding(.bottom, bottom > 60 ? 30 : 104)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .refreshable {
            isPullRefreshing = true
            // Should the next tick overtake this pull, it reads the library too.
            needsLibraryPass = true
            await refreshDashboard(forceLibraryReconciliation: true)
            isPullRefreshing = false
        }
        // Once the page moves, the clock gets a ground of its own.
        .overlay(alignment: .top) {
            LinearGradient(
                stops: [
                    .init(color: tone.room, location: 0.78),
                    .init(color: tone.room.opacity(0), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: top + 10)
            .offset(y: -top)
            .opacity(isScrolled ? 1 : 0)
            .animation(.easeOut(duration: 0.18), value: isScrolled)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        // The film covers the system's own spinner, so the page shows one.
        .overlay(alignment: .top) {
            if isPullRefreshing {
                ProgressView()
                    .tint(CinemaColor.ink)
                    .padding(.top, 14)
                    .transition(.opacity)
            }
        }
    }

    // MARK: Stage: the film you left, with its title and actions

    @ViewBuilder
    private func stage(width: CGFloat, top: CGFloat, screenHeight: CGFloat) -> some View {
        let height = min(max(screenHeight * 0.51, 360), 450)

        Group {
            if let item = dashboard.continueWatching {
                bill(item, width: width)
                    // The largest text sizes may need more than the stage.
                    .padding(.top, top + 44)
                    .frame(
                        maxWidth: .infinity,
                        minHeight: height * min(max(textScale, 1), 1.5),
                        alignment: .bottom
                    )
                    .background { film.accessibilityHidden(true) }
            } else {
                VStack(spacing: 8) {
                    Text(quietStage.title)
                        .cloudBoxFont(36, .bold)
                        .fontWidth(.expanded)
                        .tracking(-1.4)
                        .foregroundStyle(CinemaColor.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(quietStage.detail)
                        .cloudBoxFont(17)
                        .foregroundStyle(CinemaColor.muted)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
                .padding(.top, top + 84)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity)
            }
        }
        .overlay(alignment: .top) {
            brandHeader.padding(.top, top)
        }
        .background {
            GeometryReader { geo in
                // The stage starts at the very top of the screen.
                Color.clear.onChange(of: geo.frame(in: .global).minY < -24) { isScrolled = $0 }
            }
        }
        // Runs under the clock, up to the edge of the screen.
        .padding(.top, -top)
    }

    /// Shown when there is nothing to resume.
    private var quietStage: (title: String, detail: String) {
        if !library.isEmpty { return ("Nothing to resume", "Pick a title from your library.") }
        if dashboard.serverStatus == .loading { return ("One moment", "Reading your library.") }
        if dashboard.serverStatus != .online {
            return ("Library unavailable", "Connect to your server to see it.")
        }
        return ("No videos yet", "Finished downloads appear here.")
    }

    /// The still moves slower than the page. Pulled down, it stretches to fill.
    private var film: some View {
        GeometryReader { geo in
            let moved = geo.frame(in: .global).minY
            let pull = max(moved, 0)
            let drift = reduceMotion ? 0 : max(-moved, 0) * 0.3

            ZStack {
                tone.deck
                if let stageStill {
                    FilmStillImage(still: stageStill)
                        .offset(y: drift)
                        .id(ObjectIdentifier(stageStill))
                        .transition(.opacity)
                }
                LinearGradient(
                    stops: [
                        .init(color: tone.room.opacity(0.62), location: 0),
                        .init(color: tone.room.opacity(0.62), location: 0.20),
                        .init(color: tone.room.opacity(0), location: 0.42),
                        .init(color: tone.room, location: 0.97)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: geo.size.width, height: geo.size.height + pull)
            .clipped()
            .offset(y: -pull)
        }
        .allowsHitTesting(false)
    }

    private var brandHeader: some View {
        HStack(spacing: 12) {
            Text("CloudBox")
                .cloudBoxFont(19, .bold)
                .fontWidth(.expanded)
                .tracking(-0.4)
                .accessibilityAddTraits(.isHeader)
                .onLongPressGesture(minimumDuration: 2) {
                    showsArtworkDiagnostics = true
                }

            Spacer(minLength: 0)

            Text(dashboard.greetingText)
                .cloudBoxFont(15, .medium)
                .multilineTextAlignment(.trailing)
        }
        .foregroundStyle(CinemaColor.ink)
        .padding(.horizontal, 20)
        .frame(minHeight: 40)
    }

    private func bill(_ item: HomeMediaItem, width: CGFloat) -> some View {
        let isLong = item.title.count > 14
        let isNarrow = width <= 340
        let base = (isLong ? 34 : isNarrow ? 40 : 52) * min(max(textScale, 1), 1.3)
        let isLarge = dynamicTypeSize.isAccessibilitySize
        let keys = isLarge
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))

        return VStack(spacing: 0) {
            Text(item.title)
                .font(.system(
                    size: TitleFit.size(item.title, base: base, width: .expanded, room: width - 40),
                    weight: .bold
                ).leading(.tight))
                .fontWidth(.expanded)
                .tracking(isLong ? -1.2 : -2)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 14) {
                if let subtitle = item.subtitleText ?? item.yearText {
                    Text(subtitle)
                }
                Text(item.remainingText)
                    .monospacedDigit()
            }
            .cloudBoxFont(16, .medium)
            .lineLimit(2)
            .padding(.top, 8)
            .padding(.bottom, 14)

            keys {
                Button {
                    openMedia(item)
                } label: {
                    HStack(spacing: isNarrow ? 6 : 10) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 17, weight: .semibold))
                        Text("Continue Watching")
                            .cloudBoxFont(isNarrow ? 15 : 17, .semibold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(CinemaColor.on)
                    .padding(.horizontal, isNarrow ? 8 : 16)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(CinemaColor.ink)
                    .overlay(alignment: .bottom) {
                        ProgressStrip(
                            fraction: item.progressFraction,
                            fill: CinemaColor.on,
                            track: CinemaColor.on.opacity(0.22)
                        )
                        .frame(height: 5)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(CloudBoxPressStyle(size: .control))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(continueWatchingAccessibilityLabel(for: item))
                .accessibilityValue(item.watchProgressAccessibilityValue)

                Button {
                    selectedTab?.wrappedValue = .videos
                } label: {
                    Text("See all")
                        .cloudBoxFont(17, .semibold)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, isNarrow ? 12 : 18)
                        .frame(maxWidth: isLarge ? .infinity : nil, minHeight: 52)
                        .background(tone.deck, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(CloudBoxPressStyle(size: .control))
                .accessibilityLabel("See all videos")
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(CinemaColor.ink)
        .padding(.horizontal, 20)
        .padding(.bottom, 22)
    }

    /// Identity of the still on stage, so it reloads only when that changes.
    private var stageArtwork: ArtworkRequest {
        let item = dashboard.continueWatching
        return ArtworkRequest(
            official: item?.officialBackdropURL,
            thumbnail: item?.wideArtworkURL == item?.officialBackdropURL
                ? item?.thumbnailArtworkURL
                : item?.wideArtworkURL,
            isActive: scenePhase == .active,
            isLive: isLive
        )
    }

    private func loadStage() async {
        let request = stageArtwork
        guard request.isActive else { return }
        guard let item = dashboard.continueWatching else {
            stageStill = nil
            stageLoaded = nil
            // Only the server can say that there is nothing to resume.
            if request.isLive {
                withAnimation(CloudBoxMotion.arrive) { roomTone?.wrappedValue = .neutral }
                Self.remember(.neutral)
            }
            return
        }
        guard stageStill == nil || !request.hasSamePictures(as: stageLoaded) else { return }

        logArtworkDiagnostic(stage: "view-appear", item: item, wide: true)
        let result = await HomeArtwork.still(for: request, officialPixels: 1_600, thumbnailPixels: 1_600)
        guard !Task.isCancelled else { return }
        logArtworkDiagnostic(
            stage: result == nil ? "loader-failure" : "loader-success",
            item: item,
            wide: true
        )

        guard let result else {
            // The film on stage keeps its picture. Another film's has to go.
            if stageFilm != item.videoId {
                withAnimation(CloudBoxMotion.arrive) { stageStill = nil }
            }
            return
        }
        stageFilm = item.videoId
        stageLoaded = result.isFinal(for: request) ? request : nil
        guard result.still !== stageStill else { return }
        withAnimation(CloudBoxMotion.arrive) {
            stageStill = result.still
            roomTone?.wrappedValue = result.still.tone
        }
        Self.remember(result.still.tone)
    }

    /// The last page colour, so a launch does not start in another one.
    static var rememberedTone: FilmTone {
        guard let saved = UserDefaults.standard.array(forKey: roomToneKey) as? [Double],
              saved.count == 2 else { return .neutral }
        return FilmTone(hue: saved[0], chroma: saved[1])
    }

    private static let roomToneKey = "homeRoomToneV1"

    private static func remember(_ tone: FilmTone) {
        UserDefaults.standard.set([tone.hue, tone.chroma], forKey: roomToneKey)
    }

    // MARK: Deck: every server fact in one place

    private func deck(width: CGFloat) -> some View {
        let sizes = DeckSizes(width: width)

        return VStack(spacing: 0) {
            if refreshUrgency == .due { refreshRow }
            hostRow(sizes)
            rule
            readings(sizes, width: width - sizes.margin * 2)
            rule
            if refreshUrgency != .due { refreshRow }
        }
        .foregroundStyle(CinemaColor.ink)
        .background(tone.deck)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, sizes.margin)
        // Counts and status text settle with a short ease when fresh data lands.
        .animation(reduceMotion ? nil : CloudBoxMotion.arrive, value: dashboard.lastUpdated)
    }

    private var rule: some View {
        CinemaColor.line.frame(height: 1)
    }

    /// A live answer from an online server, as opposed to retained data.
    private var isLive: Bool { dashboard.serverStatus == .online }
    /// A failed answer. While a retry runs the deck is checking, not offline.
    private var isOffline: Bool {
        dashboard.serverStatus == .offline && !dashboard.isCheckingUnknownServer
    }

    /// Switches to the existing Network tab.
    private func hostRow(_ sizes: DeckSizes) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: sizes.hostGap))

        return Button {
            selectedTab?.wrappedValue = .network
        } label: {
            layout {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Oracle Tokyo")
                        .cloudBoxFont(19, .bold)
                        .fontWidth(.expanded)
                        .tracking(-0.4)

                    HStack(spacing: 7) {
                        Text(dashboard.connectionLabel)
                            .fontWeight(.semibold)
                            .foregroundColor(connectionColor)
                        Text(connectionDetail)
                            .foregroundColor(CinemaColor.muted)
                            .monospacedDigit()
                    }
                    .cloudBoxFont(sizes.hostDetail)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .contentTransition(.opacity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 5) {
                    Text("View Network")
                        .cloudBoxFont(sizes.hostLink, .semibold)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .cloudBoxPressNudge()
                }
                .fixedSize()
            }
            .padding(.horizontal, sizes.hostPadding)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(CinemaPressStyle(kind: .wash))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Oracle Tokyo, \(dashboard.connectionLabel), \(connectionDetail)")
        .accessibilityHint("Opens the Network tab")
        .accessibilityAddTraits(.isButton)
    }

    private var connectionColor: Color {
        if dashboard.isCheckingUnknownServer { return CinemaColor.ink }
        switch dashboard.serverStatus {
        case .loading: return CinemaColor.ink
        case .online: return CinemaColor.good
        case .offline: return CinemaColor.bad
        }
    }

    private var connectionDetail: String {
        if isLive, let latencyMs = dashboard.latencyMs { return "\(latencyMs) ms request time" }
        if let cachedDataAgeText { return cachedDataAgeText }
        return dashboard.latencyValueText + dashboard.latencyDescriptionText
    }

    private var cachedDataAgeText: String? {
        guard dashboard.isShowingCachedData, let age = dataAge else { return nil }
        return "Last updated \(age)"
    }

    private var dataAge: String? {
        guard let lastUpdated = dashboard.lastUpdated else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: lastUpdated, relativeTo: Date())
    }

    @ViewBuilder
    private func readings(_ sizes: DeckSizes, width: CGFloat) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 20) {
                networkReading(sizes)
                storageReading(sizes)
                downloadsReading(sizes)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            let part = width / 2.98
            HStack(alignment: .top, spacing: 0) {
                networkReading(sizes)
                    .padding(.leading, sizes.firstLead)
                    .frame(width: part, alignment: .leading)
                storageReading(sizes)
                    .padding(.leading, sizes.lead)
                    .frame(width: part * 0.94, alignment: .leading)
                downloadsReading(sizes)
                    .padding(.leading, sizes.lead)
                    .padding(.trailing, sizes.trail)
                    .frame(width: part * 1.04, alignment: .leading)
            }
            .padding(.vertical, 11)
        }
    }

    private func networkReading(_ sizes: DeckSizes) -> some View {
        let speed = isLive ? dashboard.networkBytesPerSecond : nil

        return VStack(alignment: .leading, spacing: 0) {
            readingName("Network")
            readingValue(
                speed == nil ? "No reading" : dashboard.networkSpeedText,
                size: speed == nil ? min(17, sizes.value) : sizes.value
            )

            SpeedTrace(history: speedHistory)
                .opacity(isLive ? 1 : 0.4)
                .frame(height: 40)
                .padding(.top, 6)
                .padding(.bottom, 7)

            if isLive {
                readingDetail(dashboard.receivedText.map { "\($0) down" } ?? " ", size: sizes.detail)
                readingDetail(dashboard.sentText.map { "\($0) up" } ?? " ", size: sizes.detail)
            } else {
                readingDetail(dataAge ?? " ", size: sizes.detail)
                readingDetail(" ", size: sizes.detail)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func storageReading(_ sizes: DeckSizes) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            readingName("Storage")
            readingValue(
                [dashboard.storageUsedValue, dashboard.storageUsedUnit].compactMap { $0 }.joined(separator: " "),
                size: sizes.value
            )

            ProgressStrip(
                fraction: dashboard.storageFraction,
                fill: CinemaColor.ink,
                track: CinemaColor.track
            )
            .frame(height: 10)
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            .opacity(isOffline ? 0.5 : 1)
            .frame(height: 40)
            .padding(.top, 6)
            .padding(.bottom, 7)

            readingDetail(dashboard.storageTotalText, size: sizes.detail)
            readingDetail(dashboard.rootDiskText, size: sizes.detail)
        }
        .accessibilityElement(children: .combine)
    }

    private func downloadsReading(_ sizes: DeckSizes) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            readingName("Downloads")
            readingValue("\(dashboard.torrentCountText) active", size: sizes.value)

            readingName("Library")
                .frame(height: 40 * max(textScale, 1), alignment: .bottomLeading)
                .padding(.top, 6)
                .padding(.bottom, 7)

            readingDetail(dashboard.videoCountText, size: sizes.detail)
            readingDetail(dashboard.filesIndexText, size: sizes.detail)
        }
        .accessibilityElement(children: .combine)
    }

    private func readingName(_ text: String) -> some View {
        Text(text)
            .cloudBoxFont(14, .medium)
            .foregroundStyle(CinemaColor.muted)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private func readingValue(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .cloudBoxFont(size, .semibold)
            .tracking(-0.4)
            .monospacedDigit()
            .foregroundStyle(isOffline ? CinemaColor.muted : CinemaColor.ink)
            .contentTransition(.numericText())
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .frame(minHeight: 25)
    }

    private func readingDetail(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .cloudBoxFont(size)
            .monospacedDigit()
            .foregroundStyle(CinemaColor.muted)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
    }

    // MARK: Installed provisioning profile expiry

    private enum RefreshUrgency {
        case unknown, calm, soon, due
    }

    private var refreshUrgency: RefreshUrgency {
        guard let provisioningExpirationDate else { return .unknown }
        switch remainingProvisioningDays(until: provisioningExpirationDate) {
        case 0...1: return .due
        case 2...3: return .soon
        default: return .calm
        }
    }

    /// The last row of the deck. On the last day it moves to the top, in red.
    private var refreshRow: some View {
        let isDue = refreshUrgency == .due

        return HStack(spacing: 8) {
            if isDue {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .semibold))
            }

            Text(refreshText)
                .cloudBoxFont(15, isDue ? .semibold : .medium)
                .foregroundStyle(isDue ? CinemaColor.on : refreshUrgency == .soon ? CinemaColor.warn : CinemaColor.ink)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let provisioningExpirationDate {
                Text(provisioningExpirationDate.formatted(
                    .dateTime.day().month(.abbreviated).hour().minute()
                ))
                .cloudBoxFont(15, .medium)
                .foregroundStyle(isDue ? CinemaColor.on : CinemaColor.muted)
                .multilineTextAlignment(.trailing)
            }
        }
        .foregroundStyle(CinemaColor.on)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 46)
        .background(isDue ? CinemaColor.bad : Color.clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("App Refresh")
        .accessibilityValue(appRefreshAccessibilityValue)
    }

    private var refreshText: String {
        guard let provisioningExpirationDate else { return "App refresh date unavailable" }
        let days = remainingProvisioningDays(until: provisioningExpirationDate)
        return "App refresh in \(days) \(days == 1 ? "day" : "days")"
    }

    private var appRefreshAccessibilityValue: String {
        guard let expirationDate = provisioningExpirationDate else {
            return "Refresh status unavailable"
        }
        return "\(remainingProvisioningDays(until: expirationDate)) days remaining. Expires \(expirationDate.formatted(date: .long, time: .shortened))."
    }

    private func remainingProvisioningDays(until expirationDate: Date) -> Int {
        max(0, Int(ceil(expirationDate.timeIntervalSinceNow / 86_400)))
    }

    private func refreshProvisioningExpiration() {
        guard
            let profileURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
            let profileData = try? Data(contentsOf: profileURL),
            let plistStart = profileData.range(of: Data("<?xml".utf8))?.lowerBound,
            let plistEnd = profileData.range(
                of: Data("</plist>".utf8),
                in: plistStart..<profileData.endIndex
            )?.upperBound
        else {
            provisioningExpirationDate = nil
            return
        }

        let plistData = profileData.subdata(in: plistStart..<plistEnd)
        let profile = try? PropertyListSerialization.propertyList(from: plistData, format: nil)
        provisioningExpirationDate = (profile as? [String: Any])?["ExpirationDate"] as? Date
    }

    // MARK: Library: every title, in one row

    @ViewBuilder
    private func librarySection(width: CGFloat) -> some View {
        if !library.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Library")
                        .cloudBoxFont(22, .bold)
                        .fontWidth(.expanded)
                        .tracking(-0.5)
                        .accessibilityAddTraits(.isHeader)

                    Spacer(minLength: 8)

                    Button {
                        selectedTab?.wrappedValue = .videos
                    } label: {
                        Text("View all")
                            .cloudBoxFont(15, .semibold)
                            .padding(.leading, 12)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CloudBoxPressStyle(size: .control))
                    .accessibilityLabel("View all videos")
                }
                .foregroundStyle(CinemaColor.ink)
                .padding(.horizontal, 20)
                .padding(.top, 4)

                LibraryRow(
                    titles: library,
                    posterWidth: (width <= 340 ? 136 : 152) * min(max(textScale, 1), 1.35),
                    rowWidth: width,
                    isLive: isLive,
                    open: { selectedVideo = $0 },
                    onArtwork: logLibraryArtwork
                )
                .equatable()
                .padding(.top, 10)
            }
            .padding(.bottom, 4)
        }
    }

    private func logLibraryArtwork(_ title: LibraryTitle, stage: String) {
        guard let artworkDiagnosticPath, title.paths.contains(artworkDiagnosticPath),
              let item = dashboard.recentlyAdded.first(where: {
                  normalizePath($0.relativePath) == artworkDiagnosticPath
              }) else { return }
        logArtworkDiagnostic(stage: stage, item: item)
    }

    // MARK: Foot: system status and the way to Tailscale

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            rule
            footerRow(
                icon: isLive ? "checkmark.shield.fill" : "exclamationmark.triangle.fill",
                tint: isLive
                    ? CinemaColor.good
                    : dashboard.isCheckingUnknownServer ? CinemaColor.muted : CinemaColor.bad,
                title: dashboard.isCheckingUnknownServer ? "Checking systems" : dashboard.systemStatusText,
                detail: dashboard.uptimeText
            )
            .accessibilityElement(children: .combine)

            rule
            // Opens the Tailscale app via its custom scheme.
            Link(destination: URL(string: "tailscale://")!) {
                HStack(spacing: 14) {
                    footerRow(
                        icon: "globe",
                        tint: CinemaColor.ink,
                        title: "Open Tailscale",
                        detail: "Private connection / VPN route"
                    )
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 17, weight: .semibold))
                        .cloudBoxPressNudge(x: 2, y: -2)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CinemaPressStyle(kind: .fade))
            .accessibilityLabel("Open Tailscale")

            // Not `isOffline`: a retry must not move the page.
            if dashboard.serverStatus != .offline {
                rule
                Text("Your private cloud. Always connected.")
                    .cloudBoxFont(14)
                    .foregroundStyle(CinemaColor.muted)
                    .padding(.top, 12)
            }
        }
        .foregroundStyle(CinemaColor.ink)
        .padding(.horizontal, 20)
        .padding(.top, 26)
    }

    private func footerRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .cloudBoxFont(17, .semibold)
                Text(detail)
                    .cloudBoxFont(14)
                    .foregroundStyle(CinemaColor.muted)
                    .contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 62)
    }

    // MARK: Artwork diagnostics

    private func logArtworkDiagnostic(
        stage: String,
        item: HomeMediaItem,
        reconciliation: Bool? = nil,
        selectedURL: URL? = nil,
        wide: Bool = false
    ) {
        guard let artworkDiagnosticPath,
              normalizePath(item.relativePath) == artworkDiagnosticPath else { return }
        let reconciliationText = reconciliation.map(String.init) ?? "n/a"
        let effectiveURL = selectedURL?.absoluteString ?? (wide ? item.wideArtworkURL : item.portraitArtworkURL)?.absoluteString
        let source = diagnosticArtworkSource(item: item, effectiveURL: effectiveURL, wide: wide)
        let byteCache = selectedURL.map {
            URLCache.shared.cachedResponse(for: URLRequest(url: $0)) == nil ? "miss" : "hit"
        } ?? "n/a"
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let line = "[HomeArtworkDiag] timestamp=\(timestamp) stage=\(stage) id=\(item.videoId) "
            + "pathKey=\(diagnosticURLReference(item.relativePath)) poster=\(diagnosticURLReference(item.posterURL)) "
            + "thumbnail=\(diagnosticURLReference(item.localThumbnailURL)) "
            + "effective=\(diagnosticURLReference(effectiveURL)) source=\(source) byteCache=\(byteCache) reconcile=\(reconciliationText) "
            + "loaderKey=\(diagnosticURLReference(effectiveURL)) generation=\(refreshGeneration)"

        print(line)
        artworkDiagnosticLines.append(line)
        if artworkDiagnosticLines.count > 200 {
            artworkDiagnosticLines.removeFirst(artworkDiagnosticLines.count - 200)
        }
    }

    /// TEMPORARY: preserves URL equality evidence without exposing URL contents.
    private func diagnosticURLReference(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "nil" }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in raw.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "set[key:\(String(hash, radix: 16))]"
    }

    private func diagnosticArtworkSource(item: HomeMediaItem, effectiveURL: String?, wide: Bool) -> String {
        guard let effectiveURL else { return "none" }
        let official = wide ? item.backdropURL : item.posterURL
        if official?.trimmingCharacters(in: .whitespacesAndNewlines) == effectiveURL { return "official" }
        if item.localThumbnailURL?.trimmingCharacters(in: .whitespacesAndNewlines) == effectiveURL { return "thumbnail" }
        return "other"
    }

    private func logArtworkMemoryDiagnostic(stage: String, outcome: String, before: Int, after: Int) {
        guard let artworkDiagnosticPath else { return }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let line = "[HomeArtworkDiag] timestamp=\(timestamp) stage=\(stage) "
            + "pathKey=\(diagnosticURLReference(artworkDiagnosticPath)) memory=\(outcome) "
            + "entriesBefore=\(before) entriesAfter=\(after) generation=\(refreshGeneration)"
        print(line)
        artworkDiagnosticLines.append(line)
        if artworkDiagnosticLines.count > 200 {
            artworkDiagnosticLines.removeFirst(artworkDiagnosticLines.count - 200)
        }
    }

    private func logFreshArtworkMemoryMerge(raw: HomeMediaItem, merged: HomeMediaItem) {
        guard let artworkDiagnosticPath,
              normalizePath(raw.relativePath) == artworkDiagnosticPath else { return }
        let known = UserDefaults.standard.dictionary(forKey: Self.knownArtworkKey) as? [String: [String: String]]
        let remembered = known?[artworkDiagnosticPath]
        let rememberedPoster = remembered?["poster"]
        let effectiveURL = merged.portraitArtworkURL?.absoluteString
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let line = "[HomeArtworkDiag] timestamp=\(timestamp) stage=fresh-memory-merge id=\(merged.videoId) "
            + "pathKey=\(diagnosticURLReference(merged.relativePath)) rawPoster=\(diagnosticURLReference(raw.posterURL)) "
            + "rememberedPoster=\(diagnosticURLReference(rememberedPoster)) mergedPoster=\(diagnosticURLReference(merged.posterURL)) "
            + "source=\(diagnosticArtworkSource(item: merged, effectiveURL: effectiveURL, wide: false)) generation=\(refreshGeneration)"
        print(line)
        artworkDiagnosticLines.append(line)
        if artworkDiagnosticLines.count > 200 {
            artworkDiagnosticLines.removeFirst(artworkDiagnosticLines.count - 200)
        }
    }

    /// TEMPORARY: opened by a two-second long press on the existing Home title.
    private var artworkDiagnosticsViewer: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView([.horizontal, .vertical]) {
                    Text(
                        artworkDiagnosticLines.isEmpty
                            ? "No artwork diagnostics collected yet."
                            : artworkDiagnosticLines.joined(separator: "\n")
                    )
                    .font(.caption.monospaced())
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }

                Divider()

                HStack {
                    Button("Clear Logs", role: .destructive) {
                        artworkDiagnosticLines.removeAll(keepingCapacity: true)
                    }
                    .disabled(artworkDiagnosticLines.isEmpty)

                    Spacer()

                    Button("Copy Logs") {
                        UIPasteboard.general.string = artworkDiagnosticLines.joined(separator: "\n")
                    }
                    .disabled(artworkDiagnosticLines.isEmpty)
                }
                .padding()
            }
            .navigationTitle("Home Artwork Logs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        showsArtworkDiagnostics = false
                    }
                }
            }
        }
    }

    private func continueWatchingAccessibilityLabel(for item: HomeMediaItem) -> String {
        [item.title, item.subtitleText, "Watch progress"]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    // MARK: Media open — reuse the existing VideosView → PlayerView flow.

    /// Open the existing player for a home media item. The home payload omits the
    /// stream URL (and AVPlayer/VLC routing keys off the file extension), so the
    /// item is matched to the real `CompletedFile` from `/api/completed-files`
    /// by its stable relative path — the same identity VideosView uses. Resume
    /// is seeded into the shared saved-position store (keyed by the matched
    /// file's `path`, the VLC resume key) so playback resumes at the backend
    /// `position_seconds`. Playback never uses the artwork/thumbnail.
    private func openMedia(_ item: HomeMediaItem) {
        if let cachedVideos = completedVideosCache,
           let matched = matchVideo(for: item, in: cachedVideos) {
            seedResume(for: matched, item: item)
            selectedVideo = matched
            return
        }

        guard !isCardMatchInFlight else { return }
        isCardMatchInFlight = true
        let generation = refreshGeneration

        Task {
            let fetchedVideos = try? await CompletedFilesAPI.fetchVideos()
            await MainActor.run {
                defer { isCardMatchInFlight = false }
                guard !Task.isCancelled, generation == refreshGeneration else { return }
                guard let fetchedVideos else {
                    showMediaUnavailableAlert = true
                    return
                }

                completedVideosCache = fetchedVideos
                guard let matched = matchVideo(for: item, in: fetchedVideos) else {
                    showMediaUnavailableAlert = true
                    return
                }
                seedResume(for: matched, item: item)
                selectedVideo = matched
            }
        }
    }

    private func normalizePath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
    }

    /// Seed the saved-resume position so the VLC engine resumes at the backend
    /// `position_seconds`. Keyed by the matched file's `path` (PlayerView's VLC
    /// `resumeKey`). Only seeds when a real duration is known (the store ignores
    /// zero-duration entries). Native AVPlayer formats don't resume in this app,
    /// so this affects mkv/avi/webm — matching existing behavior.
    private func seedResume(for matched: CompletedFile, item: HomeMediaItem) {
        guard item.durationSeconds > 0, item.positionSeconds > 0 else { return }
        let progress = VideoProgress.local(
            path: matched.path,
            timeMs: item.positionSeconds * 1000,
            durationMs: item.durationSeconds * 1000
        )
        VLCPlayerController.importProgressSnapshot([matched.path: progress])
    }

    // MARK: Refresh loop

    private func startRefreshLoop(force: Bool = false) {
        // Dedupe: onAppear, foreground reconnect, and the reconnect token can
        // all fire within moments of each other. If a loop is already running
        // and its refresh started seconds ago, keep it instead of restarting
        // the whole fetch chain.
        if !force,
           refreshTask != nil,
           let last = lastRefreshStart,
           Date().timeIntervalSince(last) < 3 {
            return
        }
        refreshTask?.cancel()
        refreshGeneration += 1
        lastRefreshStart = Date()
        needsLibraryPass = true
        refreshTask = Task {
            await refreshDashboard()

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: refreshInterval)
                guard !Task.isCancelled else { return }
                await refreshDashboard()
            }
        }
    }

    private func stopRefreshLoop() {
        refreshTask?.cancel()
        refreshTask = nil
        refreshGeneration += 1
    }

    private func refreshDashboard(
        forceLibraryReconciliation: Bool = false
    ) async {
        let generation = await MainActor.run {
            refreshGeneration += 1
            dashboard.isRefreshing = true
            if !dashboard.hasLoaded {
                dashboard.serverStatus = .loading
            }
            return refreshGeneration
        }

        let result = await fetchDashboard()

        // Phase 1: apply the dashboard as soon as it arrives — first paint
        // never waits for the library fetch.
        await MainActor.run {
            guard generation == refreshGeneration else { return }
            dashboard = makeState(from: result)
            if let result, dashboard.networkBytesPerSecond != nil {
                speedHistory.record(
                    received: dashboard.receivedBytesPerSecond ?? 0,
                    sent: dashboard.sentBytesPerSecond ?? 0,
                    at: result.fetchedAt ?? Date()
                )
            }
        }

        guard let response = result?.response else { return }
        let items = response.recentlyAdded ?? []
        if artworkDiagnosticPath == nil, let firstItem = items.first {
            artworkDiagnosticPath = normalizePath(firstItem.relativePath)
        }
        let recentlyAddedSet = recentlyAddedIdentitySet(for: items)
        let shouldReconcileLibrary = await MainActor.run {
            guard generation == refreshGeneration else { return false }
            // Every visit reads the whole list: a file that was deleted, or added
            // with an old date, does not show in Recently Added.
            return forceLibraryReconciliation
                || needsLibraryPass
                || completedVideosCache == nil
                || lastProcessedRecentlyAddedSet != recentlyAddedSet
        }
        if let diagnosticItem = items.first(where: {
            normalizePath($0.relativePath) == artworkDiagnosticPath
        }) {
            logArtworkDiagnostic(
                stage: "refresh-response",
                item: diagnosticItem,
                reconciliation: shouldReconcileLibrary
            )
        }
        guard shouldReconcileLibrary else { return }

        // Phase 2: the complete library and its watch progress. Guarded by the
        // same generation, so a stale answer never overwrites a newer refresh.
        let fetchedVideos = try? await CompletedFilesAPI.fetchVideos()
        let fetchedProgress = try? await CompletedFilesAPI.fetchVideoProgress()
        let mergedProgress: [String: VideoProgress]?
        if let fetchedProgress {
            mergedProgress = await mergedWithLocal(fetchedProgress)
        } else {
            mergedProgress = nil
        }

        let isCurrent = await MainActor.run {
            guard generation == refreshGeneration else {
                if let diagnosticItem = items.first(where: {
                    normalizePath($0.relativePath) == artworkDiagnosticPath
                }) {
                    logArtworkDiagnostic(stage: "reconcile-rejected", item: diagnosticItem)
                }
                return false
            }
            if let fetchedVideos {
                completedVideosCache = fetchedVideos
                lastProcessedRecentlyAddedSet = recentlyAddedSet
                libraryFiles = fetchedVideos
                pruneKnownArtwork(to: fetchedVideos)
            }
            if let fetchedProgress, let mergedProgress {
                progressByPath = mergedProgress
                // A title opened here resumes where the server has it, unless this
                // device has a newer position.
                for (path, progress) in fetchedProgress where receivedProgress[path] != progress {
                    VLCPlayerController.mergeProgressForPlayback(progress, path: path)
                }
                receivedProgress = fetchedProgress
            }
            if fetchedVideos != nil, fetchedProgress != nil { needsLibraryPass = false }
            if let diagnosticItem = items.first(where: {
                normalizePath($0.relativePath) == artworkDiagnosticPath
            }) {
                logArtworkDiagnostic(stage: "reconcile-applied", item: diagnosticItem)
            }
            return true
        }
        guard isCurrent else { return }
        await rebuildLibrary()

        if fetchedVideos != nil {
            let snapshot = LibrarySnapshot(files: libraryFiles, progress: progressByPath)
            Task.detached(priority: .utility) { snapshot.save() }
        }
    }

    // MARK: Library

    /// The full library from the last visit, so the row is there at launch and
    /// while the server is out of reach. A live list replaces it.
    private func restoreLibraryIfNeeded() {
        guard !hasRestoredLibrary else { return }
        hasRestoredLibrary = true
        Task {
            let snapshot = await Task.detached(priority: .userInitiated) { LibrarySnapshot.load() }.value
            // A live list came first, even an empty one: it wins.
            guard let snapshot, libraryFiles.isEmpty, completedVideosCache == nil else { return }
            libraryFiles = snapshot.completedFiles
            let merged = await mergedWithLocal(snapshot.progress)
            // A live answer may have come first.
            if progressByPath.isEmpty { progressByPath = merged }
            await rebuildLibrary()
        }
    }

    /// Reads a date for every entry, so it runs off the main actor.
    private func mergedWithLocal(_ progress: [String: VideoProgress]) async -> [String: VideoProgress] {
        let local = VLCPlayerController.localProgressSnapshot()
        let resumedAt = local.compactMapValues {
            VLCPlayerController.resumablePosition(for: $0.path)?.updatedAt
        }
        return await Task.detached(priority: .userInitiated) {
            LibraryTitle.progress(backend: progress, local: local, resumedAt: resumedAt)
        }.value
    }

    /// Back from the player: show its last position at once. The refresh that
    /// follows brings the server's answer.
    private func applyLocalProgress() {
        guard !libraryFiles.isEmpty else { return }
        let revision = libraryRevision
        Task {
            let merged = await mergedWithLocal(receivedProgress.isEmpty ? progressByPath : receivedProgress)
            // A refresh that finished in the meantime knows more.
            guard revision == libraryRevision else { return }
            progressByPath = merged
            await rebuildLibrary()
        }
    }

    /// Grouping, dates and names are worked out off the main actor. A result that
    /// changes nothing leaves the row alone, so it never loses its place.
    private func rebuildLibrary() async {
        libraryRevision += 1
        let revision = libraryRevision
        let files = libraryFiles
        let progress = progressByPath
        let known = UserDefaults.standard.dictionary(forKey: Self.knownArtworkKey) as? [String: [String: String]] ?? [:]
        let items = dashboard.recentlyAdded + (dashboard.continueWatching.map { [$0] } ?? [])

        let titles = await Task.detached(priority: .userInitiated) {
            LibraryTitle.all(files: files, progress: progress, artwork: known, items: items)
        }.value
        guard revision == libraryRevision, titles != library else { return }
        library = titles
    }

    /// Posters are kept for as long as their file is in the library.
    private func pruneKnownArtwork(to files: [CompletedFile]) {
        guard !files.isEmpty,
              let known = UserDefaults.standard.dictionary(forKey: Self.knownArtworkKey) as? [String: [String: String]]
        else { return }
        let paths = Set(files.flatMap { [normalizePath($0.path), normalizePath($0.name)] })
        let kept = known.filter { paths.contains($0.key) }
        guard kept.count != known.count else { return }
        UserDefaults.standard.set(kept, forKey: Self.knownArtworkKey)
    }

    // MARK: Cache-first launch

    private static let dashboardCacheKey = "homeDashboardCacheV1"
    private static let dashboardCacheTimestampKey = "homeDashboardCacheTimestampV1"
    /// Official-artwork memory: normalized relative path → ["poster"/"backdrop"
    /// → URL string]. The raw dashboard snapshot is the *last* response
    /// verbatim, which may predate TMDB enrichment; this memory never forgets a
    /// poster once one has been received, so cache-first launches can prefer it.
    private static let knownArtworkKey = "homeKnownOfficialArtworkV1"

    /// Record every official poster/backdrop present in a fresh response.
    /// Existing values are kept when a later response omits them (a response
    /// can regress to thumbnail-only after a backend restart). Titles that have
    /// left the response keep their poster for the Library, see
    /// `pruneKnownArtwork(to:)`.
    private func rememberOfficialArtwork(from response: HomeDashboardResponse) {
        let items = (response.recentlyAdded ?? []) + (response.continueWatching.map { [$0] } ?? [])
        guard !items.isEmpty else { return }
        let known = UserDefaults.standard.dictionary(forKey: Self.knownArtworkKey) as? [String: [String: String]] ?? [:]
        var updated = known
        for item in items {
            let key = normalizePath(item.relativePath)
            var entry = updated[key] ?? [:]
            if let poster = item.posterURL?.trimmingCharacters(in: .whitespacesAndNewlines), !poster.isEmpty {
                entry["poster"] = poster
            }
            if let backdrop = item.backdropURL?.trimmingCharacters(in: .whitespacesAndNewlines), !backdrop.isEmpty {
                entry["backdrop"] = backdrop
            }
            if !entry.isEmpty { updated[key] = entry }
        }
        if let artworkDiagnosticPath {
            let oldEntry = known[artworkDiagnosticPath]
            let newEntry = updated[artworkDiagnosticPath]
            let outcome: String
            if oldEntry != nil, newEntry == nil {
                outcome = "pruned"
            } else if oldEntry == nil, newEntry != nil {
                outcome = "added"
            } else if oldEntry != newEntry {
                outcome = "overwritten"
            } else {
                outcome = newEntry == nil ? "absent" : "unchanged"
            }
            logArtworkMemoryDiagnostic(
                stage: "memory-write",
                outcome: outcome,
                before: known.count,
                after: updated.count
            )
        }
        guard updated != known else { return }
        UserDefaults.standard.set(updated, forKey: Self.knownArtworkKey)
    }

    /// Read once for a whole response: it holds every poster in the library.
    private var knownArtwork: [String: [String: String]]? {
        UserDefaults.standard.dictionary(forKey: Self.knownArtworkKey) as? [String: [String: String]]
    }

    /// Fill missing official artwork on a cached item from the artwork memory.
    /// The generated thumbnail remains the fallback only when no official
    /// poster has ever been received for this path.
    private func mergingRememberedArtwork(
        _ item: HomeMediaItem,
        known: [String: [String: String]]?
    ) -> HomeMediaItem {
        let posterMissing = (item.posterURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
        let backdropMissing = (item.backdropURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
        let key = normalizePath(item.relativePath)
        let entry = known?[key]
        if key == artworkDiagnosticPath {
            logArtworkMemoryDiagnostic(
                stage: "memory-lookup",
                outcome: entry == nil ? (known == nil ? "store-missing" : "key-miss") : "hit",
                before: known?.count ?? 0,
                after: known?.count ?? 0
            )
        }
        guard posterMissing || backdropMissing, let entry
        else { return item }

        var merged = item
        if posterMissing, let poster = entry["poster"] { merged.posterURL = poster }
        if backdropMissing, let backdrop = entry["backdrop"] { merged.backdropURL = backdrop }
        if merged.posterURL != item.posterURL || merged.backdropURL != item.backdropURL {
            logArtworkDiagnostic(stage: "artwork-memory-merge", item: merged)
        }
        return merged
    }

    /// Fresh dashboard payloads can arrive before TMDB enrichment completes.
    /// Preserve only remembered official artwork; every other fresh field stays
    /// authoritative and unchanged.
    private func mergingRememberedArtwork(into response: HomeDashboardResponse) -> HomeDashboardResponse {
        let rawDiagnosticItem = response.recentlyAdded?.first(where: {
            normalizePath($0.relativePath) == artworkDiagnosticPath
        })
        let known = knownArtwork
        var merged = response
        merged.continueWatching = merged.continueWatching.map { mergingRememberedArtwork($0, known: known) }
        merged.recentlyAdded = merged.recentlyAdded?.map { mergingRememberedArtwork($0, known: known) }
        if let rawDiagnosticItem,
           let mergedDiagnosticItem = merged.recentlyAdded?.first(where: {
               normalizePath($0.relativePath) == artworkDiagnosticPath
           }) {
            logFreshArtworkMemoryMerge(raw: rawDiagnosticItem, merged: mergedDiagnosticItem)
        }
        return merged
    }

    /// Apply remembered official artwork to state retained while the app was
    /// backgrounded, before any live fetch.
    private func restoreRememberedArtworkInRenderedState(stage: String) {
        let known = knownArtwork
        dashboard.continueWatching = dashboard.continueWatching.map { mergingRememberedArtwork($0, known: known) }
        dashboard.recentlyAdded = dashboard.recentlyAdded.map { mergingRememberedArtwork($0, known: known) }
        if let item = dashboard.recentlyAdded.first(where: {
            normalizePath($0.relativePath) == artworkDiagnosticPath
        }) {
            logArtworkDiagnostic(stage: stage, item: item)
        }
    }

    /// Render the last-good dashboard snapshot immediately on a cold launch,
    /// before any network round-trip. Connection status and latency always come
    /// from a live fetch, so they stay in the "checking" state.
    private func loadCachedDashboardIfNeeded() {
        restoreRememberedArtworkInRenderedState(stage: "retained-state-memory-restore")
        guard !dashboard.hasLoaded,
              let data = UserDefaults.standard.data(forKey: Self.dashboardCacheKey),
              let decodedCache = try? JSONDecoder().decode(HomeDashboardResponse.self, from: data)
        else { return }

        // The snapshot may predate TMDB enrichment; prefer official artwork
        // already received in past sessions over the generated thumbnail.
        var cached = decodedCache
        if let firstItem = cached.recentlyAdded?.first {
            artworkDiagnosticPath = normalizePath(firstItem.relativePath)
        }
        let known = knownArtwork
        cached.continueWatching = cached.continueWatching.map { mergingRememberedArtwork($0, known: known) }
        cached.recentlyAdded = cached.recentlyAdded?.map { mergingRememberedArtwork($0, known: known) }

        let cachedAt = UserDefaults.standard.object(forKey: Self.dashboardCacheTimestampKey) as? Date
        if let firstItem = cached.recentlyAdded?.first {
            logArtworkDiagnostic(stage: "cached-launch", item: firstItem)
        }
        var state = makeState(
            from: DashboardFetch(response: cached, latencyMs: 0, fetchedAt: cachedAt)
        )
        state.serverStatus = .loading
        state.latencyMs = nil
        state.isRefreshing = true
        state.isShowingCachedData = true
        dashboard = state
    }

    /// Build the view state from a fetch outcome. A failed fetch marks the
    /// retained dashboard offline; a successful response replaces its data.
    private func makeState(from result: DashboardFetch?) -> HomeDashboardState {
        guard let result else {
            var cached = dashboard
            cached.serverStatus = .offline
            cached.isRefreshing = false
            cached.isShowingCachedData = cached.lastUpdated != nil
            cached.hasLoaded = true
            return cached
        }

        let response = result.response
        return HomeDashboardState(
            serverStatus: (response.server?.online ?? true) ? .online : .offline,
            uptimeSeconds: response.server?.uptimeSeconds,
            torrentCount: response.downloads?.activeCount,
            completedFileCount: response.library?.videoCount,
            indexedFileCount: response.library?.fileCount,
            storageUsedBytes: response.library?.storageUsedBytes,
            storageTotalBytes: response.library?.storageTotalBytes,
            cloudBoxStorageAvailable: response.server?.services?.storage,
            rootDiskStatus: response.rootDisk?.status,
            rootDiskSharesCloudBox: response.rootDisk?.sameFilesystemAsCloudBox,
            rootDiskUsedBytes: response.rootDisk?.usedBytes,
            rootDiskTotalBytes: response.rootDisk?.totalBytes,
            networkBytesPerSecond: response.network?.totalBytesPerSecond,
            receivedBytesPerSecond: response.network?.rxBytesPerSecond,
            sentBytesPerSecond: response.network?.txBytesPerSecond,
            latencyMs: result.latencyMs,
            continueWatching: response.continueWatching,
            recentlyAdded: response.recentlyAdded ?? [],
            lastUpdated: result.fetchedAt,
            isRefreshing: false,
            isShowingCachedData: false,
            hasLoaded: true
        )
    }

    /// Synchronous CompletedFile match against an already-fetched list.
    private func matchVideo(for item: HomeMediaItem, in videos: [CompletedFile]) -> CompletedFile? {
        let target = item.relativePath
        return videos.first { normalizePath($0.path) == normalizePath(target) || normalizePath($0.name) == normalizePath(target) }
    }

    private func recentlyAddedIdentitySet(for items: [HomeMediaItem]) -> Set<String> {
        Set(items.flatMap { item in
            [
                "id:\(item.videoId)",
                "path:\(normalizePath(item.relativePath))",
                "artwork:\(item.videoId):\(item.portraitArtworkURL?.absoluteString ?? "")"
            ]
        })
    }

    /// One aggregated request. Measures the round-trip time client-side for the
    /// request-time readout (the backend deliberately does not compute it).
    private func fetchDashboard() async -> DashboardFetch? {
        guard let url = URL(string: "\(backendBaseURL)/api/home-dashboard") else { return nil }

        let start = DispatchTime.now()
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 9
            let (data, response) = try await URLSession.shared.data(for: request)
            let elapsedNs = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            let decoded = try JSONDecoder().decode(HomeDashboardResponse.self, from: data)
            let fetchedAt = Date()
            // Persist the raw (small, secret-free) payload as the last-good
            // snapshot for instant cold-launch rendering.
            UserDefaults.standard.set(data, forKey: Self.dashboardCacheKey)
            UserDefaults.standard.set(fetchedAt, forKey: Self.dashboardCacheTimestampKey)
            rememberOfficialArtwork(from: decoded)
            let merged = mergingRememberedArtwork(into: decoded)
            return DashboardFetch(
                response: merged,
                latencyMs: Int(elapsedNs / 1_000_000),
                fetchedAt: fetchedAt
            )
        } catch {
            return nil
        }
    }
}

/// What a picture on Home can be loaded from. The official artwork comes first,
/// the video thumbnail stands in when there is none or it cannot be loaded.
private struct ArtworkRequest: Equatable {
    let official: URL?
    let thumbnail: URL?
    /// Nothing is fetched in the background; returning asks again.
    let isActive: Bool
    /// The server coming within reach also asks again, for what failed before.
    let isLive: Bool

    func hasSamePictures(as other: ArtworkRequest?) -> Bool {
        official == other?.official && thumbnail == other?.thumbnail
    }
}

private enum HomeArtwork {
    struct Result {
        let still: FilmStill
        let isOfficial: Bool

        /// False while a thumbnail stands in for official artwork that failed.
        func isFinal(for request: ArtworkRequest) -> Bool {
            isOfficial || request.official == nil
        }
    }

    static func still(
        for request: ArtworkRequest,
        officialPixels: Int,
        thumbnailPixels: Int
    ) async -> Result? {
        if let url = request.official, let result = await official(url, maxPixels: officialPixels) {
            return result
        }
        guard !Task.isCancelled, let url = request.thumbnail else { return nil }
        return await thumbnail(url, maxPixels: thumbnailPixels)
    }

    static func official(_ url: URL, maxPixels: Int) async -> Result? {
        await FilmStills.shared.still(for: url, maxPixels: maxPixels, fetch: officialData)
            .map { Result(still: $0, isOfficial: true) }
    }

    static func thumbnail(_ url: URL, maxPixels: Int) async -> Result? {
        await FilmStills.shared.still(for: url, maxPixels: maxPixels)
            .map { Result(still: $0, isOfficial: false) }
    }

    /// Already decoded, so it can be drawn in the first frame.
    @MainActor
    static func ready(for request: ArtworkRequest, officialPixels: Int, thumbnailPixels: Int) -> Result? {
        if let url = request.official {
            return FilmStills.shared.cached(url, maxPixels: officialPixels).map { Result(still: $0, isOfficial: true) }
        }
        return request.thumbnail
            .flatMap { FilmStills.shared.cached($0, maxPixels: thumbnailPixels) }
            .map { Result(still: $0, isOfficial: false) }
    }

    /// Official artwork also lives on disk. Thumbnails never enter that cache.
    @Sendable
    private static func officialData(_ url: URL) async -> Data? {
        if let data = await HomeOfficialArtworkDiskCache.shared.data(for: url) {
            if UIImage(data: data) != nil { return data }
            await HomeOfficialArtworkDiskCache.shared.removeEntry(for: url)
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              UIImage(data: data) != nil else { return nil }
        await HomeOfficialArtworkDiskCache.shared.store(data, for: url)
        return data
    }
}

private actor HomeOfficialArtworkDiskCache {
    static let shared = HomeOfficialArtworkDiskCache()

    private let directoryName = "CloudBoxHomeOfficialArtworkV1"
    private let maximumBytes: Int64 = 64 * 1_024 * 1_024
    private let trimTargetBytes: Int64 = 48 * 1_024 * 1_024
    private let fileManager = FileManager.default

    func data(for url: URL) -> Data? {
        guard let fileURL = cacheFileURL(for: url),
              let data = try? Data(contentsOf: fileURL) else { return nil }
        try? fileManager.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: fileURL.path
        )
        return data
    }

    func store(_ data: Data, for url: URL) {
        guard Int64(data.count) <= maximumBytes,
              let directoryURL = prepareDirectory(),
              let fileURL = cacheFileURL(for: url, directoryURL: directoryURL) else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
            trimIfNeeded(in: directoryURL)
        } catch {
            return
        }
    }

    func removeEntry(for url: URL) {
        guard let fileURL = cacheFileURL(for: url) else { return }
        try? fileManager.removeItem(at: fileURL)
    }

    private func cacheFileURL(for url: URL, directoryURL: URL? = nil) -> URL? {
        let directory = directoryURL ?? existingDirectory()
        guard let directory else { return nil }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return directory.appendingPathComponent(digest, isDirectory: false)
    }

    private func existingDirectory() -> URL? {
        guard let applicationSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else { return nil }
        let directory = applicationSupport.appendingPathComponent(directoryName, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return directory
    }

    private func prepareDirectory() -> URL? {
        guard let applicationSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        var directory = applicationSupport.appendingPathComponent(directoryName, isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? directory.setResourceValues(values)
            return directory
        } catch {
            return nil
        }
    }

    private func trimIfNeeded(in directoryURL: URL) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let files = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return }

        let entries = files.compactMap { fileURL -> (URL, Int64, Date)? in
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let size = values.fileSize else { return nil }
            return (fileURL, Int64(size), values.contentModificationDate ?? .distantPast)
        }
        var totalBytes = entries.reduce(Int64(0)) { $0 + $1.1 }
        guard totalBytes > maximumBytes else { return }

        for entry in entries.sorted(by: { $0.2 < $1.2 }) where totalBytes > trimTargetBytes {
            do {
                try fileManager.removeItem(at: entry.0)
                totalBytes -= entry.1
            } catch {
                continue
            }
        }
    }
}

/// A successful dashboard fetch plus the measured client round-trip latency.
private struct DashboardFetch {
    let response: HomeDashboardResponse
    let latencyMs: Int
    let fetchedAt: Date?
}

// MARK: - Backend response models (GET /api/home-dashboard)

/// Decodes the aggregated Home response. Every section is optional so one
/// failed/absent service never fails the whole decode — missing pieces simply
/// render as their offline/empty fallbacks.
private struct HomeDashboardResponse: Decodable {
    let server: ServerInfo?
    let library: LibraryInfo?
    let downloads: DownloadsInfo?
    let network: NetworkInfo?
    let rootDisk: RootDiskInfo?
    var continueWatching: HomeMediaItem?
    var recentlyAdded: [HomeMediaItem]?

    enum CodingKeys: String, CodingKey {
        case server, library, downloads, network
        case rootDisk = "root_disk"
        case continueWatching = "continue_watching"
        case recentlyAdded = "recently_added"
    }

    struct ServerInfo: Decodable {
        let online: Bool?
        let location: String?
        let uptimeSeconds: Int?
        let services: ServicesInfo?

        enum CodingKeys: String, CodingKey {
            case online, location, services
            case uptimeSeconds = "uptime_seconds"
        }

        struct ServicesInfo: Decodable {
            let storage: Bool?
        }
    }

    struct LibraryInfo: Decodable {
        let videoCount: Int?
        let fileCount: Int?
        let storageUsedBytes: Int?
        let storageTotalBytes: Int?

        enum CodingKeys: String, CodingKey {
            case videoCount = "video_count"
            case fileCount = "file_count"
            case storageUsedBytes = "storage_used_bytes"
            case storageTotalBytes = "storage_total_bytes"
        }
    }

    struct DownloadsInfo: Decodable {
        let activeCount: Int?

        enum CodingKeys: String, CodingKey {
            case activeCount = "active_count"
        }
    }

    struct NetworkInfo: Decodable {
        let rxBytesPerSecond: Int?
        let txBytesPerSecond: Int?

        enum CodingKeys: String, CodingKey {
            case rxBytesPerSecond = "rx_bytes_per_second"
            case txBytesPerSecond = "tx_bytes_per_second"
        }

        /// Combined current throughput for the single "Current Speed" readout.
        var totalBytesPerSecond: Int? {
            guard rxBytesPerSecond != nil || txBytesPerSecond != nil else { return nil }
            return (rxBytesPerSecond ?? 0) + (txBytesPerSecond ?? 0)
        }
    }

    struct RootDiskInfo: Decodable {
        let status: String?
        let sameFilesystemAsCloudBox: Bool?
        let usedBytes: Int?
        let totalBytes: Int?

        enum CodingKeys: String, CodingKey {
            case status
            case sameFilesystemAsCloudBox = "same_filesystem_as_cloudbox"
            case usedBytes = "used_bytes"
            case totalBytes = "total_bytes"
        }
    }
}

/// One Home media item (Continue Watching or Recently Added). Playback identity
/// is `videoId` / `relativePath` (the completed-files relative path); poster /
/// backdrop are optional artwork only, with `localThumbnailURL` as fallback.
private struct HomeMediaItem: Decodable, Identifiable, Hashable {
    let videoId: String
    let relativePath: String
    let filename: String
    let title: String
    let subtitle: String?
    let positionSeconds: Int
    let durationSeconds: Int
    let progress: Double
    let localThumbnailURL: String?
    // Mutable so a cache-first launch can merge official artwork remembered
    // from earlier sessions into a snapshot that predates TMDB enrichment.
    var posterURL: String?
    var backdropURL: String?
    let year: Int?

    var id: String { videoId }

    enum CodingKeys: String, CodingKey {
        case videoId = "video_id"
        case relativePath = "relative_path"
        case filename, title, subtitle, progress, year
        case positionSeconds = "position_seconds"
        case durationSeconds = "duration_seconds"
        case localThumbnailURL = "local_thumbnail_url"
        case posterURL = "poster_url"
        case backdropURL = "backdrop_url"
    }

    /// Release year as display text (e.g. "2022"), if the backend supplied a
    /// plausible one. nil → no year shown.
    var yearText: String? {
        guard let year, year > 0 else { return nil }
        return String(year)
    }

    /// Normalized 0.0–1.0 progress from the backend, clamped defensively.
    var progressFraction: Double { min(max(progress, 0), 1) }

    var subtitleText: String? {
        guard let subtitle, !subtitle.isEmpty else { return nil }
        return subtitle
    }

    /// "32:15 remaining" style readout for the Continue Watching card, from the
    /// backend duration/position. Falls back to a progress percentage when the
    /// duration is unknown, and to a generic line when neither is available.
    var remainingText: String {
        let remaining = durationSeconds - positionSeconds
        if durationSeconds > 0, remaining > 0 {
            return "\(Self.clockText(remaining)) remaining"
        }
        if durationSeconds > 0 {
            return "Finished"
        }
        let percent = Int((progressFraction * 100).rounded())
        return percent > 0 ? "\(percent)% watched" : "Resume watching"
    }

    var watchProgressAccessibilityValue: String {
        let percent = Int((progressFraction * 100).rounded())
        guard durationSeconds > 0,
              positionSeconds >= 0,
              positionSeconds <= durationSeconds else {
            return percent > 0 ? "\(percent) percent" : "Resume watching"
        }
        return "\(percent) percent. \(Self.clockText(positionSeconds)) elapsed. \(remainingText)"
    }

    private static func clockText(_ seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    /// Wide artwork (Continue Watching): TMDB backdrop preferred, else the local
    /// thumbnail. nil → placeholder.
    var wideArtworkURL: URL? {
        officialBackdropURL ?? validURL(localThumbnailURL)
    }

    /// Portrait artwork (Recently Added): TMDB poster preferred, else the local
    /// thumbnail. nil → placeholder.
    var portraitArtworkURL: URL? {
        officialPosterURL ?? validURL(localThumbnailURL)
    }

    var officialPosterURL: URL? { validURL(posterURL) }
    var officialBackdropURL: URL? { validURL(backdropURL) }
    var thumbnailArtworkURL: URL? { validURL(localThumbnailURL) }

    private func validURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else { return nil }
        return url
    }
}

/// One title in the Library: a film (opens the player) or a series folder (opens
/// the existing folder view). Built from the complete file list.
private struct LibraryTitle: Identifiable, Equatable {
    enum Destination: Equatable {
        case film(CompletedFile)
        case series(VideoFolder)
    }

    let id: String
    let destination: Destination
    let title: String
    /// The real file or folder name, for VoiceOver.
    let fullName: String
    let year: String?
    let posterURL: URL?
    let thumbnailURL: URL?
    let isWatched: Bool
    /// 0...1, only while partly watched.
    let watchedFraction: Double?
    /// Normalized paths of the files behind this title.
    let paths: Set<String>

    var videoCountLabel: String? {
        guard case .series(let folder) = destination else { return nil }
        return folder.videoCountLabel
    }

    var accessibilityValue: String {
        var details = [videoCountLabel ?? year].compactMap { $0 }
        if isWatched {
            details.append("Watched")
        } else if let watchedFraction {
            details.append("\(Int((watchedFraction * 100).rounded())) percent watched")
        }
        return details.joined(separator: ", ")
    }

    /// The Videos tab's merge, which keeps the larger time because positions on
    /// this device carry no date there. A title that was started again here after
    /// the server's answer would stay Watched, so its newer position wins.
    static func progress(
        backend: [String: VideoProgress],
        local: [String: VideoProgress],
        resumedAt: [String: Date]
    ) -> [String: VideoProgress] {
        var merged = VideosView.mergeProgress(backend: backend, local: local)
        let parser = ISO8601DateFormatter()
        for (path, date) in resumedAt {
            // The formatter refuses fractions of a second, so they are dropped.
            let raw = backend[path]?.updatedAt?
                .replacingOccurrences(of: "\\.\\d+", with: "", options: .regularExpression)
            if let position = local[path], let answered = raw.flatMap(parser.date(from:)), date > answered {
                merged[path] = position
            }
        }
        return merged
    }

    /// Every title in the library, newest first. Grouping is `VideoGrouping`'s, as
    /// on the Videos tab. A folder with more than one video is one series, placed
    /// by its newest video; a folder with one video is that film.
    static func all(
        files: [CompletedFile],
        progress: [String: VideoProgress],
        artwork: [String: [String: String]],
        items: [HomeMediaItem]
    ) -> [LibraryTitle] {
        let parser = ISO8601DateFormatter()
        var dates: [String: Date] = [:]
        for file in files {
            if let raw = file.modifiedAt { dates[file.id] = modified(raw, parser: parser) }
        }
        let itemByPath = Dictionary(items.map { (normalized($0.relativePath), $0) }) { first, _ in first }

        func date(_ file: CompletedFile) -> Date { dates[file.id] ?? .distantPast }
        func poster(_ file: CompletedFile) -> URL? {
            (artwork[normalized(file.path)] ?? artwork[normalized(file.name)])?["poster"].flatMap(URL.init(string:))
        }
        func percent(_ file: CompletedFile) -> Double {
            min(max(progress[file.path]?.watchedPercent ?? 0, 0), 100)
        }
        func fraction(_ percent: Double) -> Double? {
            percent > 5 && percent < watchedCompletionPercent ? percent / 100 : nil
        }

        func film(_ file: CompletedFile) -> (LibraryTitle, Date) {
            let item = itemByPath[normalized(file.path)] ?? itemByPath[normalized(file.name)]
            let name = ReleaseName(file.displayName)
            let seen = percent(file)
            let title = LibraryTitle(
                id: "film:\(file.path)",
                destination: .film(file),
                title: item?.title ?? name.title,
                fullName: file.displayName,
                year: item?.yearText ?? name.year,
                posterURL: poster(file),
                thumbnailURL: file.thumbnailImageURL,
                isWatched: seen >= watchedCompletionPercent,
                watchedFraction: fraction(seen),
                paths: [normalized(file.path), normalized(file.name)]
            )
            return (title, date(file))
        }

        func series(_ folder: VideoFolder) -> (LibraryTitle, Date) {
            let newestFirst = folder.videos.sorted { date($0) > date($1) }
            let name = ReleaseName(folder.name)
            let title = LibraryTitle(
                id: "series:\(folder.name)",
                destination: .series(folder),
                title: name.title,
                fullName: folder.name,
                year: name.year,
                posterURL: newestFirst.lazy.compactMap(poster).first,
                thumbnailURL: newestFirst.lazy.compactMap(\.thumbnailImageURL).first,
                // Every video, not only the newest one.
                isWatched: folder.videos.allSatisfy { percent($0) >= watchedCompletionPercent },
                watchedFraction: newestFirst.first.flatMap { fraction(percent($0)) },
                paths: Set(folder.videos.flatMap { [normalized($0.path), normalized($0.name)] })
            )
            return (title, newestFirst.first.map(date) ?? .distantPast)
        }

        let grouped = VideoGrouping.group(files)
        let entries = grouped.folders.map { folder -> (LibraryTitle, Date) in
            let kept = withoutGroupIntro(folder)
            return kept.videos.count > 1 ? series(kept) : film(kept.videos[0])
        } + grouped.looseVideos.map(film)

        return entries
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.id < $1.0.id }
            .map(\.0)
    }

    /// The server sends microseconds, which the formatter refuses, so they are
    /// read apart and added back.
    private static func modified(_ raw: String, parser: ISO8601DateFormatter) -> Date? {
        guard let fraction = raw.range(of: "\\.\\d+", options: .regularExpression) else {
            return parser.date(from: raw)
        }
        let whole = raw.replacingCharacters(in: fraction, with: "")
        return parser.date(from: whole)?.addingTimeInterval(Double("0\(raw[fraction])") ?? 0)
    }

    /// Leaves out a release group's own intro clip. "<film> KINGDOM_RG" holds
    /// "<film> KINGDOM.mkv" and "KINGDOM  RG.mkv". A clip goes only when it is
    /// named "<group> RG", the folder ends in that same name, and the film the
    /// folder is named after is the one other video in it. The folder must also be
    /// a release name ("1080p WEB-DL"), so plain titles that end in RG are safe.
    private static func withoutGroupIntro(_ folder: VideoFolder) -> VideoFolder {
        guard folder.videos.count == 2, !ReleaseName(folder.name).details.isEmpty else { return folder }
        func words(_ name: String) -> [Substring] {
            name.split { $0 == "." || $0 == "_" || $0.isWhitespace }
        }
        func fileWords(_ video: CompletedFile) -> [Substring] {
            words((video.displayName as NSString).deletingPathExtension)
        }
        let folderWords = words(folder.name)
        let films = folder.videos.filter { fileWords($0) + ["RG"] == folderWords }
        let intros = folder.videos.filter {
            let name = fileWords($0)
            return name.count == 2 && name.last == "RG" && folderWords.suffix(2).elementsEqual(name)
        }
        guard films.count == 1, intros.count == 1, films != intros else { return folder }
        return VideoFolder(name: folder.name, videos: films)
    }

    private static func normalized(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
    }
}

/// The last live library, kept in Caches. Names, paths and links are stored as
/// the server sent them.
private struct LibrarySnapshot: Codable, Sendable {
    struct File: Codable, Sendable {
        let name: String
        let path: String
        let url: String
        let modifiedAt: String?
        let thumbnailURL: String?
    }

    let files: [File]
    let progress: [String: VideoProgress]

    init(files: [CompletedFile], progress: [String: VideoProgress]) {
        self.files = files.map {
            File(name: $0.name, path: $0.path, url: $0.url, modifiedAt: $0.modifiedAt, thumbnailURL: $0.thumbnailURL)
        }
        self.progress = progress
    }

    var completedFiles: [CompletedFile] {
        files.map {
            CompletedFile(name: $0.name, path: $0.path, url: $0.url, modifiedAt: $0.modifiedAt, thumbnailURL: $0.thumbnailURL)
        }
    }

    private static var location: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CloudBoxLibraryV1.json", isDirectory: false)
    }

    static func load() -> LibrarySnapshot? {
        guard let location, let data = try? Data(contentsOf: location) else { return nil }
        return try? JSONDecoder().decode(LibrarySnapshot.self, from: data)
    }

    func save() {
        guard let location = Self.location, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: location, options: .atomic)
    }
}

/// The Library row. Posters are built as they come near the screen, whatever the
/// size of the library. Equatable, so the dashboard's refresh every few seconds
/// never touches it.
private struct LibraryRow: View, Equatable {
    let titles: [LibraryTitle]
    let posterWidth: CGFloat
    let rowWidth: CGFloat
    let isLive: Bool
    let open: (CompletedFile) -> Void
    let onArtwork: (LibraryTitle, String) -> Void

    /// The title at the leading edge. Followed from iOS 17 on.
    @State private var leadingID: String?
    /// The title that was opened from here, and the one that led the row then,
    /// until the return has settled.
    @State private var openedID: String?
    @State private var restingID: String?
    @State private var presence = RowPresence()

    static func == (lhs: LibraryRow, rhs: LibraryRow) -> Bool {
        lhs.titles == rhs.titles && lhs.posterWidth == rhs.posterWidth
            && lhs.rowWidth == rhs.rowWidth && lhs.isLive == rhs.isLive
    }

    var body: some View {
        ScrollViewReader { proxy in
            rail
                .frame(height: posterWidth * 1.5)
                // The navigation stack keeps the row where it was.
                .onAppear {
                    presence.isOnScreen = true
                    guard let openedID else { return }
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        guard self.openedID == openedID else { return }
                        self.openedID = nil
                        restingID = nil
                    }
                }
                .onDisappear { presence.isOnScreen = false }
                // The player turns the screen and back, which pulls a row that
                // stands near its end.
                .onChange(of: rowWidth) { _ in
                    guard let openedID else { return }
                    if #available(iOS 17.0, *) {
                        if let restingID { leadingID = restingID }
                    } else if titles.suffix(6).contains(where: { $0.id == openedID }) {
                        proxy.scrollTo(openedID)
                    }
                }
                // A row at its start stays there when a new title arrives.
                .onChange(of: titles.first?.id) { [titles] first in
                    if leadingID == titles.first?.id { leadingID = first }
                }
        }
    }

    private func remember(_ title: LibraryTitle) {
        openedID = title.id
        restingID = leadingID
    }

    @ViewBuilder
    private var rail: some View {
        if #available(iOS 17.0, *) {
            ScrollView(.horizontal, showsIndicators: false) {
                posters.scrollTargetLayout()
            }
            .safeAreaPadding(.horizontal, 20)
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .scrollPosition(id: $leadingID, anchor: .leading)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                posters.padding(.horizontal, 20)
            }
        }
    }

    private var posters: some View {
        LazyHStack(spacing: 10) {
            ForEach(titles) { title in
                Group {
                    switch title.destination {
                    case .film(let file):
                        Button {
                            remember(title)
                            open(file)
                        } label: {
                            poster(title)
                        }
                    case .series(let folder):
                        NavigationLink(value: folder) {
                            poster(title)
                        }
                        .simultaneousGesture(TapGesture().onEnded { remember(title) })
                    }
                }
                .buttonStyle(CloudBoxPressStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ReleaseName.spoken(title.title, fullName: title.fullName))
                .accessibilityValue(title.accessibilityValue)
                .accessibilityAddTraits(.isButton)
            }
        }
    }

    private func poster(_ title: LibraryTitle) -> some View {
        LibraryPoster(title: title, width: posterWidth, isLive: isLive, presence: presence) {
            onArtwork(title, $0)
        }
    }
}

/// Tells a poster that was scrolled away from one that is covered by a pushed
/// screen or another tab. A reference, so changing it draws nothing.
private final class RowPresence {
    var isOnScreen = true
}

private struct LibraryPoster: View {
    let title: LibraryTitle
    let width: CGFloat
    let isLive: Bool
    let presence: RowPresence
    let onArtwork: (String) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var artwork: HomeArtwork.Result?
    @State private var loaded: ArtworkRequest?
    @State private var isShown = false

    /// Three pixels per point: a poster by its height, a wide still by the width
    /// it has once it is as tall as its window.
    private var officialPixels: Int { Int(height * 3) }
    private var thumbnailPixels: Int { Int(height * 4.92) }

    private var height: CGFloat { width * 1.5 }
    /// Outlives a released picture, so the poster never changes colour.
    @State private var tone = FilmTone.neutral
    private var scale: CGFloat { width / 152 }

    private var request: ArtworkRequest {
        ArtworkRequest(
            official: title.posterURL,
            thumbnail: title.thumbnailURL,
            isActive: scenePhase == .active,
            isLive: isLive
        )
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            tone.deck
            picture
                .frame(width: width, height: height, alignment: .top)

            LinearGradient(
                stops: [
                    .init(color: tone.foot.opacity(0), location: 0.36),
                    .init(color: tone.foot, location: 0.91)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            words

            if let watchedFraction = title.watchedFraction {
                ProgressStrip(fraction: watchedFraction, fill: CinemaColor.ink, track: CinemaColor.track)
                    .frame(height: 5)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(CinemaColor.rim, lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: request) { await load() }
        .onAppear { isShown = true }
        .onDisappear {
            isShown = false
            Task { await releaseIfPassed() }
        }
    }

    /// A lazy row keeps what it has built, so a poster that was scrolled away
    /// lets its picture go. The shared cache decides how long that one lives.
    private func releaseIfPassed() async {
        try? await Task.sleep(nanoseconds: 600_000_000)
        guard presence.isOnScreen, !isShown else { return }
        artwork = nil
        loaded = nil
    }

    @ViewBuilder
    private var picture: some View {
        if let artwork {
            if artwork.isOfficial {
                // Already a poster: shown whole.
                FilmStillImage(still: artwork.still)
                    .transition(.opacity)
            } else {
                // A wide still, a little larger than its window so it can drift.
                FilmStillImage(still: artwork.still)
                    .frame(width: width * 1.14, height: height * 0.92)
                    .modifier(PosterDrift())
                    .frame(width: width, height: height, alignment: .top)
                    .transition(.opacity)
            }
        }
    }

    private var words: some View {
        let isLong = title.title.count > 15 || title.title.split(separator: " ").contains { $0.count > 8 }
        let size = TitleFit.size(
            title.title,
            base: (isLong ? 20 : 22) * scale,
            width: isLong ? .standard : .expanded,
            room: width - 24
        )

        return VStack(alignment: .leading, spacing: 6) {
            Text(title.title)
                .font(.system(size: size, weight: .bold).leading(.tight))
                .fontWidth(isLong ? .standard : .expanded)
                .tracking(-0.6)
                .lineLimit(3)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.leading)

            HStack(spacing: 4) {
                if let count = title.videoCountLabel {
                    Image(systemName: "folder.fill")
                    Text(count)
                } else {
                    Text(title.year ?? " ")
                }
                Spacer(minLength: 4)
                if title.isWatched {
                    Image(systemName: "checkmark.circle.fill")
                    Text("Watched")
                }
            }
            .font(.system(size: 13 * scale, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .foregroundStyle(CinemaColor.ink)
        .padding(12)
    }

    private func load() async {
        let request = request
        guard request.isActive, artwork == nil || !request.hasSamePictures(as: loaded) else { return }
        if let ready = HomeArtwork.ready(
            for: request,
            officialPixels: officialPixels,
            thumbnailPixels: thumbnailPixels
        ) {
            artwork = ready
            tone = ready.still.tone
            loaded = request
            return
        }
        guard request.official != nil || request.thumbnail != nil else {
            artwork = nil
            tone = .neutral
            return
        }
        // Both at once, so a poster that stalls never holds the thumbnail back.
        let posterPixels = officialPixels
        let stillPixels = thumbnailPixels
        var hasPicture = false
        await withTaskGroup(of: HomeArtwork.Result?.self) { group in
            if let url = request.official {
                group.addTask { await HomeArtwork.official(url, maxPixels: posterPixels) }
            }
            if let url = request.thumbnail {
                group.addTask { await HomeArtwork.thumbnail(url, maxPixels: stillPixels) }
            }
            for await result in group {
                guard !Task.isCancelled else { return }
                guard let result else { continue }
                hasPicture = true
                show(result, for: request)
                if result.isOfficial {
                    group.cancelAll()
                    return
                }
            }
        }
        guard !Task.isCancelled else { return }
        onArtwork(hasPicture ? "loader-success" : "loader-failure")
    }

    private func show(_ result: HomeArtwork.Result, for request: ArtworkRequest) {
        // A thumbnail never takes the place of a poster that is already up.
        if !result.isOfficial, request.official != nil, artwork?.isOfficial == true { return }
        loaded = result.isFinal(for: request) ? request : nil
        guard result.still !== artwork?.still else { return }
        withAnimation(CloudBoxMotion.arrive) {
            artwork = result
            tone = result.still.tone
        }
    }
}

/// The still drifts a little inside its poster as the row moves. iOS 17 can do
/// this without laying anything out again; on iOS 16 the still rests.
private struct PosterDrift: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if #available(iOS 17.0, *), !reduceMotion {
            content.visualEffect { effect, proxy in
                let row = proxy.bounds(of: .scrollView(axis: .horizontal))?.width ?? 0
                let frame = proxy.frame(in: .scrollView(axis: .horizontal))
                let travelled = row > 0 ? (row - frame.minX) / (row + frame.width) : 0.5
                let progress = min(max(travelled, 0), 1)
                return effect.offset(x: frame.width * 0.055 * (1 - 2 * progress))
            }
        } else {
            content
        }
    }
}

/// A flat bar that fills from the left.
private struct ProgressStrip: View {
    let fraction: Double
    let fill: Color
    let track: Color

    var body: some View {
        ZStack {
            track
            fill.scaleEffect(x: min(max(fraction, 0), 1), anchor: .leading)
        }
        .accessibilityHidden(true)
    }
}

/// Sizes of the deck, which tighten on narrow phones so no value is cut.
private struct DeckSizes {
    var margin: CGFloat = 12
    var hostPadding: CGFloat = 16
    var hostGap: CGFloat = 12
    var hostDetail: CGFloat = 14
    var hostLink: CGFloat = 15
    var value: CGFloat = 20
    var detail: CGFloat = 13
    var firstLead: CGFloat = 16
    var lead: CGFloat = 14
    var trail: CGFloat = 10

    init(width: CGFloat) {
        guard width <= 380 else { return }
        hostPadding = 14
        hostGap = 4
        hostDetail = 13
        hostLink = 14
        value = 17
        detail = 12
        lead = 10
        trail = 4
        guard width <= 340 else { return }
        margin = 6
        firstLead = 10
        value = 15
        detail = 11
    }
}

/// Rows without a surface of their own: a wash of light, or a fade.
private struct CinemaPressStyle: ButtonStyle {
    enum Kind { case wash, fade }
    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        return configuration.label
            .background(isPressed && kind == .wash ? CinemaColor.line : Color.clear)
            .opacity(isPressed && kind == .fade ? 0.6 : 1)
            .environment(\.cloudBoxIsPressed, isPressed)
            .animation(isPressed ? CloudBoxMotion.press : CloudBoxMotion.release, value: isPressed)
    }
}

/// Fixed colours of Home. The surfaces come from `FilmTone`.
private enum CinemaColor {
    static let ink = Color(okLightness: 0.97, chroma: 0.008, hue: 80)
    static let muted = Color(okLightness: 0.80, chroma: 0.016, hue: 75)
    static let line = Color(okLightness: 0.97, chroma: 0.008, hue: 80, opacity: 0.16)
    static let track = Color(okLightness: 0.97, chroma: 0.008, hue: 80, opacity: 0.24)
    static let rim = Color(okLightness: 0.97, chroma: 0.008, hue: 80, opacity: 0.13)
    /// Text on light or red surfaces.
    static let on = Color(okLightness: 0.18, chroma: 0.015, hue: 70)
    static let good = Color(okLightness: 0.83, chroma: 0.13, hue: 155)
    static let warn = Color(okLightness: 0.84, chroma: 0.13, hue: 78)
    static let bad = Color(okLightness: 0.74, chroma: 0.15, hue: 28)
}

/// Sets a title as large as asked, or smaller when its longest word would not
/// fit on one line, so a word is never broken in two.
private enum TitleFit {
    static func size(_ title: String, base: CGFloat, width: UIFont.Width, room: CGFloat) -> CGFloat {
        let font = UIFont.systemFont(ofSize: base, weight: .bold, width: width)
        let widest = title.split(separator: " ")
            .map { (String($0) as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 0
        return widest > room ? (base * room / widest).rounded(.down) : base
    }
}

private struct HomeDashboardState {
    var serverStatus: HomeServerStatus = .loading
    var uptimeSeconds: Int?
    var torrentCount: Int?
    var completedFileCount: Int?
    var indexedFileCount: Int?
    var storageUsedBytes: Int?
    var storageTotalBytes: Int?
    var cloudBoxStorageAvailable: Bool?
    var rootDiskStatus: String?
    var rootDiskSharesCloudBox: Bool?
    var rootDiskUsedBytes: Int?
    var rootDiskTotalBytes: Int?
    var networkBytesPerSecond: Int?
    var receivedBytesPerSecond: Int?
    var sentBytesPerSecond: Int?
    var latencyMs: Int?
    var continueWatching: HomeMediaItem?
    var recentlyAdded: [HomeMediaItem] = []
    var lastUpdated: Date?
    var isRefreshing = false
    var isShowingCachedData = false
    var hasLoaded = false

    var greetingText: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let part: String
        switch hour {
        case 5..<12: part = "Good morning"
        case 12..<17: part = "Good afternoon"
        case 17..<22: part = "Good evening"
        default: part = "Good night"
        }
        return "\(part), Aman"
    }

    var connectionLabel: String {
        if isCheckingUnknownServer { return "Checking" }
        switch serverStatus {
        case .loading: return "Checking"
        case .online: return "Connected"
        case .offline: return "Offline"
        }
    }

    var torrentCountText: String {
        guard let torrentCount else { return "—" }
        return "\(torrentCount)"
    }

    var videoCountText: String {
        guard let completedFileCount else { return "Videos unknown" }
        return completedFileCount == 1 ? "1 video" : "\(completedFileCount) videos"
    }

    var filesIndexText: String {
        guard let indexedFileCount else { return "Not indexed" }
        return indexedFileCount == 1 ? "1 file indexed" : "\(indexedFileCount) files indexed"
    }

    /// Numeric portion of the storage-used readout (e.g. "82"). The unit is shown
    /// separately so it can be set in a smaller weight, matching the reference.
    var storageUsedValue: String {
        guard cloudBoxStorageAvailable != false else { return "—" }
        guard let storageUsedBytes else { return "—" }
        return Self.byteValue(storageUsedBytes)
    }

    var storageUsedUnit: String? {
        guard cloudBoxStorageAvailable != false else { return nil }
        guard let storageUsedBytes else { return nil }
        return Self.byteUnit(storageUsedBytes)
    }

    var storageTotalText: String {
        guard cloudBoxStorageAvailable != false else { return "CloudBox unavailable" }
        guard let storageTotalBytes else { return "CloudBox storage" }
        return "of \(Self.byteValue(storageTotalBytes)) \(Self.byteUnit(storageTotalBytes))"
    }

    var storageFraction: Double {
        guard cloudBoxStorageAvailable != false,
              let storageUsedBytes, let storageTotalBytes, storageTotalBytes > 0 else { return 0 }
        return Double(storageUsedBytes) / Double(storageTotalBytes)
    }

    var rootDiskText: String {
        if rootDiskStatus == "shared_with_cloudbox" || rootDiskSharesCloudBox == true {
            return "Oracle root disk"
        }
        if rootDiskStatus == "unavailable" {
            return "Root unavailable"
        }
        if rootDiskStatus == "ok",
           let rootDiskUsedBytes,
           let rootDiskTotalBytes {
            return "Root \(Self.byteValue(rootDiskUsedBytes)) \(Self.byteUnit(rootDiskUsedBytes)) of \(Self.byteValue(rootDiskTotalBytes)) \(Self.byteUnit(rootDiskTotalBytes))"
        }
        return "CloudBox storage used"
    }

    var networkSpeedText: String {
        guard let networkBytesPerSecond else { return "—" }
        return Self.speedText(networkBytesPerSecond)
    }

    var receivedText: String? { receivedBytesPerSecond.map(Self.speedText) }
    var sentText: String? { sentBytesPerSecond.map(Self.speedText) }

    var latencyValueText: String {
        if !hasLoaded || isRefreshing { return latencyMs == nil ? "Measuring" : "Updating" }
        guard let latencyMs else { return "Request time" }
        return "\(latencyMs) ms"
    }

    var latencyDescriptionText: String {
        latencyMs == nil && hasLoaded && !isRefreshing ? " unavailable" : " request time"
    }

    var systemStatusText: String {
        switch serverStatus {
        case .loading: return "Checking systems"
        case .online: return "All systems operational"
        case .offline: return "Server unreachable"
        }
    }

    var uptimeText: String {
        guard serverStatus == .online, let uptimeSeconds, uptimeSeconds > 0 else {
            return "Uptime unavailable"
        }
        return "Uptime \(Self.uptime(uptimeSeconds))"
    }

    var serverStatusText: String {
        return isCheckingUnknownServer ? "Checking" : serverStatus.label
    }

    var isCheckingUnknownServer: Bool {
        isRefreshing && serverStatus != .online
    }

    // MARK: Formatting helpers

    /// Largest sensible binary unit value, no unit suffix (e.g. 88_000_000_000 → "82").
    private static func byteValue(_ bytes: Int) -> String {
        let (value, _) = byteParts(bytes)
        return value
    }

    private static func byteUnit(_ bytes: Int) -> String {
        let (_, unit) = byteParts(bytes)
        return unit
    }

    private static func byteParts(_ bytes: Int) -> (String, String) {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024
            index += 1
        }
        let rounded = value >= 100 || value == value.rounded()
            ? String(Int(value.rounded()))
            : String(format: "%.1f", value)
        return (rounded, units[index])
    }

    private static func speedText(_ bytesPerSecond: Int) -> String {
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var value = Double(bytesPerSecond)
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024
            index += 1
        }
        let rounded = value >= 100 ? String(Int(value.rounded())) : String(format: "%.1f", value)
        return "\(rounded) \(units[index])"
    }

    private static func uptime(_ seconds: Int) -> String {
        let d = seconds / 86_400
        let h = (seconds % 86_400) / 3600
        let m = (seconds % 3600) / 60
        func counted(_ value: Int, _ unit: String) -> String { "\(value) \(unit)\(value == 1 ? "" : "s")" }
        if d > 0 { return "\(counted(d, "day")), \(counted(h, "hour"))" }
        if h > 0 { return "\(counted(h, "hour")), \(counted(m, "minute"))" }
        return counted(m, "minute")
    }
}

private enum HomeServerStatus: Equatable {
    case loading
    case online
    case offline

    var label: String {
        switch self {
        case .loading: return "Checking"
        case .online: return "Online"
        case .offline: return "Offline"
        }
    }
}

/// Recent live speed readings, oldest first, from dashboard responses only.
private struct SpeedHistory: Equatable {
    struct Reading: Equatable {
        let received: Int
        let sent: Int
    }

    static let capacity = 34
    /// A longer silence starts a new history, so old readings never pass as recent.
    private static let maximumGap: TimeInterval = 120

    private(set) var readings: [Reading] = []
    private var lastReadingAt: Date?

    /// Full height is the highest recent reading, but never under 100 KB/s, so
    /// idle chatter stays visibly low.
    var ceiling: Int { max(readings.map(\.received).max() ?? 0, readings.map(\.sent).max() ?? 0, 100 * 1_024) }

    mutating func record(received: Int, sent: Int, at date: Date) {
        if let lastReadingAt, date.timeIntervalSince(lastReadingAt) > Self.maximumGap {
            readings.removeAll(keepingCapacity: true)
        }
        lastReadingAt = date
        readings.append(Reading(received: max(0, received), sent: max(0, sent)))
        if readings.count > Self.capacity { readings.removeFirst() }
    }
}

/// Received and sent on one scale, the newest reading at the right edge.
private struct SpeedTrace: View {
    let history: SpeedHistory

    var body: some View {
        Canvas { context, size in
            let received = points(history.readings.map(\.received), in: size)
            let sent = points(history.readings.map(\.sent), in: size)
            guard received.count > 1, let first = received.first, let last = received.last else { return }

            let line = curve(received)
            var area = line
            area.addLine(to: CGPoint(x: last.x, y: size.height - 1))
            area.addLine(to: CGPoint(x: first.x, y: size.height - 1))
            area.closeSubpath()
            context.fill(area, with: .color(CinemaColor.track))
            context.stroke(line, with: .color(CinemaColor.ink), lineWidth: 1.75)
            context.stroke(curve(sent), with: .color(CinemaColor.muted), lineWidth: 1.25)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func points(_ values: [Int], in size: CGSize) -> [CGPoint] {
        let base = size.height - 1
        let ceiling = CGFloat(history.ceiling)
        let step = size.width / CGFloat(max(1, values.count - 1))
        return values.enumerated().map { index, value in
            CGPoint(x: CGFloat(index) * step, y: base - CGFloat(value) / ceiling * (base - 3))
        }
    }

    private func curve(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for (before, point) in zip(points, points.dropFirst()) {
            let middle = (before.x + point.x) / 2
            path.addCurve(
                to: point,
                control1: CGPoint(x: middle, y: before.y),
                control2: CGPoint(x: middle, y: point.y)
            )
        }
        return path
    }
}

#Preview {
    HomeView()
}
