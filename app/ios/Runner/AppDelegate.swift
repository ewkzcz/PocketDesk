import AudioToolbox
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var deviceChannel: FlutterMethodChannel?
  private var pendingLink: String?
  private var notificationAuthRequested = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    if let url = launchOptions?[.url] as? URL, isPocketDeskURL(url) {
      pendingLink = url.absoluteString
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "pocketdesk/device",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    deviceChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handleDeviceCall(call, result: result)
    }
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if isPocketDeskURL(url) {
      deliverLink(url.absoluteString)
      return true
    }
    return super.application(app, open: url, options: options)
  }

  func handleIncomingURL(_ url: URL) -> Bool {
    guard isPocketDeskURL(url) else { return false }
    deliverLink(url.absoluteString)
    return true
  }

  private func isPocketDeskURL(_ url: URL) -> Bool {
    return url.scheme?.lowercased() == "pocketdesk"
  }

  private func deliverLink(_ link: String) {
    guard !link.isEmpty else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      if let ch = self.deviceChannel {
        ch.invokeMethod("open", arguments: link)
      } else {
        self.pendingLink = link
      }
    }
  }

  private func handleDeviceCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "takeLink":
      let link = pendingLink
      pendingLink = nil
      result(link)

    case "alert":
      let sound = args?["sound"] as? Bool ?? true
      DispatchQueue.main.async {
        if sound {
          AudioServicesPlaySystemSound(1007)
        }
        let gen = UINotificationFeedbackGenerator()
        gen.prepare()
        gen.notificationOccurred(.warning)
        result(nil)
      }

    case "notify":
      guard let id = args?["id"] as? Int,
            let title = args?["title"] as? String,
            let body = args?["body"] as? String else {
        result(nil)
        return
      }
      let count = args?["count"] as? Int ?? 0
      let link = args?["link"] as? String ?? ""
      let urgent = args?["urgent"] as? Bool ?? false
      scheduleNotification(id: id, title: title, body: body, count: count, link: link, urgent: urgent)
      result(nil)

    case "cancelNotify":
      let center = UNUserNotificationCenter.current()
      if let id = args?["id"] as? Int {
        let key = "pd-\(id)"
        center.removeDeliveredNotifications(withIdentifiers: [key])
        center.removePendingNotificationRequests(withIdentifiers: [key])
      } else {
        center.removeAllDeliveredNotifications()
        center.removeAllPendingNotificationRequests()
        clearBadge()
      }
      result(nil)

    case "copyImage":
      guard let path = args?["path"] as? String else {
        result(false)
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let ok: Bool
        if let img = UIImage(contentsOfFile: path) ?? (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap(UIImage.init(data:)) {
          DispatchQueue.main.async {
            UIPasteboard.general.image = img
            result(true)
          }
          return
        } else {
          ok = false
        }
        DispatchQueue.main.async { result(ok) }
      }

    case "clipboardImage":
      DispatchQueue.main.async {
        guard UIPasteboard.general.hasImages, let img = UIPasteboard.general.image else {
          result(nil)
          return
        }
        DispatchQueue.global(qos: .userInitiated).async {
          let path = Self.saveClipboardImage(img)
          DispatchQueue.main.async { result(path) }
        }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func ensureNotificationAuth(_ done: @escaping (Bool) -> Void) {
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { [weak self] settings in
      switch settings.authorizationStatus {
      case .authorized, .provisional, .ephemeral:
        done(true)
      case .notDetermined:
        guard let self, !self.notificationAuthRequested else {
          done(false)
          return
        }
        self.notificationAuthRequested = true
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
          done(granted)
        }
      default:
        done(false)
      }
    }
  }

  private func scheduleNotification(id: Int, title: String, body: String, count: Int, link: String, urgent: Bool) {
    ensureNotificationAuth { granted in
      guard granted else { return }
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = body
      content.sound = .default
      content.badge = NSNumber(value: max(0, count))
      if !link.isEmpty {
        content.userInfo = ["link": link]
      }
      if #available(iOS 15.0, *), urgent {
        content.interruptionLevel = .timeSensitive
      }
      let req = UNNotificationRequest(identifier: "pd-\(id)", content: content, trigger: nil)
      UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
  }

  private func clearBadge() {
    if #available(iOS 16.0, *) {
      UNUserNotificationCenter.current().setBadgeCount(0, withCompletionHandler: nil)
    } else {
      DispatchQueue.main.async {
        UIApplication.shared.applicationIconBadgeNumber = 0
      }
    }
  }

  private static func saveClipboardImage(_ image: UIImage) -> String? {
    guard let data = image.pngData() else { return nil }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("paste", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let ms = Int(Date().timeIntervalSince1970 * 1000)
    let out = dir.appendingPathComponent("粘贴图片-\(ms).png")
    do {
      try data.write(to: out, options: .atomic)
      return out.path
    } catch {
      return nil
    }
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .sound, .badge])
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if let link = response.notification.request.content.userInfo["link"] as? String {
      deliverLink(link)
    }
    completionHandler()
  }
}
