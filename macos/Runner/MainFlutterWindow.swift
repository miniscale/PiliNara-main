import Cocoa
import FlutterMacOS
import UserNotifications

class MainFlutterWindow: NSWindow {
  private var lotteryNotifications: LotteryNotifications?

  private func applyOpaqueWindowAppearance() {
    // 恢复系统默认的不透明窗口背景
    self.isOpaque = true
    self.backgroundColor = .windowBackgroundColor

    // 正常显示标题栏时禁用透明效果
    if self.titleVisibility == .visible {
      self.titlebarAppearsTransparent = false
      self.styleMask.remove(.fullSizeContentView)
    }
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController.init()
    // 先不显示窗口
    self.isReleasedWhenClosed = false
    self.contentViewController = flutterViewController
    self.setFrame(self.frame, display: true)

    applyOpaqueWindowAppearance()

    RegisterGeneratedPlugins(registry: flutterViewController)
    lotteryNotifications = LotteryNotifications(
      messenger: flutterViewController.engine.binaryMessenger, window: self)

    // 监听首帧渲染完成再显示窗口
    NotificationCenter.default.addObserver(
      forName: NSNotification.Name("io.flutter.embedding.engine.firstFrame"),
      object: flutterViewController.engine, queue: .main
    ) { [weak self] _ in
      guard let self else { return }
      // window_manager 配置完成后恢复不透明样式
      self.applyOpaqueWindowAppearance()
      self.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    }
    // 不在这里调用 makeKeyAndOrderFront
    super.awakeFromNib()
  }
}

/// Local delivery only. No notification response handler changes participation state.
private final class LotteryNotifications: NSObject, UNUserNotificationCenterDelegate {
  private let channel: FlutterMethodChannel
  private let center = UNUserNotificationCenter.current()
  private weak var window: NSWindow?
  private static let marker = "pilinara.lottery.notification"

  init(messenger: FlutterBinaryMessenger, window: NSWindow) {
    self.window = window
    channel = FlutterMethodChannel(
      name: "com.example.pilinara/lottery_notifications", binaryMessenger: messenger)
    super.init()
    // Never displace a plugin's delegate. Existing delegates own foreground policy.
    if center.delegate == nil { center.delegate = self }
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

  private var isActive: Bool {
    guard let window = window else { return false }
    return NSApp.isActive && window.isVisible && !window.isMiniaturized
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
      guard isActive else { result(false); return }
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
      guard isActive else { result("cancelled"); return }
      center.getNotificationSettings { [weak self] settings in
        DispatchQueue.main.async { [weak self] in
          guard let self = self else { result("cancelled"); return }
          // Recheck lifecycle and the freshly read permission on the main thread.
          guard self.isActive else { result("cancelled"); return }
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

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    // Installed only in an empty delegate slot; do not present unrelated notifications.
    completionHandler(notification.request.content.userInfo[Self.marker] as? Bool == true ? [.alert, .sound] : [])
  }
}
