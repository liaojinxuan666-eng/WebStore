# WebStore (iOS)

单宿主、无限桌面图标、自带 WebKit WASM JIT 与真实 UIKit/SwiftUI 原生能力的 iOS 本地应用运行时。

## 核心架构

1. **无限桌面 Web Clip（`.mobileconfig`）**：每个本地应用一键生成独立桌面图标，点击通过 `webstore://open?id=<uuid>` 拉起宿主并自动启动本地服务，彻底绕过免费 Apple ID 3-App 签名限制。
2. **本地 HTTP 运行时 + COOP/COEP**：基于 Apple `Network.framework` (`NWListener`)，自动为 `/apps/<uuid>/*` 注入 `Cross-Origin-Opener-Policy: same-origin` 与 `Cross-Origin-Embedder-Policy: require-corp`，直接解锁 `SharedArrayBuffer`、WASM 多线程与苹果原生 WebKit JIT。
3. **完整原生 UIKit + SwiftUI 桥接（`window.WebStore`）**：
   - `WebStore.uikit.*`：`alert`、`actionSheet`、`share`、`haptic`、`pickFile`、`pickPhoto`、`biometrics`、`openSafari`、`clipboardSet/Get`、`deviceInfo`。
   - `WebStore.swiftui.*`：`render(tree)`（Pure Native 模式 100% 渲染真 SwiftUI 界面）与 `presentSheet(tree)`（Hybrid 模式弹出真 SwiftUI 原生表单），事件实时回传 JS。
   - `WebStore.fs.*`：每应用独立沙盒文件读写。
   - `WebStore.net.fetch(url, opts)`：基于 `URLSession` 的无 CORS 限制原生网络请求。
4. **零第三方依赖**：内置基于 Apple `Compression` 框架的纯 Swift ZIP 解压器，支持导入 `.zip`、单文件 HTML/JS 或在线网址套壳。

## 构建方式

### 本地 Xcode
```bash
brew install xcodegen
xcodegen generate
open WebStore.xcodeproj
```

### GitHub Actions 自动出 IPA
直接推送到 GitHub 仓库，`.github/workflows/build.yml` 会自动生成未签名 `WebStore.ipa`，可用 AltStore / SideStore / TrollStore 安装。
