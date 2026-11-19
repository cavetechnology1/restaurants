import Foundation
import FlutterMacOS

// Main engine only. Registration reads no Keychain/files/clock/network. Dart's
// closed build policy never invokes this channel in default/beta/offline builds.
final class CloudPaidDevicePlugin: NSObject, FlutterPlugin {
  private let store: CloudPaidNativeStore
  init(product: String) {
    store = CloudPaidNativeStore(product: product, bundle: Bundle.main.bundleIdentifier ?? "")
  }
  static func register(with registrar: FlutterPluginRegistrar) {
    let product = "restaurants"
    let channel = FlutterMethodChannel(name: "technology.cave.\(product)/cloud_paid_device", binaryMessenger: registrar.messenger)
    registrar.addMethodCallDelegate(CloudPaidDevicePlugin(product: product), channel: channel)
  }
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let allowed: Set<String> = ["prepare", "read", "readActive", "clock", "sign", "compareAndSwap", "prepareOperation", "finishOperation", "pause"]
    guard allowed.contains(call.method) else { result(FlutterMethodNotImplemented); return }
    DispatchQueue.global(qos: .userInitiated).async { [store] in
      do {
        let value = try store.execute(call.method, arguments: call.arguments)
        DispatchQueue.main.async { result(value) }
      } catch {
        // Fixed nonsecret diagnostics. Missing custody is never repaired/reset.
        let code = error is CloudPaidCustodyError ? "PAID_CUSTODY_UNAVAILABLE" : "PAID_CUSTODY_FAILED"
        DispatchQueue.main.async { result(FlutterError(code: code, message: "Paid access requires a fresh verified Cloud delivery or custody review. Free offline work remains available.", details: nil)) }
      }
    }
  }
}
