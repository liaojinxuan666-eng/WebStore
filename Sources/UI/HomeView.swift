import SwiftUI

public struct HomeView: View {
    @ObservedObject public var storeManager: AppStoreManager
    @ObservedObject public var server: LocalHTTPServer
    @Binding public var activeApp: WebAppManifest?

    @State private var showingImport = false
    @State private var installGuideApp: WebAppManifest?

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    public init(
        storeManager: AppStoreManager,
        server: LocalHTTPServer,
        activeApp: Binding<WebAppManifest?>
    ) {
        self.storeManager = storeManager
        self.server = server
        self._activeApp = activeApp
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    statusBanner

                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(storeManager.apps) { app in
                            appCard(app)
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("WebStore")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingImport = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                }
            }
            .sheet(isPresented: $showingImport) {
                ImportAppSheet(storeManager: storeManager)
            }
            .alert("安装桌面图标", isPresented: Binding(
                get: { installGuideApp != nil },
                set: { if !$0 { installGuideApp = nil } }
            )) {
                Button("前往 Safari 下载描述文件") {
                    if let app = installGuideApp {
                        server.startIfNeeded()
                        let url = server.installProfileURL(for: app)
                        UIApplication.shared.open(url)
                    }
                    installGuideApp = nil
                }
                Button("取消", role: .cancel) { installGuideApp = nil }
            } message: {
                Text("下载完成后，前往系统「设置 → 已下载描述文件」点击安装，即可在桌面生成独立全屏图标，点击直接拉起本地服务运行。")
            }
        }
    }

    private var statusBanner: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(server.isRunning ? Color.green : Color.orange)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(server.isRunning ? "本地运行时已就绪 (127.0.0.1:\(server.port))" : "正在启动本地服务…")
                    .font(.subheadline.weight(.semibold))
                Text("COOP/COEP 隔离 · WebKit WASM JIT · 原生 UIKit/SwiftUI 桥接")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func appCard(_ app: WebAppManifest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(app.accentColor.gradient)
                        .frame(width: 48, height: 48)
                    Image(systemName: app.sfSymbol)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                }
                Spacer()
                Menu {
                    Button {
                        installGuideApp = app
                    } label: {
                        Label("添加到主屏幕", systemImage: "plus.app")
                    }
                    Button(role: .destructive) {
                        storeManager.deleteApp(app)
                    } label: {
                        Label("卸载应用", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(.headline)
                    .lineLimit(1)
                Text(app.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            HStack {
                Text(app.mode == .native ? "SwiftUI" : "Hybrid")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(app.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(app.accentColor)
                Spacer()
                Button {
                    installGuideApp = app
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture {
            server.startIfNeeded()
            activeApp = app
        }
    }
}
