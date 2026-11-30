import SwiftUI

private enum CoinTableColor {
    static let text = Color(red: 244/255, green: 232/255, blue: 206/255)
    static let secondary = Color(red: 196/255, green: 201/255, blue: 180/255)
    static let brass = Color(red: 228/255, green: 197/255, blue: 135/255)
    static let line = Color(red: 207/255, green: 185/255, blue: 127/255)
    static let rule = Color(red: 165/255, green: 173/255, blue: 135/255).opacity(0.18)
    static let seal = Color(red: 161/255, green: 65/255, blue: 49/255)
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
            ScrollView {
                VStack(spacing: 0) {
                    masthead
                    if reviewing { review } else { casting }
                }
                .frame(maxWidth: 394)
                .frame(minHeight: min(620, max(0, proxy.size.height - 20)))
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(CoinTableColor.text)
                .background(InkTheme.ink, in: RoundedRectangle(cornerRadius: 24))
                .padding(.horizontal, 10).padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("interactionScroll")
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

    private var masthead: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: "聽").font(.system(size: 16, design: .serif))
                    .foregroundStyle(Color(red: 253/255, green: 233/255, blue: 200/255))
                    .frame(width: 23, height: 24).background(CoinTableColor.seal, in: RoundedRectangle(cornerRadius: 3))
                    .rotationEffect(.degrees(-3)).accessibilityHidden(true)
                Text(L10n.text("听风者", "Wind Listener")).font(.system(.subheadline, design: .serif)).tracking(1.4)
                Spacer(minLength: 6)
                Text(L10n.text("六爻　/　铜钱法", "Six lines  /  Three coins"))
                    .font(.caption2).foregroundStyle(CoinTableColor.secondary)
            }.frame(minHeight: 55)
            rule
        }.padding(.horizontal, 23)
    }

    private func heading(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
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
                .lineSpacing(3).foregroundStyle(CoinTableColor.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 23).padding(.top, 18)
    }

    private var casting: some View {
        VStack(spacing: 0) {
            heading(L10n.text("三钱落案", "Three-Coin Cast"))
            Spacer(minLength: 8)
            ThreeCoinTray(faces: visibleFaces, isGathering: gathering,
                         tossID: pendingIndex.map { $0 + 1 } ?? lines.count, isTossing: pendingIndex != nil)
                .padding(.horizontal, 8)
            Spacer(minLength: 11)
            VStack(spacing: 0) {
                rule
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("已得 \(lines.count) / 6 爻", "\(lines.count) / 6 lines"))
                            .font(.caption.monospacedDigit()).foregroundStyle(CoinTableColor.brass)
                            .accessibilityIdentifier("coinCastProgress")
                        Text(lastLineTitle).font(.system(.title3, design: .serif)).tracking(0.5)
                            .accessibilityIdentifier("coinLineTitle")
                        Text(lastLineDetail).font(.caption).foregroundStyle(CoinTableColor.secondary)
                    }
                    Spacer(minLength: 0)
                    hexagram(lines, color: CoinTableColor.line).frame(width: 68)
                }.padding(.vertical, 15)
                rule
                if complete {
                    Button(L10n.text("查看成卦", "View hexagram")) { reviewing = true }
                        .buttonStyle(CoinTableButtonStyle()).accessibilityIdentifier("viewCoinHexagram")
                        .padding(.top, 17)
                } else {
                    Button {
                        guard pendingIndex == nil, lines.count < 6 else { return }
                        pendingIndex = lines.count
                    } label: { Text(actionTitle) }
                        .buttonStyle(CoinTableButtonStyle(onPress: { gathering = $0 }))
                        .disabled(pendingIndex != nil)
                        .accessibilityHint(L10n.text("轻点也可投掷。", "You can also tap to toss."))
                        .accessibilityIdentifier("castCoins")
                        .padding(.top, 17)
                }
                Text(actionHint).font(.caption2).foregroundStyle(CoinTableColor.secondary)
                    .padding(.top, 6)
            }
            .padding(.horizontal, 23).padding(.bottom, 17)
        }
    }

    private var actionTitle: String {
        if pendingIndex != nil { return L10n.text("铜钱落案中…", "Coins in flight…") }
        if gathering { return L10n.text("松手掷出", "Release to toss") }
        return lines.isEmpty ? L10n.text("按住聚钱，松手掷出", "Hold to gather, release to toss") : L10n.text("再掷三钱", "Toss again")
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

    private var rule: some View { Rectangle().fill(CoinTableColor.rule).frame(height: 1) }

    private func hexagram(_ values: [Int], color: Color) -> some View {
        VStack(spacing: 5) {
            ForEach((0..<6).reversed(), id: \.self) { i in
                if i < values.count {
                    HStack(spacing: 9) {
                        Rectangle().fill(color)
                        if values[i].isMultiple(of: 2) { Rectangle().fill(color) }
                    }.frame(height: 5)
                    .overlay(alignment: .leading) {
                        if changes(values[i]) {
                            Circle().strokeBorder(color, lineWidth: 1).frame(width: 5, height: 5).offset(x: -8)
                        }
                    }
                } else {
                    GeometryReader { geo in
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: 4))
                            path.addLine(to: CGPoint(x: geo.size.width, y: 4))
                        }
                        .stroke(i == values.count ? CoinTableColor.brass.opacity(0.8) : CoinTableColor.secondary.opacity(0.22),
                                style: StrokeStyle(lineWidth: 1, dash: i == values.count ? [3, 2] : []))
                    }.frame(height: 5)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: values)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("卦象，自下而上", "Hexagram, bottom to top"))
        .accessibilityValue(values.map(LiuyaoPlugin.lineName).joined(separator: ", "))
    }

    private var review: some View {
        VStack(spacing: 0) {
            heading(L10n.text("六爻成卦", "Your hexagram"))
            VStack(alignment: .leading, spacing: 0) {
                rule.padding(.top, 17)
                HStack(spacing: 14) {
                    figure(lines, changed: false)
                    if lines.contains(where: changes) {
                        Text("→").font(.title2).foregroundStyle(CoinTableColor.brass).accessibilityHidden(true)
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
                    .font(.caption).foregroundStyle(CoinTableColor.secondary).padding(.vertical, 5)
                    .accessibilityElement(children: .combine).accessibilityIdentifier("castLine-\(i)")
                    rule
                }
                Spacer(minLength: 15)
                Button(confirmTitle, action: onConfirm).buttonStyle(CoinTableButtonStyle())
                    .disabled(isCompleting).accessibilityIdentifier("confirmInteraction")
            }
            .padding(.horizontal, 23).padding(.bottom, 17)
        }
    }

    private func figure(_ values: [Int], changed: Bool) -> some View {
        let bits = values.enumerated().reduce(0) { $0 | (($1.element % 2) << $1.offset) }
        return VStack(spacing: 7) {
            Text(changed ? L10n.text("之卦", "Resulting") : L10n.text("本卦", "Original"))
                .foregroundStyle(CoinTableColor.secondary).font(.caption)
            hexagram(values, color: CoinTableColor.brass)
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
