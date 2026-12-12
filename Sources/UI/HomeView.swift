import SwiftUI
import UniformTypeIdentifiers

public struct HomeView: View {
    @ObservedObject public var storeManager: AppStoreManager
    @ObservedObject public var server: LocalHTTPServer
    @Binding public var activeSession: IPARuntimeSession?

    @State private var showingImporter = false
    @State private var installGuideApp: WebAppManifest?
    @State private var errorMessage: String?

    public init(
        storeManager: AppStoreManager,
        server: LocalHTTPServer,
        activeSession: Binding<IPARuntimeSession?>
    ) {
        self.storeManager = storeManager
        self.server = server
        self._activeSession = activeSession
    }

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(server.isRunning ? Color.green : Color.orange)
                            .frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("IPA WASM 运行时就绪 (127.0.0.1:\(server.portString))")
                                .font(.subheadline.weight(.semibold))
                            Text("ARM64 → WASM JIT · SharedArrayBuffer Worker · 真 ObjC/UIKit 桥接")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.caption)
                    }
                }

                Section("已安装的 .ipa 应用") {
                    if storeManager.apps.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "square.and.arrow.down.on.square")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text("点击右上角 + 导入解密后的 ARM64 .ipa")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("仓库已自带 DemoUIKitApp.ipa 测试包（由 GitHub Actions 自动编译）")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else {
                        ForEach(storeManager.apps) { app in
                            HStack(spacing: 14) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(app.accentColor.gradient)
                                        .frame(width: 44, height: 44)
                                    Image(systemName: app.sfSymbol)
                                        .foregroundStyle(.white)
                                        .font(.title3)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name).font(.headline)
                                    Text(app.subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    installGuideApp = app
                                } label: {
                                    Image(systemName: "plus.app")
                                        .font(.title3)
                                }
                                .buttonStyle(.borderless)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { launch(app) }
                            .swipeActions {
                                Button(role: .destructive) {
                                    storeManager.deleteApp(app)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("WebStore IPA")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingImporter = true
                    } label: {
                        Image(systemName: "plus.circle.fill").font(.title3)
                    }
                }
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.data, .zip],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    do {
                        errorMessage = nil
                        _ = try storeManager.installIPA(from: url)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                case .failure(let err):
                    errorMessage = err.localizedDescription
                }
            }
            .alert("添加到主屏幕", isPresented: Binding(
                get: { installGuideApp != nil },
                set: { if !$0 { installGuideApp = nil } }
            )) {
                Button("下载桌面图标描述文件") {
                    if let app = installGuideApp {
                        server.startIfNeeded()
                        server.keepAliveForProfileDownload()
                        UIApplication.shared.open(server.installProfileURL(for: app))
                    }
                    installGuideApp = nil
                }
                Button("取消", role: .cancel) { installGuideApp = nil }
            } message: {
                Text("下载后前往「设置 → 已下载描述文件」安装，即可在桌面无限添加独立图标，点击直接以 WASM JIT + 真 UIKit 启动此 IPA。")
            }
        }
    }

    private func launch(_ app: WebAppManifest) {
        guard let bundle = storeManager.loadGuestBundle(for: app.id) else {
            errorMessage = "无法读取该 IPA 的 Mach-O 解析缓存"
            return
        }
        activeSession = IPARuntimeSession(appID: app.id, manifest: app, bundle: bundle, server: server)
    }
}
