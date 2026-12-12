import Foundation
import SwiftUI

@MainActor
public final class AppStoreManager: ObservableObject {
    @Published public private(set) var apps: [WebAppManifest] = []

    private let fm = FileManager.default
    public let rootDirectory: URL

    public init() {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.rootDirectory = docs.appendingPathComponent("WebApps", isDirectory: true)
        try? fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        loadApps()
        if apps.isEmpty {
            seedBuiltInDemos()
        }
    }

    public func appDirectory(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public func wwwDirectory(for id: UUID) -> URL {
        appDirectory(for: id).appendingPathComponent("www", isDirectory: true)
    }

    public func dataDirectory(for id: UUID) -> URL {
        appDirectory(for: id).appendingPathComponent("data", isDirectory: true)
    }

    public func iconData(for id: UUID) -> Data? {
        let url = appDirectory(for: id).appendingPathComponent("icon.png")
        return try? Data(contentsOf: url)
    }

    public func loadApps() {
        guard let dirs = try? fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil) else {
            apps = []
            return
        }
        var loaded: [WebAppManifest] = []
        let decoder = JSONDecoder()
        for dir in dirs {
            let manifestURL = dir.appendingPathComponent("manifest.json")
            if let data = try? Data(contentsOf: manifestURL),
               let manifest = try? decoder.decode(WebAppManifest.self, from: data) {
                loaded.append(manifest)
            }
        }
        apps = loaded.sorted { $0.createdAt > $1.createdAt }
    }

    public func deleteApp(_ manifest: WebAppManifest) {
        try? fm.removeItem(at: appDirectory(for: manifest.id))
        loadApps()
    }

    // MARK: - Pack & Install Local Apps

    @discardableResult
    public func installFromHTML(
        name: String,
        subtitle: String,
        htmlContent: String,
        mode: WebAppRuntimeMode,
        accentHex: String = "#007AFF",
        sfSymbol: String = "globe"
    ) throws -> WebAppManifest {
        let manifest = WebAppManifest(
            name: name,
            subtitle: subtitle,
            mode: mode,
            accentHex: accentHex,
            sfSymbol: sfSymbol
        )
        let www = wwwDirectory(for: manifest.id)
        try fm.createDirectory(at: www, withIntermediateDirectories: true)
        try Data(htmlContent.utf8).write(to: www.appendingPathComponent("index.html"), options: .atomic)
        try saveManifest(manifest)
        loadApps()
        return manifest
    }

    @discardableResult
    public func installFromZip(
        name: String,
        subtitle: String,
        zipURL: URL,
        mode: WebAppRuntimeMode,
        accentHex: String = "#34C759",
        sfSymbol: String = "shippingbox.fill"
    ) throws -> WebAppManifest {
        let manifest = WebAppManifest(
            name: name,
            subtitle: subtitle,
            mode: mode,
            accentHex: accentHex,
            sfSymbol: sfSymbol
        )
        let www = wwwDirectory(for: manifest.id)
        try MiniZipExtractor.extract(zipURL: zipURL, to: www)

        // If the zip wrapped everything inside a single top-level folder, unwrap it cleanly
        if !fm.fileExists(atPath: www.appendingPathComponent("index.html").path),
           let items = try? fm.contentsOfDirectory(at: www, includingPropertiesForKeys: [.isDirectoryKey]),
           items.count == 1,
           (try? items[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let nested = items[0]
            let nestedItems = (try? fm.contentsOfDirectory(at: nested, includingPropertiesForKeys: nil)) ?? []
            for item in nestedItems {
                let dest = www.appendingPathComponent(item.lastPathComponent)
                try? fm.moveItem(at: item, to: dest)
            }
            try? fm.removeItem(at: nested)
        }

        try saveManifest(manifest)
        loadApps()
        return manifest
    }

    @discardableResult
    public func installFromRemoteURL(
        name: String,
        subtitle: String,
        urlString: String,
        accentHex: String = "#FF9500",
        sfSymbol: String = "safari.fill"
    ) throws -> WebAppManifest {
        let manifest = WebAppManifest(
            name: name,
            subtitle: subtitle,
            mode: .hybrid,
            accentHex: accentHex,
            sfSymbol: sfSymbol,
            remoteURL: urlString
        )
        try fm.createDirectory(at: wwwDirectory(for: manifest.id), withIntermediateDirectories: true)
        try saveManifest(manifest)
        loadApps()
        return manifest
    }

    private func saveManifest(_ manifest: WebAppManifest) throws {
        let dir = appDirectory(for: manifest.id)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)
        try data.write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
    }

    // MARK: - Built-in Verification Demos

    private func seedBuiltInDemos() {
        _ = try? installFromHTML(
            name: "WebStore Lab",
            subtitle: "WASM JIT + UIKit + SwiftUI 全功能验证",
            htmlContent: Self.hybridLabDemoHTML,
            mode: .hybrid,
            accentHex: "#0A84FF",
            sfSymbol: "cpu.fill"
        )

        _ = try? installFromHTML(
            name: "Native Counter",
            subtitle: "纯 JS/WASM 逻辑驱动 100% 真 SwiftUI",
            htmlContent: Self.pureNativeDemoHTML,
            mode: .native,
            accentHex: "#AF52DE",
            sfSymbol: "swift"
        )
    }

    private static let hybridLabDemoHTML = #"""
    <!doctype html>
    <html lang="zh-CN">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
      <title>WebStore Lab</title>
      <style>
        :root { color-scheme: dark; }
        body {
          margin: 0; padding: calc(env(safe-area-inset-top) + 48px) 18px 40px;
          background: #0b0d12; color: #f5f7fa;
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
        }
        h1 { font-size: 26px; margin: 0 0 6px; }
        .sub { color: #8e97a8; font-size: 13px; margin-bottom: 18px; }
        .card {
          background: rgba(255,255,255,0.06); border: 1px solid rgba(255,255,255,0.09);
          border-radius: 16px; padding: 14px; margin-bottom: 14px;
        }
        .card h2 { font-size: 15px; margin: 0 0 10px; color: #7cc4ff; }
        .grid { display: grid; grid-template-columns: 1fr 1fr; gap: 8px; }
        button {
          background: #0a84ff; color: #fff; border: none; border-radius: 11px;
          padding: 11px 12px; font-size: 13px; font-weight: 600; cursor: pointer;
        }
        button.sec { background: rgba(255,255,255,0.12); }
        button.pur { background: #bf5af2; }
        pre {
          background: #05070a; border-radius: 10px; padding: 10px; font-size: 12px;
          color: #a6e3a1; overflow-x: auto; white-space: pre-wrap; margin: 10px 0 0;
        }
      </style>
    </head>
    <body>
      <h1>WebStore Lab</h1>
      <div class="sub">本地 HTTP + COOP/COEP + WebKit WASM JIT + 真 UIKit / SwiftUI 桥接</div>

      <div class="card">
        <h2>1. WebKit WASM JIT &amp; SharedArrayBuffer 检测</h2>
        <div class="grid">
          <button onclick="runWasmBench()">运行 WASM JIT 跑分</button>
          <button class="sec" onclick="checkEnv()">检查隔离与设备信息</button>
        </div>
        <pre id="wasmOut">点击按钮开始实测…</pre>
      </div>

      <div class="card">
        <h2>2. 真 UIKit 原生能力</h2>
        <div class="grid">
          <button onclick="testAlert()">UIAlertController</button>
          <button onclick="testSheet()">ActionSheet</button>
          <button class="sec" onclick="testShare()">原生分享 Sheet</button>
          <button class="sec" onclick="testHaptic()">触觉反馈 Haptic</button>
          <button class="sec" onclick="testPickFile()">UIDocumentPicker</button>
          <button class="sec" onclick="testPickPhoto()">PHPicker 相册</button>
          <button class="sec" onclick="testBio()">Face ID / Touch ID</button>
          <button class="sec" onclick="testFS()">沙盒文件读写</button>
        </div>
        <pre id="uikitOut">等待调用 UIKit…</pre>
      </div>

      <div class="card">
        <h2>3. 真 SwiftUI 声明式原生界面</h2>
        <button class="pur" style="width:100%" onclick="openNativeSwiftUI()">弹出真 SwiftUI 原生 Sheet</button>
        <pre id="suiOut">等待 SwiftUI 事件回传…</pre>
      </div>

      <script>
        const $ = id => document.getElementById(id);

        // Minimal valid WASM module: (func (export "sum") (param $n i32) (result i32) ... loop 1..n)
        const wasmBytes = new Uint8Array([
          0x00,0x61,0x73,0x6d,0x01,0x00,0x00,0x00,
          0x01,0x06,0x01,0x60,0x01,0x7f,0x01,0x7f,
          0x03,0x02,0x01,0x00,
          0x07,0x07,0x01,0x03,0x73,0x75,0x6d,0x00,0x00,
          0x0a,0x1e,0x01,0x1c,0x01,0x02,0x7f,
          0x03,0x40,
            0x20,0x01,0x20,0x02,0x6a,0x21,0x01,
            0x20,0x02,0x41,0x01,0x6a,0x22,0x02,
            0x20,0x00,0x49,0x0d,0x00,
          0x0b,
          0x20,0x01,0x0b
        ]);

        async function runWasmBench() {
          const t0 = performance.now();
          const { instance } = await WebAssembly.instantiate(wasmBytes);
          const t1 = performance.now();
          const res = instance.exports.sum(50000000);
          const t2 = performance.now();
          $("wasmOut").textContent =
            `crossOriginIsolated: ${window.crossOriginIsolated}\n` +
            `SharedArrayBuffer: ${typeof SharedArrayBuffer !== "undefined" ? "可用 ✅" : "不可用 ❌"}\n` +
            `WASM 编译耗时: ${(t1 - t0).toFixed(2)} ms\n` +
            `50,000,000 次循环耗时: ${(t2 - t1).toFixed(2)} ms (结果=${res})`;
        }

        async function checkEnv() {
          const info = await WebStore.uikit.deviceInfo();
          $("wasmOut").textContent = JSON.stringify({
            crossOriginIsolated: window.crossOriginIsolated,
            sharedArrayBuffer: typeof SharedArrayBuffer !== "undefined",
            device: info
          }, null, 2);
        }

        async function testAlert() {
          const r = await WebStore.uikit.alert({
            title: "来自 UIKit 的原生弹窗",
            message: "这是通过 window.WebStore.uikit.alert 拉起的真实 UIAlertController。",
            buttons: [
              { title: "取消", style: "cancel" },
              { title: "很酷!", style: "default" }
            ]
          });
          $("uikitOut").textContent = "Alert 返回: " + JSON.stringify(r);
        }

        async function testSheet() {
          const r = await WebStore.uikit.actionSheet({
            title: "原生 ActionSheet",
            message: "选择一个操作",
            buttons: [
              { title: "复制当前地址", style: "default" },
              { title: "删除缓存", style: "destructive" },
              { title: "取消", style: "cancel" }
            ]
          });
          $("uikitOut").textContent = "ActionSheet 返回: " + JSON.stringify(r);
        }

        async function testShare() {
          const r = await WebStore.uikit.share({ text: "我正在用 WebStore 在 iOS 上无限安装本地原生+WASM 应用!" });
          $("uikitOut").textContent = "Share 返回: " + JSON.stringify(r);
        }

        async function testHaptic() {
          await WebStore.uikit.haptic("success");
          $("uikitOut").textContent = "已触发 UINotificationFeedbackGenerator(.success)";
        }

        async function testPickFile() {
          const r = await WebStore.uikit.pickFile();
          $("uikitOut").textContent = "选中文件: " + JSON.stringify({ cancelled: r.cancelled, name: r.name, size: r.size });
        }

        async function testPickPhoto() {
          const r = await WebStore.uikit.pickPhoto();
          $("uikitOut").textContent = "选中图片: " + JSON.stringify({ cancelled: r.cancelled, width: r.width, height: r.height });
        }

        async function testBio() {
          const r = await WebStore.uikit.biometrics("WebStore Lab 请求原生生物识别");
          $("uikitOut").textContent = "Biometrics: " + JSON.stringify(r);
        }

        async function testFS() {
          await WebStore.fs.writeText("note.txt", "Hello from WebStore FS @ " + new Date().toISOString());
          const read = await WebStore.fs.readText("note.txt");
          const list = await WebStore.fs.list("");
          $("uikitOut").textContent = "沙盒文件列表: " + JSON.stringify(list.items) + "\n内容: " + read.content;
        }

        let suiSlider = 60;
        let suiToggle = true;

        WebStore.on("suiToggle", p => {
          suiToggle = p.value;
          $("suiOut").textContent = "SwiftUI Toggle 变化: " + JSON.stringify(p);
        });
        WebStore.on("suiSlider", p => {
          suiSlider = p.value;
          $("suiOut").textContent = "SwiftUI Slider 变化: " + p.value.toFixed(1);
        });
        WebStore.on("suiDone", async () => {
          await WebStore.uikit.haptic("medium");
          await WebStore.swiftui.dismissSheet();
          $("suiOut").textContent = `SwiftUI Sheet 已提交并关闭 (toggle=${suiToggle}, slider=${suiSlider.toFixed(1)})`;
        });

        async function openNativeSwiftUI() {
          await WebStore.swiftui.presentSheet({
            type: "navstack",
            title: "原生 SwiftUI 表单",
            children: [
              {
                type: "form",
                children: [
                  {
                    type: "section",
                    title: "由 JS 动态驱动的真 SwiftUI 组件",
                    subtitle: "这里的 NavigationStack、Form、Toggle、Slider 全都是系统原生 SwiftUI。",
                    children: [
                      { type: "toggle", id: "t1", title: "启用原生毛玻璃加速", boolValue: suiToggle, onChange: "suiToggle" },
                      { type: "slider", id: "s1", title: "WASM 线程配额", doubleValue: suiSlider, minValue: 1, maxValue: 100, onChange: "suiSlider" },
                      { type: "textfield", id: "tf1", placeholder: "输入原生文本…", text: "WebStore Native" }
                    ]
                  },
                  {
                    type: "section",
                    children: [
                      { type: "button", title: "确认并返回 Web 层", icon: "checkmark.circle.fill", style: "prominent", action: "suiDone" }
                    ]
                  }
                ]
              }
            ]
          });
        }
      </script>
    </body>
    </html>
    """#

    private static let pureNativeDemoHTML = #"""
    <!doctype html>
    <html>
    <head><meta charset="utf-8"><title>Native Counter</title></head>
    <body>
    <script>
      let count = 0;
      let turbo = true;

      function renderNative() {
        WebStore.swiftui.render({
          type: "navstack",
          title: "Native Counter",
          children: [
            {
              type: "list",
              children: [
                {
                  type: "section",
                  title: "100% 原生 SwiftUI 渲染（零 HTML DOM）",
                  subtitle: "业务逻辑运行在后台 WebKit JIT 引擎，界面完全由 SwiftUI 实时渲染。",
                  children: [
                    { type: "text", text: "当前计数: " + count, style: "title" },
                    { type: "toggle", id: "turbo", title: "触觉震动反馈", boolValue: turbo, onChange: "toggleTurbo" },
                    { type: "button", title: "点击 +1", icon: "plus.circle.fill", style: "prominent", action: "inc" },
                    { type: "button", title: "归零", icon: "arrow.counterclockwise", color: "red", action: "reset" }
                  ]
                },
                {
                  type: "section",
                  title: "系统原生交互",
                  children: [
                    { type: "button", title: "调起原生 UIAlertController", icon: "bell.fill", action: "showAlert" }
                  ]
                }
              ]
            }
          ]
        });
      }

      WebStore.on("inc", async () => {
        count += 1;
        if (turbo) WebStore.uikit.haptic("light");
        renderNative();
      });

      WebStore.on("reset", async () => {
        count = 0;
        if (turbo) WebStore.uikit.haptic("warning");
        renderNative();
      });

      WebStore.on("toggleTurbo", p => { turbo = p.value; });

      WebStore.on("showAlert", () => {
        WebStore.uikit.alert({
          title: "Pure Native 模式",
          message: "当前计数是 " + count + "，整个界面没有显示任何 HTML 元素！",
          buttons: [{ title: "收到", style: "default" }]
        });
      });

      renderNative();
    </script>
    </body>
    </html>
    """#
}
