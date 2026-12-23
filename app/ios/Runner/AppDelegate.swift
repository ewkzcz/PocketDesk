import AudioToolbox
import Darwin
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var deviceChannel: FlutterMethodChannel?
  private var networkChannel: FlutterMethodChannel?
  private let lanBypass = LanBypass()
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
    let netChannel = FlutterMethodChannel(
      name: "pocketdesk/network",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    networkChannel = netChannel
    netChannel.setMethodCallHandler { [weak self] call, result in
      self?.lanBypass.handle(call, result: result)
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

  override func applicationWillTerminate(_ application: UIApplication) {
    lanBypass.closeAll()
    super.applicationWillTerminate(application)
  }
}

/**
 * LanBypass：手机开启 VPN 或代理时，把发往私有局域网 IP 的连接通过 IP_BOUND_IF 绑定到物理网卡，绕过 utun 隧道
 */
private final class LanBypass {
  private let ipBoundIf: Int32 = 25
  private let ipv6BoundIf: Int32 = 125
  private let queue = DispatchQueue(label: "com.pocketdesk.lanbypass", attributes: .concurrent)
  private let lock = NSLock()
  private var nextId = 1
  private var tunnels: [Int: TunnelEntry] = [:]

  private struct LanInterface {
    let name: String
    let index: UInt32
    let family: sa_family_t
    let subnetMatch: Bool
    let score: Int
  }

  private final class TunnelEntry {
    private let stateLock = NSLock()
    private var canceled = false
    var listenFd: Int32 = -1
    var localFd: Int32 = -1
    var remoteFd: Int32 = -1

    var isCanceled: Bool {
      stateLock.lock()
      defer { stateLock.unlock() }
      return canceled
    }

    func setRemote(_ fd: Int32) {
      stateLock.lock()
      remoteFd = fd
      let drop = canceled
      stateLock.unlock()
      if drop && fd >= 0 {
        Darwin.shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
      }
    }

    func setListen(_ fd: Int32) {
      stateLock.lock()
      listenFd = fd
      let drop = canceled
      stateLock.unlock()
      if drop && fd >= 0 {
        Darwin.close(fd)
      }
    }

    func takeListen() -> Int32 {
      stateLock.lock()
      defer { stateLock.unlock() }
      let fd = listenFd
      listenFd = -1
      return fd
    }

    func currentRemote() -> Int32 {
      stateLock.lock()
      defer { stateLock.unlock() }
      return remoteFd
    }

    func setLocal(_ fd: Int32) {
      stateLock.lock()
      localFd = fd
      let drop = canceled
      stateLock.unlock()
      if drop && fd >= 0 {
        Darwin.shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
      }
    }

    func closeAll() {
      stateLock.lock()
      canceled = true
      let l = listenFd
      let c = localFd
      let r = remoteFd
      listenFd = -1
      localFd = -1
      remoteFd = -1
      stateLock.unlock()

      if l >= 0 {
        Darwin.close(l)
      }
      if c >= 0 {
        Darwin.shutdown(c, SHUT_RDWR)
        Darwin.close(c)
      }
      if r >= 0 {
        Darwin.shutdown(r, SHUT_RDWR)
        Darwin.close(r)
      }
    }
  }

  /** handle：处理网络状态查询与局域网直连请求 */
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "networkStatus":
      queue.async { [weak self] in
        let status = self?.queryStatus() ?? ["vpn": false, "wifi": false]
        DispatchQueue.main.async { result(status) }
      }

    case "connectLan":
      let args = call.arguments as? [String: Any]
      let host = args?["host"] as? String ?? ""
      let port = args?["port"] as? Int ?? 0
      let timeoutMs = min(max(args?["timeoutMs"] as? Int ?? 4000, 500), 15000)
      if host.isEmpty || port <= 0 || port > 65535 {
        result(nil)
        return
      }
      queue.async { [weak self] in
        let opened = self?.openTunnel(host: host, port: port, timeoutMs: timeoutMs)
        DispatchQueue.main.async { result(opened) }
      }

    case "closeLan":
      let args = call.arguments as? [String: Any]
      if let id = args?["id"] as? Int {
        removeTunnel(id)?.closeAll()
      }
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /** closeAll：清理全部活跃隧道 */
  func closeAll() {
    lock.lock()
    let all = Array(tunnels.values)
    tunnels.removeAll()
    lock.unlock()
    for entry in all {
      entry.closeAll()
    }
  }

  private func nextTunnelId(_ entry: TunnelEntry) -> Int {
    lock.lock()
    defer { lock.unlock() }
    let id = nextId
    nextId += 1
    tunnels[id] = entry
    return id
  }

  private func removeTunnel(_ id: Int) -> TunnelEntry? {
    lock.lock()
    defer { lock.unlock() }
    return tunnels.removeValue(forKey: id)
  }

  /** queryStatus：检测是否有活跃 VPN 隧道与物理局域网网卡 */
  private func queryStatus() -> [String: Bool] {
    let snap = inspectInterfaces(targetV4: nil, targetFamily: nil)
    return ["vpn": snap.vpn, "wifi": !snap.lan.isEmpty]
  }

  /** inspectInterfaces：扫描系统网卡，区分活跃 VPN 隧道与可用的物理局域网网卡 */
  private func inspectInterfaces(targetV4: in_addr?, targetFamily: sa_family_t?) -> (vpn: Bool, lan: [LanInterface]) {
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
      return (false, [])
    }
    defer { freeifaddrs(ifaddr) }

    var vpn = false
    var byIndex: [UInt32: LanInterface] = [:]
    var ptr: UnsafeMutablePointer<ifaddrs>? = first
    while let cur = ptr {
      defer { ptr = cur.pointee.ifa_next }
      guard let addrPtr = cur.pointee.ifa_addr else { continue }
      let flags = Int32(cur.pointee.ifa_flags)
      if (flags & IFF_UP) == 0 || (flags & IFF_RUNNING) == 0 || (flags & IFF_LOOPBACK) != 0 {
        continue
      }
      let name = String(cString: cur.pointee.ifa_name)
      let family = addrPtr.pointee.sa_family
      if family != sa_family_t(AF_INET) && family != sa_family_t(AF_INET6) {
        continue
      }

      let isVpnIf = name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") || (flags & IFF_POINTOPOINT) != 0
      if isVpnIf {
        if family == sa_family_t(AF_INET) {
          vpn = true
        } else {
          let sin6 = addrPtr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
          if !isLinkLocalV6(sin6.sin6_addr) {
            vpn = true
          }
        }
        continue
      }

      if name.hasPrefix("pdp_ip") || name.hasPrefix("awdl") || name.hasPrefix("llw") || name.hasPrefix("lo") {
        continue
      }
      if let tf = targetFamily, family != tf {
        continue
      }
      if family == sa_family_t(AF_INET6) {
        let sin6 = addrPtr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
        if isLinkLocalV6(sin6.sin6_addr) && !(targetFamily == sa_family_t(AF_INET6)) {
          continue
        }
      }

      let idx = if_nametoindex(name)
      if idx == 0 { continue }

      var subnetMatch = false
      if family == sa_family_t(AF_INET), let target = targetV4, let maskPtr = cur.pointee.ifa_netmask {
        let local = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
        let mask = maskPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
        if mask != 0 && (local & mask) == (target.s_addr & mask) {
          subnetMatch = true
        }
      }

      var score = 1
      if name == "en0" {
        score = 5
      } else if name.hasPrefix("en") {
        score = 4
      } else if name.hasPrefix("bridge") {
        score = 3
      }
      if subnetMatch {
        score += 20
      }

      if let prev = byIndex[idx], prev.score >= score {
        continue
      }
      byIndex[idx] = LanInterface(name: name, index: idx, family: family, subnetMatch: subnetMatch, score: score)
    }

    let sorted = byIndex.values.sorted { $0.score > $1.score }
    return (vpn, sorted)
  }

  private func isLinkLocalV6(_ addr: in6_addr) -> Bool {
    return addr.__u6_addr.__u6_addr8.0 == 0xfe && (addr.__u6_addr.__u6_addr8.1 & 0xc0) == 0x80
  }

  /**
   * openTunnel：在存在活跃 VPN 时绑定物理网卡直连目标，并启动本机回环中继端口
   */
  private func openTunnel(host: String, port: Int, timeoutMs: Int) -> [String: Int]? {
    let clean = stripHost(host)
    var addr4 = in_addr()
    var addr6 = in6_addr()
    let targetFamily: sa_family_t
    if inet_pton(AF_INET, clean, &addr4) == 1 {
      targetFamily = sa_family_t(AF_INET)
    } else if inet_pton(AF_INET6, clean, &addr6) == 1 {
      targetFamily = sa_family_t(AF_INET6)
    } else {
      return nil
    }

    let snap = inspectInterfaces(
      targetV4: targetFamily == sa_family_t(AF_INET) ? addr4 : nil,
      targetFamily: targetFamily
    )
    if !snap.vpn || snap.lan.isEmpty {
      return nil
    }

    let entry = TunnelEntry()
    let id = nextTunnelId(entry)
    let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
    var connectedFd: Int32 = -1

    for iface in snap.lan {
      if entry.isCanceled || Date() >= deadline { break }
      let fd = connectBoundSocket(
        family: targetFamily,
        addr4: addr4,
        addr6: addr6,
        port: UInt16(port),
        ifIndex: iface.index,
        deadline: deadline,
        entry: entry
      )
      if fd >= 0 {
        connectedFd = fd
        break
      }
    }

    if connectedFd < 0 || entry.isCanceled {
      _ = removeTunnel(id)
      entry.closeAll()
      return nil
    }

    guard let listener = openLoopbackListener() else {
      _ = removeTunnel(id)
      entry.closeAll()
      return nil
    }
    entry.setListen(listener.fd)

    queue.async { [weak self] in
      self?.relayLoop(id: id, entry: entry)
    }
    return ["id": id, "port": listener.port]
  }

  private func stripHost(_ host: String) -> String {
    var s = host.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.hasPrefix("[") && s.hasSuffix("]") && s.count >= 2 {
      s = String(s.dropFirst().dropLast())
    }
    if let pct = s.firstIndex(of: "%") {
      s = String(s[..<pct])
    }
    return s
  }

  private func connectBoundSocket(
    family: sa_family_t,
    addr4: in_addr,
    addr6: in6_addr,
    port: UInt16,
    ifIndex: UInt32,
    deadline: Date,
    entry: TunnelEntry
  ) -> Int32 {
    let fd = Darwin.socket(Int32(family), SOCK_STREAM, 0)
    if fd < 0 { return -1 }

    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    _ = setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))

    var boundIdx = ifIndex
    let bindRes: Int32
    if family == sa_family_t(AF_INET) {
      bindRes = setsockopt(fd, IPPROTO_IP, ipBoundIf, &boundIdx, socklen_t(MemoryLayout<UInt32>.size))
    } else {
      bindRes = setsockopt(fd, IPPROTO_IPV6, ipv6BoundIf, &boundIdx, socklen_t(MemoryLayout<UInt32>.size))
    }
    if bindRes != 0 {
      Darwin.close(fd)
      return -1
    }

    let origFlags = fcntl(fd, F_GETFL, 0)
    if origFlags < 0 || fcntl(fd, F_SETFL, origFlags | O_NONBLOCK) != 0 {
      Darwin.close(fd)
      return -1
    }

    entry.setRemote(fd)
    let connRes: Int32
    if family == sa_family_t(AF_INET) {
      var sa = sockaddr_in()
      sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      sa.sin_family = sa_family_t(AF_INET)
      sa.sin_port = port.bigEndian
      sa.sin_addr = addr4
      connRes = withUnsafePointer(to: &sa) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
      }
    } else {
      var sa6 = sockaddr_in6()
      sa6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
      sa6.sin6_family = sa_family_t(AF_INET6)
      sa6.sin6_port = port.bigEndian
      sa6.sin6_addr = addr6
      if isLinkLocalV6(addr6) {
        sa6.sin6_scope_id = ifIndex
      }
      connRes = withUnsafePointer(to: &sa6) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
        }
      }
    }

    if connRes != 0 {
      if errno != EINPROGRESS {
        entry.setRemote(-1)
        Darwin.close(fd)
        return -1
      }
      var ready = false
      while !entry.isCanceled {
        let leftMs = Int32(deadline.timeIntervalSinceNow * 1000)
        if leftMs <= 0 { break }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pr = Darwin.poll(&pfd, 1, min(leftMs, 100))
        if pr > 0 {
          var soErr: Int32 = 0
          var len = socklen_t(MemoryLayout<Int32>.size)
          if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0 && soErr == 0 {
            ready = true
          }
          break
        }
        if pr < 0 && errno != EINTR { break }
      }
      if !ready {
        entry.setRemote(-1)
        Darwin.close(fd)
        return -1
      }
    }

    _ = fcntl(fd, F_SETFL, origFlags & ~O_NONBLOCK)
    return fd
  }

  private func openLoopbackListener() -> (fd: Int32, port: Int)? {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    if fd < 0 { return nil }
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))

    var sa = sockaddr_in()
    sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    sa.sin_family = sa_family_t(AF_INET)
    sa.sin_port = 0
    sa.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

    let bindOk = withUnsafePointer(to: &sa) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    if bindOk != 0 || Darwin.listen(fd, 1) != 0 {
      Darwin.close(fd)
      return nil
    }

    var bound = sockaddr_in()
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameOk = withUnsafeMutablePointer(to: &bound) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.getsockname(fd, $0, &len)
      }
    }
    if nameOk != 0 {
      Darwin.close(fd)
      return nil
    }
    return (fd, Int(UInt16(bigEndian: bound.sin_port)))
  }

  private func relayLoop(id: Int, entry: TunnelEntry) {
    let listenFd = entry.takeListen()
    if listenFd < 0 {
      _ = removeTunnel(id)
      entry.closeAll()
      return
    }

    let acceptDeadline = Date().addingTimeInterval(5.0)
    var localFd: Int32 = -1
    while !entry.isCanceled {
      let leftMs = Int32(acceptDeadline.timeIntervalSinceNow * 1000)
      if leftMs <= 0 { break }
      var pfd = pollfd(fd: listenFd, events: Int16(POLLIN), revents: 0)
      let pr = Darwin.poll(&pfd, 1, min(leftMs, 100))
      if pr > 0 {
        var clientAddr = sockaddr_storage()
        var addrLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
        localFd = withUnsafeMutablePointer(to: &clientAddr) {
          $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.accept(listenFd, $0, &addrLen)
          }
        }
        break
      }
      if pr < 0 && errno != EINTR { break }
    }
    Darwin.close(listenFd)

    let remoteFd = entry.currentRemote()
    if localFd < 0 || remoteFd < 0 || entry.isCanceled {
      if localFd >= 0 { Darwin.close(localFd) }
      _ = removeTunnel(id)
      entry.closeAll()
      return
    }

    var one: Int32 = 1
    _ = setsockopt(localFd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    _ = setsockopt(localFd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
    entry.setLocal(localFd)
    if entry.isCanceled {
      _ = removeTunnel(id)
      entry.closeAll()
      return
    }

    let group = DispatchGroup()
    group.enter()
    queue.async { [weak self] in
      self?.pipe(src: localFd, dst: remoteFd, entry: entry)
      group.leave()
    }
    group.enter()
    queue.async { [weak self] in
      self?.pipe(src: remoteFd, dst: localFd, entry: entry)
      group.leave()
    }
    group.notify(queue: queue) { [weak self] in
      _ = self?.removeTunnel(id)
      entry.closeAll()
    }
  }

  private func pipe(src: Int32, dst: Int32, entry: TunnelEntry) {
    var buf = [UInt8](repeating: 0, count: 65536)
    while !entry.isCanceled {
      let n = buf.withUnsafeMutableBytes { Darwin.recv(src, $0.baseAddress, 65536, 0) }
      if n == 0 {
        Darwin.shutdown(dst, SHUT_WR)
        return
      }
      if n < 0 {
        if errno == EINTR { continue }
        entry.closeAll()
        return
      }
      var sent = 0
      while sent < n {
        let w = buf.withUnsafeBytes { ptr -> Int in
          guard let base = ptr.baseAddress else { return -1 }
          return Darwin.send(dst, base.advanced(by: sent), n - sent, 0)
        }
        if w > 0 {
          sent += w
          continue
        }
        if w < 0 && errno == EINTR { continue }
        entry.closeAll()
        return
      }
    }
  }
}
