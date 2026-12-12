import Foundation
import UIKit
import WebKit

/// Hosts a live decrypted ARM64 .ipa inside WebStore:
/// - Dynamically registers guest ObjC subclasses in the real iOS ObjC Runtime
/// - Bridges synchronous WASM Worker FFI calls (objc_msgSend, UIApplicationMain, NSStringFromClass)
/// - Mounts the .ipa's real UIViewController directly onto the screen
@MainActor
public final class IPARuntimeSession: NSObject, ObservableObject, WKScriptMessageHandler {
    public let appID: UUID
    public let manifest: WebAppManifest
    public let bundle: GuestImageBundle

    @Published public var mountedViewController: UIViewController?
    @Published public var logs: [String] = []

    public private(set) var webView: WKWebView!

    private var handleToObj: [UInt64: AnyObject] = [:]
    private var objPtrToHandle: [UInt: UInt64] = [:]
    private var nextHandle: UInt64 = 0x7F00_0001

    private var handleToSel: [UInt64: Selector] = [:]
    private var registeredClassMap: [String: AnyClass] = [:] // guest class name -> runtime Class
    private var classOffsetToClass: [UInt32: AnyClass] = [:]
    private var bindTagToSymbol: [UInt64: String] = [:]
    private var superClassByRuntimeName: [String: AnyClass] = [:]

    public init(appID: UUID, manifest: WebAppManifest, bundle: GuestImageBundle, server: LocalHTTPServer) {
        self.appID = appID
        self.manifest = manifest
        self.bundle = bundle
        super.init()

        // Build bindTag -> symbol map for O(1) lookup
        for (_, sym) in bundle.bindMap {
            _ = sym
        }
        for (hexAddr, sym) in bundle.bindMap {
            if let addr = UInt64(hexAddr.dropFirst(2), radix: 16) {
                bindTagToSymbol[addr] = sym
            }
        }

        // Pre-register all ObjC classes found in __DATA,__objc_classlist
        registerGuestObjCClasses()

        // Create headless WKWebView hosting the SharedArrayBuffer WASM Worker
        let config = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        ucc.add(self, name: "ipaBridge")
        config.userContentController = ucc

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        if #available(iOS 16.4, *) {
            wv.isInspectable = true
        }
        self.webView = wv

        server.startIfNeeded()
        let url = URL(string: "http://127.0.0.1:\(server.portString)/ipa-runtime/index.html?id=\(appID.uuidString)")!
        wv.load(URLRequest(url: url))
    }

    public func teardown() {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "ipaBridge")
        webView.stopLoading()
    }

    private func appendLog(_ text: String) {
        logs.append(text)
        if logs.count > 120 { logs.removeFirst(logs.count - 120) }
    }

    // MARK: - Handle Table

    @discardableResult
    private func registerObject(_ obj: AnyObject) -> UInt64 {
        let ptr = UInt(bitPattern: Unmanaged.passUnretained(obj).toOpaque())
        if let existing = objPtrToHandle[ptr] { return existing }
        let h = nextHandle
        nextHandle += 1
        handleToObj[h] = obj
        objPtrToHandle[ptr] = h
        return h
    }

    private func resolveObject(_ raw: UInt64) -> AnyObject? {
        if raw == 0 { return nil }
        if let obj = handleToObj[raw] { return obj }

        // Check if raw is a guest __cfstring pointer
        let hexKey = String(format: "0x%x", raw)
        if let str = bundle.cfStrings[hexKey] {
            return str as NSString
        }

        // Check if raw is a guest ObjC class address
        if let cls = classOffsetToClass[UInt32(truncatingIfNeeded: raw)] {
            return cls
        }

        // Check if raw is a bound class symbol
        if let sym = bundle.bindMap[hexKey], sym.hasPrefix("_OBJC_CLASS_$_") {
            let clsName = String(sym.dropFirst("_OBJC_CLASS_$_".count))
            return NSClassFromString(clsName)
        }
        return nil
    }

    private func resolveSelector(_ raw: UInt64) -> Selector? {
        if raw == 0 { return nil }
        if let sel = handleToSel[raw] { return sel }
        let hexKey = String(format: "0x%x", raw)
        if let selName = bundle.selRefs[hexKey] {
            return NSSelectorFromString(selName)
        }
        return nil
    }

    // MARK: - Dynamic ObjC Subclass Registration

    private func registerGuestObjCClasses() {
        let suffix = appID.uuidString.prefix(6)
        for gClass in bundle.objcClasses {
            let runtimeName = "WS_\(gClass.name)_\(suffix)"
            guard let cls = WSObjCTrampoline.registerGuestClassNamed(runtimeName, superClassNamed: gClass.superClassName) else {
                continue
            }
            registeredClassMap[gClass.name] = cls
            classOffsetToClass[gClass.classOffset] = cls
            if let superCls = NSClassFromString(gClass.superClassName) {
                superClassByRuntimeName[runtimeName] = superCls
            }

            for method in gClass.methods {
                let impOffset = method.impOffset
                let selName = method.selector
                _ = WSObjCTrampoline.addMethod(to: cls, selectorName: selName, typeEnc: method.types) { [weak self] selfObj, _, arg0, arg1 in
                    Task { @MainActor in
                        guard let self else { return }
                        let selfHandle = self.registerObject(selfObj)
                        self.appendLog("← UIKit 回调 [\(gClass.name) \(selName)] -> WASM 0x\(String(impOffset, radix: 16))")
                        let js = "window.__ipa_invokeGuestMethod(\(impOffset), '\(selfHandle)', '\(arg0)', '\(arg1)');"
                        self.webView.evaluateJavaScript(js, completionHandler: nil)
                    }
                }
            }
            appendLog("已向宿主 ObjC Runtime 注册类: \(gClass.name) : \(gClass.superClassName) (\(gClass.methods.count) 方法)")
        }
    }

    // MARK: - WKScriptMessageHandler (Synchronous FFI from WASM Worker)

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        if type == "log", let msg = body["message"] as? String {
            appendLog(msg)
            return
        }

        guard type == "ffi",
              let symbol = body["symbol"] as? String,
              let xStrs = body["xArgs"] as? [String],
              let dArgs = body["dArgs"] as? [Double] else { return }

        let xArgs = xStrs.map { UInt64($0) ?? 0 }
        let cstrs = body["cstrs"] as? [String: String] ?? [:]

        handleFFI(symbol: symbol, xArgs: xArgs, dArgs: dArgs, cstrs: cstrs)
    }

    private func handleFFI(symbol: String, xArgs: [UInt64], dArgs: [Double], cstrs: [String: String]) {
        // 1. Hook UIApplicationMain -> instantiate guest AppDelegate & mount rootViewController
        if symbol == "_UIApplicationMain" {
            let delegateNameObj = resolveObject(xArgs[3]) as? NSString
            let delegateName = (delegateNameObj as String?) ?? ""
            appendLog("→ 拦截 UIApplicationMain(delegate=\(delegateName))")
            if let delegateCls = registeredClassMap[delegateName] ?? NSClassFromString(delegateName),
               let nsCls = delegateCls as? NSObject.Type {
                let delegateObj = nsCls.init()
                _ = registerObject(delegateObj)
                let sel = NSSelectorFromString("application:didFinishLaunchingWithOptions:")
                if delegateObj.responds(to: sel) {
                    _ = delegateObj.perform(sel, with: UIApplication.shared, with: nil)
                }
            }
            replyToWorker(x0: 0)
            return
        }

        // 2. NSStringFromClass
        if symbol == "_NSStringFromClass" {
            if let cls = resolveObject(xArgs[0]) as? AnyClass {
                let name = NSStringFromClass(cls) as NSString
                replyToWorker(x0: registerObject(name))
                return
            }
            replyToWorker(x0: 0)
            return
        }

        // 3. objc_alloc / objc_alloc_init / objc_opt_new
        if symbol == "_objc_alloc" || symbol == "_objc_alloc_init" || symbol == "_objc_opt_new" {
            if let cls = resolveObject(xArgs[0]) as? NSObject.Type {
                let instance = cls.init()
                replyToWorker(x0: registerObject(instance))
                return
            }
            replyToWorker(x0: 0)
            return
        }

        // 4. objc_msgSend / objc_msgSendSuper2 / _objc_msgSend$<selector>
        if symbol == "_objc_msgSend" || symbol == "_objc_msgSendSuper2" || symbol.hasPrefix("_objc_msgSend$") {
            let isSuper = (symbol == "_objc_msgSendSuper2")
            var target: AnyObject?
            var sel: Selector?
            var argOffset = 2

            if symbol.hasPrefix("_objc_msgSend$") {
                let selName = String(symbol.dropFirst("_objc_msgSend$".count))
                target = resolveObject(xArgs[0])
                sel = NSSelectorFromString(selName)
                argOffset = 1
            } else {
                target = resolveObject(xArgs[0])
                sel = resolveSelector(xArgs[1])
                if sel == nil, let selStr = cstrs["1"], !selStr.isEmpty {
                    sel = NSSelectorFromString(selStr)
                }
                argOffset = 2
            }

            // Intercept UIWindow.setRootViewController: so it mounts into WebStore's screen!
            if let sel, NSStringFromSelector(sel) == "setRootViewController:",
               let vc = resolveObject(xArgs[argOffset]) as? UIViewController {
                appendLog("→ 挂载真实 UIViewController: \(type(of: vc))")
                self.mountedViewController = vc
                replyToWorker(x0: 0)
                return
            }
            if let sel, NSStringFromSelector(sel) == "makeKeyAndVisible" {
                replyToWorker(x0: 0)
                return
            }

            guard let target, let sel else {
                replyToWorker(x0: 0)
                return
            }

            var gpArgs = [UInt64](repeating: 0, count: 8)
            for i in 0..<(8 - argOffset) {
                gpArgs[i] = xArgs[argOffset + i]
            }
            var fpArgs = dArgs
            while fpArgs.count < 8 { fpArgs.append(0) }

            let runtimeName = NSStringFromClass(type(of: target))
            let superCls = superClassByRuntimeName[runtimeName]

            let result = WSObjCTrampoline.invokeTarget(
                target,
                selector: sel,
                isSuperMsg: isSuper,
                superClass: superCls,
                gpArgs: gpArgs,
                fpArgs: fpArgs,
                objectResolver: { [weak self] h in self?.resolveObject(h) },
                selectorResolver: { [weak self] h in self?.resolveSelector(h) },
                cStringResolver: { _ in nil }
            )

            if !result.ok, let err = result.errorMessage {
                appendLog("⚠️ \(err)")
            }

            if result.returnsObject, let obj = result.objectValue {
                let h = registerObject(obj as AnyObject)
                replyToWorker(x0: h, d0: result.d0, d1: result.d1, d2: result.d2, d3: result.d3)
            } else {
                replyToWorker(x0: result.x0, d0: result.d0, d1: result.d1, d2: result.d2, d3: result.d3)
            }
            return
        }

        // Unhandled symbol: log & return 0
        appendLog("stub: \(symbol)")
        replyToWorker(x0: 0)
    }

    private func replyToWorker(x0: UInt64, d0: Double = 0, d1: Double = 0, d2: Double = 0, d3: Double = 0) {
        let js = "window.__ipa_bridge_reply('\(x0)', \(d0), \(d1), \(d2), \(d3));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
}
