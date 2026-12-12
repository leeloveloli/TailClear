import AppKit
import SwiftUI

private extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255,
                alpha: 1
            )
        })
    }
}

enum Theme {
    static let bg = Color(light: 0xFFFFFF, dark: 0x101011)
    static let sidebar = Color(light: 0xF6F6F6, dark: 0x151516)
    static let surface = Color(light: 0xF8F8F8, dark: 0x1A1A1B)
    static let toolbar = Color(light: 0xFAFAFA, dark: 0x161617)
    static let selected = Color(light: 0xFFFFFF, dark: 0x242426)
    static let hover = Color(light: 0xEDEDED, dark: 0x2B2B2D)
    static let tint = Color(light: 0xEBEBEB, dark: 0x2B2B2E)
    static let border = Color(light: 0xE2E2E2, dark: 0x303034)
    static let chartGrid = Color(light: 0xDFDFDF, dark: 0x38383A)
    static let text = Color(light: 0x181818, dark: 0xFFFFFF)
    static let secondary = Color(light: 0x454545, dark: 0xD0D0D1)
    static let muted = Color(light: 0x626262, dark: 0xA2A2A5)
    static let accent = Color(light: 0x1A1A1A, dark: 0xFFFFFF)
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x171717)
    static let pressed = Color(light: 0x414141, dark: 0xDADADA)
    static let safe = Color(light: 0x63866B, dark: 0x8BA290)
    static let warning = Color(light: 0x9B753D, dark: 0xB8A070)
    static let risk = Color(light: 0xA65D5A, dark: 0xBA807C)
}

extension View {
    func panelSurface(_ fill: Color = Theme.surface, radius: CGFloat = 12) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return background(fill, in: shape)
            .overlay { shape.strokeBorder(Theme.border, lineWidth: 1).allowsHitTesting(false) }
    }

    func rowRule() -> some View {
        overlay(alignment: .top) {
            Rectangle().fill(Theme.border).frame(height: 1).allowsHitTesting(false)
        }
    }
}

struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 31, weight: .semibold)).tracking(-0.7)
                Text(subtitle).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            trailing()
        }
        .frame(minHeight: 65)
    }
}

extension PageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String) {
        self.init(title: title, subtitle: subtitle, trailing: { EmptyView() })
    }
}

struct PageScroll<Content: View>: View {
    var inset: CGFloat = 36
    var scrolls = true
    @ViewBuilder var content: () -> Content

    var body: some View {
        if scrolls {
            ScrollView { pageContent }
        } else {
            GeometryReader { geometry in
                pageContent.fixedSize(horizontal: false, vertical: true)
                    .frame(height: geometry.size.height, alignment: .top)
                    .clipped()
            }
        }
    }

    private var pageContent: some View {
        VStack(alignment: .leading, spacing: 20, content: content)
            .padding(.horizontal, inset)
            .padding(.top, 28)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StatusDot: View {
    let color: Color
    var body: some View {
        Circle().fill(color).frame(width: 6, height: 6)
            .accessibilityHidden(true)
    }
}

struct CountBadge: View {
    let count: Int
    var body: some View {
        Text(count, format: .number).font(.system(size: 11, weight: .semibold)).monospacedDigit()
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, 4)
            .frame(minWidth: 21, minHeight: 20)
            .background(Theme.tint, in: RoundedRectangle(cornerRadius: 5))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 16)
            .frame(minHeight: 34)
            .background(configuration.isPressed ? Theme.pressed : Theme.accent, in: RoundedRectangle(cornerRadius: 7))
            .opacity(enabled ? 1 : 0.5)
    }
}

struct QuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, compact ? 4 : 9)
            .frame(minHeight: compact ? 24 : 30)
            .panelSurface(configuration.isPressed ? Theme.hover : Theme.toolbar, radius: 7)
            .opacity(enabled ? 1 : 0.5)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var quiet: QuietButtonStyle { QuietButtonStyle() }
}

func runtimeText(_ minutes: Int) -> String {
    minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时 \(minutes % 60) 分"
}

struct AppMark: View {
    var size: CGFloat = 42

    private static let bundledIcon: NSImage? = {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
           let img = NSImage(contentsOf: url) { return img }
        return nil
    }()

    var body: some View {
        if let img = Self.bundledIcon {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            // Crisp monochrome TailClear fallback mark (sweeping ribbon cut + solitary dot)
            Canvas { ctx, s in
                let w = s.width, h = s.height
                let tile = Path(roundedRect: CGRect(x: 0.5, y: 0.5, width: w - 1, height: h - 1), cornerRadius: w * 0.24)
                ctx.fill(tile, with: .color(.white))
                ctx.stroke(tile, with: .color(Color.black.opacity(0.14)), lineWidth: 1)

                var ribbon = Path()
                ribbon.move(to: CGPoint(x: w * 0.62, y: h * 0.42))
                ribbon.addCurve(
                    to: CGPoint(x: w * 0.28, y: h * 0.54),
                    control1: CGPoint(x: w * 0.52, y: h * 0.22),
                    control2: CGPoint(x: w * 0.26, y: h * 0.30)
                )
                ribbon.addCurve(
                    to: CGPoint(x: w * 0.64, y: h * 0.56),
                    control1: CGPoint(x: w * 0.30, y: h * 0.78),
                    control2: CGPoint(x: w * 0.52, y: h * 0.74)
                )
                ctx.stroke(ribbon, with: .color(.black), style: StrokeStyle(lineWidth: w * 0.125, lineCap: .butt, lineJoin: .round))

                let dotR = w * 0.085
                let dotRect = CGRect(x: w * 0.74 - dotR, y: h * 0.46 - dotR, width: dotR * 2, height: dotR * 2)
                ctx.fill(Path(ellipseIn: dotRect), with: .color(.black))
            }
            .frame(width: size, height: size)
        }
    }
}

@MainActor enum MenuBarIcon {
    /// Crisp 18x18 macOS template glyph matching the TailClear ribbon-cut + dot silhouette.
    static let image: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let w = rect.width, h = rect.height
            let path = NSBezierPath()
            path.move(to: NSPoint(x: w * 0.64, y: h * 0.64))
            path.curve(
                to: NSPoint(x: w * 0.22, y: h * 0.48),
                controlPoint1: NSPoint(x: w * 0.52, y: h * 0.88),
                controlPoint2: NSPoint(x: w * 0.22, y: h * 0.76)
            )
            path.curve(
                to: NSPoint(x: w * 0.66, y: h * 0.40),
                controlPoint1: NSPoint(x: w * 0.22, y: h * 0.16),
                controlPoint2: NSPoint(x: w * 0.52, y: h * 0.18)
            )
            path.lineWidth = 2.5
            path.lineCapStyle = .butt
            path.stroke()

            let r: CGFloat = 2.2
            let dot = NSBezierPath(ovalIn: NSRect(x: w * 0.80 - r, y: h * 0.54 - r, width: r * 2, height: r * 2))
            dot.fill()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "TailClear 清尾"
        return img
    }()
}
