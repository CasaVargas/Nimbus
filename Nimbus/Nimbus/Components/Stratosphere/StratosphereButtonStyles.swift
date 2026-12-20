import SwiftUI

/// The one filled, glowing control on a screen. A screen has at most one.
struct PrimaryPillButtonStyle: ButtonStyle {
    enum Size {
        case large, small

        var height: CGFloat { self == .large ? 46 : 32 }
        var padding: CGFloat { self == .large ? 26 : 16 }
        var font: Font {
            self == .large ? DesignSystem.Stratosphere.Typography.action
                           : DesignSystem.Stratosphere.Typography.actionSmall
        }
    }

    var size: Size = .large

    func makeBody(configuration: Configuration) -> some View {
        FilledPillBody(configuration: configuration, size: size, role: .primary)
    }
}

/// The filled, glowing destructive control on a confirmation sheet, replacing
/// the primary pill there. Same geometry as `PrimaryPillButtonStyle`.
struct DestructivePillButtonStyle: ButtonStyle {
    var size: PrimaryPillButtonStyle.Size = .small

    func makeBody(configuration: Configuration) -> some View {
        FilledPillBody(configuration: configuration, size: size, role: .destructive)
    }
}

private struct FilledPillBody: View {
    enum Role { case primary, destructive }

    let configuration: ButtonStyleConfiguration
    let size: PrimaryPillButtonStyle.Size
    let role: Role
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @Environment(\.stratosphere) private var palette
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let top = role == .primary ? palette.actionTop : palette.destructiveTop
        let bottom = role == .primary ? palette.actionBottom : palette.destructiveBottom
        let glow = role == .primary ? palette.actionGlow : palette.destructiveGlow

        configuration.label
            .font(size.font)
            .foregroundStyle(palette.onAction.color)
            .lineLimit(1)
            // A button's label is never worth truncating.
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, size.padding)
            .frame(height: size.height)
            .background {
                Capsule()
                    .fill(LinearGradient(
                        colors: [top.color, bottom.color],
                        startPoint: .top, endPoint: .bottom
                    ))
                    .shadow(
                        color: glow.color.opacity(isEnabled ? 1 : 0),
                        radius: size == .large ? 14 : 8, y: size == .large ? 8 : 5
                    )
            }
            .overlay {
                // Top highlight: the edge a lit capsule would catch.
                Capsule().strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.5), .white.opacity(0)],
                        startPoint: .top, endPoint: .center
                    ),
                    lineWidth: 1
                )
            }
            .brightness(configuration.isPressed ? -0.06 : (hovered && isEnabled ? 0.05 : 0))
            .onHover { hovered = $0 }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .opacity(isEnabled ? 1 : 0.5)
            .animation(reduceMotion ? nil : DesignSystem.Motion.snappy, value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// Every other button: a quiet glass capsule.
struct GlassCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CapsuleBody(configuration: configuration)
    }

    private struct CapsuleBody: View {
        @State private var hovered = false
        let configuration: ButtonStyleConfiguration
        @Environment(\.stratosphere) private var palette
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(DesignSystem.Stratosphere.Typography.control)
                .foregroundStyle(palette.textPrimary.color)
                .lineLimit(1)
                // A button's label is never worth truncating.
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 14)
                .frame(minWidth: 32, minHeight: 32)
                .glassSurface(radius: 16)
                .overlay {
                    Capsule().strokeBorder(palette.textPrimary.color.opacity(hovered && isEnabled ? 0.28 : 0))
                        .allowsHitTesting(false)
                }
                .onHover { hovered = $0 }
                .brightness(configuration.isPressed ? -0.05 : 0)
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(Capsule())
        }
    }
}

extension ButtonStyle where Self == PrimaryPillButtonStyle {
    static var primaryPill: PrimaryPillButtonStyle { .init() }
    static func primaryPill(_ size: PrimaryPillButtonStyle.Size) -> PrimaryPillButtonStyle { .init(size: size) }
}

extension ButtonStyle where Self == DestructivePillButtonStyle {
    static var destructivePill: DestructivePillButtonStyle { .init() }
    static func destructivePill(_ size: PrimaryPillButtonStyle.Size) -> DestructivePillButtonStyle { .init(size: size) }
}

extension ButtonStyle where Self == GlassCapsuleButtonStyle {
    static var glassCapsule: GlassCapsuleButtonStyle { .init() }
}
