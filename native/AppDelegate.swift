import Flutter
import UIKit
import UserNotifications
import AVFoundation
import VisionKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let taskPresenter = TaskNoticePresenter()
  private let extensionPicker = ExtensionFilePicker()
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
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ExtensionFilePicker") {
      let channel = FlutterMethodChannel(name: "colab_super/extension_file", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { [weak self] call, result in
        guard call.method == "pick" else { result(FlutterMethodNotImplemented); return }
        DispatchQueue.main.async {
          guard let self = self else { result(nil); return }
          self.extensionPicker.pick(result)
        }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TaskNotices") {
      let channel = FlutterMethodChannel(name: "colab_super/notices", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { [weak self] call, result in
        guard let self = self else { result(false); return }
        let center = UNUserNotificationCenter.current()
        switch call.method {
        case "request":
          center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
            DispatchQueue.main.async {
              if allowed { center.delegate = self.taskPresenter }
              result(allowed)
            }
          }
        case "show":
          guard let arguments = call.arguments as? [String: Any], let id = arguments["id"] as? Int,
                let kind = arguments["kind"] as? String,
                let message = ["completed": "انتهت المهمة", "failed": "تعذّرت المهمة", "interrupted": "انقطع الاتصال بالمهمة"][kind]
          else { result(false); return }
          center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
              DispatchQueue.main.async { result(false) }; return
            }
            let content = UNMutableNotificationContent()
            content.title = "Colab Super"
            content.body = message
            content.sound = .default
            let request = UNNotificationRequest(identifier: "colab-task-\(id)", content: content, trigger: nil)
            center.add(request) { error in DispatchQueue.main.async { result(error == nil) } }
          }
        default: result(FlutterMethodNotImplemented)
        }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SessionVault") {
      let channel = FlutterMethodChannel(name: "colab_super/vault", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler(SessionVault.handle)
    }
  }
}

// File selection only: the bundle is transferred to the selected server, never executed on iOS.
@MainActor
private final class ExtensionFilePicker: NSObject, UIDocumentPickerDelegate {
  private var completion: FlutterResult?
  private let maximum = 8 * 1024 * 1024

  @MainActor func pick(_ reply: @escaping FlutterResult) {
    guard #available(iOS 14.0, *) else {
      reply(FlutterError(code: "unavailable", message: nil, details: nil)); return
    }
    guard completion == nil else {
      reply(FlutterError(code: "busy", message: nil, details: nil)); return
    }
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive }
      .flatMap { $0.windows }.filter { $0.isKeyWindow }
    guard windows.count == 1, let root = windows.first?.rootViewController,
          root.viewIfLoaded?.window != nil, root.presentedViewController == nil else {
      reply(FlutterError(code: "unavailable", message: nil, details: nil)); return
    }
    completion = reply
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: false)
    picker.allowsMultipleSelection = false
    picker.delegate = self
    root.present(picker, animated: true)
  }

  @MainActor private func finish(_ value: Any?) {
    guard let reply = completion else { return }
    completion = nil
    reply(value)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish(nil)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard urls.count == 1, let url = urls.first,
          url.isFileURL, url.pathExtension.lowercased() == "mcpb" else {
      finish(FlutterError(code: "invalid_bundle_file", message: nil, details: nil)); return
    }
    let maximum = self.maximum
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard #available(iOS 14.0, *) else {
        DispatchQueue.main.async { self?.finish(FlutterError(code: "unavailable", message: nil, details: nil)) }
        return
      }
      let access = url.startAccessingSecurityScopedResource()
      defer { if access { url.stopAccessingSecurityScopedResource() } }
      do {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size > 0, size <= maximum else {
          DispatchQueue.main.async { self?.finish(FlutterError(code: "invalid_bundle_size", message: nil, details: nil)) }
          return
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var bytes = Data()
        while let block = try file.read(upToCount: min(32768, maximum + 1 - bytes.count)), !block.isEmpty {
          bytes.append(block)
          if bytes.count > maximum { break }
        }
        if bytes.count != size || bytes.count > maximum {
          DispatchQueue.main.async { self?.finish(FlutterError(code: "invalid_bundle_size", message: nil, details: nil)) }
        } else {
          let result = FlutterStandardTypedData(bytes: bytes)
          DispatchQueue.main.async { self?.finish(result) }
        }
      } catch {
        DispatchQueue.main.async { self?.finish(FlutterError(code: "invalid_bundle_file", message: nil, details: nil)) }
      }
    }
  }
}

private final class TaskNoticePresenter: NSObject, UNUserNotificationCenterDelegate {
  func userNotificationCenter(_ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    if #available(iOS 14.0, *) { completionHandler([.banner, .list, .sound]) }
    else { completionHandler([.alert, .sound]) }
  }
}

import Security

private enum SessionVault {
  static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let parts = call.method.split(separator: ".", omittingEmptySubsequences: false)
    let owner: String
    if parts.count == 1 {
      owner = ""
    } else if parts.count == 2 && ["p2", "p3", "p4", "p5"].contains(String(parts[0])) {
      owner = String(parts[0]) + "."
    } else {
      result(FlutterMethodNotImplemented); return
    }
    let key: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "colabsuper") + ".sessions",
      kSecAttrAccount as String: owner + "hosts.v1"
    ]
    let status: OSStatus
    switch String(parts[parts.count - 1]) {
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
  "p2.browser-chat": "F2642BA7-29D7-4988-9DD9-BED2C6CF7330",
  "p2.browser-isolated-1": "574B8DD0-E747-4ADD-8E0E-B80614A3163B",
  "p2.browser-isolated-2": "DAEC594A-02EE-474D-B4DC-26D3F91A4E70",
  "p3.browser-chat": "1E295BA7-5AA2-4F0A-A6BA-826CAFA4DEA4",
  "p3.browser-isolated-1": "A20B4491-B78B-4261-A12E-31ADF30E7782",
  "p3.browser-isolated-2": "C8053BB4-4F60-49D1-859B-E120FFB15819",
  "p4.browser-chat": "841BDD72-D9C5-45A0-8E45-0C8657E8290E",
  "p4.browser-isolated-1": "DCAEABFF-DE6F-40AB-8839-29173E486228",
  "p4.browser-isolated-2": "72478492-3A6B-4CBC-8BAC-8FDA615606A5",
  "p5.browser-chat": "40442E6D-1640-42B9-A342-1FF5B3263917",
  "p5.browser-isolated-1": "9B4B579E-4852-4E88-AA26-F9C32D3E1159",
  "p5.browser-isolated-2": "F4E610E4-F637-4FD3-B8BD-5D604FB12A54",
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

// Separate device-only Keychain records for browser return routes. Neither
// runtime connection credentials nor arbitrary browsing history enter this vault.
private enum BrowserCheckpoints {
  private struct Entry: Codable {
    let route: String
    let updated: Date
  }
  static func validID(_ raw: String) -> Bool {
    raw.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil &&
      raw.utf8.count == 32
  }
  static func canonical(_ url: URL) -> URL? {
    guard safePage(url), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let host = parts.host?.lowercased(), parts.port == nil else { return nil }
    let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
    guard path.utf8.count <= 1024, !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
      else { return nil }
    let pattern: String
    let origin: String
    if host == "colab.research.google.com" {
      origin = host
      pattern = "^/(?:drive/[a-zA-Z0-9_-]+/?|github/[a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+/blob/[a-zA-Z0-9_-]+/(?:[a-zA-Z0-9_.-]+/)*[a-zA-Z0-9_.-]+[.]ipynb)?$"
    } else if host == "www.kaggle.com" || host == "kaggle.com" {
      origin = "www.kaggle.com"
      pattern = "^/(?:code(?:/[a-zA-Z0-9_-]+/[a-zA-Z0-9_-]+(?:/edit)?)?/?)?$"
    } else { return nil }
    guard path.range(of: pattern, options: .regularExpression) != nil,
          !path.contains("\n"), !path.contains("\r") else { return nil }
    // Reopen only an allow-listed document GET, never the original request,
    // credentials, search query, fragment, form contents or OAuth redirect.
    return URL(string: "https://" + origin + path)
  }
  private static func key(_ partition: UUID) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "colabsuper") + ".browser.routes",
      kSecAttrAccount as String: partition.uuidString
    ]
  }
  private static func read(_ partition: UUID) throws -> [String: Entry] {
    var query = key(partition)
    query[kSecReturnData as String] = true
    var raw: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &raw)
    if status == errSecItemNotFound { return [:] }
    guard status == errSecSuccess, let data = raw as? Data, data.count <= 65536 else {
      throw NSError(domain: "BrowserCheckpoint", code: Int(status))
    }
    let entries = try JSONDecoder().decode([String: Entry].self, from: data)
    guard entries.count <= 32 else { throw NSError(domain: "BrowserCheckpoint", code: 1) }
    return entries
  }
  private static func write(_ partition: UUID, _ entries: [String: Entry]) throws {
    let query = key(partition)
    if entries.isEmpty {
      let status = SecItemDelete(query as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw NSError(domain: "BrowserCheckpoint", code: Int(status))
      }
      return
    }
    let data = try JSONEncoder().encode(entries)
    let fields: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    ]
    let update = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
    let status = update == errSecItemNotFound
      ? SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil) : update
    guard status == errSecSuccess else { throw NSError(domain: "BrowserCheckpoint", code: Int(status)) }
  }
  static func restore(_ partition: UUID, _ tab: String) throws -> URL? {
    guard validID(tab), let entry = try read(partition)[tab],
          let raw = URL(string: entry.route), let route = canonical(raw),
          route.absoluteString == entry.route else { return nil }
    return route
  }
  static func save(_ partition: UUID, _ tab: String, _ url: URL) throws {
    guard validID(tab), let route = canonical(url) else { return }
    var entries = try read(partition)
    if entries[tab]?.route == route.absoluteString { return }
    entries[tab] = Entry(route: route.absoluteString, updated: Date())
    // Limit any crash-orphaned records. Normal explicit tab close removes them.
    for stale in entries.sorted(by: { $0.value.updated < $1.value.updated }).prefix(max(0, entries.count - 32)) {
      entries.removeValue(forKey: stale.key)
    }
    try write(partition, entries)
  }
  static func remove(_ partition: UUID, _ tab: String) throws {
    var entries = try read(partition)
    if entries.removeValue(forKey: tab) != nil { try write(partition, entries) }
  }
  static func clear(_ partition: UUID) throws { try write(partition, [:]) }
}

@available(iOS 16.0, *)
private final class PairQRScannerController: UIViewController, DataScannerViewControllerDelegate {
  private let scanner = DataScannerViewController(
    recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
    recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
    isPinchToZoomEnabled: true, isGuidanceEnabled: true, isHighlightingEnabled: true)
  private var completion: FlutterResult?
  init(completion: @escaping FlutterResult) {
    self.completion = completion
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { return nil }
  override func viewDidLoad() {
    super.viewDidLoad()
    title = "مسح رمز الربط المؤقت"
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: "إلغاء", style: .plain, target: self, action: #selector(cancelScan))
    addChild(scanner)
    scanner.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scanner.view)
    NSLayoutConstraint.activate([
      scanner.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scanner.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      scanner.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scanner.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)])
    scanner.didMove(toParent: self)
    scanner.delegate = self
  }
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    do { try scanner.startScanning() } catch { finish(browserError("camera_unavailable")) }
  }
  override func viewWillDisappear(_ animated: Bool) {
    scanner.stopScanning()
    super.viewWillDisappear(animated)
  }
  @objc private func cancelScan() { finish(nil) }
  private func finish(_ value: Any?) {
    guard let reply = completion else { return }
    completion = nil
    scanner.stopScanning()
    dismiss(animated: true) { reply(value) }
  }
  func dataScanner(_ dataScanner: DataScannerViewController,
                   didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
    for item in addedItems {
      if case .barcode(let barcode) = item, let raw = barcode.payloadStringValue,
         raw.utf8.count <= 4096, raw.hasPrefix("colabsuper://pair#") {
        // Never navigate or persist scanned data here. Flutter validates the
        // grant and asks the user before redemption.
        finish(raw)
        return
      }
    }
  }
  func dataScanner(_ dataScanner: DataScannerViewController,
                   becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
    finish(browserError("camera_unavailable"))
  }
}

private final class ProfileBrowserFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  private var clearing = Set<UUID>()
  private var active = [UUID: NSHashTable<ProfilePage>]()
  private weak var notebookSafari: SFSafariViewController?
  init(_ messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
    let control = FlutterMethodChannel(name: "colab_super/browser", binaryMessenger: messenger)
    control.setMethodCallHandler { [weak self] call, reply in
      guard let self = self else { reply(browserError("closed")); return }
      // Only dismiss the specific notebook controller after the app has
      // validated a pairing link. Never dismiss an isolated browser profile.
      if call.method == "dismissNotebookSafari" {
        guard let safari = self.notebookSafari, safari.presentingViewController != nil else {
          reply(true); return
        }
        self.notebookSafari = nil
        safari.dismiss(animated: true) { reply(true) }
        return
      }
      if call.method == "scanPairingQR" {
        // VisionKit and presentation state must both be accessed on the main actor.
        DispatchQueue.main.async { self.scanPairingQR(reply) }
        return
      }
      if call.method == "safari" {
        let sites = ["colab": "https://colab.research.google.com/",
                     "colab-notebook": "https://colab.research.google.com/github/diabyelmagico28-lab/Colab-super/blob/64b8b40474772915d59857a35370be39394027e7/notebooks/ColabSuper_Compact.ipynb",
                     "kaggle-notebook": "https://raw.githubusercontent.com/diabyelmagico28-lab/Colab-super/64b8b40474772915d59857a35370be39394027e7/notebooks/KaggleSuper_Compact.ipynb",
                     "owned-notebook": "https://raw.githubusercontent.com/diabyelmagico28-lab/Colab-super/64b8b40474772915d59857a35370be39394027e7/notebooks/SelfHosted_QuickConnect.ipynb",
                     "kaggle": "https://www.kaggle.com/code",
                     "kaggle-api-settings": "https://www.kaggle.com/settings/api",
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
        if key == "colab-notebook" || key == "kaggle-notebook" || key == "owned-notebook" || key == "kaggle" {
          self.notebookSafari = safari
        }
        root.present(safari, animated: true) { reply(true) }
        return
      }
      guard #available(iOS 17.0, *) else { reply(browserError("unsupported")); return }
      if call.method == "forgetCheckpoint" {
        guard let args = call.arguments as? [String: String], args.count == 2,
              let profile = args["profile"], profile.contains("browser-isolated-"),
              let raw = partitions[profile], let id = UUID(uuidString: raw),
              let tab = args["checkpoint"], BrowserCheckpoints.validID(tab) else {
          reply(browserError("invalid")); return
        }
        // A closing view may still deliver a navigation callback; disable its
        // checkpoint first so a late didFinish cannot recreate a revoked route.
        self.active[id]?.allObjects.forEach { $0.forgetCheckpoint(tab) }
        do { try BrowserCheckpoints.remove(id, tab); reply(true) }
        catch { reply(browserError("checkpoint_clear")) }
        return
      }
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
            try BrowserCheckpoints.clear(id)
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
  @MainActor
  private func scanPairingQR(_ reply: @escaping FlutterResult) {
    guard #available(iOS 16.0, *), DataScannerViewController.isSupported else {
      reply(browserError("scanner_unavailable")); return
    }
    @MainActor func presentScanner() {
      guard #available(iOS 16.0, *), DataScannerViewController.isAvailable else {
        reply(browserError("camera_unavailable")); return
      }
      let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .filter { $0.activationState == .foregroundActive }
        .flatMap { $0.windows }.filter { $0.isKeyWindow }
      guard windows.count == 1, let root = windows.first?.rootViewController,
            root.presentedViewController == nil, root.viewIfLoaded?.window != nil else {
        reply(browserError("busy")); return
      }
      let nav = UINavigationController(rootViewController: PairQRScannerController(completion: reply))
      nav.modalPresentationStyle = .fullScreen
      root.present(nav, animated: true)
    }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized: presentScanner()
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { allowed in
        DispatchQueue.main.async {
          if allowed { presentScanner() } else { reply(browserError("camera_unavailable")) }
        }
      }
    default: reply(browserError("camera_unavailable"))
    }
  }
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }
  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    guard #available(iOS 17.0, *) else { return BlockedPage() }
    let profile: String
    var checkpoint: String?
    var restore = false
    if let legacy = args as? String {
      profile = legacy
    } else if let values = args as? [String: Any], values.count == 3,
              let name = values["profile"] as? String, name.contains("browser-isolated-"),
              let tab = values["checkpoint"] as? String, BrowserCheckpoints.validID(tab),
              let resume = values["restore"] as? Bool {
      profile = name
      checkpoint = tab
      restore = resume
    } else { return BlockedPage() }
    guard let raw = partitions[profile], let id = UUID(uuidString: raw),
          !clearing.contains(id) else { return BlockedPage() }
    let page = ProfilePage(frame, viewId, id, messenger, checkpoint, restore)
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
  private var document = ""
  private var pageURL: URL?
  @available(iOS 17.0, *)
  private func chatStep(_ args: Any?, _ reply: @escaping FlutterResult) {
    guard let data = args as? [String:String],
          !document.isEmpty, data["document"] == document, !web.isLoading,
          let url = web.url, pageURL == url, safePage(url),
          let host = url.host, host == data["host"],
          let action = data["action"], ["read","click","type","scroll","links","article","sources","explore","abort"].contains(action),
          let value = data["value"], value.utf8.count <= 2048,
          web.window != nil, web.window?.windowScene?.activationState == .foregroundActive,
          !["kaggle.com","colab.research.google.com","accounts.google.com"].contains(where: {
             host.lowercased() == $0 || host.lowercased().hasSuffix("." + $0)
          }) else { reply(browserError("scope")); return }
    let current = document
    let script = """
    if(action==='abort') {delete globalThis.__superTrail;globalThis.__superFetch?.abort();return 'ok';}
    if (document.hidden || location.href !== expected || document.querySelector('input[type=password]')) return null;
    const hidden = e => e.matches('[hidden],[inert],[aria-hidden=true]') ||
      getComputedStyle(e).opacity === '0' || getComputedStyle(e).visibility !== 'visible';
    const shown = e => {
      if (!e.getClientRects().length) return false;
      for (let node=e;node;node=node.parentElement) if (hidden(node)) return false;
      return true;
    };
    const multi=action==='sources'||action==='explore';
    const safeURL = u => {
      const host=u.hostname;
      const external=multi && host.includes('.') && /^[a-z0-9.-]+[.][a-z]{2,}$/.test(host) &&
        !/(^|[.])(local|internal|localhost|home|lan|kaggle[.]com|colab[.]research[.]google[.]com|accounts[.]google[.]com)$/.test(host);
      return (u.origin===location.origin || external) && u.protocol==='https:' && !u.port &&
        !u.username && !u.password && !u.search && !u.hash && u.href!==expected && u.href.length<=480 &&
        /^[/a-zA-Z0-9_.-]+$/.test(u.pathname) &&
        !/(logout|signout|delete|confirm|checkout|billing|login|account|auth|token|admin|session|unsubscribe|reset|payment)/i.test(u.pathname);
    };
    const eligible = e => {
      if (!shown(e) || e.querySelector('input,select,textarea,[contenteditable]') || e.hasAttribute('download') || e.closest('form,[contenteditable]')) return false;
      try {return safeURL(new URL(e.href));}catch{return false;}
    };
    if (action==='links' || action==='article' || multi) {
      const links=[...document.querySelectorAll('a[href]')].slice(0,300).filter(eligible);
      if(action==='links'||action==='sources') {
        delete globalThis.__superTrail;
        const items=new Map();
        for(const e of links) {
          if(!items.has(e.href) && ![...e.querySelectorAll('*')].some(hidden))
            items.set(e.href,e.innerText.trim().slice(0,100));
          if(items.size===10) break;
        }
        return JSON.stringify([...items]);
      }
      if(globalThis.__superFetch) return null;
      if(action==='explore'){
        const state=globalThis.__superTrail;
        const u=new URL(value);
        if(!safeURL(u) || !(links.some(e=>e.href===value) ||
            (state?.document===expected && state.urls.has(value))))return null;
      } else if(!links.some(e=>e.href===value)) return null;
      const controller=new AbortController();
      globalThis.__superFetch=controller;
      const timer=setTimeout(()=>controller.abort(),6000);
      try {
        const res=await fetch(value,{method:'GET',mode:multi?'cors':'same-origin',credentials:'omit',redirect:'error',
          referrerPolicy:'no-referrer',cache:'no-store',signal:controller.signal});
        if(!res.ok || res.url!==value || res.headers.get('Content-Type')?.split(';')[0].trim()!=='text/html' ||
          Number(res.headers.get('Content-Length'))>262144) {await res.body?.cancel();return null;}
        const reader=res.body.getReader(), decoder=new TextDecoder();
        let bytes=0, html='';
        for(;;){
          const part=await reader.read();
          if(part.done)break;
          bytes+=part.value.byteLength;
          if(bytes>262144){await reader.cancel();return null;}
          html+=decoder.decode(part.value,{stream:true});
        }
        if(document.hidden || location.href!==expected || controller.signal.aborted) return null;
        const template=document.createElement('template');
        template.innerHTML=html+decoder.decode();
        const tree=template.content;
        if(tree.querySelector('input[type=password]'))return null;
        tree.querySelectorAll('script,style,link,iframe,noscript,form,nav,header,footer,template,svg,[style],[hidden],[inert],[aria-hidden=true],[contenteditable]').forEach(n=>n.remove());
        const region=tree.querySelector('article,main')||tree;
        const excerpt=[...region.querySelectorAll('h1,h2,h3,p')].slice(0,100).map(n=>n.textContent.trim()).filter(Boolean).join('\\n').slice(0,4000);
        if(!multi)return excerpt;
        const next=new Map();
        for(const a of [...region.querySelectorAll('a[href]')].slice(0,150)){
          let u;
          try{u=new URL(a.getAttribute('href'),value);}catch{continue;}
          if(!a.hasAttribute('download') && safeURL(u) && u.origin===new URL(value).origin &&
              u.href!==value)next.set(u.href,a.textContent.trim().slice(0,100));
          if(next.size===10)break;
        }
        const trail=globalThis.__superTrail;
        if(!trail || trail.document!==expected || trail.urls.size>100)
          globalThis.__superTrail={document:expected,urls:new Set()};
        for(const url of next.keys())globalThis.__superTrail.urls.add(url);
        return JSON.stringify({excerpt,links:[...next]});
      }finally{
        clearTimeout(timer);
        if(globalThis.__superFetch===controller)delete globalThis.__superFetch;
      }
    }
    if (action === 'scroll') {
      const start=window.scrollY;
      window.scrollBy({top:innerHeight*0.75,behavior:'instant'});
      return window.scrollY>start?'ok':null;
    }
    if (action === 'read') {
      const nodes = [...document.querySelectorAll('h1,h2,h3,p,li')].slice(0,500);
      return nodes.filter(e => shown(e) && !e.closest('form,[contenteditable],nav') &&
        ![...e.querySelectorAll('*')].some(hidden) &&
        !e.querySelector('input,textarea,select,[contenteditable]')).map(e=>e.innerText.trim()).filter(Boolean).join('\\n').slice(0,6000);
    }
    if (action === 'type') {
      const inputs=[...document.querySelectorAll('input[type=search]:enabled')].filter(shown);
      if (inputs.length!==1 || inputs[0].readOnly ||
          !['','off','on'].includes(inputs[0].autocomplete) ||
          inputs[0].closest('[contenteditable]')) return null;
      inputs[0].value=value;
      inputs[0].dispatchEvent(new Event('input',{bubbles:true}));
      return inputs[0].value===value ? 'ok':null;
    }
    if (action === 'click') {
      const links=[...document.links].filter(e => eligible(e) && e.href===value && !e.hasAttribute('target'));
      if (links.length!==1) return null;
      links[0].click(); return 'ok';
    }
    return null;
    """
    web.callAsyncJavaScript(script, arguments: ["expected":url.absoluteString,"action":action,"value":value],
                            in: nil, in: .defaultClient) { [weak self] result in
      guard let self = self, self.document == current, self.web.url == url,
            case let .success(raw) = result, let text = raw as? String, !text.isEmpty else {
        reply(browserError("changed")); return
      }
      reply(text)
    }
  }
  private var safeReturn: URL?
  private let partition: UUID
  private var checkpoint: String?
  private var restoreCheckpoint: Bool
  private var checkpointFailed = false
  private var checkpointObservation: NSKeyValueObservation?
  private let channel: FlutterMethodChannel
  func forgetCheckpoint(_ tab: String) {
    if checkpoint == tab { checkpoint = nil; restoreCheckpoint = false }
  }
  @available(iOS 17.0, *)
  init(_ frame: CGRect, _ viewId: Int64, _ id: UUID, _ messenger: FlutterBinaryMessenger,
       _ checkpoint: String?, _ restore: Bool) {
    self.partition = id
    self.checkpoint = checkpoint
    self.restoreCheckpoint = restore
    let config = WKWebViewConfiguration()
    config.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
    web = WKWebView(frame: frame, configuration: config)
    channel = FlutterMethodChannel(name: "colab_super/tab/\(viewId)", binaryMessenger: messenger)
    super.init()
    web.navigationDelegate = self
    web.allowsBackForwardNavigationGestures = true
    if checkpoint != nil {
      // Kaggle and Colab can use same-document History API navigation.
      // Observe visible URL changes in an already rendered document, without
      // running JS, polling, holding a background task or touching a runtime.
      checkpointObservation = web.observe(\.url, options: [.new]) { [weak self] page, _ in
        guard let self = self, let displayed = self.pageURL,
              !page.isLoading, let current = page.url, current.host == displayed.host,
              let route = BrowserCheckpoints.canonical(current) else { return }
        self.recordCheckpoint(route)
      }
    }
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self = self else { reply(browserError("closed")); return }
      let page = self.web
      switch call.method {
      case "chatStep":
        guard #available(iOS 17.0, *), partitions.contains(where: { ($0.key == "browser-chat" || $0.key.hasSuffix(".browser-chat")) && $0.value == id.uuidString }) else {
          reply(browserError("scope")); return
        }
        self.chatStep(call.arguments, reply)
      case "load", "restore":
        guard let raw = call.arguments as? String, raw.utf8.count <= 4096,
              let url = URL(string: raw), safePage(url) else { reply(browserError("invalid")); return }
        var destination = url
        let shouldRestore = call.method == "restore" && self.restoreCheckpoint
        self.restoreCheckpoint = false
        if shouldRestore, let tab = self.checkpoint {
          do {
            if let restored = try BrowserCheckpoints.restore(id, tab) { destination = restored }
          } catch {
            self.checkpointFailed = true
            self.send("failed")
            reply(browserError("checkpoint_read")); return
          }
        }
        if let host = destination.host?.lowercased(),
           ["colab.research.google.com", "www.kaggle.com", "kaggle.com"].contains(host) {
          self.safeReturn = BrowserCheckpoints.canonical(destination) ??
            URL(string: "https://" + host + "/")
        }
        reply(page.load(URLRequest(url: destination, timeoutInterval: 30)) != nil)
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
    checkpointObservation?.invalidate()
    channel.setMethodCallHandler(nil)
    web.navigationDelegate = nil
    web.stopLoading()
  }
  private func send(_ status: String) {
    document = status == "ready" ? UUID().uuidString : ""
    pageURL = status == "ready" ? web.url : nil
    channel.invokeMethod("state", arguments: [
      "document": document,
      "checkpointFailed": checkpointFailed,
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
    if let url = webView.url, let route = BrowserCheckpoints.canonical(url) {
      recordCheckpoint(route)
    }
    send("ready")
  }
  private func recordCheckpoint(_ route: URL) {
    safeReturn = route
    if let tab = checkpoint {
      do {
        try BrowserCheckpoints.save(partition, tab, route)
        checkpointFailed = false
      } catch { checkpointFailed = true }
    }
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
