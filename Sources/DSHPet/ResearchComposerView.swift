import AppKit
import SwiftUI

struct ResearchPalette {
    let paper: Color
    let rail: Color
    let ink: Color
    let secondary: Color
    let raised: Color
    let rule: Color
    let accent: Color

    init(_ scheme: ColorScheme) {
        let dark = scheme == .dark
        paper = Color(hex: dark ? 0x121821 : 0xf7f9fc)
        rail = Color(hex: dark ? 0x0e141d : 0xeef2f8)
        ink = Color(hex: dark ? 0xe7edf6 : 0x182235)
        secondary = Color(hex: dark ? 0xb5c0d3 : 0x53617a)
        raised = Color(hex: dark ? 0x1c2533 : 0xffffff)
        rule = Color(hex: dark ? 0x334155 : 0xd8e0eb)
        accent = Color(hex: dark ? 0x86b7ff : 0x1955ce)
    }
}

struct ResearchToolbarButton: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    let filled: Bool

    init(filled: Bool = false) { self.filled = filled }

    func makeBody(configuration: Configuration) -> some View {
        let palette = ResearchPalette(scheme)
        let base = filled ? palette.raised : Color.clear
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10)
            .frame(minWidth: 30, minHeight: 30)
            .foregroundStyle(palette.ink.opacity(enabled ? 1 : 0.42))
            .background(configuration.isPressed ? palette.accent.opacity(0.13) : base,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if filled {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(palette.rule, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
    }
}

/// A full local conversation surface over the existing Agent and session.
struct ResearchComposerView: View {
    @ObservedObject var model: DSHPetModel
    @ObservedObject var command: DSHPetCommandClient
    @ObservedObject var presentation: ResearchWindowPresentation
    @State private var scrollRequest = 0
    @State private var historyPresented = false
    @State private var setupPresented = false
    @State private var discardPresented = false
    @Environment(\.colorScheme) private var scheme

    private var palette: ResearchPalette { ResearchPalette(scheme) }

    private enum DocumentReview: Identifiable {
        case layout(DSHPetCommandClient.PDFLayoutReview)
        case range(DSHPetCommandClient.PDFRangeReview)

        var id: UUID {
            switch self {
            case .layout(let review): review.id
            case .range(let review): review.id
            }
        }
    }

    private var documentReview: DocumentReview? {
        if let review = command.pdfRangeReview { return .range(review) }
        return command.pdfLayoutReview.map(DocumentReview.layout)
    }

    var body: some View {
        GeometryReader { size in content(availableSize: size.size) }
    }

    private func content(availableSize: CGSize) -> some View {
        let inset: CGFloat = availableSize.width < 520 ? 14 : 22
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                header
                ResearchMaterialCard(command: command, availableSize: availableSize)
            }
            .padding(.horizontal, inset)
            .padding(.top, 8)
            .padding(.bottom, 12)
            Rectangle().fill(palette.rule).frame(height: 1)
            conversation
            if let plan = command.pdfBatchApproval {
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.description).font(.caption).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("开始分段处理") { command.resolvePDFApproval(plan.id, allow: true) }
                        Button("取消") { command.resolvePDFApproval(plan.id, allow: false) }
                    }.controlSize(.small)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, inset)
                .padding(.vertical, 8)
            }
            VStack(spacing: 9) {
                composer
                footer
            }
            .padding(.horizontal, inset)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.paper)
        .tint(palette.accent)
        .sheet(item: Binding(get: { documentReview }, set: { _ in })) { presentation in
            switch presentation {
            case .layout(let review):
                ResearchPDFReviewView(review: review) { command.resolveLayoutReview(review.id, accept: $0) }
                    .onDisappear { command.resolveLayoutReview(review.id, accept: false) }
            case .range(let review):
                rangePicker(review)
            }
        }
        .onChange(of: presentation.revision) { _, _ in scrollRequest &+= 1 }
        .onChange(of: command.submissionStatus) { _, status in
            if status == .submitting { scrollRequest &+= 1 }
        }
    }

    private func rangePicker(_ review: DSHPetCommandClient.PDFRangeReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择原文范围").font(.headline)
            Text(review.reason).font(.callout).foregroundStyle(.secondary)
            if let anchors = review.anchors {
                PDFRangeAnchorEditor(anchors: anchors) {
                    command.resolveRangeReview(review.id, choice: .edit($0))
                }
            }
            if review.truncated {
                Text("还有其他匹配位置。如未看到目标，可以取消并补充页码或章节。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !review.candidates.isEmpty { ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(review.candidates, id: \.id) { candidate in
                        Button {
                            command.resolveRangeReview(review.id, choice: .candidate(candidate.id))
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                let pages = candidate.startPage == candidate.endPage ?
                                    "文件第 \(candidate.startPage) 页" : "文件第 \(candidate.startPage)–\(candidate.endPage) 页"
                                Text([pages, candidate.section].compactMap { $0 }.joined(separator: " · "))
                                    .font(.subheadline.weight(.semibold))
                                Text("起点 · " + candidate.startPreview).lineLimit(2)
                                Text("终点 · " + candidate.endPreview).lineLimit(2)
                            }
                            .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                        }
                    }
                }.padding(2)
            } }
            HStack {
                Spacer()
                Button("取消，保留问题") { command.resolveRangeReview(review.id, choice: nil) }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 490, height: 390)
        .onDisappear { command.resolveRangeReview(review.id, choice: nil) }
    }

    private var header: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                ResearchBrandMark(size: 28)
                Text("科研助手")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(palette.ink)
                    .fixedSize().accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            ResearchModelPicker(command: command) { setupPresented = true }
            Rectangle().fill(palette.rule).frame(width: 1, height: 18).padding(.horizontal, 2)
            Button { historyPresented.toggle() } label: {
                Image(systemName: "clock.arrow.circlepath")
            }
            .fixedSize()
            .accessibilityLabel("科研会话历史")
            .help("按标题、材料和归档状态查找历史")
            .popover(isPresented: $historyPresented, arrowEdge: .bottom) {
                ResearchHistoryView(command: command) { row in
                    if command.selectResearchSession(row) { historyPresented = false }
                }
            }
            Button {
                if needsConnectionRefresh { model.recheckResearchConnection() }
                else { command.refreshResearch() }
            } label: { Image(systemName: "arrow.clockwise") }
                .help(needsConnectionRefresh ? "重新检查连接" : "刷新对话")
                .accessibilityLabel(needsConnectionRefresh ? "重新检查连接" : "刷新对话")
            Button { model.startNewSession() } label: { Image(systemName: "square.and.pencil") }
                .disabled(command.hasPendingSubmission || command.conversationRunning || command.modelSwitching)
                .help("新建对话，保留原对话").accessibilityLabel("新建科研对话")
        }
        .buttonStyle(ResearchToolbarButton())
    }

    private var conversation: some View {
        ResearchTranscript(messages: command.conversationMessages, historyRevision: command.conversationHistoryRevision,
                                  stream: command.conversationStream,
                                  sessionID: command.sessionID, jump: scrollRequest,
                                  emptyGuidance: emptyConversationGuidance, didDisplay: command.transcriptDidDisplay)
            .frame(minHeight: 90, maxHeight: .infinity)
    }

    private var emptyConversationGuidance: String {
        if command.capturingSelection { return "正在读取选区…" }
        if command.loadingResearchFile { return "正在读取文件…" }
        if command.displayedResearchMaterial != nil {
            if !command.includePaperContext { return "材料带入已关闭，可以直接输入问题。" }
            if command.hasSendableResearchMaterial { return "材料已就绪。输入问题，或要求翻译、解释。" }
            return "请查看材料状态，或关闭材料带入后直接提问。"
        }
        if command.hasSelectionFailure { return "可以重新选取文字，或直接输入问题。" }
        if command.hasAssociatedFile { return "请查看上方的文件状态。" }
        if !command.researchAvailable { return "打开「连接设置」开始。可以先输入问题，连接后再发送。" }
        return "选取文字、选择文件，或直接输入问题。"
    }

    private var composer: some View {
        VStack(spacing: 3) {
            if !command.draftImages.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(command.draftImages) { image in
                            ResearchDraftImagePreview(image: image, palette: palette, canRemove: command.canEditDraftImages) {
                                command.removeDraftImage(image.id)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .scrollIndicators(.hidden)
                .padding(.top, 5)
            }
            DSHPetTextView(text: $command.draft, command: command, selectedSkillPrefix: $command.selectedSkillPrefix,
                measuredHeight: Binding(get: { model.composerInputHeight }, set: { model.setComposerInputHeight($0) }),
                placeholder: "输入问题",
                onSubmit: { model.submitDraft() }, onEscape: { model.collapseComposer(reason: .textEscape) },
                focusRequest: model.composerFocusRequest, acceptsImageAttachments: true)
                .frame(height: max(54, model.composerInputHeight))
                .padding(.horizontal, 4)
            HStack(alignment: .center) {
                if let statusText {
                    Text(statusText).font(.caption).foregroundStyle(palette.secondary)
                        .lineLimit(3).textSelection(.enabled)
                } else {
                    Text("↵ 发送  ·  ⇧↵ 换行")
                        .font(.system(size: 10)).foregroundStyle(palette.secondary)
                        .accessibilityLabel("回车发送，Shift 加回车换行")
                }
                Spacer(minLength: 5)
                if command.hasPendingSubmission && command.submissionStatus != .submitting && !command.pdfRequestRunning {
                    Button("结束核对…") { discardPresented = true }
                        .controlSize(.small)
                        .help("先用工具栏中的刷新按钮核对对话和历史。")
                        .confirmationDialog("结束这次请求的核对？", isPresented: $discardPresented, titleVisibility: .visible) {
                            Button("保留草稿并结束核对") { command.discardPendingSubmission() }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("草稿和材料会保留。已送达的请求仍会处理，重发前请先刷新对话，避免重复。")
                        }
                }
                Button { chooseImages() } label: {
                    Image(systemName: "photo")
                }
                .buttonStyle(ResearchToolbarButton(filled: true))
                .disabled(!command.canImportDraftImages)
                .accessibilityLabel("附加图片")
                .accessibilityHint("选择图片，也可将图片拖入输入区或粘贴。")
                Button { model.submitDraft() } label: {
                    Label("发送", systemImage: "arrow.up")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(!command.canSend || !command.researchAvailable || command.conversationRunning || command.pdfRequestRunning)
                .accessibilityLabel("发送科研问题")
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 9)
        }
        .padding(.top, 4)
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(palette.rule, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func chooseImages() {
        guard command.canImportDraftImages, command.beginResearchFileChoice() else { return }
        let panel = NSOpenPanel()
        panel.message = "选择要带入本轮问题的图片。"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = ResearchDraftImageInput.contentTypes
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            command.finishDraftImageChoice(response == .OK ? panel.urls : [])
        }
        if let parent = NSApp.keyWindow { panel.beginSheetModal(for: parent, completionHandler: finish) }
        else { panel.begin(completionHandler: finish) }
    }

    private var statusText: String? {
        if command.importingDraftImages { return "正在准备图片预览…" }
        if command.submissionStatus == .submitting { return "正在准备或提交请求…" }
        if command.hasPendingSubmission, command.submissionStatus == .unconfirmed || !command.pdfRequestRunning {
            return "是否送达尚未确认。请刷新对话核对，避免重复发送。"
        }
        switch command.connection {
        case .disconnected: return "未连接 DSH。请使用「连接设置」。"
        case .connecting: return "正在连接 DSH…"
        case .connected: break
        }
        if bridgeCheckFailed { return command.lastError ?? "连接验证失败，请点刷新。" }
        if !command.capabilitiesAvailable { return "正在检查科研桥…" }
        if !command.researchAvailable { return "当前连接不支持文档问答。" }
        if command.sessionSnapshot?.waitingForUser == true { return command.busyMessage }
        if command.conversationRunning {
            return command.conversationStream?.text.isEmpty == false ? "正在输出回答…" : "已提交 · 等待模型回复…"
        }
        if command.pdfRequestRunning { return command.pdfRequestStatus ?? "正在准备原文…" }
        return command.continuationWarning ?? command.lastError ?? command.pdfRequestStatus
            ?? command.draftImageSendIssue ?? command.conversationError.map { "会话错误：\($0)" }
            ?? command.submissionStatus.label ?? command.busyMessage
    }

    private var bridgeCheckFailed: Bool { command.connection == .connected && command.bridgeCheck == .failed }

    private var needsConnectionRefresh: Bool {
        command.connection != .connected || bridgeCheckFailed || !command.hasWorkspace
    }

    private var footer: some View {
        HStack {
            if let workspace = command.selectedWorkspaceTitle {
                Label(workspace, systemImage: "folder").lineLimit(1)
            }
            Spacer()
            if !needsConnectionRefresh && command.researchAvailable && command.modelSelectionAvailable {
                Button("打开 DSH") { model.openHarness() }.buttonStyle(.link)
            } else {
                Button("连接设置") { setupPresented = true }.buttonStyle(.link)
            }
        }
        .popover(isPresented: $setupPresented) { ResearchSetupView(recheckBridge: model.recheckResearchConnection) }
        .font(.system(size: 11)).foregroundStyle(palette.secondary)
        .padding(.trailing, 8) // Space for the native resize grip outside links.
    }
}

private struct ResearchDraftImagePreview: View {
    let image: DSHPetDraftImage
    let palette: ResearchPalette
    let canRemove: Bool
    let remove: () -> Void
    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 8).fill(palette.rail)
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("图片预览：\(image.name)")
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(palette.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityHidden(true)
                }
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(4)
                        .foregroundStyle(Color.primary, palette.raised)
                }
                .buttonStyle(.plain)
                .disabled(!canRemove)
                .accessibilityLabel("移除图片：\(image.name)")
            }
            .frame(width: 90, height: 59)
            .clipShape(.rect(cornerRadius: 8))
            Text(image.name)
                .font(.system(size: 10)).foregroundStyle(palette.secondary)
                .lineLimit(1).truncationMode(.middle).frame(width: 90, alignment: .leading)
        }
        .task(id: image.id) {
            let url = image.fileURL
            let preview = await Task.detached(priority: .userInitiated) { ResearchDraftImageInput.preview(at: url) }.value
            guard !Task.isCancelled, let preview else { return }
            thumbnail = NSImage(cgImage: preview, size: .zero)
        }
    }
}

private struct PDFRangeAnchorEditor: View {
    @State private var start: String
    @State private var end: String
    let apply: (ResearchPDFAnchors) -> Void

    init(anchors: ResearchPDFAnchors, apply: @escaping (ResearchPDFAnchors) -> Void) {
        _start = State(initialValue: anchors.start)
        _end = State(initialValue: anchors.end)
        self.apply = apply
    }

    private var correction: ResearchPDFAnchors {
        .init(start: start.trimmingCharacters(in: .whitespacesAndNewlines),
              end: end.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            TextField("起点原文", text: $start)
            TextField("终点原文", text: $end)
            Button("核验修正后的范围") { apply(correction) }
                .disabled(!correction.complete || correction.start.utf16.count > ResearchMaterial.maximumLength ||
                          correction.end.utf16.count > ResearchMaterial.maximumLength)
        }
    }
}
