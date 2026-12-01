import SwiftUI

/// All visible coin layers use these projected ellipses, including the finite ground shadow.
struct ThreeCoinTrayLayout {
    struct Pose {
        let coinBounds: CGRect
        let edgeBounds: CGRect
        let shadowBounds: CGRect
        let heading: Double
        let face: Int
        let depth: CGFloat
        let shadowOpacity: Double
    }

    let size: CGSize

    // The original 374 × 235 stage, with a 2% side margin and the rim at 10% from the top.
    static let aspectRatio: CGFloat = 374.0 / 235.0
    var unit: CGFloat { max(0, min(size.width / 374, size.height / 235)) }
    var outerBounds: CGRect {
        CGRect(x: size.width * 0.02, y: size.height * 0.10, width: size.width * 0.96, height: size.height * 0.87)
    }
    var innerBounds: CGRect {
        outerBounds.insetBy(dx: 6 * unit, dy: 6 * unit).offsetBy(dx: 0, dy: -unit)
    }
    var lacquerBounds: CGRect { innerBounds.insetBy(dx: unit, dy: unit) }

    private struct Coin {
        let x: CGFloat, y: CGFloat, rotation: Double
        let delay: Double, rise: CGFloat, drift: CGFloat, swing: Double, halfTurns: Int
    }

    private static let coins = [
        Coin(x: 0.30, y: 0.46, rotation: -17, delay: 0, rise: 59, drift: -12, swing: 83, halfTurns: 4),
        Coin(x: 0.57, y: 0.34, rotation: 17, delay: 0.055, rise: 50, drift: 9, swing: -66, halfTurns: 4),
        Coin(x: 0.65, y: 0.67, rotation: -4, delay: 0.095, rise: 67, drift: 14, swing: 74, halfTurns: 4)
    ]

    private func restingCenter(_ coin: Coin, index: Int, toss: Int, gathered: Bool) -> CGPoint {
        let phase = Double(toss % 47)
        let x = size.width * coin.x + 8 * unit * sin(phase * (1.45 + Double(index) * 0.48))
        let y = size.height * coin.y + 5 * unit * sin(phase * (2.61 + Double(index) * 0.56))
        guard gathered else { return CGPoint(x: x, y: y) }
        // Loose stack: even with three equal faces, all three metal edges stay visible.
        return CGPoint(x: size.width * 0.5 + (x - size.width * 0.5) * 0.16,
                       y: size.height * 0.52 + (y - size.height * 0.52) * 0.21)
    }

    private func restingHeading(_ coin: Coin, index: Int, toss: Int) -> Double {
        toss == 0 ? coin.rotation : 28 * sin(Double(toss % 47) * (1.31 + 0.56 * Double(index)))
    }

    /// Erode the normalized unit disk by a bound on the complete projected layer.
    /// If |center| + max(rx/a, ry/b) ≤ 1, every point of the layer is inside the lacquer ellipse.
    private func contain(_ point: CGPoint, radii: CGSize, edgeOffset: CGSize = .zero) -> CGPoint {
        let bowl = lacquerBounds
        let a = bowl.width * 0.5, b = bowl.height * 0.5
        guard a > 0, b > 0 else { return CGPoint(x: bowl.midX, y: bowl.midY) }
        let dx = point.x - bowl.midX, dy = point.y - bowl.midY
        let distance = hypot(dx / a, dy / b)
        // A small paint margin accounts for antialiasing at the rim of the sprites.
        let margin = 1.5 * unit
        let footprint = max((radii.width + margin) / a, (radii.height + margin) / b)
            + hypot(edgeOffset.width / a, edgeOffset.height / b)
        let budget = max(0, 1 - footprint)
        let factor = distance > budget ? budget / distance : 1
        return CGPoint(x: bowl.midX + dx * factor, y: bowl.midY + dy * factor)
    }

    private func ellipse(center: CGPoint, radii: CGSize) -> CGRect {
        CGRect(x: center.x - radii.width, y: center.y - radii.height, width: radii.width * 2, height: radii.height * 2)
    }

    func pose(coin index: Int, fromToss: Int, toToss: Int, gathered: Bool,
              fromFace: Int, toFace: Int, elapsed: TimeInterval) -> Pose {
        let coin = Self.coins[index]
        let t = max(0, min(1, (elapsed - coin.delay) / 0.57))
        let glide = 1 - pow(1 - t, 1.8)
        let side = sin(.pi * t)
        let origin = restingCenter(coin, index: index, toss: fromToss, gathered: gathered)
        let target = restingCenter(coin, index: index, toss: toToss, gathered: false)
        let ground = CGPoint(x: origin.x + (target.x - origin.x) * glide + unit * coin.drift * side,
                             y: origin.y + (target.y - origin.y) * glide)

        // One main flight and two shrinking bounces; the last coin settles at 665 ms.
        let arc: Double
        if t < 0.70 {
            let p = t / 0.70
            arc = 4 * p * (1 - p)
        } else if t < 0.90 {
            let p = (t - 0.70) / 0.20
            arc = 0.16 * 4 * p * (1 - p)
        } else {
            let p = (t - 0.90) / 0.10
            arc = 0.035 * 4 * p * (1 - p)
        }
        let lift = coin.rise * unit * arc
        let halfTurns = coin.halfTurns + (fromFace == toFace ? 0 : 1)
        let angle = 28 * Double.pi / 180 + .pi * Double(halfTurns) * (1 - pow(1 - t, 1.55))
        let zoom = 1 + 0.035 * arc
        let radius = min(size.width * (size.width < 364 ? 0.125 : 0.12), lacquerBounds.height * 0.30) * zoom

        // Pinhole projection of a disk tilted about its horizontal diameter, including
        // the shifted ellipse center. Its in-plane heading rotates only the circular artwork.
        let focalLength = max(unit * 620, 1)
        let depthRatio = radius * sin(angle) / focalLength
        let denominator = 1 - depthRatio * depthRatio
        let radii = CGSize(width: radius / sqrt(denominator),
                           height: max(0.52 * unit, radius * abs(cos(angle)) / denominator))
        let opticalShift = radius * cos(angle) * depthRatio / denominator
        let edgeOffset = CGSize(width: 0.55 * unit, height: (1.5 + abs(sin(angle))) * unit)
        let center = contain(CGPoint(x: ground.x, y: ground.y - lift + opticalShift), radii: radii, edgeOffset: edgeOffset)
        let faceRect = ellipse(center: center, radii: radii)
        let shadowRadii = CGSize(width: radius * (1.1 - 0.15 * arc), height: radius * (0.84 - 0.24 * arc))
        let shadowCenter = contain(CGPoint(x: ground.x + 2 * unit, y: ground.y + (6 + 3 * arc) * unit), radii: shadowRadii)
        let startHeading = restingHeading(coin, index: index, toss: fromToss)
        let endHeading = restingHeading(coin, index: index, toss: toToss)
        return Pose(coinBounds: faceRect, edgeBounds: faceRect.offsetBy(dx: edgeOffset.width, dy: edgeOffset.height),
                    shadowBounds: ellipse(center: shadowCenter, radii: shadowRadii),
                    heading: startHeading + (endHeading - startHeading) * glide + coin.swing * side,
                    face: cos(angle) >= 0 ? fromFace : 5 - fromFace,
                    depth: ground.y + lift, shadowOpacity: 0.66 - 0.33 * arc)
    }
}

struct ThreeCoinTray: View {
    let faces: [Int]
    let isGathering: Bool
    let tossID: Int
    let isTossing: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var launch: Launch?

    private struct Input: Equatable {
        let faces: [Int]
        let isGathering: Bool
        let tossID: Int
    }

    private struct Launch {
        let date: Date
        let previous: Input
        let id: Int
    }

    private var input: Input { Input(faces: faces, isGathering: isGathering, tossID: tossID) }

    var body: some View {
        GeometryReader { geometry in
            let layout = ThreeCoinTrayLayout(size: geometry.size)
            ZStack {
                trayShadow(in: layout)
                // The lower copper lip extends just past the nominal stage height.
                lacquerTray(in: layout)
                    .padding(.bottom, -2 * layout.unit)
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !isTossing || reduceMotion)) { clock in
                    ZStack {
                        ForEach(0..<3) { index in
                            let pose = pose(for: index, at: clock.date, layout: layout)
                            Ellipse()
                                .fill(EllipticalGradient(stops: [
                                    .init(color: Self.color(0x0E1B12).opacity(pose.shadowOpacity), location: 0),
                                    .init(color: Self.color(0x0E1B12).opacity(pose.shadowOpacity * 0.67), location: 0.72),
                                    .init(color: .clear, location: 1)
                                ], endRadiusFraction: 0.5))
                                .frame(width: pose.shadowBounds.width, height: pose.shadowBounds.height)
                                .position(x: pose.shadowBounds.midX, y: pose.shadowBounds.midY)
                                .zIndex(-1)
                            coinImage(pose, bounds: pose.edgeBounds)
                                .brightness(-0.23)
                                .colorMultiply(Self.color(0xC5A275))
                                .zIndex(pose.depth)
                            coinImage(pose, bounds: pose.coinBounds)
                                .zIndex(pose.depth + 0.01)
                        }
                    }
                    .animation(!reduceMotion && !isTossing ? .easeOut(duration: 0.20) : nil, value: isGathering)
                }
                .allowsHitTesting(false)
            }
        }
        .aspectRatio(ThreeCoinTrayLayout.aspectRatio, contentMode: .fit)
        .onChange(of: input) { oldValue, newValue in
            if oldValue.tossID != newValue.tossID {
                launch = Launch(date: .now, previous: oldValue, id: newValue.tossID)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(L10n.text("铜钱盘", "Coin tray"))
        .accessibilityValue(accessibilityDescription)
    }

    // Rotation happens on the round source before the perspective ellipse scales it.
    private func coinImage(_ pose: ThreeCoinTrayLayout.Pose, bounds: CGRect) -> some View {
        let width = max(bounds.width, 0.0001)
        return Image(pose.face == 3 ? "LiuyaoCoinObverse" : "LiuyaoCoinReverse")
            .resizable().interpolation(.high)
            .frame(width: width, height: width)
            .clipShape(Circle())
            .rotationEffect(.degrees(pose.heading))
            .scaleEffect(x: 1, y: bounds.height / width)
            .position(x: bounds.midX, y: bounds.midY)
    }

    private func pose(for index: Int, at date: Date, layout: ThreeCoinTrayLayout) -> ThreeCoinTrayLayout.Pose {
        let targetFace = face(in: faces, at: index)
        if isTossing, let launch, launch.id == tossID {
            return layout.pose(coin: index, fromToss: launch.previous.tossID, toToss: tossID,
                               gathered: launch.previous.isGathering && !reduceMotion,
                               fromFace: face(in: launch.previous.faces, at: index), toFace: targetFace,
                               elapsed: reduceMotion ? 0 : date.timeIntervalSince(launch.date))
        }
        return layout.pose(coin: index, fromToss: tossID, toToss: tossID,
                           gathered: isGathering && !reduceMotion && !isTossing,
                           fromFace: targetFace, toFace: targetFace, elapsed: 0)
    }

    private func face(in values: [Int], at index: Int) -> Int {
        values.indices.contains(index) && values[index] == 3 ? 3 : 2
    }

    private var accessibilityDescription: String {
        if isTossing { return L10n.text("三枚铜钱投掷中", "Three coins in flight") }
        if isGathering { return L10n.text("三枚铜钱已拢起", "The three coins are gathered") }
        return (0..<3).map { face(in: faces, at: $0) == 3 ? L10n.text("字面", "inscribed side") : L10n.text("背面", "reverse side") }
            .joined(separator: L10n.text("、", ", "))
    }

    private static func color(_ rgb: Int) -> Color {
        Color(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    // A small, fixed monochrome tile reproduces the lacquer grain at every display scale.
    private static let lacquerGrain: Image? = {
        let side = 96
        var random: UInt32 = 171
        let bytes = (0..<(side * side)).map { _ -> UInt8 in
            random = 1_664_525 &* random &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: random >> 24)
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let tile = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                                 space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                 provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return Image(decorative: tile, scale: 1).interpolation(.none)
    }()

    private func trayShadow(in layout: ThreeCoinTrayLayout) -> some View {
        let outer = layout.outerBounds, u = layout.unit
        let shadow = Self.color(0x06130F)
        // The penumbra fades to transparent on an ellipse extending beyond the stage.
        // Keeping it separate from the rim's raster surface lets it blend into the paper.
        return Ellipse()
            .fill(EllipticalGradient(stops: [
                .init(color: shadow.opacity(0.40), location: 0),
                .init(color: shadow.opacity(0.34), location: 0.80),
                .init(color: shadow.opacity(0.25), location: 0.87),
                .init(color: shadow.opacity(0.085), location: 0.94),
                .init(color: .clear, location: 1)
            ], endRadiusFraction: 0.5))
            .frame(width: outer.width + 22 * u, height: outer.height + 28 * u)
            .position(x: outer.midX, y: outer.midY + 10 * u)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func lacquerTray(in layout: ThreeCoinTrayLayout) -> some View {
        Canvas { context, _ in
            let u = layout.unit, outer = layout.outerBounds, inner = layout.innerBounds
            guard u > 0 else { return }
            let path = Path(ellipseIn: outer)
            for (offset, shade) in [(8.0, 0x3E3D2C), (6.0, 0x534A33), (3.0, 0x3D3A2A)] {
                context.fill(Path(ellipseIn: outer.offsetBy(dx: 0, dy: offset * u)), with: .color(Self.color(shade)))
            }
            let metal = Gradient(stops: [
                .init(color: Self.color(0xD4BD85), location: 0), .init(color: Self.color(0x9E855A), location: 0.13),
                .init(color: Self.color(0x716044), location: 0.29), .init(color: Self.color(0x282B1E), location: 0.45),
                .init(color: Self.color(0x444638), location: 0.66), .init(color: Self.color(0xA18C62), location: 0.85),
                .init(color: Self.color(0x544937), location: 1)
            ])
            // CSS linear-gradient(154deg, …), including the projected gradient length.
            let dx = sin(154.0 * .pi / 180), dy = -cos(154.0 * .pi / 180)
            let length = (abs(dx) * outer.width + abs(dy) * outer.height) / 2
            context.fill(path, with: .linearGradient(metal, startPoint: CGPoint(x: outer.midX - dx * length, y: outer.midY - dy * length),
                                                     endPoint: CGPoint(x: outer.midX + dx * length, y: outer.midY + dy * length)))
            context.stroke(Path(ellipseIn: outer.insetBy(dx: 0.65 * u, dy: 0.65 * u)),
                           with: .linearGradient(Gradient(colors: [Self.color(0xFAE5B1).opacity(0.7), .clear]),
                                                 startPoint: CGPoint(x: outer.midX, y: outer.minY), endPoint: CGPoint(x: outer.midX, y: outer.midY)),
                           lineWidth: 1.2 * u)

            var glaze = context
            glaze.translateBy(x: inner.minX, y: inner.minY)
            glaze.scaleBy(x: inner.width, y: inner.height)
            let enamel = Gradient(stops: [
                .init(color: Self.color(0x536249), location: 0), .init(color: Self.color(0x384E3E), location: 0.48),
                .init(color: Self.color(0x233A2C), location: 0.82), .init(color: Self.color(0x101F19), location: 1)
            ])
            glaze.fill(Path(ellipseIn: CGRect(x: 0, y: 0, width: 1, height: 1)),
                       with: .radialGradient(enamel, center: CGPoint(x: 0.4, y: 0.4), startRadius: 0, endRadius: 0.6 * sqrt(2.0)))
            let enamelPath = Path(ellipseIn: inner)
            if let grain = Self.lacquerGrain {
                var texture = context
                texture.clip(to: enamelPath)
                texture.blendMode = .softLight
                texture.opacity = 0.19
                let tile = texture.resolve(grain)
                let grid = 96 * u
                for y in stride(from: inner.minY, to: inner.maxY, by: grid) {
                    for x in stride(from: inner.minX, to: inner.maxX, by: grid) {
                        texture.draw(tile, in: CGRect(x: x, y: y, width: grid, height: grid))
                    }
                }
            }
            var recess = context
            recess.clip(to: enamelPath)
            recess.addFilter(.blur(radius: 3.3 * u))
            recess.stroke(Path(ellipseIn: inner.offsetBy(dx: 0, dy: 4 * u)), with: .color(Self.color(0x061B13).opacity(0.79)), lineWidth: 6 * u)
            context.stroke(Path(ellipseIn: inner.insetBy(dx: u / 2, dy: u / 2)), with: .color(Self.color(0x524B33)), lineWidth: u)

            let engraving = inner.insetBy(dx: 0.06 * inner.width, dy: 0.08 * inner.height)
            context.stroke(Path(ellipseIn: engraving.insetBy(dx: -1.5 * u, dy: -1.5 * u)),
                           with: .color(Self.color(0xA8AA7A).opacity(0.10)), lineWidth: 2 * u)
            context.stroke(Path(ellipseIn: engraving), with: .color(Self.color(0xC2B78B).opacity(0.29)), lineWidth: u)
        }
        .accessibilityHidden(true)
    }
}
