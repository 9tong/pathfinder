import SwiftUI

// MARK: - 就地重命名

/// 直接在文件名位置编辑。回车或点到别处即保存，Esc 取消；默认只选中扩展名之前的部分。
struct InlineRenameField: View {
    let item: FileItem
    let pane: PaneState
    var font: Font = .system(size: 12.5)
    var alignment: TextAlignment = .leading

    @State private var text: String
    @State private var finished = false
    @FocusState private var focused: Bool

    init(item: FileItem, pane: PaneState, font: Font = .system(size: 12.5), alignment: TextAlignment = .leading) {
        self.item = item
        self.pane = pane
        self.font = font
        self.alignment = alignment
        _text = State(initialValue: item.name)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespaces) }
    private var isValid: Bool { !trimmed.isEmpty && !trimmed.contains("/") && !trimmed.contains(":") }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(font)
            .multilineTextAlignment(alignment)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5))
            .focused($focused)
            .onSubmit { finish(commit: true) }
            .onExitCommand { finish(commit: false) }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { finish(commit: true) }
            }
            .task {
                // 等文本框挂到窗口上再聚焦，然后只选中扩展名之前的部分
                try? await Task.sleep(for: .milliseconds(30))
                focused = true
                try? await Task.sleep(for: .milliseconds(30))
                selectBaseName()
            }
    }

    private func selectBaseName() {
        guard let editor = WorkspaceState.shared.mainWindow?.firstResponder as? NSTextView else { return }
        let ns = item.name as NSString
        let length = item.isDirectory || ns.pathExtension.isEmpty
            ? ns.length
            : (ns.deletingPathExtension as NSString).length
        editor.setSelectedRange(NSRange(location: 0, length: length))
    }

    private func finish(commit: Bool) {
        guard !finished else { return }
        finished = true
        pane.finishRename(item, newName: commit && isValid ? trimmed : nil)
    }
}

// MARK: - 前往文件夹

struct GoToFolderSheet: View {
    let onGo: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("goto.last") private var path = "~/"
    @FocusState private var focused: Bool
    @State private var error: String?

    private var expanded: String { (path as NSString).expandingTildeInPath }

    /// 根据输入补全的子文件夹建议。
    private var suggestions: [URL] {
        let fm = FileManager.default
        let full = expanded
        let (dir, prefix): (String, String) = full.hasSuffix("/")
            ? (full, "")
            : ((full as NSString).deletingLastPathComponent, (full as NSString).lastPathComponent)
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        return names
            .filter { !$0.hasPrefix(".") && (prefix.isEmpty || $0.lowercased().hasPrefix(prefix.lowercased())) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { URL(fileURLWithPath: dir).appendingPathComponent($0) }
            .filter { url in
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }
            .prefix(7)
            .map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("前往文件夹", systemImage: "arrow.right.circle").font(.headline)
            TextField("路径，例如 ~/Projects", text: $path)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .font(.system(.body, design: .monospaced))
                .focused($focused)
                .onSubmit(go)
            let items = suggestions
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(items, id: \.self) { url in
                        Button {
                            path = (url.path as NSString).abbreviatingWithTildeInPath + "/"
                        } label: {
                            HStack(spacing: 8) {
                                Image(nsImage: ThumbnailCache.shared.icon(for: url))
                                    .resizable().frame(width: 16, height: 16)
                                Text(url.lastPathComponent).lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glass)
                Button("前往", action: go)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
            .controlSize(.large)
        }
        .padding(22)
        .frame(width: 460)
        .onAppear { focused = true }
    }

    private func go() {
        var isDir: ObjCBool = false
        let full = expanded
        guard FileManager.default.fileExists(atPath: full, isDirectory: &isDir) else {
            error = String(localized: "找不到该文件夹。")
            return
        }
        let url = URL(fileURLWithPath: full, isDirectory: isDir.boolValue)
        dismiss()
        onGo(isDir.boolValue ? url : url.deletingLastPathComponent())
    }
}

// MARK: - 设置

struct SettingsView: View {
    @Environment(WorkspaceState.self) private var workspace
    @State private var language = AppLanguage.current

    var body: some View {
        @Bindable var workspace = workspace
        Form {
            Section {
                Picker("界面语言", selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: language) { _, newValue in newValue.apply() }
            } header: {
                Text("语言")
            } footer: {
                Text("更改后需要重新启动 Pathfinder。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("显示") {
                Picker("外观", selection: $workspace.appearance) {
                    ForEach(AppAppearance.allCases) { option in
                        Label(option.label, systemImage: option.symbol).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("显示隐藏文件", isOn: $workspace.showHidden)
                Toggle("文件夹置顶", isOn: $workspace.foldersFirst)
                Picker("面板布局", selection: $workspace.layout) {
                    ForEach(PaneLayout.allCases) { Text($0.title).tag($0) }
                }
            }
            Section("快捷键") {
                LabeledContent("快速查看", value: String(localized: "空格"))
                LabeledContent("切换面板", value: "Tab / ⇧Tab")
                LabeledContent("平铺 / 列表 / 缩略图", value: "⌘1 / ⌘2 / ⌘3")
                LabeledContent("切换布局", value: "⌥⌘1 – ⌥⌘5")
                LabeledContent("重命名", value: String(localized: "回车"))
                LabeledContent("打开 / 上层", value: "⌘↓ / ⌘↑")
                LabeledContent("拷贝 / 粘贴 / 移动到此", value: "⌘C / ⌘V / ⌥⌘V")
                LabeledContent("移到废纸篓", value: "⌘⌫")
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize()
    }
}
