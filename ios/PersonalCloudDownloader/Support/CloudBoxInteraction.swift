import ImageIO
import SwiftUI
import UIKit
import Vision

/// Shared interaction vocabulary. One rule across the app: light means
/// something happened. Touched surfaces sink and their edge brightens; nothing
/// moves on its own. Motion never overshoots, and Reduce Motion keeps the
/// light while dropping the movement.
enum CloudBoxMotion {
    /// Finger down: immediate, so the surface feels attached to the touch.
    static let press = Animation.easeOut(duration: 0.09)
    /// Finger up: critically damped, so it settles without bouncing.
    static let release = Animation.spring(response: 0.30, dampingFraction: 1)
    /// Content or state arriving.
    static let arrive = Animation.easeOut(duration: 0.28)
    /// Content or state leaving.
    static let leave = Animation.easeIn(duration: 0.18)

    /// The pale blue already used for the selected tab.
    static let edgeLight = Color(red: 0.72, green: 0.88, blue: 1.0)
}

/// Press feedback for every CloudBox control.
struct CloudBoxPressStyle: ButtonStyle {
    /// Larger surfaces travel less, so the perceived depth stays the same.
    enum Size {
        case card
        case control
        case compact

        var pressedScale: CGFloat {
            switch self {
            case .card: return 0.985
            case .control: return 0.97
            case .compact: return 0.94
            }
        }
    }

    var size: Size = .card
    /// Corner radius of the edge that lights up. Values past half the height
    /// give a capsule. `nil` for controls that have no visible edge.
    var edgeRadius: CGFloat?
    /// Runs on finger down, before the action. Used to warm up haptics.
    var onPress: (() -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.cloudBoxPressEffect(
            isPressed: configuration.isPressed,
            size: size,
            edgeRadius: edgeRadius,
            onPress: onPress
        )
    }
}

/// The press treatment itself, for button styles that draw their own fill.
private struct CloudBoxPressEffect: ViewModifier {
    let isPressed: Bool
    let size: CloudBoxPressStyle.Size
    let edgeRadius: CGFloat?
    let onPress: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if let edgeRadius {
                    CloudBoxPressEdge(radius: edgeRadius)
                }
            }
            .environment(\.cloudBoxIsPressed, isPressed)
            .scaleEffect(isPressed && !reduceMotion ? size.pressedScale : 1)
            .opacity(isPressed ? 0.92 : 1)
            .animation(isPressed ? CloudBoxMotion.press : CloudBoxMotion.release, value: isPressed)
            .onChange(of: isPressed) { pressed in
                if pressed { onPress?() }
            }
    }
}

/// The edge that lights under a touch. Place it on the part of a label that has
/// the visible edge when that is smaller than the whole tap target.
struct CloudBoxPressEdge: View {
    let radius: CGFloat

    @Environment(\.cloudBoxIsPressed) private var isPressed

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(CloudBoxMotion.edgeLight.opacity(0.55), lineWidth: 1)
            .opacity(isPressed ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct CloudBoxIsPressedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside a `CloudBoxPressStyle` label while the finger is down.
    var cloudBoxIsPressed: Bool {
        get { self[CloudBoxIsPressedKey.self] }
        set { self[CloudBoxIsPressedKey.self] = newValue }
    }
}

/// Leans a chevron or arrow toward where the tap leads while it is pressed.
private struct CloudBoxPressNudge: ViewModifier {
    let x: CGFloat
    let y: CGFloat

    @Environment(\.cloudBoxIsPressed) private var isPressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.offset(
            x: isPressed && !reduceMotion ? x : 0,
            y: isPressed && !reduceMotion ? y : 0
        )
    }
}

extension View {
    func cloudBoxPressEffect(
        isPressed: Bool,
        size: CloudBoxPressStyle.Size = .card,
        edgeRadius: CGFloat? = nil,
        onPress: (() -> Void)? = nil
    ) -> some View {
        modifier(
            CloudBoxPressEffect(
                isPressed: isPressed,
                size: size,
                edgeRadius: edgeRadius,
                onPress: onPress
            )
        )
    }

    func cloudBoxPressNudge(x: CGFloat = 3, y: CGFloat = 0) -> some View {
        modifier(CloudBoxPressNudge(x: x, y: y))
    }
}

/// Status dot that rings once each time `beat` increases. Callers raise `beat`
/// only when a live response has arrived, so a still dot means no new data.
struct CloudBoxHeartbeatDot: View {
    let color: Color
    let beat: Int
    var frameSize: CGFloat = 14

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            HeartbeatRing(travel: CGFloat(beat), color: color)
                .animation(reduceMotion ? nil : .easeOut(duration: 1.1), value: beat)

            Circle()
                .fill(color)
                .frame(width: 9, height: 9)
        }
        .frame(width: frameSize, height: frameSize)
        .accessibilityHidden(true)
    }
}

/// `travel` only ever grows by whole numbers. Its fractional part is the
/// position inside the current beat, and zero means at rest and invisible.
private struct HeartbeatRing: View, Animatable {
    var travel: CGFloat
    let color: Color

    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }

    var body: some View {
        let phase = travel - travel.rounded(.down)
        Circle()
            .stroke(color.opacity(0.55), lineWidth: 1)
            .frame(width: 9, height: 9)
            .scaleEffect(1 + phase * 1.1)
            .opacity(phase == 0 ? 0 : Double(1 - phase) * 0.8)
    }
}

// MARK: - Colour taken from a film

extension Color {
    /// The tint every screen inherits from the tab shell.
    static let cloudBoxTint = Color(red: 0.42, green: 0.76, blue: 1.0)
    /// The ice light of the folder view, and its back button.
    static let cloudBoxIce = Color(okLightness: 0.89, chroma: 0.062, hue: 225)

    /// An OKLCH colour, the space the approved design is specified in.
    /// Lightness and chroma are 0...1, hue is in degrees.
    init(okLightness lightness: Double, chroma: Double, hue: Double, opacity: Double = 1) {
        let radians = hue * .pi / 180
        let a = chroma * cos(radians)
        let b = chroma * sin(radians)
        let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)

        func encoded(_ linear: Double) -> Double {
            let value = min(max(linear, 0), 1)
            return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
        }

        self.init(
            .sRGB,
            red: encoded(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
            green: encoded(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
            blue: encoded(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s),
            opacity: opacity
        )
    }
}

/// Dominant hue and average chroma of a still. Surfaces around a film take
/// their colour from it, so the page always belongs to what is on it.
struct FilmTone: Equatable {
    var hue: Double
    var chroma: Double

    /// Used until a still has been measured.
    static let neutral = FilmTone(hue: 262, chroma: 0.03)

    /// The page and the tab bar on Home.
    var room: Color { Color(okLightness: 0.18, chroma: chroma * 0.8, hue: hue) }
    /// Raised surfaces on that page, and an empty poster.
    var deck: Color { Color(okLightness: 0.275, chroma: chroma, hue: hue) }
    /// The foot of a poster, under its title.
    var foot: Color { Color(okLightness: 0.17, chroma: chroma * 0.45, hue: hue) }
    /// The spine of a film in a boxed set.
    var spine: Color { Color(okLightness: 0.58, chroma: 0.035 + chroma * 1.7, hue: hue) }
    var darkSpine: Color { Color(okLightness: 0.48, chroma: 0.03 + chroma * 1.7, hue: hue) }

    /// `pixels` is packed RGBA, 8 bits per channel.
    static func measured(from pixels: [UInt8]) -> FilmTone {
        func linear(_ byte: UInt8) -> Double {
            let value = Double(byte) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }

        let binCount = 24
        var bins = [Double](repeating: 0, count: binCount)
        var total = 0.0
        let count = pixels.count / 4
        guard count > 0 else { return .neutral }

        for index in 0..<count {
            let red = linear(pixels[index * 4])
            let green = linear(pixels[index * 4 + 1])
            let blue = linear(pixels[index * 4 + 2])
            let l = cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
            let m = cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
            let s = cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
            let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
            let b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
            let chroma = (a * a + b * b).squareRoot()
            var angle = atan2(b, a) * 180 / .pi
            if angle < 0 { angle += 360 }
            total += chroma
            bins[Int(angle / 15) % binCount] += chroma
        }

        // The strongest three neighbouring bins, then their centre of weight.
        func neighbours(_ index: Int) -> (Double, Double, Double) {
            (bins[(index + binCount - 1) % binCount], bins[index], bins[(index + 1) % binCount])
        }
        func weight(_ index: Int) -> Double {
            let (before, here, after) = neighbours(index)
            return before + here + after
        }
        let peak = bins.indices.max { weight($0) < weight($1) } ?? 0
        guard weight(peak) > 0 else { return FilmTone(hue: 262, chroma: 0) }
        let (before, _, after) = neighbours(peak)
        let centre = Double(peak) + 0.5 + (after - before) / weight(peak)
        let hue = (centre * 15 + 360).truncatingRemainder(dividingBy: 360)
        return FilmTone(hue: hue, chroma: total / Double(count))
    }
}

// MARK: - Stills

/// A decoded picture with what the design needs to know about it.
final class FilmStill: @unchecked Sendable {
    let image: UIImage
    let tone: FilmTone
    /// Where the subject stands across the picture, 0 at the left edge and 1 at
    /// the right, so a portrait crop of a wide still keeps it.
    let focus: CGFloat

    init(image: UIImage, tone: FilmTone, focus: CGFloat) {
        self.image = image
        self.tone = tone
        self.focus = focus
    }

    /// Decodes at the size it is drawn, never at full size. Called by `FilmDecoder`.
    static func decode(_ data: Data, maxPixels: Int) -> FilmStill? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return FilmStill(
            image: UIImage(cgImage: image),
            tone: tone(of: image),
            focus: image.width > image.height ? subject(of: image) : 0.5
        )
    }

    private static func tone(of image: CGImage) -> FilmTone {
        let width = 32
        let height = 18
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: buffer.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return isDrawn ? FilmTone.measured(from: pixels) : .neutral
    }

    private static func subject(of image: CGImage) -> CGFloat {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return request.results?.first?.salientObjects?.first?.boundingBox.midX ?? 0.5
    }
}

/// One still at a time, so a folder of a hundred episodes never fills every
/// thread, and stills that were passed in the meantime are skipped.
private actor FilmDecoder {
    static let shared = FilmDecoder()

    func decode(_ data: Data, maxPixels: Int) -> FilmStill? {
        Task.isCancelled ? nil : FilmStill.decode(data, maxPixels: maxPixels)
    }
}

/// Decoded stills, shared by Home and the folder view. A still several views ask
/// for is fetched once, and a fetch nobody waits for any more is stopped, so a
/// fast swipe through a long library never queues what it has already passed.
@MainActor
final class FilmStills {
    static let shared = FilmStills()

    @MainActor private final class Fetch {
        let task: Task<FilmStill?, Never>
        var waiting = 0
        init(task: Task<FilmStill?, Never>) { self.task = task }
    }

    private let stills = NSCache<NSString, FilmStill>()
    private var fetches: [String: Fetch] = [:]

    private init() {
        stills.totalCostLimit = 96 * 1_024 * 1_024
    }

    private static func key(_ url: URL, _ maxPixels: Int) -> String {
        "\(maxPixels)|\(url.absoluteString)"
    }

    func cached(_ url: URL, maxPixels: Int) -> FilmStill? {
        stills.object(forKey: Self.key(url, maxPixels) as NSString)
    }

    func still(
        for url: URL,
        maxPixels: Int,
        fetch: @escaping @Sendable (URL) async -> Data? = FilmStills.download
    ) async -> FilmStill? {
        if let still = cached(url, maxPixels: maxPixels) { return still }

        let key = Self.key(url, maxPixels)
        let current: Fetch
        if let running = fetches[key] {
            current = running
        } else {
            current = Fetch(task: Task.detached(priority: .userInitiated) {
                guard let data = await fetch(url), !Task.isCancelled else { return nil }
                return await FilmDecoder.shared.decode(data, maxPixels: maxPixels)
            })
            fetches[key] = current
        }

        current.waiting += 1
        let still = await withTaskCancellationHandler {
            await current.task.value
        } onCancel: {
            Task { @MainActor in self.leave(current, key: key) }
        }

        if let still {
            let cost = still.image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
            stills.setObject(still, forKey: key as NSString, cost: cost)
        }
        if fetches[key] === current { fetches[key] = nil }
        return still
    }

    private func leave(_ fetch: Fetch, key: String) {
        fetch.waiting -= 1
        guard fetch.waiting <= 0 else { return }
        fetch.task.cancel()
        if fetches[key] === fetch { fetches[key] = nil }
    }

    @Sendable nonisolated static func download(_ url: URL) async -> Data? {
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        return data
    }
}

/// Fills its frame with a still and keeps the subject inside the crop.
struct FilmStillImage: View {
    let still: FilmStill

    var body: some View {
        GeometryReader { geo in
            let size = still.image.size
            let scale = max(geo.size.width / max(size.width, 1), geo.size.height / max(size.height, 1))
            let width = size.width * scale
            let height = size.height * scale
            let hidden = width - geo.size.width
            let lead = min(max(still.focus * width - geo.size.width / 2, 0), max(hidden, 0))

            Image(uiImage: still.image)
                .resizable()
                .frame(width: width, height: height)
                .offset(x: -lead, y: (geo.size.height - height) / 2)
        }
        .clipped()
    }
}

// MARK: - Names

/// Splits a release name into a title and its technical tail, for display only.
/// Files, folders and paths keep their names, and VoiceOver still reads them.
struct ReleaseName: Equatable {
    let title: String
    let year: String?
    /// "S01E03", when the name carries one.
    let episode: String?
    /// "1080p BluRay x264"
    let details: String

    init(_ raw: String) {
        var name = raw
        let ext = (raw as NSString).pathExtension.lowercased()
        if CompletedFilesAPI.videoExtensions.contains(ext) {
            name = (raw as NSString).deletingPathExtension
        }
        name = name
            .replacingOccurrences(of: "[._\\s]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)

        var head = name
        var tail = ""
        if let cut = name.range(
            of: "\\b(480p|720p|1080p|2160p|4K|BluRay|WEB-?DL|WEBRip|HDTV|x26[45]|HEVC)\\b",
            options: [.regularExpression, .caseInsensitive]
        ), cut.lowerBound > name.startIndex {
            head = String(name[..<cut.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " ([-"))
            tail = name[cut.lowerBound...].trimmingCharacters(in: CharacterSet(charactersIn: " []()"))
        }

        var episode: String?
        if let tag = head.range(
            of: "\\bS\\d{2}E\\d{2}\\b",
            options: [.regularExpression, .caseInsensitive]
        ) {
            episode = head[tag].uppercased()
            let separators = CharacterSet(charactersIn: " -")
            let after = head[tag.upperBound...].trimmingCharacters(in: separators)
            let before = head[..<tag.lowerBound].trimmingCharacters(in: separators)
            head = after.isEmpty ? before : after
        }

        var year: String?
        if let found = head.range(
            of: "\\s+\\(?(19|20)\\d{2}\\)?$",
            options: .regularExpression
        ), found.lowerBound > head.startIndex {
            year = head[found].trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
            head = String(head[..<found.lowerBound])
        }

        let title = head.trimmingCharacters(in: .whitespaces)
        self.title = title.isEmpty ? (episode ?? raw) : title
        self.year = year
        self.episode = episode
        self.details = tail
    }

    /// What VoiceOver says: the short title, then the real name when it differs.
    static func spoken(_ title: String, fullName: String) -> String {
        title == fullName ? title : "\(title), \(fullName)"
    }
}

// MARK: - Type

private struct CloudBoxFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let leading: Font.Leading

    init(size: CGFloat, weight: Font.Weight, leading: Font.Leading) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self.weight = weight
        self.leading = leading
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight).leading(leading))
    }
}

extension View {
    /// The exact size from the design, still following Dynamic Type.
    func cloudBoxFont(
        _ size: CGFloat,
        _ weight: Font.Weight = .regular,
        leading: Font.Leading = .standard
    ) -> some View {
        modifier(CloudBoxFont(size: size, weight: weight, leading: leading))
    }
}

// MARK: - Shell

private struct CloudBoxFolderIsOpenKey: EnvironmentKey {
    static let defaultValue: Binding<Bool>? = nil
}

extension EnvironmentValues {
    /// Set by the tab shell. The folder view raises it while it is on screen, so
    /// the tab bar can take the folder's colour.
    var cloudBoxFolderIsOpen: Binding<Bool>? {
        get { self[CloudBoxFolderIsOpenKey.self] }
        set { self[CloudBoxFolderIsOpenKey.self] = newValue }
    }
}
