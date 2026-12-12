# WebStore IPA Runtime (Phase 1)

直接导入解密后的 **ARM64 `.ipa`**，在本地通过 **Mach-O 解析 + `SharedArrayBuffer` Worker AArch64→WASM 执行 + 同步 `Atomics.wait` ObjC/UIKit 双向桥接**，实现无需重签、无需 `dlopen`、自带 WebKit WASM JIT 的真实 UIKit 运行时与无限桌面 Web Clip。

## 架构组件

- `Sources/IPARuntime/MachOParser.swift`：支持 Fat/ARM64 Mach-O 解析、`LC_DYLD_CHAINED_FIXUPS`（rebase + bind 解码）、`__stubs` 符号表、`__cfstring`、`__objc_selrefs` 与 `__objc_classlist`（兼容传统与相对方法表）。
- `Sources/IPARuntime/AArch64WasmRuntimeJS.swift`：运行在 `COOP/COEP` 隔离的 `SharedArrayBuffer` Web Worker 中，支持 ARM64 指令执行与 WASM JIT 加速，并在触发外部符号时通过 `Atomics.wait` 同步阻塞等待宿主 UIKit 返回。
- `Sources/IPARuntime/ObjCTrampoline.h/.m`：基于 `NSInvocation` + `NSMethodSignature` 的通用 `objc_msgSend` 转发器（支持对象、`SEL`、整数、`double`/`CGFloat`、`CGRect`/`CGSize`/`CGPoint`）及 `objc_allocateClassPair` 动态子类注册与反向回调。
- `DemoUIKitApp/`：真实编译的 ARM64 Objective-C + UIKit 测试 `.ipa`，推送到 GitHub 后 Actions 会自动产出 `WebStore.ipa` 与 `DemoUIKitApp.ipa`。
