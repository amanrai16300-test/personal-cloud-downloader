import SwiftUI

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
