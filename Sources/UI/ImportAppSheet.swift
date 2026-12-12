import SwiftUI
import UniformTypeIdentifiers

public struct ImportAppSheet: View {
    @ObservedObject public var storeManager: AppStoreManager
    @Environment(\.dismiss) private var dismiss

    enum SourceTab: String, CaseIterable, Identifiable {
        case zip = "ZIP 包"
        case html = "单文件代码"
        case url = "网页套壳"
        var id: String { rawValue }
    }

    @State private var tab: SourceTab = .zip
    @State private var appName: String = ""
    @State private var subtitle: String = "本地应用"
    @State private var mode: WebAppRuntimeMode = .hybrid
    @State private var accentHex: String = "#007AFF"
    @State private var sfSymbol: String = "app.fill"

    @State private var pickedZipURL: URL?
    @State private var htmlCode: String = """
    <!doctype html>
    <html>
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
      <style>body{font-family:-apple-system;padding:60px 20px;}</style>
    </head>
    <body>
      <h2>我的本地 App</h2>
      <button onclick="WebStore.uikit.alert({title:'Hello',message:'来自原生 UIKit!'})">测试原生弹窗</button>
    </body>
    </html>
    """
    @State private var remoteURL: String = "https://"
    @State private var showingFileImporter = false
    @State private var errorMessage: String?

    private let colorChoices = ["#007AFF", "#34C759", "#FF9500", "#FF3B30", "#AF52DE", "#5AC8FA"]
    private let symbolChoices = ["app.fill", "cpu.fill", "swift", "terminal.fill", "gamecontroller.fill", "bolt.fill", "globe", "wrench.and.screwdriver.fill"]

    public init(storeManager: AppStoreManager) {
        self.storeManager = storeManager
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("打包来源") {
                    Picker("来源", selection: $tab) {
                        ForEach(SourceTab.allCases) { t in
                            Text(t.rawValue).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("应用信息") {
                    TextField("应用名称", text: $appName)
                    TextField("副标题", text: $subtitle)
                    if tab != .url {
                        Picker("运行模式", selection: $mode) {
                            ForEach(WebAppRuntimeMode.allCases) { m in
                                Text(m.displayName).tag(m)
                            }
                        }
                    }
                }

                Section("图标样式") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(colorChoices, id: \.self) { hex in
                                Circle()
                                    .fill(Color(hex: hex) ?? .blue)
                                    .frame(width: 28, height: 28)
                                    .overlay(
                                        Circle().stroke(Color.primary, lineWidth: accentHex == hex ? 2.5 : 0)
                                            .padding(-3)
                                    )
                                    .onTapGesture { accentHex = hex }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(symbolChoices, id: \.self) { sym in
                                Image(systemName: sym)
                                    .font(.title3)
                                    .frame(width: 38, height: 38)
                                    .background(sfSymbol == sym ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                                    .onTapGesture { sfSymbol = sym }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                if tab == .zip {
                    Section("选择本地 ZIP 包（含 index.html）") {
                        Button {
                            showingFileImporter = true
                        } label: {
                            Label(pickedZipURL?.lastPathComponent ?? "从“文件”选择 .zip 包", systemImage: "folder.badge.plus")
                        }
                    }
                } else if tab == .html {
                    Section("HTML / JS 源码（可直接调用 window.WebStore）") {
                        TextEditor(text: $htmlCode)
                            .font(.system(.footnote, design: .monospaced))
                            .frame(minHeight: 180)
                    }
                } else {
                    Section("目标网址") {
                        TextField("https://example.com", text: $remoteURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("打包新应用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("安装") { install() }
                        .disabled(appName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.zip],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        pickedZipURL = url
                        if appName.isEmpty {
                            appName = url.deletingPathExtension().lastPathComponent
                        }
                    }
                case .failure(let err):
                    errorMessage = err.localizedDescription
                }
            }
        }
    }

    private func install() {
        let trimmedName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            switch tab {
            case .zip:
                guard let zipURL = pickedZipURL else {
                    errorMessage = "请先选择一个 .zip 文件"
                    return
                }
                let access = zipURL.startAccessingSecurityScopedResource()
                defer { if access { zipURL.stopAccessingSecurityScopedResource() } }
                _ = try storeManager.installFromZip(
                    name: trimmedName,
                    subtitle: subtitle,
                    zipURL: zipURL,
                    mode: mode,
                    accentHex: accentHex,
                    sfSymbol: sfSymbol
                )
            case .html:
                _ = try storeManager.installFromHTML(
                    name: trimmedName,
                    subtitle: subtitle,
                    htmlContent: htmlCode,
                    mode: mode,
                    accentHex: accentHex,
                    sfSymbol: sfSymbol
                )
            case .url:
                _ = try storeManager.installFromRemoteURL(
                    name: trimmedName,
                    subtitle: subtitle,
                    urlString: remoteURL.trimmingCharacters(in: .whitespacesAndNewlines),
                    accentHex: accentHex,
                    sfSymbol: sfSymbol
                )
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
