import SwiftUI

private enum CoinTableColor {
    static let brass = Color(red: 228/255, green: 197/255, blue: 135/255)
    static let bronzeInk = Color(red: 121/255, green: 93/255, blue: 47/255)
    static let gold = LinearGradient(colors: [Color(red: 231/255, green: 211/255, blue: 163/255),
                                              Color(red: 211/255, green: 183/255, blue: 126/255)],
                                     startPoint: .leading, endPoint: .trailing)
    static let goldText = Color(red: 33/255, green: 54/255, blue: 43/255)
}

/// A seeded toss is saved only after all three coins land.
struct ThreeCoinCastingView: View {
    let seed: UInt64
    let lines: [Int]
    let question: String
    let confirmTitle: String
    let isCompleting: Bool
    let didLand: (Int) -> Void
    let onConfirm: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 41
    @State private var gathering = false
    @State private var pendingIndex: Int?
    @State private var reviewing = false

    private var casts: [[Int]] {
        var random = OracleSeededRandom(seed: seed)
        return (0..<6).map { _ in (0..<3).map { _ in Int.random(in: 2...3, using: &random) } }
    }

    private func settledFaces(at index: Int) -> [Int] {
        let faces = casts[index], value = lines[index]
        guard faces.reduce(0, +) != value else { return faces }
        // A legacy, value-only draft still determines the counts of both faces.
        return (0..<3).map { $0 < value - 6 ? 3 : 2 }
    }

    private var visibleFaces: [Int] {
        if let pendingIndex { return casts[pendingIndex] }
        if let index = lines.indices.last { return settledFaces(at: index) }
        return [3, 2, 3]
    }

    private func position(_ index: Int) -> String {
        L10n.text(["初爻", "二爻", "三爻", "四爻", "五爻", "上爻"][index], "Line \(index + 1)")
    }

    private var complete: Bool { lines.count == 6 }

    var body: some View {
        GeometryReader { proxy in
            let inset = min(32, max(14, proxy.size.height * 0.04))
            VStack(spacing: 0) {
                GeometryReader { viewport in
                    ScrollView {
                        Group {
                            if reviewing { review } else { casting }
                        }
                        .frame(maxWidth: 394, minHeight: viewport.size.height, alignment: .top)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .accessibilityIdentifier("interactionScroll")
                    .id(reviewing)
                }
                footer
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 23)
                    .frame(maxWidth: 394)
                    .padding(.horizontal, 10)
            }
            .frame(maxHeight: 840)
            .padding(.vertical, inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(InkTheme.ink)
        }
        .task(id: pendingIndex) {
            guard let index = pendingIndex else { return }
            do { try await Task.sleep(for: .milliseconds(reduceMotion ? 90 : 760)) }
            catch { return }
            guard !Task.isCancelled, pendingIndex == index, lines.count == index else { return }
            let value = casts[index].reduce(0, +)
            pendingIndex = nil
            didLand(value)
        }
    }

    private func heading(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("六爻　/　铜钱法", "Six lines  /  Three coins"))
                .font(.caption2).foregroundStyle(InkTheme.secondary)
            Group {
                if AppLanguage.current.isEnglish {
                    Text(title).font(.system(size: titleSize, weight: .regular, design: .serif)).tracking(2)
                } else {
                    Image(reviewing ? "CoinReviewTitle" : "CoinCastTitle")
                        .renderingMode(.template).resizable().scaledToFit()
                        .frame(height: titleSize * 1.18)
                        .accessibilityRepresentation { Text(title) }
                }
            }
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(reviewing ? "coinReviewTitle" : "coinCastTitle")
            Text(question).font(.system(.subheadline, design: .serif))
                .lineSpacing(3).foregroundStyle(InkTheme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 23)
    }

    private var casting: some View {
        VStack(spacing: 0) {
            heading(L10n.text("三钱落案", "Three-Coin Cast"))
            Spacer(minLength: 12)
            ThreeCoinTray(faces: visibleFaces, isGathering: gathering,
                         tossID: pendingIndex.map { $0 + 1 } ?? lines.count, isTossing: pendingIndex != nil)
                .accessibilityIdentifier("coinTray")
                .padding(.horizontal, 8)
            Spacer(minLength: 32)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("已得 \(lines.count) / 6 爻", "\(lines.count) / 6 lines"))
                        .font(.caption.monospacedDigit()).foregroundStyle(CoinTableColor.bronzeInk)
                        .accessibilityIdentifier("coinCastProgress")
                    Text(lastLineTitle).font(.system(.title3, design: .serif)).tracking(0.5)
                        .accessibilityIdentifier("coinLineTitle")
                    Text(lastLineDetail).font(.caption).foregroundStyle(InkTheme.secondary)
                }
                Spacer(minLength: 0)
                CoinHexagram(values: lines, color: CoinTableColor.bronzeInk, animatesNewLines: true)
                    .containerRelativeFrame(.horizontal) { width, _ in
                        min(120, width * 0.32)
                    }
            }
            .padding(.horizontal, 23)
            Spacer(minLength: 20)
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if !reviewing {
                Text(actionHint).font(.caption).foregroundStyle(InkTheme.secondary)
                    .accessibilityIdentifier("coinCastHint")
            }
            Button(action: performPrimaryAction) {
                ZStack {
                    // Reserve the longest casting label's wrapped height at larger text sizes.
                    Text(holdToTossTitle).hidden()
                    Text(actionTitle)
                }
            }
            .buttonStyle(CoinTableButtonStyle(onPress: { if !complete { gathering = $0 } }))
            .disabled(pendingIndex != nil || isCompleting)
            .accessibilityLabel(actionTitle)
            .accessibilityHint(complete ? "" : L10n.text("轻点也可投掷。", "You can also tap to toss."))
            .accessibilityIdentifier(reviewing ? "confirmInteraction" : (complete ? "viewCoinHexagram" : "castCoins"))
        }
    }

    private func performPrimaryAction() {
        if reviewing { onConfirm() }
        else if complete { reviewing = true }
        else if pendingIndex == nil { pendingIndex = lines.count }
    }

    private var holdToTossTitle: String {
        L10n.text("按住聚钱，松手掷出", "Hold to gather, release to toss")
    }

    private var actionTitle: String {
        if reviewing { return confirmTitle }
        if complete { return L10n.text("查看成卦", "View hexagram") }
        if pendingIndex != nil { return L10n.text("铜钱落案中…", "Coins in flight…") }
        if gathering { return L10n.text("松手掷出", "Release to toss") }
        return lines.isEmpty ? holdToTossTitle : L10n.text("再掷三钱", "Toss again")
    }

    private var actionHint: String {
        if complete { return L10n.text("六次铜钱均已落定", "All six tosses have settled") }
        if lines.isEmpty { return L10n.text("也可轻点投掷", "Or tap to toss") }
        return L10n.text("下一掷记入" + position(lines.count), "Next toss: " + position(lines.count))
    }

    private var lastLineTitle: String {
        guard let i = lines.indices.last else { return L10n.text("待取初爻", "Ready for the first line") }
        return position(i) + " · " + lineTitle(lines[i])
    }

    private var lastLineDetail: String {
        guard let i = lines.indices.last else { return L10n.text("字面记三，背面记二。", "Inscribed sides count as 3, reverse sides as 2.") }
        let faces = settledFaces(at: i)
        return faces.map { $0 == 3 ? L10n.text("字 3", "3") : L10n.text("背 2", "2") }
            .joined(separator: " + ") + L10n.text(" ＝ ", " = ") + String(lines[i])
    }

    private func changes(_ value: Int) -> Bool { value == 6 || value == 9 }

    private func lineTitle(_ value: Int) -> String {
        LiuyaoPlugin.lineName(value) + (changes(value) ? L10n.text("（动）", " · changing") : "")
    }

    private var rule: some View { Rectangle().fill(InkTheme.line.opacity(0.8)).frame(height: 1) }

    private var review: some View {
        VStack(spacing: 0) {
            heading(L10n.text("六爻成卦", "Your hexagram"))
            VStack(alignment: .leading, spacing: 0) {
                rule.padding(.top, 17)
                HStack(spacing: 14) {
                    figure(lines, changed: false)
                    if lines.contains(where: changes) {
                        Text("→").font(.title2).foregroundStyle(CoinTableColor.bronzeInk).accessibilityHidden(true)
                        figure(lines.map { changes($0) ? ($0 == 6 ? 7 : 8) : $0 }, changed: true)
                    }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 16)
                rule
                let moving = lines.indices.filter { changes(lines[$0]) }.map(position)
                Text(moving.isEmpty ? L10n.text("六爻皆静", "No changing lines")
                     : L10n.text(moving.joined(separator: "、") + "为动爻", "Changing: " + moving.joined(separator: ", ")))
                    .font(.system(.subheadline, design: .serif)).padding(.vertical, 8)
                ForEach(lines.indices.reversed(), id: \.self) { i in
                    let value = lines[i]
                    HStack {
                        Text(position(i) + "　" + L10n.text(["三背", "一字两背", "两字一背", "三字"][value - 6],
                                                        ["Three reverse", "One inscribed", "Two inscribed", "Three inscribed"][value - 6]))
                        Spacer(minLength: 6)
                        Text("\(value) · " + lineTitle(value))
                    }
                    .font(.caption).foregroundStyle(InkTheme.secondary).padding(.vertical, 5)
                    .accessibilityElement(children: .combine).accessibilityIdentifier("castLine-\(i)")
                    rule
                }
                Spacer(minLength: 15)
            }
            .padding(.horizontal, 23)
        }
    }

    private func figure(_ values: [Int], changed: Bool) -> some View {
        let bits = values.enumerated().reduce(0) { $0 | (($1.element % 2) << $1.offset) }
        return VStack(spacing: 7) {
            Text(changed ? L10n.text("之卦", "Resulting") : L10n.text("本卦", "Original"))
                .foregroundStyle(InkTheme.secondary).font(.caption)
            CoinHexagram(values: values, color: CoinTableColor.bronzeInk, animatesNewLines: false)
            Text(NativeHexagrams.displayName(bits))
                .font(.system(.headline, design: .serif)).multilineTextAlignment(.center)
                .accessibilityIdentifier(changed ? "coinChangedName" : "coinOriginalName")
        }.frame(maxWidth: 115)
    }
}

private struct CoinTableButtonStyle: ButtonStyle {
    var onPress: ((Bool) -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(.body, design: .serif, weight: .semibold))
            .tracking(0.6).foregroundStyle(CoinTableColor.goldText)
            .frame(maxWidth: .infinity, minHeight: 49)
            .background(CoinTableColor.gold, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(CoinTableColor.brass.opacity(0.8), lineWidth: 1) }
            .brightness(configuration.isPressed ? -0.06 : 0)
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .onChange(of: configuration.isPressed) { _, value in onPress?(value) }
    }
}

struct CoinHexagramStroke: Shape {
    let isYin: Bool
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    static func segments(in rect: CGRect, isYin: Bool, progress: CGFloat) -> [CGRect] {
        let fraction = min(max(progress, 0), 1)
        guard fraction > 0, rect.width > 0, rect.height > 0 else { return [] }
        let gap: CGFloat = isYin ? 9 : 0
        let fullWidth = isYin ? (rect.width - gap) / 2 : rect.width
        guard fullWidth > 0 else { return [] }
        let width = fullWidth * fraction
        let first = CGRect(x: rect.minX + (fullWidth - width) / 2, y: rect.minY,
                           width: width, height: rect.height)
        return isYin ? [first, first.offsetBy(dx: fullWidth + gap, dy: 0)] : [first]
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRects(Self.segments(in: rect, isYin: isYin, progress: progress))
        return path
    }
}

private struct CoinHexagram: View {
    let values: [Int]
    let color: Color
    let animatesNewLines: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawnValues: [Int]

    init(values: [Int], color: Color, animatesNewLines: Bool) {
        self.values = values
        self.color = color
        self.animatesNewLines = animatesNewLines
        _drawnValues = State(initialValue: values)
    }

    var body: some View {
        let usesMotion = animatesNewLines && !reduceMotion
        let displayed = usesMotion ? drawnValues : values
        VStack(spacing: 5) {
            ForEach((0..<6).reversed(), id: \.self) { index in
                let value = displayed.indices.contains(index) ? displayed[index] : nil
                ZStack(alignment: .leading) {
                    // Keep each shape mounted while its slot is empty, so only its extent interpolates.
                    CoinHexagramStroke(isYin: value?.isMultiple(of: 2) == true, progress: value == nil ? 0 : 1)
                        .fill(color)
                    if value == nil {
                        let next = index == displayed.count
                        GeometryReader { geometry in
                            Path { path in
                                path.move(to: CGPoint(x: 0, y: 4))
                                path.addLine(to: CGPoint(x: geometry.size.width, y: 4))
                            }
                            .stroke(next ? color.opacity(0.8) : InkTheme.secondary.opacity(0.22),
                                    style: StrokeStyle(lineWidth: 1, dash: next ? [3, 2] : []))
                        }
                        .transaction { $0.animation = nil }
                        .transition(.identity)
                    } else if value == 6 || value == 9 {
                        Circle().strokeBorder(color, lineWidth: 1)
                            .frame(width: 5, height: 5).offset(x: -8)
                            .transition(.identity)
                    }
                }
                .frame(height: 5)
            }
        }
        .id(usesMotion)
        .onChange(of: values) { old, new in
            let singleAppend = new.count == old.count + 1 && new.starts(with: old)
            let animate = usesMotion && singleAppend && drawnValues == old
            var transaction = Transaction(animation: animate ? .easeOut(duration: 0.32) : nil)
            transaction.disablesAnimations = !animate
            withTransaction(transaction) { drawnValues = new }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("卦象，自下而上", "Hexagram, bottom to top"))
        .accessibilityValue(values.map(LiuyaoPlugin.lineName).joined(separator: ", "))
    }
}
