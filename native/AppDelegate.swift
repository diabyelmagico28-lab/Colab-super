import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let browser = engineBridge.pluginRegistry.registrar(forPlugin: "ProfileBrowser") {
      browser.register(ProfileBrowserFactory(browser.messenger()), withId: "colab_super/page")
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SessionVault") {
      let channel = FlutterMethodChannel(name: "colab_super/vault", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler(SessionVault.handle)
    }
  }
}

import Security

private enum SessionVault {
  static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let key: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "colabsuper") + ".sessions",
      kSecAttrAccount as String: "hosts.v1"
    ]
    let status: OSStatus
    switch call.method {
    case "read":
      var query = key
      query[kSecReturnData as String] = true
      var output: CFTypeRef?
      status = SecItemCopyMatching(query as CFDictionary, &output)
      if status == errSecItemNotFound { result(nil); return }
      if status == errSecSuccess, let data = output as? Data,
          let text = String(data: data, encoding: .utf8) { result(text); return }
    case "write":
      guard let value = call.arguments as? String else {
        result(FlutterError(code: "invalid", message: nil, details: nil)); return
      }
      let fields: [String: Any] = [
        kSecValueData as String: Data(value.utf8),
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      ]
      let update = SecItemUpdate(key as CFDictionary, fields as CFDictionary)
      status = update == errSecItemNotFound
        ? SecItemAdd(key.merging(fields) { _, new in new } as CFDictionary, nil) : update
      if status == errSecSuccess { result(nil); return }
    case "clear":
      status = SecItemDelete(key as CFDictionary)
      if status == errSecSuccess || status == errSecItemNotFound { result(nil); return }
    default:
      result(FlutterMethodNotImplemented); return
    }
    result(FlutterError(code: "keychain", message: "Keychain unavailable", details: status))
  }
}

import WebKit
import SafariServices

// Stable partition identifiers. Neither a tunnel URL nor a runtime name selects a store.
private let partitions = [
  "browser-chat": "4121D9EF-62F6-4C64-A38D-B28D30F0539C",
  "browser-isolated-1": "29765268-98E8-49B9-B534-1CAFB3A178C2",
  "browser-isolated-2": "CCD487D9-9208-4D7A-8FAA-B025852BA58B"
]

private func browserError(_ code: String) -> FlutterError {
  FlutterError(code: code, message: nil, details: nil)
}

private func safePage(_ url: URL) -> Bool {
  guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
        !host.isEmpty, url.user == nil, url.password == nil else { return false }
  let domain = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
  return domain != "accounts.google.com" && !domain.hasSuffix(".accounts.google.com")
}

private final class ProfileBrowserFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  private var clearing = Set<UUID>()
  private var active = [UUID: NSHashTable<ProfilePage>]()
  init(_ messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
    let control = FlutterMethodChannel(name: "colab_super/browser", binaryMessenger: messenger)
    control.setMethodCallHandler { [weak self] call, reply in
      guard let self = self else { reply(browserError("closed")); return }
      if call.method == "safari" {
        let sites = ["colab": "https://colab.research.google.com/",
                     "kaggle": "https://www.kaggle.com/code",
                     "chat": "https://www.google.com/"]
        guard let key = call.arguments as? String, let site = sites[key],
              let url = URL(string: site) else { reply(browserError("invalid")); return }
        // Safari's UI is presented inside the app. It is outside the isolated stores.
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .filter { $0.activationState == .foregroundActive }
          .flatMap { $0.windows }.filter { $0.isKeyWindow }
        guard windows.count == 1, let root = windows.first?.rootViewController,
              root.presentedViewController == nil, root.viewIfLoaded?.window != nil else {
          reply(browserError("busy"))
          return
        }
        let safari = SFSafariViewController(url: url)
        root.present(safari, animated: true) { reply(true) }
        return
      }
      guard #available(iOS 17.0, *) else { reply(browserError("unsupported")); return }
      guard let profile = call.arguments as? String, let raw = partitions[profile],
            let id = UUID(uuidString: raw) else { reply(browserError("invalid")); return }
      guard !self.clearing.contains(id) else { reply(browserError("busy")); return }
      switch call.method {
      case "available": reply(true)
      case "clear":
        guard self.active[id]?.allObjects.isEmpty != false else { reply(browserError("busy")); return }
        self.clearing.insert(id)
        Task { @MainActor in
          defer { self.clearing.remove(id) }
          do {
            let identifiers = await WKWebsiteDataStore.allDataStoreIdentifiers
            if identifiers.contains(id) { try await WKWebsiteDataStore.remove(forIdentifier: id) }
            let remaining = await WKWebsiteDataStore.allDataStoreIdentifiers
            guard !remaining.contains(id) else { reply(browserError("clear_failed")); return }
            reply(true)
          } catch { reply(browserError("clear_failed")) }
        }
      default: reply(FlutterMethodNotImplemented)
      }
    }
  }
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }
  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    guard #available(iOS 17.0, *), let profile = args as? String,
          let raw = partitions[profile], let id = UUID(uuidString: raw),
          !clearing.contains(id) else { return BlockedPage() }
    let page = ProfilePage(frame, viewId, id, messenger)
    let pages = active[id] ?? NSHashTable<ProfilePage>.weakObjects()
    pages.add(page)
    active[id] = pages
    return page
  }
}

private final class BlockedPage: NSObject, FlutterPlatformView {
  func view() -> UIView {
    let label = UILabel()
    label.text = "تعذّر فتح المخزن المعزول"
    return label
  }
}

private final class ProfilePage: NSObject, FlutterPlatformView, WKNavigationDelegate {
  private let web: WKWebView
  private var safeReturn: URL?
  private let channel: FlutterMethodChannel
  @available(iOS 17.0, *)
  init(_ frame: CGRect, _ viewId: Int64, _ id: UUID, _ messenger: FlutterBinaryMessenger) {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
    web = WKWebView(frame: frame, configuration: config)
    channel = FlutterMethodChannel(name: "colab_super/tab/\(viewId)", binaryMessenger: messenger)
    super.init()
    web.navigationDelegate = self
    web.allowsBackForwardNavigationGestures = true
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self = self else { reply(browserError("closed")); return }
      let page = self.web
      switch call.method {
      case "load":
        guard let raw = call.arguments as? String, raw.utf8.count <= 4096,
              let url = URL(string: raw), safePage(url) else { reply(browserError("invalid")); return }
        if let host = url.host, ["colab.research.google.com", "www.kaggle.com"].contains(host) {
          self.safeReturn = URL(string: "https://"+host+"/")
        }
        reply(page.load(URLRequest(url: url, timeoutInterval: 30)) != nil)
      case "recover":
        // Never replay a submitted form or an authentication redirect.
        guard let url = self.safeReturn else { reply(false); return }
        reply(page.load(URLRequest(url: url, timeoutInterval: 30)) != nil)
      case "reload": reply(page.reload() != nil)
      case "back": reply(page.goBack() != nil)
      case "forward": reply(page.goForward() != nil)
      case "stop": page.stopLoading(); self.send("stopped"); reply(true)
      default: reply(FlutterMethodNotImplemented)
      }
    }
  }
  func view() -> UIView { web }
  deinit {
    channel.setMethodCallHandler(nil)
    web.navigationDelegate = nil
    web.stopLoading()
  }
  private func send(_ status: String) {
    channel.invokeMethod("state", arguments: [
      "status": status, "host": web.url?.host ?? "", "back": web.canGoBack, "forward": web.canGoForward
    ])
  }
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    guard let url = action.request.url, safePage(url) else {
      if action.targetFrame?.isMainFrame != false { send("blocked") }
      decisionHandler(.cancel)
      return
    }
    if action.targetFrame == nil {
      decisionHandler(.cancel)
      if action.navigationType == .linkActivated { webView.load(action.request) }
      else { send("blocked") }
      return
    }
    decisionHandler(.allow)
  }
  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
      send("http")
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { send("loading") }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    if let url = webView.url, safePage(url), let host = url.host,
       ["colab.research.google.com", "www.kaggle.com"].contains(host),
       url.query == nil, url.fragment == nil, url.port == nil,
       url.path.range(of: "^/(drive/[a-zA-Z0-9_-]+|code(/[a-zA-Z0-9_-]+){0,2})?/?$", options: .regularExpression) != nil {
      safeReturn = url
    }
    send("ready")
  }
  private func failed(_ error: Error) {
    let e = error as NSError
    if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
    send(e.domain == NSURLErrorDomain && e.code == NSURLErrorTimedOut ? "timeout" : "failed")
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { send("terminated") }
}
