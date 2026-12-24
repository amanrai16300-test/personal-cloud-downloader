import SwiftUI

/// Reusable web screen: a `WebView` plus minimal loading and error UI.
///
/// Tabs (Downloader, qBittorrent, Files) will use this later by passing a URL.
/// No URLs are wired in yet.
struct WebScreen: View {
    let url: URL

    @State private var isLoading = false
    @State private var error: Error?
    @State private var reloadGeneration = 0
    @State private var retryInProgress = false
    /// Until the first page arrives, an empty web view would flash white.
    @State private var hasPage = false

    // Palette mirrored from the native CloudBox screens.
    private let background = Color(red: 0.008, green: 0.022, blue: 0.055)
    private let panel = Color(red: 0.035, green: 0.065, blue: 0.125)
    private let muted = Color(red: 0.56, green: 0.64, blue: 0.78)
    private let premiumBlue = Color(red: 0.30, green: 0.59, blue: 1.0)

    var body: some View {
        ZStack {
            WebView(
                url: url,
                isLoading: $isLoading,
                error: $error,
                reloadGeneration: reloadGeneration,
                onCommit: {
                    withAnimation(CloudBoxMotion.arrive) { hasPage = true }
                }
            )

            if !hasPage {
                background
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }

            if isLoading {
                ProgressView()
                    .controlSize(.large)
                    .tint(premiumBlue)
            }

            if let error {
                errorView(error)
            }
        }
        .onChange(of: isLoading) { loading in
            if !loading {
                retryInProgress = false
            }
        }
    }

    private func errorView(_ error: Error) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(muted)
                .frame(width: 76, height: 76)
                .background(panel, in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.08), lineWidth: 1))
                .accessibilityHidden(true)

            Text("Failed to load")
                .font(.system(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(.white)

            Text(error.localizedDescription)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(muted)
                .multilineTextAlignment(.center)

            Button("Retry") {
                guard !retryInProgress else { return }
                retryInProgress = true
                self.error = nil
                reloadGeneration += 1
            }
            .buttonStyle(.borderedProminent)
            .tint(premiumBlue)
            .disabled(retryInProgress)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background)
    }
}
