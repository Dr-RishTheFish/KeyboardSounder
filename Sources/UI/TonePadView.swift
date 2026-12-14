import SwiftUI

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b, a: UInt64
        switch cleaned.count {
        case 6:
            (r, g, b, a) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF, 0xFF)
        case 8:
            (a, r, g, b) = ((int >> 24) & 0xFF, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (r, g, b, a) = (0x9B, 0x6B, 0xFF, 0xFF)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: Double(a) / 255.0
        )
    }
}

/// Interactive 2D XY tone pad mapping `toneX` (-1...1 Warm <-> Bright pitch)
/// and `toneY` (-1...1 Deep <-> Crisp EQ shelf). Double-click resets to (0, 0).
struct TonePadView: View {
    @Binding var toneX: Double
    @Binding var toneY: Double
    var accentColor: Color = .purple
    var height: CGFloat = 116
    var onChange: ((Double, Double) -> Void)?

    @State private var isDragging = false

    private let inset: CGFloat = 14

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))

                Canvas { context, size in
                    drawPad(in: &context, size: size)
                }

                axisLabels
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isDragging ? accentColor.opacity(0.65) : Color.primary.opacity(0.12),
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .highPriorityGesture(
                TapGesture(count: 2)
                    .onEnded {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                            updateTone(x: 0, y: 0)
                        }
                    }
            )
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        updateFromLocation(value.location, size: proxy.size)
                    }
                    .onEnded { _ in
                        isDragging = false
                    }
            )
        }
        .frame(height: height)
        .help("Drag to shape Pitch (Warm ↔ Bright) and EQ (Deep ↔ Crisp). Double-click to reset.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tone and Pitch XY Pad")
        .accessibilityValue(accessibilitySummary)
    }

    private var axisLabels: some View {
        ZStack {
            VStack {
                Text("CRISP")
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.secondary.opacity(0.75))
                Spacer()
                Text("DEEP")
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.secondary.opacity(0.75))
            }
            .padding(.vertical, 5)

            HStack {
                Text("WARM")
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.secondary.opacity(0.75))
                Spacer()
                Text("BRIGHT")
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.secondary.opacity(0.75))
            }
            .padding(.horizontal, 7)
        }
        .allowsHitTesting(false)
    }

    private var accessibilitySummary: String {
        let pitchPct = Int(round(toneX * 100))
        let eqPct = Int(round(toneY * 100))
        return "Pitch \(pitchPct) percent, Tone \(eqPct) percent"
    }

    private func updateFromLocation(_ location: CGPoint, size: CGSize) {
        let usableWidth = max(1, size.width - inset * 2)
        let usableHeight = max(1, size.height - inset * 2)

        let nx = min(max((location.x - inset) / usableWidth, 0), 1)
        let ny = min(max((location.y - inset) / usableHeight, 0), 1)

        let newX = clampUnit(nx * 2.0 - 1.0)
        let newY = clampUnit(1.0 - ny * 2.0)

        let snappedX = abs(newX) < 0.03 ? 0.0 : newX
        let snappedY = abs(newY) < 0.03 ? 0.0 : newY
        updateTone(x: snappedX, y: snappedY)
    }

    private func updateTone(x: Double, y: Double) {
        toneX = x
        toneY = y
        onChange?(x, y)
    }

    private func clampUnit(_ value: Double) -> Double {
        min(max(value, -1.0), 1.0)
    }

    private func drawPad(in context: inout GraphicsContext, size: CGSize) {
        let usableWidth = max(1, size.width - inset * 2)
        let usableHeight = max(1, size.height - inset * 2)

        let puckX = inset + ((clampUnit(toneX) + 1.0) / 2.0) * usableWidth
        let puckY = inset + ((1.0 - clampUnit(toneY)) / 2.0) * usableHeight
        let puckCenter = CGPoint(x: puckX, y: puckY)

        // Subtle ambient glow centered on the puck.
        let glowRadius = max(size.width, size.height) * 0.55
        let glowGradient = Gradient(colors: [
            accentColor.opacity(isDragging ? 0.28 : 0.18),
            accentColor.opacity(0.05),
            Color.clear
        ])
        context.fill(
            Path(ellipseIn: CGRect(
                x: puckCenter.x - glowRadius,
                y: puckCenter.y - glowRadius,
                width: glowRadius * 2,
                height: glowRadius * 2
            )),
            with: .radialGradient(
                glowGradient,
                center: puckCenter,
                startRadius: 2,
                endRadius: glowRadius
            )
        )

        // Subtle quadrant grid lines.
        let subdivisions = 4
        for step in 1..<subdivisions {
            let fraction = CGFloat(step) / CGFloat(subdivisions)
            let isCenter = step == subdivisions / 2
            let lineColor = Color.primary.opacity(isCenter ? 0.14 : 0.06)

            var vPath = Path()
            let x = inset + usableWidth * fraction
            vPath.move(to: CGPoint(x: x, y: inset * 0.6))
            vPath.addLine(to: CGPoint(x: x, y: size.height - inset * 0.6))
            context.stroke(vPath, with: .color(lineColor), lineWidth: isCenter ? 1 : 0.75)

            var hPath = Path()
            let y = inset + usableHeight * fraction
            hPath.move(to: CGPoint(x: inset * 0.6, y: y))
            hPath.addLine(to: CGPoint(x: size.width - inset * 0.6, y: y))
            context.stroke(hPath, with: .color(lineColor), lineWidth: isCenter ? 1 : 0.75)
        }

        // Crosshair tracker lines while actively dragging.
        if isDragging {
            var guide = Path()
            guide.move(to: CGPoint(x: puckCenter.x, y: 0))
            guide.addLine(to: CGPoint(x: puckCenter.x, y: size.height))
            guide.move(to: CGPoint(x: 0, y: puckCenter.y))
            guide.addLine(to: CGPoint(x: size.width, y: puckCenter.y))
            context.stroke(
                guide,
                with: .color(accentColor.opacity(0.32)),
                style: StrokeStyle(lineWidth: 1, dash: [3, 3])
            )
        }

        // Center origin dot.
        let centerOrigin = CGPoint(x: inset + usableWidth * 0.5, y: inset + usableHeight * 0.5)
        context.fill(
            Path(ellipseIn: CGRect(x: centerOrigin.x - 2, y: centerOrigin.y - 2, width: 4, height: 4)),
            with: .color(Color.primary.opacity(0.22))
        )

        // Glowing puck halo.
        let haloRadius: CGFloat = isDragging ? 14 : 11
        context.fill(
            Path(ellipseIn: CGRect(
                x: puckCenter.x - haloRadius,
                y: puckCenter.y - haloRadius,
                width: haloRadius * 2,
                height: haloRadius * 2
            )),
            with: .color(accentColor.opacity(isDragging ? 0.32 : 0.22))
        )

        // Puck body.
        let puckRadius: CGFloat = isDragging ? 7.5 : 6.5
        let puckRect = CGRect(
            x: puckCenter.x - puckRadius,
            y: puckCenter.y - puckRadius,
            width: puckRadius * 2,
            height: puckRadius * 2
        )
        context.fill(Path(ellipseIn: puckRect), with: .color(accentColor))
        context.stroke(Path(ellipseIn: puckRect), with: .color(.white.opacity(0.92)), lineWidth: 2)
    }
}
