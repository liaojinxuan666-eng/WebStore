import Foundation

/// Injected into every WebStore app at document start.
/// Exposes Promise-based APIs for real UIKit, declarative SwiftUI, filesystem,
/// haptics, biometrics, and CORS-free native networking.
public enum WebStoreSDKScript {
    public static let source: String = #"""
    (function() {
      if (window.WebStore) return;

      let _seq = 1;
      const _pending = new Map();
      const _eventHandlers = new Map();

      function _invoke(namespace, method, params) {
        return new Promise((resolve, reject) => {
          const id = "ws_" + (_seq++);
          _pending.set(id, { resolve, reject });
          window.webkit.messageHandlers.webstore.postMessage({
            id: id,
            namespace: namespace,
            method: method,
            params: params || {}
          });
        });
      }

      window.__webstore_resolve = function(id, result) {
        const entry = _pending.get(id);
        if (!entry) return;
        _pending.delete(id);
        entry.resolve(result);
      };

      window.__webstore_reject = function(id, message) {
        const entry = _pending.get(id);
        if (!entry) return;
        _pending.delete(id);
        entry.reject(new Error(message || "WebStore native error"));
      };

      window.__webstore_dispatchEvent = function(eventName, payload) {
        const handler = _eventHandlers.get(eventName);
        if (typeof handler === "function") {
          try { handler(payload || {}); } catch (err) { console.error("[WebStore Event Error]", err); }
        }
        window.dispatchEvent(new CustomEvent("webstore:" + eventName, { detail: payload || {} }));
      };

      window.WebStore = {
        version: "1.0.0",

        on(eventName, callback) {
          _eventHandlers.set(eventName, callback);
          return () => _eventHandlers.delete(eventName);
        },

        // Real UIKit native controls & system frameworks
        uikit: {
          alert(opts) { return _invoke("uikit", "alert", opts); },
          actionSheet(opts) { return _invoke("uikit", "actionSheet", opts); },
          share(opts) { return _invoke("uikit", "share", opts); },
          haptic(style) { return _invoke("uikit", "haptic", { style: style || "medium" }); },
          pickFile(opts) { return _invoke("uikit", "pickFile", opts || {}); },
          pickPhoto() { return _invoke("uikit", "pickPhoto", {}); },
          openSafari(url) { return _invoke("uikit", "openSafari", { url: url }); },
          biometrics(reason) { return _invoke("uikit", "biometrics", { reason: reason || "验证身份以继续" }); },
          clipboardSet(text) { return _invoke("uikit", "clipboardSet", { text: String(text) }); },
          clipboardGet() { return _invoke("uikit", "clipboardGet", {}); },
          deviceInfo() { return _invoke("uikit", "deviceInfo", {}); }
        },

        // Real declarative SwiftUI rendering engine
        swiftui: {
          render(tree) { return _invoke("swiftui", "render", { tree: tree }); },
          presentSheet(tree) { return _invoke("swiftui", "presentSheet", { tree: tree }); },
          dismissSheet() { return _invoke("swiftui", "dismissSheet", {}); }
        },

        // Per-app sandboxed filesystem
        fs: {
          writeText(path, content) { return _invoke("fs", "writeText", { path, content }); },
          readText(path) { return _invoke("fs", "readText", { path }); },
          list(path) { return _invoke("fs", "list", { path: path || "" }); },
          remove(path) { return _invoke("fs", "remove", { path }); }
        },

        // CORS-free native URLSession HTTP fetch
        net: {
          fetch(url, opts) { return _invoke("net", "fetch", Object.assign({ url }, opts || {})); }
        },

        // App lifecycle
        system: {
          closeApp() { return _invoke("system", "closeApp", {}); }
        }
      };

      window.dispatchEvent(new Event("WebStoreReady"));
    })();
    """#
}
