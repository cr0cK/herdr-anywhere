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
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TerminalPreferences")
    else { return }
    let channel = FlutterMethodChannel(
      name: "herdr_anywhere/terminal",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      let defaults = UserDefaults.standard
      switch call.method {
      case "readSize":
        result(defaults.object(forKey: "terminalTextSize"))
      case "writeSize":
        guard let size = call.arguments as? Int, [11, 13, 15].contains(size) else {
          result(FlutterError(code: "invalid_size", message: "Invalid terminal text size", details: nil))
          return
        }
        defaults.set(size, forKey: "terminalTextSize")
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
