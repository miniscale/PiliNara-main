import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var lotteryNotifications: LotteryNotifications?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    application.applicationSupportsShakeToEdit = false // Disable shake to undo
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PipPlugin") {
      PipPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LotteryNotifications") {
      lotteryNotifications = LotteryNotifications(messenger: registrar.messenger())
      // Reuse the app delegate's plugin forwarding; never displace another delegate.
      let center = UNUserNotificationCenter.current()
      if center.delegate == nil { center.delegate = self }
    }
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if notification.request.content.userInfo[LotteryNotifications.marker] as? Bool == true {
      completionHandler([.alert, .sound])
    } else {
      super.userNotificationCenter(center, willPresent: notification, withCompletionHandler: completionHandler)
    }
  }
}

/// Local delivery only. No notification response handler changes participation state.
private final class LotteryNotifications: NSObject {
  private let channel: FlutterMethodChannel
  private let center = UNUserNotificationCenter.current()
  fileprivate static let marker = "pilinara.lottery.notification"

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(
      name: "com.example.pilinara/lottery_notifications", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      DispatchQueue.main.async { [weak self] in
        guard let self = self else {
          result(FlutterError(code: "NOTIFICATION_UNAVAILABLE", message: "Notification channel owner was released", details: nil))
          return
        }
        self.handle(call, result: result)
      }
    }
  }

  private static func isReady(_ settings: UNNotificationSettings) -> Bool {
    switch settings.authorizationStatus {
    case .authorized:
      return settings.alertSetting == .enabled
    default:
      return false
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "lotteryNotificationStatus":
      center.getNotificationSettings { settings in
        DispatchQueue.main.async { result(Self.isReady(settings) ? "ready" : "denied") }
      }
    case "lotteryNotificationRequestPermission":
      // This is the only entry point allowed to trigger a system permission prompt.
      guard UIApplication.shared.applicationState == .active else { result(false); return }
      center.requestAuthorization(options: [.alert, .sound]) { granted, error in
        DispatchQueue.main.async {
          if let error = error {
            result(FlutterError(code: "NOTIFICATION_PERMISSION", message: error.localizedDescription, details: nil))
          } else {
            result(granted)
          }
        }
      }
    case "lotteryNotificationShow":
      guard let args = call.arguments as? [String: Any],
        let key = args["key"] as? String, let title = args["title"] as? String,
        let body = args["body"] as? String,
        !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        key.utf16.count <= 250, title.utf16.count <= 200, body.utf16.count <= 2000
      else {
        result(FlutterError(code: "INVALID_ARGUMENTS", message: "Expected nonempty key/title and UTF-16 limits key<=250, title<=200, body<=2000", details: nil))
        return
      }
      guard UIApplication.shared.applicationState == .active else { result("cancelled"); return }
      center.getNotificationSettings { [weak self] settings in
        DispatchQueue.main.async { [weak self] in
          guard let self = self else { result("cancelled"); return }
          // Recheck lifecycle and the freshly read permission on the main thread.
          guard UIApplication.shared.applicationState == .active else { result("cancelled"); return }
          guard Self.isReady(settings) else { result("denied"); return }
          let content = UNMutableNotificationContent()
          content.title = title
          content.body = body
          content.sound = .default
          content.userInfo = [Self.marker: true]
          let request = UNNotificationRequest(
            identifier: "pilinara.lottery." + key, content: content, trigger: nil)
          self.center.add(request) { error in
            DispatchQueue.main.async {
              if let error = error {
                result(FlutterError(code: "NOTIFICATION_ADD", message: error.localizedDescription, details: nil))
              } else {
                // A late receipt confirms system acceptance, never visible presentation.
                result("accepted")
              }
            }
          }
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
