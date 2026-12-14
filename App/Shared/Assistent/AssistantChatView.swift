import MNAsk
import MNAccess
import MNCore
import MNMatrix
import SwiftUI

/// The assistant's chat. Same view on Mac and iPhone: header, window and coverage, transcript, the existing input
/// field with voice and dictation. No overlay, no panel, no sheet of its own.
///
/// The answer is a chat bubble like ChatGPT's: one direct answer in whole sentences, then a few tappable sources.
/// There is no hit list, no „Auszug“ block and no per-section card any more.
struct AssistantChatView: View {
    @Bindable var controller: AssistantController
    /// N16: no second Face ID prompt when the assistant opens. The lab can still show the covered state.
    var labLocked = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var text = ""
    @FocusState private var focused: Bool
    @State private var recorder = VoiceRecorder()
    @State private var dictation = DictationEngine()
    @State private var dictationBase = ""
    @State private var showSetup = false
    @State private var verdeckt = false
    @State private var confirmNewChat = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.line).frame(height: 1)
            if labLocked {
                lockCover
            } else if verdeckt {
                cover
            } else if showSetup {
                AssistantSetupView(controller: controller, fertig: {
                    showSetup = false
                    focusLater()
                })
            } else {
                transcript
                composer
            }
        }
        .background(Theme.bgBase)
        .task {
            await controller.reload()
            // The chat is the read receipt: the dot on the entry button goes away while the chat is on screen.
            controller.markRead()
            focusLater()
        }
        .onChange(of: controller.entries.count) { _, _ in
            // An answer that arrives while the chat is open is read; one that arrives after leaving keeps the dot.
            controller.markRead()
        }
        .onChange(of: scenePhase) { _, phase in
            // The `integriert` rules: a locked or inactive device empties the view and stops the run.
            verdeckt = phase != .active
            if phase != .active {
                // N15: a lock or app switch stops the run, including a PCC request that is already out.
                controller.cancel()
                recorder.cancel()
                dictation.cancel()
            }
        }
        .confirmationDialog("Neuer Chat?", isPresented: $confirmNewChat, titleVisibility: .visible) {
            Button("Verlauf und Kontext löschen", role: .destructive) {
                Task { await controller.newChat(); focusLater() }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Der bisherige Verlauf wird gelöscht und nicht aufbewahrt. Folgefragen beginnen neu.")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            AssistantAvatar(size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("Assistent").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                if let answer = controller.lastAnswer {
                    Text(answer.period.title)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                } else {
                    Text(controller.settings.cloudEnabled
                         ? "Private Cloud Compute, nur auf deine Anforderung"
                         : "Deine Chats, nur auf diesem Gerät")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            Button { confirmNewChat = true } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 30, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(controller.running || controller.entries.isEmpty)
            .help("Neuer Chat")
            .accessibilityLabel("Neuer Chat")
            .accessibilityIdentifier("assistant.newchat")
            Button { showSetup.toggle(); if !showSetup { focusLater() } } label: {
                Image(systemName: showSetup ? "checkmark.circle" : "slider.horizontal.3")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(showSetup ? Theme.cyan : Theme.textSecondary)
                    .frame(width: 30, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(showSetup ? "Einrichtung schließen" : "Einrichtung und Chats")
            .accessibilityLabel("Einrichtung")
            .accessibilityIdentifier("assistant.setup")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var lockCover: some View {
        VStack(spacing: 12) {
            AssistantAvatar(size: 46)
            Text("Gesperrt").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            Text("Der Assistent liest nur im Vordergrund. Sperren oder Wechseln leert die Anzeige.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bgBase)
    }

    private var cover: some View {
        VStack(spacing: 10) {
            AssistantAvatar(size: 46)
            Text("Verdeckt").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            Text("Der Assistent liest nur im Vordergrund. Sperren oder Wechseln leert die Anzeige.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bgBase)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let answer = controller.lastAnswer {
                        CoverageHeader(answer: answer)
                    }
                    if controller.lastAnswer?.coverage.modelUnavailable == true, !controller.settings.cloudEnabled {
                        // N16: the chat names the missing model in one sentence and offers the only way off the device.
                        HStack(spacing: 8) {
                            Text("Das Modell auf diesem Gerät hat nicht geantwortet. Private Cloud Compute kann es übernehmen.")
                                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button("Einschalten") { Task { await controller.setCloud(true) } }
                                .buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.cyan)
                                .accessibilityIdentifier("assistant.cloud.tip")
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bgSurface))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                        .padding(.horizontal, 16)
                    }
                    if controller.entries.isEmpty && !controller.running {
                        emptyHint
                    }
                    ForEach(controller.entries) { entry in
                        if entry.role == .assistant {
                            answerBubble(entry)
                        } else {
                            questionBubble(entry)
                        }
                    }
                    if controller.running {
                        if !controller.liveAnswerText.isEmpty {
                            streamingBubble
                        }
                        runningRow
                    }
                    if controller.transcribing {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Sprachnachricht wird auf dem Gerät erkannt …")
                                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        }
                        .padding(.horizontal, 16)
                    }
                    if let error = controller.errorText {
                        HStack(spacing: 8) {
                            Text(error).font(.system(size: 12)).foregroundStyle(Theme.error)
                                .accessibilityIdentifier("assistant.error")
                            if error.contains("Grenze") || error.contains("pausiert") {
                                Button("Weiter") { Task { await controller.resume() } }
                                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.cyan)
                                    .accessibilityIdentifier("assistant.resume")
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    if let error = controller.storeError {
                        Text(error).font(.system(size: 12)).foregroundStyle(Theme.error)
                            .padding(.horizontal, 16)
                    }
                    Color.clear.frame(height: 1).id("assistant.bottom")
                }
                .padding(.vertical, 12)
            }
            .onChange(of: controller.entries.count) { _, _ in scroll(proxy) }
            .onChange(of: controller.running) { _, _ in scroll(proxy) }
            .onChange(of: controller.liveAnswerText) { _, _ in scroll(proxy) }
            .onChange(of: controller.lastAnswer?.id) { _, _ in scroll(proxy) }
            .onAppear { scroll(proxy) }
        }
    }

    private var emptyHint: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Frag zum Beispiel:").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            Text("„War für morgen was ausgemacht?“")
            Text("„Was habe ich seit gestern verpasst?“")
            Text("„Was schrieb Anna zum Umzug?“")
        }
        .font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bgSurface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
        .padding(.horizontal, 16)
    }

    private func roleLabel(_ entry: AssistantEntry) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "sparkles").font(.system(size: 9, weight: .semibold))
            Text("Assistent").font(.system(size: 10, weight: .semibold))
            if entry.isVoice {
                Image(systemName: "waveform").font(.system(size: 9))
            }
        }
        .foregroundStyle(Theme.cyan)
    }

    private func timeLabel(_ date: Date) -> some View {
        Text(date.formatted(date: .omitted, time: .shortened))
            .font(.system(size: 9, design: .monospaced))
            .foregroundStyle(Theme.textSecondary)
    }

    /// A stored assistant answer: the direct text, then its sources. The same bubble is used for every earlier
    /// answer, so the chat looks the same after a restart.
    private func answerBubble(_ entry: AssistantEntry) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                roleLabel(entry)
                AssistantMarkdownView(text: entry.text)
                    .textSelection(.enabled)
                if let chips = entry.sourceChips, !chips.isEmpty {
                    AssistantSourceChips(chips: chips) { controller.jump(to: $0) }
                }
                timeLabel(entry.date)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bgSurface))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
            Spacer(minLength: 40)
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant.answer")
        .contextMenu {
            Button("Diesen Eintrag löschen", role: .destructive) { Task { await controller.delete(entry) } }
        }
    }

    private func questionBubble(_ entry: AssistantEntry) -> some View {
        HStack {
            Spacer(minLength: 40)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: entry.text)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                timeLabel(entry.date)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.cyan.opacity(0.14)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.cyan.opacity(0.35)))
        }
        .padding(.horizontal, 16)
        .contextMenu {
            Button("Diesen Eintrag löschen", role: .destructive) { Task { await controller.delete(entry) } }
        }
    }

    /// The answer while it is still being written: the text grows, the typing dots stay at its end.
    private var streamingBubble: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles").font(.system(size: 9, weight: .semibold))
                    Text("Assistent").font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(Theme.cyan)
                HStack(alignment: .lastTextBaseline, spacing: 6) {
                    Text(verbatim: controller.liveAnswerText)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textPrimary)
                        .textSelection(.enabled)
                    AssistantTypingDots()
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bgSurface))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
            Spacer(minLength: 40)
        }
        .padding(.horizontal, 16)
        .accessibilityIdentifier("assistant.streaming")
    }

    private var runningRow: some View {
        HStack(spacing: 8) {
            AssistantTypingDots()
            Text(controller.progressLine.isEmpty ? "Liest …" : controller.progressLine)
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            Spacer()
            Button("Abbrechen") { controller.cancel() }
                .buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityIdentifier("assistant.cancel")
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if let dictationError = dictation.errorText {
                Text(dictationError).font(.system(size: 12)).foregroundStyle(Theme.error)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    if recorder.isRecording {
                        if let stopped = recorder.stop() { Task { await controller.askRecording(stopped.url) } }
                    } else {
                        Task { _ = await recorder.start() }
                    }
                } label: {
                    Image(systemName: recorder.isRecording ? "stop.fill" : "mic")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(recorder.isRecording ? Theme.error : Theme.textSecondary)
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bgElevated))
                        .overlay(RoundedRectangle(cornerRadius: 12)
                            .stroke(recorder.isRecording ? Theme.error : Theme.line))
                }
                .buttonStyle(.plain)
                .disabled(controller.running || controller.transcribing)
                .help(recorder.isRecording ? "Aufnahme senden" : "Sprachnachricht aufnehmen")
                .accessibilityLabel("Sprachnachricht")
                .accessibilityIdentifier("assistant.voice")

                if recorder.isRecording {
                    HStack(spacing: 8) {
                        Circle().fill(Theme.error).frame(width: 8, height: 8)
                        Text("Aufnahme \(mmss(recorder.seconds))")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Button("Verwerfen") { recorder.cancel() }
                            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bgElevated))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.error.opacity(0.6)))
                } else {
                    TextField("Frage an deine Chats …", text: $text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .lineLimit(1...6)
                        .focused($focused)
                        .glitchEingabefeld(fokus: focused, text: text)
                        .writingToolsDisabled()
                        .umbruchImNachrichtenfeld(beiReturnSenden: send)
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(GlitchForm(stufe: 6, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.bgElevated))
                        .overlay(GlitchForm(stufe: 6, ruhig: RuhigeDarstellung.shared.istAktiv).stroke(Theme.line))
                        .accessibilityIdentifier("assistant.field")
                }

                Button {
                    if dictation.isDictating {
                        let result = dictation.stop()
                        text = (dictationBase + result).trimmingCharacters(in: .whitespacesAndNewlines)
                        dictationBase = ""
                        focused = true
                    } else {
                        dictationBase = text.isEmpty ? "" : text + " "
                        Task { _ = await dictation.start() }
                    }
                } label: {
                    Image(systemName: dictation.isDictating ? "stop.circle.fill" : "text.bubble")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(dictation.isDictating ? Theme.error : Theme.textSecondary)
                        .frame(width: 30, height: 38)
                }
                .buttonStyle(.plain)
                .help(dictation.isDictating ? "Diktat beenden" : "Diktieren (nur auf dem Gerät)")
                .accessibilityLabel("Diktieren")
                .accessibilityIdentifier("assistant.dictate")

                Button { send() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 38, height: 38)
                        .background(GlitchForm(stufe: 6, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.cyan))
                }
                .buttonStyle(.plain)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || controller.running || controller.transcribing)
                .accessibilityLabel("Senden")
                .accessibilityIdentifier("assistant.send")
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 8).padding(.bottom, 14)
        .onChange(of: dictation.transcript) { text = dictationBase + dictation.transcript }
        .onDisappear { recorder.cancel(); dictation.cancel() }
    }

    private func send() {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !controller.running, !controller.transcribing, !question.isEmpty else { return }
        text = ""
        Task { await controller.ask(question) }
    }

    private func focusLater() {
        Task { await Task.yield(); focused = true }
    }

    private func mmss(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("assistant.bottom", anchor: .bottom) }
    }
}

/// Zeitraum and coverage, above the answer. The last number is for the app only and never leaves it.
struct CoverageHeader: View {
    let answer: AssistantAnswer

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(answer.period.title)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.cyan)
            Text(answer.coverage.line)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bgSurface))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
        .padding(.horizontal, 16)
        .accessibilityIdentifier("assistant.coverage")
    }
}

/// A few tappable sources. Three are visible; „Mehr Quellen“ opens the rest (at most five altogether).
struct AssistantSourceChips: View {
    let chips: [AssistantSourceChip]
    var jump: (AssistantSourceChip) -> Void
    @State private var expanded = false

    private var shown: [AssistantSourceChip] {
        expanded ? chips : Array(chips.prefix(AskSources.visibleChips))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AssistantChipFlow(spacing: 6) {
                ForEach(shown) { chip in
                    Button { jump(chip) } label: { AssistantSourceChipView(chip: chip) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("assistant.source")
                }
            }
            if chips.count > AskSources.visibleChips {
                Button(expanded ? "Weniger Quellen" : "Mehr Quellen") { expanded.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("assistant.more")
            }
        }
    }
}

/// A small wrapping row: chips keep their natural width instead of being squeezed into equal grid columns, so a
/// chat name and its time stay readable on the Mac and on the iPhone.
struct AssistantChipFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private struct AssistantSourceChipView: View {
    let chip: AssistantSourceChip

    private var service: Service? { ServiceCatalog.service(id: chip.network) }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: service?.symbol ?? "bubble.left.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Theme.cyan)
            Text(chip.roomName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Text(chip.timestamp.formatted(.dateTime.day().month(.abbreviated).hour().minute()
                .locale(Locale(identifier: "de_DE"))))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            if chip.isTranscript {
                Image(systemName: "waveform").font(.system(size: 8)).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bgElevated))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Quelle: \(chip.roomName), \(service?.name ?? "Chat"), "
            + "\(chip.timestamp.formatted(date: .abbreviated, time: .shortened)). Öffnet die Nachricht.")
    }
}

/// The answer text with the two markdown forms the assistant uses: **bold** inside a sentence and short lists.
/// Everything else stays literal, so a crafted message cannot become a link or a heading in the bubble.
struct AssistantMarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let value):
                    inline(value)
                case .bullet(let value):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.cyan)
                        inline(value)
                    }
                case .numbered(let number, let value):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(number).").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.cyan)
                        inline(value)
                    }
                }
            }
        }
        .accessibilityIdentifier("assistant.answer.text")
    }

    enum Block: Equatable {
        case paragraph(String)
        case bullet(String)
        case numbered(Int, String)
    }

    /// Line-based, because `AttributedString` alone would not lay out a list. Consecutive plain lines become one
    /// paragraph; blank lines separate paragraphs.
    static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        func flush() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: " ")))
            paragraph = []
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if let bullet = line.first, "-•*–".contains(bullet), line.count > 1,
               line.dropFirst().first == " " {
                flush()
                blocks.append(.bullet(String(line.dropFirst()).trimmingCharacters(in: .whitespaces)))
                continue
            }
            let digits = line.prefix { $0.isNumber }
            if !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". ") {
                flush()
                blocks.append(.numbered(Int(digits) ?? 1,
                                        String(line.dropFirst(digits.count + 2))))
                continue
            }
            paragraph.append(line)
        }
        flush()
        return blocks
    }

    private func inline(_ value: String) -> Text {
        if var attributed = try? AttributedString(
            markdown: value,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            // Belt and braces: markdown links and autolinks are stripped from the stored answer already, but a link
            // attribute must never survive into the bubble either. Only bold and italic remain.
            for run in attributed.runs where run.link != nil {
                attributed[run.range].link = nil
            }
            return Text(attributed).font(.system(size: 13)).foregroundColor(Theme.textPrimary)
        }
        return Text(verbatim: value).font(.system(size: 13)).foregroundColor(Theme.textPrimary)
    }
}

/// Three dots while the answer is being written. A `TimelineView` keeps it alive without a timer of its own.
struct AssistantTypingDots: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.4)) { context in
            let phase = Int(context.date.timeIntervalSinceReferenceDate / 0.4) % 3
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(Theme.textSecondary)
                        .frame(width: 4, height: 4)
                        .opacity(index == phase ? 1 : 0.3)
                }
            }
            .accessibilityLabel("Der Assistent schreibt")
            .accessibilityIdentifier("assistant.typing")
        }
    }
}

private extension View {
    /// Writing tools could use Private Cloud Compute or extensions (`docs/MCP-PLAN.md` §10.6).
    func writingToolsDisabled() -> some View {
        writingToolsBehavior(.disabled)
    }
}
