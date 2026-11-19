import Cocoa
import FlutterMacOS
import desktop_multi_window

class MainFlutterWindow: NSWindow {
  private var startupChannel: FlutterMethodChannel?
  private var regularFrame: NSRect?
  private var startupScreen: NSScreen?
  private var starting = true
  private var wantsFullScreen = false
  private var transitioning = false
  private var transitionTimeout: DispatchWorkItem?
  private var observers: [NSObjectProtocol] = []

  static func fittedFrame(_ frame: NSRect, within area: NSRect) -> NSRect {
    let width = min(frame.width, area.width)
    let height = min(frame.height, area.height)
    return NSRect(x: min(max(frame.minX, area.minX), area.maxX - width),
      y: min(max(frame.minY, area.minY), area.maxY - height), width: width, height: height)
  }

  private func activeScreen() -> NSScreen? {
    NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
      ?? NSApp.keyWindow?.screen ?? screen ?? NSScreen.main
  }

  private func beginStartup() {
    if !starting {
      if !transitioning && !styleMask.contains(.fullScreen) { regularFrame = frame }
      startupScreen = activeScreen()
    }
    starting = true
    reconcileStartup()
  }

  private func reconcileStartup() {
    if transitioning { return }
    guard let display = NSScreen.screens.first(where: { $0 == startupScreen }) ?? activeScreen() else { return }
    let area = display.visibleFrame
    if !starting {
      minSize = NSSize(width: min(1000, area.width), height: min(680, area.height))
    }
    let fullScreen = styleMask.contains(.fullScreen)
    let targetFullScreen = !starting && wantsFullScreen
    if fullScreen != targetFullScreen {
      transitioning = true
      let timeout = DispatchWorkItem { [weak self] in
        guard let self = self, self.transitioning else { return }
        self.transitioning = false
        // Do not retry a refused native transition or strand the live app.
        self.wantsFullScreen = self.styleMask.contains(.fullScreen)
        if !self.wantsFullScreen { self.reconcileStartup() }
      }
      transitionTimeout = timeout
      DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timeout)
      toggleFullScreen(nil)
      return
    }
    if fullScreen { return }
    if starting {
      minSize = NSSize(width: min(280, area.width), height: min(240, area.height))
      backgroundColor = NSColor(srgbRed: 6 / 255, green: 27 / 255, blue: 53 / 255, alpha: 1)
      let size = frameRect(forContentRect: NSRect(x: 0, y: 0, width: 642, height: 396)).size
      let target = NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
        width: size.width, height: size.height)
      setFrame(Self.fittedFrame(target, within: area), display: true)
    } else {
      // Restore the existing regular window, retaining the POS's usable minimum.
      minSize = NSSize(width: min(1000, area.width), height: min(680, area.height))
      let saved = regularFrame ?? frame
      let size = NSSize(width: max(minSize.width, saved.width), height: max(minSize.height, saved.height))
      let target = NSRect(origin: saved.origin, size: size)
      setFrame(Self.fittedFrame(target, within: area), display: true)
    }
  }

  deinit {
    transitionTimeout?.cancel()
    observers.forEach { NotificationCenter.default.removeObserver($0) }
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    BuildIdentityPlugin.register(with: flutterViewController.registrar(forPlugin: "BuildIdentityPlugin"))
    CloudPaidDevicePlugin.register(with: flutterViewController.registrar(forPlugin: "CloudPaidDevicePlugin"))
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let startup = FlutterMethodChannel(name: "technology.cave.restaurants/startup",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    startupChannel = startup
    startup.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      switch call.method {
      case "begin": self.beginStartup(); result(nil)
      case "finish":
        self.wantsFullScreen = (call.arguments as? [String: Any])?["fullScreen"] as? Bool ?? false
        self.starting = false
        self.reconcileStartup()
        result(nil)
      case "state":
        func rect(_ r: NSRect) -> [Double] { [r.minX, r.minY, r.width, r.height] }
        result(["frame": rect(self.frame), "content": rect(self.contentRect(forFrameRect: self.frame)),
          "workArea": rect(self.screen?.visibleFrame ?? self.frame),
          "starting": self.starting, "transitioning": self.transitioning,
          "fullScreen": self.styleMask.contains(.fullScreen)])
      default: result(FlutterMethodNotImplemented)
      }
    }
    regularFrame = frame
    startupScreen = activeScreen()
    for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: self, queue: .main) { [weak self] _ in
        guard let self = self, self.transitioning else { return }
        self.transitioning = false
        self.transitionTimeout?.cancel()
        self.reconcileStartup()
      })
    }
    beginStartup()

    // The customer display is a second window with its own engine: it gets the
    // same plugins (window_manager, ...).
    FlutterMultiWindowPlugin.setOnWindowCreatedCallback { controller in
      BuildIdentityPlugin.register(with: controller.registrar(forPlugin: "BuildIdentityPlugin"))
      RegisterGeneratedPlugins(registry: controller)
    }

    super.awakeFromNib()
  }
}

// Registered in every engine, including customer/kitchen secondary windows.
// Registrar owns the delegate/channel lifecycle; no global engine retention.
private class BuildIdentityPlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "technology.cave.restaurants/build_identity",
      binaryMessenger: registrar.messenger)
    registrar.addMethodCallDelegate(BuildIdentityPlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "betaSupportCandidate" {
      guard Bundle.main.bundleIdentifier == "technology.cave.restaurants.beta",
        let base = NSSearchPathForDirectoriesInDomains(.applicationSupportDirectory, .userDomainMask, true).first else {
        result(FlutterError(code: "BETA_SUPPORT_IDENTITY_UNAVAILABLE", message: nil, details: nil))
        return
      }
      // Same noncreating Foundation lookup as pinned path_provider_foundation.
      result(URL(fileURLWithPath: base).appendingPathComponent("technology.cave.restaurants.beta").path)
      return
    }
    guard call.method == "identity" else {
      result(FlutterMethodNotImplemented)
      return
    }
    // Immutable local bundle metadata only. No path, keychain or network read.
    let bundle = Bundle.main
    result([
      "appId": bundle.bundleIdentifier ?? "",
      "appName": (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
        ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "",
      "appVersion": (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "",
      "appBuild": (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
    ])
  }
}
