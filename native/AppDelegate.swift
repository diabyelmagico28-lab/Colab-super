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
