import SwiftUI

struct ChatView: View {
    @EnvironmentObject private var store: OracleStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Binding var draft: String
    @Binding var showHistory: Bool
    @Binding var isRestoringChat: Bool
    @State private var topUpPresented = false
    @State private var aiConsentPresented = false
    @State private var pendingConsentSubmission: Submission?
    @State private var resumeSubmissionAfterConsent = false
    @State private var checkingAIConsent = false
    @State private var selectedReading: ReadingReference?
    @State private var inspectingActivities = false
    @State private var followsLatest = true
    @State private var pendingQuote: ChatMessageQuote?
    @State private var highlightedMessageID: UUID?
    @State private var composerFocus = ComposerFocus()

    var body: some View {
        NavigationStack {
            ZStack {
                PaperBackground()
                VStack(spacing: 0) {
                    if usesWideHeader { wideHeader }
                    GeometryReader { viewport in transcript(height: viewport.size.height) }
                        .clipped()
                    composer.accessibilityHidden(showHistory)
                }
            }
            .toolbar {
                if !usesWideHeader {
                    ToolbarItem(placement: .topBarLeading) { historyButton }
                    ToolbarItem(placement: .principal) {
                        HStack(spacing: 6) { titleText; TestEnvironmentBadge() }
                            .contentShape(Rectangle()).onTapGesture { composerFocus.dismiss() }
                            .accessibilityHidden(showHistory)
                    }
                    ToolbarItem(placement: .topBarTrailing) { dataUseButton }
                    ToolbarItem(placement: .topBarTrailing) { newConversationButton }
                }
            }
            .toolbar(usesWideHeader ? .hidden : .visible, for: .navigationBar)
            .toolbarBackground(InkTheme.paper, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: Binding(get: {
                store.selectedTab == 0 && (store.showIntake || store.showInteraction) && !showHistory && selectedReading == nil
            }, set: { presented in
                if !presented { store.showIntake = false; store.showInteraction = false }
            })) {
                if store.showIntake, let plan = store.pendingPlan {
                    let sessionID = store.intakeSessionID
                    GroupIntakeView(plan: plan, profiles: store.intakeParticipants, numbers: store.intakeNumbers,
                                    castingProfile: store.intakeCastingProfile, onDraftChange: {
                        profiles, numbers, castingProfile, editedFields, keepNewProfiles, newProfileIDs in
                        store.saveIntakeDraft(profiles: profiles, numbers: numbers, castingProfile: castingProfile,
                                              editedFields: editedFields, keepNewProfiles: keepNewProfiles,
                                              newProfileIDs: newProfileIDs, sessionID: sessionID)
                    }, onConfirm: { profiles, numbers, castingProfile, editedFields, keepNewProfiles, newProfileIDs in
                        store.confirmGroupIntake(profiles: profiles, numbers: numbers, castingProfile: castingProfile,
                                                 editedFields: editedFields, keepNewProfiles: keepNewProfiles,
                                                 newProfileIDs: newProfileIDs, sessionID: sessionID)
                    }).id(sessionID)
                } else if let session = store.pendingInteraction {
                    OracleInteractionView(session: session, onProgress: { response in
                        store.saveInteractionProgress(response, sessionID: session.id)
                    }, onComplete: { response in
                        store.completeInteraction(response, sessionID: session.id)
                    }, onCancel: {
                        store.cancelPendingReading()
                    })
                    .id("\(session.id.uuidString)-\(session.currentIndex)")
                    .interactiveDismissDisabled(false)
                }
            }
            .sheet(isPresented: $topUpPresented) { NavigationStack { AccountTopUpView() } }
            .sheet(isPresented: $aiConsentPresented, onDismiss: consentDismissed) {
                AIDataSharingConsentView(onContinue: {
                    resumeSubmissionAfterConsent = pendingConsentSubmission != nil
                }, onDecline: {
                    pendingConsentSubmission = nil
                    resumeSubmissionAfterConsent = false
                })
            }
            .sheet(item: $selectedReading) { reference in
                ReadingResultsSheet(runID: reference.id, messageID: reference.messageID)
            }
        }
        .onChange(of: store.selectedTab) { _, _ in composerFocus.dismiss() }
    }

    private var usesWideHeader: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }

    private var isWelcomeOnly: Bool {
        store.messages.isEmpty && store.activities.isEmpty && store.pendingInteraction == nil
            && store.notice == nil && !isRestoringChat
    }

    private var titleText: some View {
        Text(L10n.text("瞎子", "BlindOracle"))
            .font(.system(size: 20, weight: .medium, design: .serif))
            .tracking(AppLanguage.current.isEnglish ? 0.7 : 3)
            .foregroundStyle(InkTheme.ink)
            .accessibilityIdentifier("chatTitle")
    }

    private var historyButton: some View {
        Button { composerFocus.dismiss(); showHistory = true } label: {
            HistoryMenuIcon().foregroundStyle(InkTheme.ink)
                .frame(minWidth: usesWideHeader ? 44 : nil, minHeight: usesWideHeader ? 44 : nil).contentShape(Rectangle())
        }
        .accessibilityLabel(L10n.text("历史", "History"))
        .accessibilityIdentifier("historyButton").accessibilityHidden(showHistory)
    }

    private var dataUseButton: some View {
        Button {
            composerFocus.dismiss()
            pendingConsentSubmission = nil
            aiConsentPresented = true
        } label: {
            Image(systemName: "hand.raised").font(.system(size: 16)).foregroundStyle(InkTheme.secondary)
                .frame(minWidth: usesWideHeader ? 44 : nil, minHeight: usesWideHeader ? 44 : nil).contentShape(Rectangle())
        }
        .accessibilityLabel(L10n.text("AI 数据使用", "AI data use"))
        .accessibilityIdentifier("aiDataSharingSettings").accessibilityHidden(showHistory)
    }

    private var newConversationButton: some View {
        Button { composerFocus.dismiss(); store.newConversation() } label: {
            Image(systemName: "square.and.pencil").font(.system(size: 17)).foregroundStyle(InkTheme.secondary)
                .frame(minWidth: usesWideHeader ? 44 : nil, minHeight: usesWideHeader ? 44 : nil).contentShape(Rectangle())
        }
        .disabled(store.isBusy || store.messages.isEmpty)
        .accessibilityLabel(L10n.text("开启新对话", "New conversation"))
        .accessibilityIdentifier("newConversationButton").accessibilityHidden(showHistory)
    }

    private var wideHeader: some View {
        ZStack {
            HStack {
                historyButton.modifier(HeaderGlass(shape: Circle()))
                Spacer()
                HStack(spacing: 0) {
                    dataUseButton
                    newConversationButton
                        .opacity(store.isBusy || store.messages.isEmpty ? 0.5 : 1)
                }
                .modifier(HeaderGlass(shape: Capsule()))
            }
            titleText
                .overlay(alignment: .trailing) {
                    TestEnvironmentBadge().alignmentGuide(.trailing) { _ in -6 }
                }
                .contentShape(Rectangle()).onTapGesture { composerFocus.dismiss() }
        }
        .buttonStyle(.plain).padding(.horizontal, 12).frame(height: 56)
        .accessibilityHidden(showHistory)
    }

    private func transcript(height: CGFloat) -> some View {
        ScrollViewReader { proxy in
          ScrollView {
              if isWelcomeOnly {
                  welcome(height: height)
                      .padding(.horizontal, 24).frame(maxWidth: .infinity)
              } else {
                  conversationContent(proxy)
              }
          }
          .scrollDismissesKeyboard(.interactively)
          .modifier(TranscriptEdgeEffect())
          .contentShape(Rectangle())
          .simultaneousGesture(TapGesture().onEnded { composerFocus.dismiss() })
          .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { value in
              guard !isWelcomeOnly, abs(value.translation.height) > abs(value.translation.width) else { return }
              followsLatest = false
          })
          .accessibilityHidden(showHistory)
          .accessibilityIdentifier("chatTranscript")
          .onAppear {
              guard !isRestoringChat, !isWelcomeOnly else { return }
              Task { @MainActor in
                  await Task.yield()
                  guard !isWelcomeOnly, followsLatest, !inspectingActivities,
                        selectedReading == nil, !showHistory else { return }
                  proxy.scrollTo("bottom", anchor: .bottom)
              }
          }
          .onChange(of: store.messages.last?.content) { _, _ in
              guard !isWelcomeOnly, followsLatest, !inspectingActivities, selectedReading == nil, !showHistory else { return }
              withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
          }
          .onChange(of: store.messages.count) { _, _ in
              guard !isWelcomeOnly, followsLatest, !inspectingActivities, selectedReading == nil, !showHistory else { return }
              withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
          }
          .onChange(of: store.activities.last?.id) { _, _ in
              guard !isWelcomeOnly, followsLatest, !inspectingActivities, selectedReading == nil, !showHistory else { return }
              withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
          }
          .task(id: highlightedMessageID) {
              guard highlightedMessageID != nil else { return }
              do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
              withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { highlightedMessageID = nil }
          }
          .onChange(of: store.activitySessionID) { _, _ in inspectingActivities = false }
          .onChange(of: store.activeConversationID) { _, _ in
              draft = ""; pendingQuote = nil; highlightedMessageID = nil
              selectedReading = nil; inspectingActivities = false
              followsLatest = true
              Task { @MainActor in
                  await Task.yield()
                  guard !isWelcomeOnly else { return }
                  proxy.scrollTo("bottom", anchor: .bottom)
              }
          }
          .onChange(of: store.historyResetID) { _, _ in
              draft = ""; pendingQuote = nil; highlightedMessageID = nil
              selectedReading = nil; inspectingActivities = false
              composerFocus.dismiss()
              followsLatest = true
          }
        }
    }

    private func conversationContent(_ proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 26) {
            if store.messages.isEmpty { welcome(height: 0) }
            else {
                HStack(spacing: 10) {
                    OracleMark(size: 30)
                    Text(L10n.text("一事一问，慢慢说。 ", "One question at a time. Take your time.")).font(.system(size: 12, design: .serif)).foregroundStyle(InkTheme.secondary)
                    Spacer()
                }.padding(.top, 8)
            }
            LazyVStack(spacing: 24) {
                ForEach(store.messages.prefix(activityInsertionIndex)) { message in
                    messageView(message, proxy: proxy).id(message.id)
                }
                if !store.activities.isEmpty {
                    OracleProcessingView(activities: store.activities, isBusy: store.isBusy) { expanded in
                        inspectingActivities = expanded
                    }
                    .id(store.activitySessionID)
                }
                ForEach(store.messages.dropFirst(activityInsertionIndex)) { message in
                    messageView(message, proxy: proxy).id(message.id)
                }
            }
            if let session = store.pendingInteraction, let request = session.currentRequest {
                interactionCard(request)
            }
            if let notice = store.notice {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle")
                    Text(notice).textSelection(.enabled)
                    if store.requiresTopUp {
                        Button(L10n.text("补充额度", "Replenish")) { topUpPresented = true }
                            .accessibilityIdentifier("chatTopUpEntry")
                    }
                    Spacer(minLength: 0)
                    Button { store.notice = nil } label: { Image(systemName: "xmark") }.accessibilityLabel(L10n.text("收起提示", "Dismiss notice"))
                }.font(.system(size: 12)).foregroundStyle(InkTheme.secondary).padding(12)
                    .background(InkTheme.wash.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
            }
            Color.clear.frame(height: 1).id("bottom")
                .onGeometryChange(for: Bool?.self) { geometry in
                    guard let viewport = geometry.bounds(of: .scrollView), viewport.height > 0 else { return nil }
                    let marker = geometry.frame(in: .scrollView)
                    return marker.minY >= -1 && marker.maxY <= viewport.height + 1
                } action: { bottomIsVisible in
                    guard isRestoringChat, let bottomIsVisible else { return }
                    if bottomIsVisible {
                        isRestoringChat = false
                    } else {
                        // Position the transcript after layout, while the launch cover is still visible.
                        Task { @MainActor in
                            guard isRestoringChat else { return }
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                    }
                }
        }.frame(maxWidth: 720).padding(.horizontal, 24).padding(.bottom, 18).frame(maxWidth: .infinity)
    }

    private var activityInsertionIndex: Int {
        guard let messageID = store.activityMessageID,
              let index = store.messages.firstIndex(where: { $0.id == messageID }) else { return store.messages.count }
        return store.messages[index].role == .user ? index + 1 : index
    }

    private func welcome(height: CGFloat) -> some View {
        WelcomeLayout(viewportHeight: height, preferredPortrait: usesWideHeader ? 162.8 : 440.0 / 3,
                      wordmarkGap: usesWideHeader ? 20 : 18) {
            Image("OraclePortrait").resizable().scaledToFit()
                .blendMode(.multiply)
                .mask {
                    GeometryReader { space in
                        RadialGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.68),
                                               .init(color: .clear, location: 1)],
                                       center: .center, startRadius: 0, endRadius: space.size.width * 120 / 220)
                    }
                }
                .accessibilityLabel(L10n.text("水墨绘制的瞎子", "Ink portrait of the Oracle"))
                .accessibilityIdentifier("welcomePortrait")
            Text(L10n.text("X I A  Z I", "BLINDORACLE"))
                .font(.system(size: 10, weight: .medium)).tracking(2)
                .foregroundStyle(InkTheme.secondary.opacity(0.8))
                .accessibilityIdentifier("welcomeWordmark")
            // The composer supplies the other 10 points between its outer edge and the input.
            WelcomeQuestions(bottomPadding: height > 0 ? (usesWideHeader ? 22 : 14) : 0) {
                question in submitShortcut(question)
            }
        }
        .frame(maxWidth: 430)
    }

    @ViewBuilder private func messageView(_ message: ChatMessage, proxy: ScrollViewProxy) -> some View {
        if message.role == .assistant, message.content.isEmpty,
           message.id == store.activityMessageID, !store.activities.isEmpty {
            EmptyView()
        } else if message.role == .user {
            HStack {
                Spacer(minLength: 35)
                VStack(alignment: .trailing, spacing: 5) {
                    Text(message.content).font(.system(size: 16, design: .serif)).lineSpacing(6).foregroundStyle(InkTheme.ink)
                        .modifier(MessageBubble(message: message, highlighted: highlightedMessageID == message.id, onQuote: selectQuote))
                    if let quote = message.userQuote {
                        let sourceExists = store.messages.contains { $0.id == quote.sourceMessageID }
                        Button {
                            followsLatest = false
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                                proxy.scrollTo(quote.sourceMessageID, anchor: UnitPoint(x: 0.5, y: 1.0 / 3))
                            }
                            highlightedMessageID = quote.sourceMessageID
                        } label: {
                            QuoteExcerpt(quote: quote)
                                .padding(.horizontal, 11).padding(.vertical, 8)
                                .background(QuoteExcerpt.fill, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain).disabled(!sourceExists)
                        .accessibilityHint(sourceExists ? L10n.text("查看原消息", "Go to original message") : "")
                        .accessibilityIdentifier("sentQuote-\(message.id.uuidString)")
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("userBubble-\(message.id.uuidString)")
        } else {
            let reading = message.runID.flatMap { id in store.runs.first { $0.id == id } }
            let details = reading?.synthesis?.archivedConflictDetails?.trimmingCharacters(in: .whitespacesAndNewlines)
            let visibleDetails = details.flatMap { text in
                message.kind == .reading && !message.content.isEmpty && !text.isEmpty && !message.content.contains(text) ? text : nil
            }
            HStack(alignment: .bottom, spacing: 0) {
              VStack(alignment: .leading, spacing: 12) {
                if message.content.isEmpty {
                    Text(L10n.text("稍坐片刻…", "One moment…")).font(.system(size: 16, design: .serif)).foregroundStyle(InkTheme.secondary)
                } else {
                    Text(.init(message.content)).font(.system(size: 16, design: .serif)).lineSpacing(6).foregroundStyle(InkTheme.ink).tint(InkTheme.cinnabar)
                }
                if message.kind == .intake {
                    if message.id == store.pendingIntakeMessageID {
                        intakeCard
                    } else if message.runID != nil {
                        Label(L10n.text("问事笺已确认", "Details confirmed"), systemImage: "checkmark.seal").font(.system(size: 12)).foregroundStyle(InkTheme.sage)
                    }
                }
                if let deletedID = message.deletedRunID {
                    Label(L10n.text("推演记录已删除", "Reading deleted"), systemImage: "trash")
                        .font(.system(size: 11)).foregroundStyle(InkTheme.secondary)
                        .accessibilityIdentifier("deletedReading-\(deletedID.uuidString)")
                }
                if message.role == .assistant, let suggestion = store.tarotClarificationOffer(for: message) {
                    tarotClarificationButton(suggestion, messageID: message.id)
                }
                if message.kind != .intake, let reading, !message.content.isEmpty {
                    let runID = reading.id
                    if let details = visibleDetails {
                        Text(.init(details))
                            .font(.system(size: 16, design: .serif))
                            .lineSpacing(6)
                            .foregroundStyle(InkTheme.ink)
                            .tint(InkTheme.cinnabar)
                            .accessibilityIdentifier("archivedConflictDetails-\(message.id.uuidString)")
                    }
                    HStack(spacing: 18) {
                        Button { selectedReading = ReadingReference(id: runID, messageID: message.id) } label: { Label(L10n.text("翻看数据", "View reading"), systemImage: "books.vertical") }
                            .accessibilityIdentifier("readingData-\(message.id.uuidString)")
                        if !store.isBusy {
                            if reading.synthesis == nil {
                                if !store.canRetryAnalysis(for: message.id) {
                                    Button { store.retrySynthesis(reading) } label: { Label(L10n.text("重试解读", "Retry interpretation"), systemImage: "arrow.clockwise") }
                                        .accessibilityIdentifier("retryReading-\(runID.uuidString)")
                                }
                            } else {
                                Button { submitShortcut(L10n.text("请结合刚才的结果再详细解释一下，给我更具体的建议。", "Please explain the same reading in more detail and give me some practical advice.")) } label: { Label(L10n.text("再细说些", "Explain further"), systemImage: "text.bubble") }
                            }
                        }
                    }.font(.system(size: 11)).foregroundStyle(InkTheme.secondary).padding(.top, 6)
                }
              }
              .modifier(MessageBubble(message: message, details: visibleDetails, highlighted: highlightedMessageID == message.id, onQuote: selectQuote))
              .accessibilityElement(children: .contain)
              .accessibilityIdentifier("assistantBubble-\(message.id.uuidString)")
              Spacer(minLength: 35)
            }
        }
    }

    private func tarotClarificationButton(_ suggestion: TarotClarificationSuggestion, messageID: UUID) -> some View {
        Button {
            composerFocus.dismiss()
            store.acceptTarotClarification(messageID: messageID)
        } label: {
            Label(L10n.text("补抽 1 张 · \(suggestion.focus)", "Draw 1 clarifier · \(suggestion.focus)"), systemImage: "rectangle.on.rectangle.angled")
                .font(.system(size: 13, weight: .medium, design: .serif))
                .multilineTextAlignment(.leading)
                .foregroundStyle(InkTheme.cinnabar)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(minHeight: 44, alignment: .leading)
                .background(InkTheme.cinnabar.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("补抽一张塔罗牌，澄清\(suggestion.focus)", "Draw a tarot card to clarify \(suggestion.focus)"))
        .accessibilityHint(L10n.text("打开补牌界面，选牌并翻开后确认。", "Opens the card picker. Choose a card, reveal it, and confirm."))
        .accessibilityIdentifier("offerTarotClarification")
    }

    private var intakeCard: some View {
        Button { composerFocus.dismiss(); store.confirmPendingIntake() } label: {
            HStack(spacing: 15) {
                Image(systemName: "doc.text").font(.system(size: 25, weight: .ultraLight)).foregroundStyle(InkTheme.cinnabar)
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.text("填写问事资料", "Add reading details")).font(.system(size: 17, design: .serif)).foregroundStyle(InkTheme.ink)
                    Text(L10n.text("一次填写并核对，确认后直接开始。", "Review the details, then confirm to begin.")).font(.system(size: 11)).foregroundStyle(InkTheme.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.right").font(.system(size: 13)).foregroundStyle(InkTheme.cinnabar)
            }.padding(19).background(.white.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(InkTheme.line, lineWidth: 0.7))
        }.buttonStyle(.plain).accessibilityIdentifier("openIntake")
    }

    private func interactionCard(_ request: OracleInteractionRequest) -> some View {
        Button { composerFocus.dismiss(); store.showInteraction = true } label: {
            HStack(spacing: 15) {
                Image(systemName: request.kind == .tarot ? "rectangle.on.rectangle.angled" : request.kind == .coins ? "circle.grid.2x2" : "number")
                    .font(.system(size: 25, weight: .ultraLight)).foregroundStyle(InkTheme.cinnabar)
                VStack(alignment: .leading, spacing: 5) {
                    if let clarification = request.tarotClarification {
                        Text(L10n.text("继续补牌", "Continue drawing a clarifier"))
                            .font(.system(size: 19, design: .serif)).tracking(2).foregroundStyle(InkTheme.ink)
                        Text(clarification.focus)
                            .font(.system(size: 11)).foregroundStyle(InkTheme.secondary)
                    } else {
                        Text(request.kind == .coins && store.pendingInteraction?.input.castingStyle == "yarrow" ? L10n.text("蓍草成卦", "Cast with yarrow stalks") : request.title)
                            .font(.system(size: 19, design: .serif)).tracking(2).foregroundStyle(InkTheme.ink)
                        Text(L10n.text("慢慢来，已有的进度替你留着。", "Take your time. Your progress is saved.")).font(.system(size: 11)).foregroundStyle(InkTheme.secondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.right").font(.system(size: 13)).foregroundStyle(InkTheme.cinnabar)
            }.padding(19).background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(InkTheme.line, lineWidth: 0.7))
        }.buttonStyle(.plain).accessibilityIdentifier("interactionCard")
    }

    private var composer: some View {
        let hasDraft = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let stopWithoutSending = store.isBusy && !hasDraft
        let actionEnabled = hasDraft || stopWithoutSending
        let sendLabel = store.isBusy ? L10n.text("停止并发送追问", "Stop and send follow-up") : L10n.text("发送问题", "Send question")
        let stopLabel = L10n.text("停止回答", "Stop reply")
        return VStack(spacing: pendingQuote == nil ? 8 : 6) {
            if store.canRetryAnalysis {
                Button {
                    composerFocus.dismiss()
                    store.retryAnalysis()
                } label: {
                    Label(L10n.text("重试", "Retry"), systemImage: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(InkTheme.cinnabar)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 38)
                        .background(InkTheme.cinnabar.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("retryAnalysis")
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let pendingQuote {
                HStack(spacing: 8) {
                    QuoteExcerpt(quote: pendingQuote)
                        .accessibilityIdentifier("pendingQuote")
                    Spacer(minLength: 0)
                    Button {
                        self.pendingQuote = nil
                        composerFocus.focus()
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Color(white: 0.573), in: Circle())
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("取消引用", "Remove quote"))
                    .accessibilityIdentifier("removePendingQuote")
                }
                .padding(.leading, 12).padding(.trailing, 2).padding(.vertical, 3)
                .background(QuoteExcerpt.fill, in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(alignment: .bottom, spacing: 10) {
                let prompt = store.isBusy ? L10n.text("想补充什么？", "Add a follow-up…") : L10n.text("说说你想问的事…", "What’s on your mind?")
                QuestionInput(text: $draft, focus: composerFocus, prompt: prompt, onSend: submit)
                    .overlay(alignment: .topLeading) {
                        if draft.isEmpty {
                            Text(prompt).font(.system(size: 16, design: .serif))
                                .foregroundStyle(Color(uiColor: .placeholderText))
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .padding(.leading, 4).padding(.vertical, 10)
                if store.isBusy && hasDraft {
                    Button { store.stop() } label: {
                        Image(systemName: "stop.fill").font(.system(size: 15, weight: .medium))
                            .foregroundStyle(InkTheme.ink).frame(width: 38, height: 38)
                            .background(InkTheme.wash, in: Circle())
                    }
                    .accessibilityLabel(stopLabel)
                    .accessibilityIdentifier("stopAnswer")
                }
                Button {
                    if stopWithoutSending { store.stop() } else { submit() }
                } label: {
                    Image(systemName: stopWithoutSending ? "stop.fill" : "arrow.up").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(InkTheme.paper).frame(width: 38, height: 38)
                        .background(actionEnabled ? InkTheme.ink : InkTheme.secondary.opacity(0.3), in: Circle())
                }.disabled(!actionEnabled)
                    .accessibilityLabel(stopWithoutSending ? stopLabel : sendLabel)
                    .accessibilityIdentifier("sendQuestion")
            }.padding(.horizontal, 13).padding(.vertical, 8)
                .background(Color(red: 0.982, green: 0.975, blue: 0.959), in: RoundedRectangle(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(InkTheme.line, lineWidth: 0.8))
        }.frame(maxWidth: 720).padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 8).frame(maxWidth: .infinity)
            .background {
                InkTheme.paper.ignoresSafeArea(.container, edges: .bottom)
                    .contentShape(Rectangle()).onTapGesture { composerFocus.dismiss() }
            }
            .overlay(alignment: .top) { Rectangle().fill(InkTheme.line).frame(height: 0.6) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chatComposerPanel")
    }

    private func selectQuote(_ quote: ChatMessageQuote) {
        guard store.messages.contains(where: { $0.id == quote.sourceMessageID }) else { return }
        pendingQuote = quote
        composerFocus.focus()
    }

    private struct Submission {
        let conversationID: UUID
        let question: String
        let quote: ChatMessageQuote?
        let fromComposer: Bool
    }

    private func submit() {
        submit(Submission(conversationID: store.activeConversationID, question: draft, quote: pendingQuote, fromComposer: true))
    }

    private func submitShortcut(_ question: String) {
        if pendingQuote == nil {
            draft = question
            submit()
            return
        }
        submit(Submission(conversationID: store.activeConversationID, question: question, quote: nil, fromComposer: false))
    }

    private func submit(_ submission: Submission) {
        let question = submission.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !checkingAIConsent, !question.isEmpty else { return }
        if store.canPresentProfileCorrection(question, quote: submission.quote) {
            performSubmit(submission)
            return
        }
        checkingAIConsent = true
        Task { @MainActor in
            let authorized = await AIDataSharingConsentStore.shared.isAuthorized()
            checkingAIConsent = false
            guard submission.conversationID == store.activeConversationID else { return }
            if authorized { performSubmit(submission) }
            else {
                pendingConsentSubmission = submission
                composerFocus.dismiss()
                aiConsentPresented = true
            }
        }
    }

    private func consentDismissed() {
        let submission = resumeSubmissionAfterConsent ? pendingConsentSubmission : nil
        pendingConsentSubmission = nil
        resumeSubmissionAfterConsent = false
        guard let submission else { return }
        Task { @MainActor in
            guard await AIDataSharingConsentStore.shared.isAuthorized() else { return }
            performSubmit(submission)
        }
    }

    private func performSubmit(_ submission: Submission) {
        guard submission.conversationID == store.activeConversationID,
              store.send(submission.question, quote: submission.quote) else { return }
        if submission.fromComposer, draft == submission.question,
           pendingQuote == submission.quote {
            draft = ""
            pendingQuote = nil
        }
        composerFocus.dismiss()
        followsLatest = true
    }
}

private struct QuoteExcerpt: View {
    static let fill = Color(white: 0.906)
    let quote: ChatMessageQuote

    var body: some View {
        let speaker = quote.role == .user ? L10n.text("我：", "Me: ") : L10n.text("瞎子：", "BlindOracle: ")
        Text(verbatim: speaker + quote.text)
            .font(.system(size: 14)).foregroundStyle(Color(white: 0.384))
            .lineLimit(2).multilineTextAlignment(.leading)
    }
}

private struct MessageBubble: ViewModifier {
    let message: ChatMessage
    var details: String? = nil
    let highlighted: Bool
    let onQuote: (ChatMessageQuote) -> Void

    func body(content: Content) -> some View {
        let isUser = message.role == .user
        let shape = UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: isUser ? 18 : 5,
                                           bottomTrailingRadius: isUser ? 5 : 18, topTrailingRadius: 18)
        content
            .padding(.horizontal, 17).padding(.vertical, 13)
            .background(isUser ? InkTheme.wash : Color.white.opacity(0.65), in: shape)
            .overlay { if !isUser { shape.stroke(InkTheme.line.opacity(0.6), lineWidth: 0.6).allowsHitTesting(false) } }
            .overlay { if highlighted { shape.strokeBorder(InkTheme.cinnabar.opacity(0.7), lineWidth: 2).allowsHitTesting(false) } }
            .contentShape(.interaction, shape)
            .contentShape(.contextMenuPreview, shape)
            .contextMenu {
                if !message.content.isEmpty {
                    Button {
                        UIPasteboard.general.string = copyText
                    } label: {
                        Label(L10n.text("拷贝", "Copy"), systemImage: "doc.on.doc")
                    }
                    if message.canQuote {
                        Button {
                            onQuote(ChatMessageQuote(sourceMessageID: message.id, role: message.role, text: copyText))
                        } label: {
                            Label(L10n.text("引用", "Quote"), systemImage: "quote.bubble")
                        }
                    }
                }
            }
    }

    private var copyText: String {
        guard message.role != .user else { return message.content }
        return [message.content, details].compactMap { $0 }.map { source in
            let rendered = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            return rendered.map { String($0.characters) } ?? source
        }.joined(separator: "\n\n")
    }
}

/// Change first responder from the user action so UIKit can update the keyboard safe area.
private final class ComposerFocus {
    weak var editor: UITextView?

    func focus() {
        editor?.becomeFirstResponder()
    }

    func dismiss() {
        editor?.resignFirstResponder()
    }
}

/// Keep the composer multiline and route the keyboard's Send action through the same path as the arrow.
private struct QuestionInput: UIViewRepresentable {
    @Binding var text: String
    let focus: ComposerFocus
    let prompt: String
    let onSend: () -> Void

    final class Editor: UITextView {
        var onSend: (() -> Void)?

        override func insertText(_ text: String) {
            if text == "\n", markedTextRange == nil {
                onSend?()
            } else {
                super.insertText(text)
            }
        }
    }

    func makeUIView(context: Context) -> Editor {
        let editor = Editor()
        editor.delegate = context.coordinator
        focus.editor = editor
        editor.returnKeyType = .send
        editor.enablesReturnKeyAutomatically = true
        editor.backgroundColor = .clear
        editor.textColor = UIColor(InkTheme.ink)
        let system = UIFont.systemFont(ofSize: 16)
        editor.font = UIFont(descriptor: system.fontDescriptor.withDesign(.serif) ?? system.fontDescriptor, size: system.pointSize)
        editor.textContainerInset = .zero
        editor.textContainer.lineFragmentPadding = 0
        editor.scrollsToTop = false
        editor.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editor.accessibilityIdentifier = "questionInput"
        return editor
    }

    func updateUIView(_ editor: Editor, context: Context) {
        let coordinator = context.coordinator
        coordinator.input = self
        editor.onSend = onSend
        editor.accessibilityLabel = prompt
        coordinator.applyDraft(text, to: editor)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Editor, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, let font = uiView.font else { return nil }
        let fit = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(min(max(font.lineHeight, fit.height), font.lineHeight * 5)))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var input: QuestionInput
        private var lastSyncedText: String?
        private var applyingDraft = false
        init(_ input: QuestionInput) { self.input = input }

        func applyDraft(_ draft: String, to editor: Editor) {
            guard lastSyncedText != draft else { return }
            lastSyncedText = draft
            guard editor.text != draft else { return }
            applyingDraft = true
            defer { applyingDraft = false }
            if editor.markedTextRange != nil { editor.unmarkText() }
            editor.text = draft
            editor.invalidateIntrinsicContentSize()
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !applyingDraft else { return }
            lastSyncedText = textView.text
            input.text = textView.text
            textView.invalidateIntrinsicContentSize()
        }
    }
}

private struct ReadingReference: Identifiable { let id: UUID; let messageID: UUID }

private struct HeaderGlass<S: Shape>: ViewModifier {
    var shape: S

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

private struct WelcomeLayout: Layout {
    let viewportHeight: CGFloat
    let preferredPortrait: CGFloat
    let wordmarkGap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 430
        let sizes = measure(width: width, subviews: subviews)
        return CGSize(width: width, height: max(viewportHeight, sizes.group + sizes.questions + 32))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = measure(width: bounds.width, subviews: subviews)
        let top = bounds.minY + (bounds.height - sizes.questions - sizes.group) / 2
        subviews[0].place(at: CGPoint(x: bounds.midX, y: top), anchor: .top,
                          proposal: ProposedViewSize(width: sizes.portrait, height: sizes.portrait))
        subviews[1].place(at: CGPoint(x: bounds.midX, y: top + sizes.portrait + wordmarkGap),
                          anchor: .top, proposal: .unspecified)
        subviews[2].place(at: CGPoint(x: bounds.midX, y: bounds.maxY), anchor: .bottom,
                          proposal: ProposedViewSize(width: bounds.width, height: nil))
    }

    private func measure(width: CGFloat, subviews: Subviews) -> (portrait: CGFloat, group: CGFloat, questions: CGFloat) {
        let wordmark = subviews[1].sizeThatFits(.unspecified).height
        let questions = subviews[2].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        // Allow 16 points of breathing room on both sides of the group before the page starts scrolling.
        let available = viewportHeight - questions - wordmark - wordmarkGap - 32
        let portrait = min(width, preferredPortrait, viewportHeight > 0 ? max(96, available) : preferredPortrait)
        return (portrait, portrait + wordmarkGap + wordmark, questions)
    }
}

private struct TranscriptEdgeEffect: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.scrollEdgeEffectHidden(true, for: .bottom) }
        else { content }
    }
}

private struct WelcomeQuestions: View {
    @EnvironmentObject private var account: AccountStore
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var questions = HomeQuestions()
    @State private var reload = UUID()
    let bottomPadding: CGFloat
    let choose: (String) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            if questions.canRefresh {
                Button { questions.refresh() } label: {
                    Image(systemName: "arrow.clockwise").font(.subheadline)
                        .foregroundStyle(InkTheme.secondary).frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(L10n.text("换一组问题", "Show other questions"))
                .accessibilityIdentifier("refreshHomeQuestions")
            }
            if !questions.visible.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(questions.visible.enumerated()), id: \.element.id) { index, question in
                        if index > 0 { Divider().overlay(InkTheme.line.opacity(0.5)) }
                        let text = question.text(in: .current)
                        Button { choose(text) } label: {
                            HStack(spacing: 14) {
                                Text(InkTheme.stepNumber(at: index)).font(.system(size: 11, design: .serif))
                                    .foregroundStyle(InkTheme.cinnabar.opacity(0.7)).accessibilityHidden(true)
                                Text(text).font(.subheadline).fontDesign(.serif).foregroundStyle(InkTheme.ink.opacity(0.85))
                                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 2)
                                Image(systemName: "arrow.up.left").font(.system(size: 10))
                                    .foregroundStyle(InkTheme.secondary.opacity(0.6)).accessibilityHidden(true)
                            }
                            .padding(.vertical, 15).frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(text)
                        .accessibilityIdentifier("homeQuestion-\(question.id.uuidString)")
                    }
                }.padding(.horizontal, 18).background(.white.opacity(0.24), in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .padding(.bottom, questions.visible.isEmpty ? 0 : bottomPadding)
        .task(id: Request(user: account.user?.id, reload: reload)) {
            await questions.load(for: account.user?.id, environment: .current) {
                try await account.homeQuestions()
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { reload = UUID() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in reload = UUID() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in reload = UUID() }
    }

    private struct Request: Equatable { let user: String?; let reload: UUID }
}
