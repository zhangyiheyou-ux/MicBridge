import ApplicationServices
import Cocoa
import IOKit.hid
import ServiceManagement

func attr(_ e: AXUIElement, _ k: String) -> CFTypeRef? {
  var v: CFTypeRef?
  AXUIElementCopyAttributeValue(e, k as CFString, &v)
  return v
}
func str(_ e: AXUIElement, _ k: String) -> String { attr(e, k) as? String ?? "" }
let id = "com.openai.codex"
func front() -> NSRunningApplication? { NSWorkspace.shared.frontmostApplication }
final class Gate: @unchecked Sendable {
  let lock = NSLock()
  private var active = true
  func cancel() {
    lock.lock()
    active = false
    lock.unlock()
  }
  func ok() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return active
  }
}
func action(_ previous: AXUIElement?, _ gate: Gate, _ result: (AXUIElement?, String) -> Void) {
  let armed = previous != nil
  guard AXIsProcessTrusted(), let app = front(), app.bundleIdentifier == id else { return }
  let root = AXUIElementCreateApplication(app.processIdentifier)
  _ = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
  Thread.sleep(forTimeInterval: 0.35)
  guard let w = attr(root, "AXFocusedWindow") else {
    print("未找到当前聊天窗口")
    return
  }
  let window = w as! AXUIElement
  if let previous, !CFEqual(previous, window) { return }
  func valid() -> Bool {
    guard gate.ok(), front()?.processIdentifier == app.processIdentifier,
      let now = attr(root, "AXFocusedWindow")
    else { return false }
    return CFEqual(now, window)
  }
  var buttons = [(String, AXUIElement)]()
  var fields = [AXUIElement]()
  var visited = 0
  var web = 0
  var limited = false
  var roles = [String: Int]()
  func scan() {
    roles.removeAll()
    buttons = []
    fields = []
    visited = 0
    web = 0
    limited = false
    var stack = [window]
    var seen = Set<AXUIElement>()
    let focus = attr(root, "AXFocusedUIElement")
    if let focus { stack.append(focus as! AXUIElement) }
    while let e = stack.popLast() {
      if !seen.insert(e).inserted { continue }
      visited += 1
      if visited > 4200 {
        limited = true
        break
      }
      let role = str(e, "AXRole")
      roles[role, default: 0] += 1
      if role == "AXWebArea" { web += 1 }
      if role == "AXButton" {
        for k in ["AXDescription", "AXTitle", "AXHelp"] {
          let label = str(e, k).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
          if !label.isEmpty { buttons.append((label, e)) }
        }
      } else if role == "AXTextArea" || role == "AXTextField"
        || (role == "AXGroup" && (attr(e, "AXEditable") as? Bool) == true)
      {
        if str(e, "AXSubrole") != "AXSearchField" { fields.append(e) }
      }
      if role != "AXStaticText" && role != "AXImage" {
        let kids = attr(e, "AXChildren") as? [AXUIElement] ?? []
        stack += kids
        if kids.isEmpty
          && ["AXWindow", "AXGroup", "AXScrollArea", "AXSplitGroup", "AXWebArea", "AXUnknown"]
            .contains(role)
        {
          for key in ["AXContents", "AXVisibleChildren", "AXChildrenInNavigationOrder"] {
            if let extra = attr(e, key) as? [AXUIElement] { stack += extra }
          }
        }
      }
    }
    if let focus, fields.contains(where: { CFEqual($0, focus) }) {
      fields = [focus as! AXUIElement]
    }
  }
  func find(_ names: [String]) -> AXUIElement? {
    let items = buttons.filter { names.contains($0.0) }
    guard !limited, let first = items.first, items.allSatisfy({ CFEqual($0.1, first.1) }) else {
      return nil
    }
    return first.1
  }
  func press(_ e: AXUIElement) -> Bool {
    valid() && AXUIElementPerformAction(e, "AXPress" as CFString) == .success
  }
  let start = [
    "开始录音", "听写消息", "start recording", "dictate message", "听写", "开始听写", "语音输入", "开始语音输入", "dictate",
    "start dictation", "dictation", "record voice", "录音",
  ]
  let finish = [
    "确认语音输入", "结束语音输入", "停止语音输入", "完成语音输入", "提交听写", "转写", "转写录音", "确认转录", "accept recording",
    "submit recording", "end dictation", "transcribe audio", "stop and transcribe", "结束录音", "完成录音",
    "确认录音", "finish recording", "confirm dictation", "结束听写", "完成听写", "停止听写", "确认听写", "接受听写", "停止录音",
    "stop dictation", "finish dictation", "accept dictation", "stop recording", "submit dictation",
    "转录", "transcribe",
  ]
  let send = ["发送", "发送消息", "send", "send message", "send prompt", "提交消息"]
  scan()
  if fields.isEmpty && web == 0 {
    Thread.sleep(forTimeInterval: 0.65)
    scan()
  }
  func cue(_ name: String) {
    if let sound = NSSound(named: NSSound.Name(name)) {
      sound.volume = 0.25
      sound.play()
      Thread.sleep(forTimeInterval: 0.23)
    }
  }
  func near(_ a: AXUIElement, _ b: AXUIElement) -> Bool {
    func parents(_ e: AXUIElement) -> [AXUIElement] {
      var result = [AXUIElement]()
      var node = e
      for _ in 0..<3 {
        guard let p = attr(node, "AXParent") else { break }
        node = p as! AXUIElement
        if ["AXWindow", "AXWebArea", "AXApplication"].contains(str(node, "AXRole")) { break }
        result.append(node)
      }
      return result
    }
    let list = parents(a)
    return parents(b).contains { node in list.contains { CFEqual(node, $0) } }
  }

  var stop = find(finish)
  if armed && stop == nil && find(start) == nil,
    let cancel = find([
      "取消听写", "取消录音", "取消语音输入", "cancel recording", "cancel dictation", "discard recording", "放弃录音",
    ]),
    let ok = find(["确认", "完成", "确定", "accept", "confirm", "done", "submit"]), near(cancel, ok)
  {
    stop = ok
  }
  func empty(_ f: AXUIElement) -> Bool {
    (attr(f, "AXValue") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
  }
  if !armed, let b = find(start), find(finish) == nil, fields.count == 1, empty(fields[0]),
    find(send) == nil || (attr(find(send)!, "AXEnabled") as? Bool) == false
  {
    if press(b) {
      cue("Tink")
      result(window, "听写中 · 再按结束并发送")
      return
    }
  }
  if let b = stop,
    armed
      || find([
        "结束听写", "停止听写", "完成听写", "确认听写", "stop dictation", "finish dictation", "accept dictation",
      ]) != nil, press(b)
  {
    cue("Pop")
    guard armed, fields.count <= 1, fields.allSatisfy(empty) else {
      result(nil, "请核对文字并手动发送")
      return
    }
    let f = fields.first
    var previous = ""
    let deadline = Date().addingTimeInterval(18)
    while Date() < deadline {
      Thread.sleep(forTimeInterval: 0.35)
      guard valid() else { break }
      scan()
      guard !limited, fields.count == 1, f.map({ CFEqual(fields[0], $0) }) ?? true,
        let value = attr(fields[0], "AXValue") as? String,
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        find(finish) == nil, let sendButton = find(send),
        (attr(sendButton, "AXEnabled") as? Bool) == true
      else {
        previous = ""
        continue
      }
      if value == previous && press(sendButton) {
        cue("Glass")
        result(nil, "已点击发送")
        return
      }
      previous = value
    }
    result(nil, "请检查转写结果")
    return
  }
  result(previous, "未找到控件 · 请检查聊天窗口")
}
struct Edge {
  var held = false
  mutating func press(_ bytes: [UInt8]) -> Bool {
    guard bytes.count == 3, bytes[0] == 6 else { return false }
    let next = bytes == [6, 1, 0]
    defer { held = next }
    return next && !held
  }
}
final class Bridge: NSObject, NSApplicationDelegate {
  let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  let menu = NSMenu(), status = NSMenuItem(), login = NSMenuItem(), pause = NSMenuItem()
  var manager: IOHIDManager?
  var edge = Edge(), paused = false, busy = false, gate = Gate()
  var recording: AXUIElement?, deadline = Date.distantPast
  var note = "等待 ChatGPT"
  let service = SMAppService.mainApp
  func applicationDidFinishLaunching(_ notification: Notification) {
    item.menu = menu
    menu.autoenablesItems = false
    status.isEnabled = false
    menu.addItem(status)
    func add(_ title: String, _ selector: Selector, _ row: NSMenuItem = NSMenuItem()) {
      row.title = title
      row.target = self
      row.action = selector
      menu.addItem(row)
    }
    menu.addItem(.separator())
    add("暂停控制", #selector(toggle), pause)
    add("授权与使用说明", #selector(help))
    add("登录时启动", #selector(startup), login)
    add("退出 MicBridge", #selector(quit))
    tick()
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in self.tick() }
    if !AXIsProcessTrusted()
      || IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted
    {
      help()
    }
  }
  @objc func help() {
    let alert = NSAlert()
    alert.messageText = "MicBridge  ·  DJI 语音遥控"
    alert.informativeText =
      "在系统设置中为 MicBridge 开启辅助功能和输入监控。若提示重启应用，请重新打开 MicBridge。\n\n打开 ChatGPT，输入框留空。短按开始听写，再按结束并尝试发送。转写期间请勿编辑或切换对话，可能误发。\n\n登录启动："
      + (service.status == .enabled ? "已开启" : "未开启（可选）")
    for name in ["辅助功能", "输入监控", "登录项", "关闭"] { alert.addButton(withTitle: name) }
    NSApp.activate(ignoringOtherApps: true)
    let i = alert.runModal().rawValue - 1000
    if i == 0 && !AXIsProcessTrusted() {
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
    if i == 1 && IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
      _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }
    let urls = [
      "com.apple.preference.security?Privacy_Accessibility",
      "com.apple.preference.security?Privacy_ListenEvent",
      "com.apple.LoginItems-Settings.extension",
    ]
    if urls.indices.contains(i) {
      NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:" + urls[i])!)
    }
  }
  @objc func startup() {
    do {
      if service.status == .enabled { try service.unregister() } else { try service.register() }
      UserDefaults.standard.set(true, forKey: "configured")
    } catch { help() }
    tick()
  }
  @objc func toggle() {
    paused.toggle()
    tick()
  }
  @objc func quit() {
    releaseDevice()
    NSApp.terminate(nil)
  }
  func applicationWillTerminate(_ n: Notification) { releaseDevice() }
  func cancel() {
    gate.cancel()
    gate = Gate()
    recording = nil
    busy = false
  }
  func releaseDevice() {
    cancel()
    if let m = manager {
      IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
      IOHIDManagerClose(m, 0)
      manager = nil
    }
    edge = Edge()
  }
  func show(_ text: String, _ icon: String = "mic.slash") {
    status.title = text
    item.button?.toolTip = text
    item.button?.image = NSImage(systemSymbolName: icon, accessibilityDescription: text)
  }
  func tick() {
    login.state = service.status == .enabled ? .on : .off
    pause.title = paused ? "恢复控制" : "暂停控制"
    if paused || NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
      if manager != nil { releaseDevice() }
      show(paused ? "已暂停" : "等待 ChatGPT")
      return
    }
    guard AXIsProcessTrusted() else {
      if manager != nil { releaseDevice() }
      show("请开启辅助功能")
      return
    }
    guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else {
      if manager != nil { releaseDevice() }
      show("请开启输入监控")
      return
    }
    if manager == nil {
      let m = IOHIDManagerCreate(kCFAllocatorDefault, 0)
      IOHIDManagerSetDeviceMatching(m, ["VendorID": 0x2ca3, "ProductID": 0x4011] as CFDictionary)
      IOHIDManagerRegisterInputReportCallback(
        m,
        { ctx, err, _, _, rid, buf, n in
          guard let ctx, err == 0, rid == 6, n == 3 else { return }
          let b = Unmanaged<Bridge>.fromOpaque(ctx).takeUnretainedValue()
          if b.edge.press([buf[0], buf[1], buf[2]]) { b.trigger() }
        }, Unmanaged.passUnretained(self).toOpaque())
      IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
      manager = m
      guard IOHIDManagerOpen(m, 1) == 0 else {
        releaseDevice()
        show("接收器占用中 · 请停止旧版")
        return
      }
      note = "就绪 · 短按听写"
    }
    guard let devices = IOHIDManagerCopyDevices(manager!), CFSetGetCount(devices) == 1 else {
      releaseDevice()
      show("请连接一只 DJI 接收器")
      return
    }
    if front()?.bundleIdentifier != id {
      if busy || recording != nil {
        cancel()
        note = "请手动检查当前听写"
      }
      show("切回 ChatGPT 即可使用", "mic")
      return
    }
    if recording != nil && Date() > deadline && !busy {
      cancel()
      note = "听写超时 · 请手动检查"
    }
    show(
      busy ? "处理中…" : note, busy ? "ellipsis.circle" : recording == nil ? "mic.fill" : "waveform")
  }
  func trigger() {
    guard !busy, !paused, manager != nil, front()?.bundleIdentifier == id else { return }
    busy = true
    let token = gate
    let old = recording
    show("处理中…", "ellipsis.circle")
    DispatchQueue.global(qos: .userInitiated).async {
      var window: AXUIElement?
      var message = "请检查 ChatGPT 输入框"
      action(old, token) {
        window = $0
        message = $1
      }
      DispatchQueue.main.async { [window, message] in
        guard token.ok() else { return }
        self.busy = false
        self.recording = window
        self.note = message
        if old == nil { self.deadline = Date().addingTimeInterval(180) }
        self.tick()
      }
    }
  }
}
if CommandLine.arguments.contains("--test") {
  var edge = Edge()
  let replay: [[UInt8]] = [[6, 1, 0], [6, 1, 0], [6, 0, 0], [7, 1, 0], [6, 1, 0], [6, 0, 0]]
  precondition(replay.map { edge.press($0) } == [true, false, false, false, true, false])
  let gate = Gate()
  gate.cancel()
  precondition(!gate.ok())
  print("PASS")
  exit(0)
}
let app = NSApplication.shared
let bridge = Bridge()
app.delegate = bridge
app.run()
