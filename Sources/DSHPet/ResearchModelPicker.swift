import SwiftUI

enum ResearchModelCatalogPresentation: Equatable {
    case loading
    case failed(String)
    case empty
    case available

    init(catalog: ResearchModelCatalog?, loading: Bool, error: String?) {
        if loading {
            self = .loading
        } else if let error {
            self = .failed(error)
        } else if let catalog {
            self = catalog.groups.contains { $0.error == nil && !$0.models.isEmpty } ? .available : .empty
        } else {
            self = .loading
        }
    }

    func title(selectedModel: String?, conversationModel: String?) -> String {
        switch self {
        case .loading: selectedModel ?? conversationModel ?? "正在读取模型目录…"
        case .failed: "模型目录读取失败"
        case .empty: "没有可用模型"
        case .available: selectedModel ?? conversationModel ?? "选择模型"
        }
    }
}

struct ResearchModelPicker: View {
    @ObservedObject var command: DSHPetCommandClient
    let onOpenConnection: () -> Void
    @State private var showingModels = false
    @State private var openingConnection = false
    @Environment(\.colorScheme) private var colorScheme

    private var detailInk: Color {
        colorScheme == .dark ? ResearchPalette(colorScheme).secondary : .secondary
    }

    private var selected: ResearchModelSelection? { command.selectedResearchModel }
    private var selectedModel: ResearchModelCatalog.Model? { command.modelCatalog?.model(for: selected) }
    private var catalogPresentation: ResearchModelCatalogPresentation {
        .init(catalog: command.modelCatalog, loading: command.modelCatalogLoading, error: command.modelCatalogError)
    }

    private var catalogBlocker: (title: String, detail: String)? {
        switch command.connection {
        case .disconnected:
            return ("未连接 DSH", "未连接 DSH。请使用「连接设置」。")
        case .connecting:
            return ("正在连接 DSH…", "正在连接 DSH，连接成功后会读取模型目录。")
        case .connected:
            if !command.capabilitiesAvailable {
                if command.bridgeCheck == .failed {
                    return ("科研桥检查失败", "无法读取科研桥功能。请在「连接设置」中重试。")
                }
                return ("正在检查科研桥…", "正在确认科研桥提供的功能。")
            }
            if !command.modelSelectionAvailable {
                return ("模型目录不可用", "当前科研桥无法读取模型目录。")
            }
            return nil
        }
    }

    private var title: String {
        if let catalogBlocker { return catalogBlocker.title }
        if command.modelSwitching { return "切换模型中…" }
        return catalogPresentation.title(selectedModel: selectedModel?.name ?? selected?.model,
                                         conversationModel: command.conversationModel)
    }

    private var effort: String? {
        guard let selected, let model = selectedModel else { return nil }
        guard let reasoning = model.reasoning, !reasoning.efforts.isEmpty else { return "不可调" }
        let id = selected.reasoningEffort ?? reasoning.defaultEffort
        return reasoning.efforts.first { $0.id == id }?.name ?? id ?? "默认"
    }

    var body: some View {
        Button {
            showingModels = true
            command.refreshModelCatalog()
        } label: {
            HStack(spacing: 5) {
                Text(title).lineLimit(1).truncationMode(.tail)
                if let effort {
                    Text(effort).foregroundStyle(detailInk).lineLimit(1)
                }
                Image(systemName: "chevron.down").imageScale(.small)
            }
        }
        .buttonStyle(ResearchToolbarButton(filled: true))
        .accessibilityIdentifier("research.modelPicker")
        .accessibilityLabel("模型 " + title + (effort.map { "，推理强度 " + $0 } ?? ""))
        .popover(isPresented: $showingModels, arrowEdge: .bottom) {
            modelPanel.onDisappear {
                guard openingConnection else { return }
                openingConnection = false
                onOpenConnection()
            }
        }
    }

    private var modelPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("会话模型").font(.headline)
                Spacer()
                Button("刷新") { command.refreshModelCatalog() }
                    .disabled(!command.modelSelectionAvailable || command.modelCatalogLoading)
            }
            if let catalogBlocker {
                Text(catalogBlocker.detail).foregroundStyle(detailInk)
                if command.connection == .disconnected || command.bridgeCheck == .failed || command.capabilitiesAvailable {
                    Button("连接设置") {
                        openingConnection = true
                        showingModels = false
                    }
                }
            } else {
                switch catalogPresentation {
                case .loading:
                    ProgressView().controlSize(.small).accessibilityLabel("正在读取可用模型")
                case .failed(let issue):
                    Text(issue).foregroundStyle(detailInk)
                case .empty:
                    Text("没有可用模型。请在 DSH 的模型设置中检查账号，再回来刷新。")
                        .foregroundStyle(detailInk)
                case .available:
                    EmptyView()
                }
            }
            if let selectionError = command.modelSwitchError {
                Text(selectionError).foregroundStyle(.red)
            } else if command.conversationRunning {
                Text("正在生成，结束后可切换。").foregroundStyle(detailInk)
            } else if let selected, command.modelCatalog != nil, selectedModel == nil {
                Text(selected.model + " 当前不可用，请选择可用模型。").foregroundStyle(detailInk)
            }
            if let selected, let reasoning = selectedModel?.reasoning, !reasoning.efforts.isEmpty {
                HStack {
                    Text("推理强度")
                    Spacer()
                    Menu(effort ?? "默认") {
                        ForEach(reasoning.efforts) { level in
                            Button {
                                command.selectResearchModel(.init(provider: selected.provider, model: selected.model, reasoningEffort: level.id))
                            } label: {
                                if (selected.reasoningEffort ?? reasoning.defaultEffort) == level.id {
                                    Label(level.name, systemImage: "checkmark")
                                } else { Text(level.name) }
                            }
                        }
                    }
                    .accessibilityIdentifier("research.reasoningPicker")
                    .disabled(!command.canSelectResearchModel || command.modelCatalogLoading)
                }
            } else if selectedModel != nil {
                Text("推理强度不可调").foregroundStyle(detailInk)
            }
            if let directory = command.modelCatalog {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(directory.groups) { group in
                            Text(group.name).font(.subheadline.weight(.semibold)).padding(.top, 4)
                            if let error = group.error {
                                Text(error).font(.caption).foregroundStyle(detailInk)
                            }
                            ForEach(group.models) { model in
                                let active = selected?.provider == group.id && selected?.model == model.id
                                Button {
                                    if active, let selected { command.selectResearchModel(selected); return }
                                    command.selectResearchModel(.init(provider: group.id, model: model.id, reasoningEffort: model.reasoning?.defaultEffort))
                                } label: {
                                    HStack {
                                        Text(model.name).lineLimit(1)
                                        Spacer(minLength: 8)
                                        if active { Image(systemName: "checkmark").accessibilityHidden(true) }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .padding(4)
                                .accessibilityIdentifier("research.model.\(group.id).\(model.id)")
                                .accessibilityAddTraits(active ? .isSelected : [])
                                .disabled(group.error != nil || !command.canSelectResearchModel || command.modelCatalogLoading)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 300)
            }
        }
        .padding(14)
        .frame(width: 282, alignment: .leading)
    }
}
