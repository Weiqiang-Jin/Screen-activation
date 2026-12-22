import AppKit
import CoreGraphics
import IOKit.pwr_mgt

let appID = "com.shijingshu.screen-awake"
let supportURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/ScreenAwake", isDirectory: true)
let statusURL = supportURL.appendingPathComponent("status.json")
let agentURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/LaunchAgents/\(appID).plist")

struct AwakeState {
    var paused = false
    var locked = true
    var onConsole = false
    var sleeping = false

    var shouldStayAwake: Bool { !paused && !locked && onConsole && !sleeping }
}

func sessionState() -> (locked: Bool, onConsole: Bool)? {
    guard let info = CGSessionCopyCurrentDictionary() as? [String: Any],
          let onConsole = info[kCGSessionOnConsoleKey as String] as? Bool else {
        return nil
    }
    return (info["CGSSessionScreenIsLocked"] as? Bool ?? false, onConsole)
}

final class PowerAssertions {
    private var ids: [IOPMAssertionID] = []
    var active: Bool { ids.count == 2 }

    func acquire() -> String? {
        if active { return nil }
        release()
        for type in [kIOPMAssertionTypePreventUserIdleDisplaySleep,
                     kIOPMAssertionTypePreventUserIdleSystemSleep] {
            var id: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "ScreenAwake: unlocked work session" as CFString, &id)
            guard result == kIOReturnSuccess else {
                release()
                return "IOPM error \(result)"
            }
            ids.append(id)
        }
        return nil
    }

    func release() {
        for id in ids { IOPMAssertionRelease(id) }
        ids.removeAll()
    }

    deinit { release() }
}

@discardableResult
func runLaunchctl(_ arguments: [String]) -> Int32 {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    task.arguments = arguments
    do {
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus
    } catch {
        fputs("launchctl: \(error)\n", stderr)
        return 1
    }
}

func installLoginAgent() throws {
    let executable = Bundle.main.executableURL!.path
    let plist: [String: Any] = [
        "Label": appID,
        "ProgramArguments": [executable],
        "RunAtLoad": true,
        "LimitLoadToSessionType": "Aqua",
        "ProcessType": "Interactive"
    ]
    try FileManager.default.createDirectory(
        at: agentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try PropertyListSerialization.data(
        fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: agentURL, options: .atomic)
}

func postCommand(_ command: String) {
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name("\(appID).\(command)"), object: nil,
        userInfo: nil, deliverImmediately: true)
}

func selfTest() {
    func check(_ condition: Bool, _ label: String) {
        guard condition else {
            fputs("FAIL: \(label)\n", stderr)
            exit(1)
        }
        print("PASS: \(label)")
    }
    var state = AwakeState()
    check(!state.shouldStayAwake, "unknown session starts without assertions")
    state.locked = false
    state.onConsole = true
    check(state.shouldStayAwake, "unlocked console stays awake")
    state.locked = true
    check(!state.shouldStayAwake, "lock releases assertions")
    state.locked = false
    check(state.shouldStayAwake, "unlock resumes")
    state.paused = true
    state.locked = true
    state.locked = false
    check(!state.shouldStayAwake, "pause survives lock and unlock")
    state.paused = false
    state.onConsole = false
    check(!state.shouldStayAwake, "switched user releases assertions")
    state.onConsole = true
    state.sleeping = true
    check(!state.shouldStayAwake, "explicit sleep releases assertions")
    state.sleeping = false
    check(state.shouldStayAwake, "wake resumes unlocked session")
    let power = PowerAssertions()
    check(power.acquire() == nil && power.active, "native power assertions acquired")
    check(power.acquire() == nil && power.active, "acquire is idempotent")
    power.release()
    check(!power.active, "native power assertions released")
    print("Session: \(String(describing: sessionState()))")
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var state = AwakeState()
    private let power = PowerAssertions()
    private var item: NSStatusItem!
    private var timer: Timer?
    private var errorMessage: String?
    private var lastSnapshot: String?
    private var started = false
    private let statusItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let toggleItem = NSMenuItem(title: "", action: #selector(toggle), keyEquivalent: "")
    private let loginItem = NSMenuItem(
        title: "登录时自动启动", action: #selector(toggleLogin), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: appID)
            .filter { $0.processIdentifier != getpid() }
        guard others.isEmpty else { NSApp.terminate(nil); return }
        started = true
        state.paused = UserDefaults.standard.bool(forKey: "paused")
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.addItem(statusItem)
        menu.addItem(.separator())
        toggleItem.target = self
        menu.addItem(toggleItem)
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出屏幕常亮", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        item.menu = menu

        let center = DistributedNotificationCenter.default()
        for (name, selector) in [
            ("com.apple.screenIsLocked", #selector(screenLocked)),
            ("com.apple.screenIsUnlocked", #selector(screenUnlocked)),
            ("\(appID).pause", #selector(pause)),
            ("\(appID).resume", #selector(resume)),
            ("\(appID).quit", #selector(quit))
        ] {
            center.addObserver(self, selector: selector, name: Notification.Name(name), object: nil)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, selector) in [
            (NSWorkspace.sessionDidResignActiveNotification, #selector(sessionInactive)),
            (NSWorkspace.sessionDidBecomeActiveNotification, #selector(refresh)),
            (NSWorkspace.willSleepNotification, #selector(willSleep)),
            (NSWorkspace.didWakeNotification, #selector(didWake)),
            (NSWorkspace.screensDidSleepNotification, #selector(willSleep)),
            (NSWorkspace.screensDidWakeNotification, #selector(didWake))
        ] {
            workspace.addObserver(self, selector: selector, name: name, object: nil)
        }
        refresh()
        // Recheck the actual session if a distributed lock notification is missed.
        timer = Timer.scheduledTimer(
            timeInterval: 2, target: self, selector: #selector(refresh),
            userInfo: nil, repeats: true)
        RunLoop.main.add(timer!, forMode: .common)
    }

    @objc private func refresh() {
        if let session = sessionState() {
            state.locked = session.locked
            state.onConsole = session.onConsole
        } else {
            state.locked = true
            state.onConsole = false
        }
        apply()
    }

    @objc private func screenLocked() { state.locked = true; apply() }
    @objc private func screenUnlocked() { refresh() }
    @objc private func sessionInactive() { state.onConsole = false; apply() }
    @objc private func willSleep() { state.sleeping = true; apply() }
    @objc private func didWake() { state.sleeping = false; refresh() }
    @objc private func toggle() { setPaused(!state.paused) }
    @objc private func pause() { setPaused(true) }
    @objc private func resume() { setPaused(false) }
    @objc private func quit() { NSApp.terminate(nil) }

    private func setPaused(_ value: Bool) {
        state.paused = value
        UserDefaults.standard.set(value, forKey: "paused")
        refresh()
    }

    @objc private func toggleLogin() {
        do {
            if FileManager.default.fileExists(atPath: agentURL.path) {
                // Keep this session alive; removing the file disables the next login.
                try FileManager.default.removeItem(at: agentURL)
            } else {
                try installLoginAgent()
            }
            apply()
        } catch {
            showError("无法更改登录启动设置：\(error.localizedDescription)")
        }
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "屏幕常亮"
        alert.informativeText = message
        alert.runModal()
    }

    private func apply() {
        if state.shouldStayAwake {
            errorMessage = power.acquire()
        } else {
            power.release()
            errorMessage = nil
        }
        let title: String
        let symbol: String
        if let error = errorMessage {
            title = "保亮失败：\(error)"
            symbol = "exclamationmark.triangle"
        } else if state.paused {
            title = "已暂停常亮"
            symbol = "pause.circle"
        } else if power.active {
            title = "屏幕常亮中"
            symbol = "sun.max.fill"
        } else {
            title = "锁屏或休眠中，已停止保亮"
            symbol = "moon"
        }
        item.button?.image = NSImage(
            systemSymbolName: symbol, accessibilityDescription: title)
        item.button?.toolTip = title
        statusItem.title = title
        toggleItem.title = state.paused ? "恢复常亮" : "暂停常亮"
        loginItem.state = FileManager.default.fileExists(atPath: agentURL.path) ? .on : .off
        writeStatus(running: true)
    }

    private func writeStatus(running: Bool) {
        let snapshot: [String: Any] = [
            "running": running, "pid": getpid(), "paused": state.paused,
            "locked": state.locked, "onConsole": state.onConsole,
            "sleeping": state.sleeping, "keepingAwake": power.active,
            "loginEnabled": FileManager.default.fileExists(atPath: agentURL.path),
            "error": errorMessage ?? ""
        ]
        do {
            let plain = try JSONSerialization.data(withJSONObject: snapshot, options: .sortedKeys)
            let key = String(decoding: plain, as: UTF8.self)
            guard key != lastSnapshot else { return }
            try FileManager.default.createDirectory(
                at: supportURL, withIntermediateDirectories: true)
            var timed = snapshot
            timed["updatedAt"] = ISO8601DateFormatter().string(from: Date())
            let data = try JSONSerialization.data(
                withJSONObject: timed, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: statusURL, options: .atomic)
            lastSnapshot = key
        } catch {
            NSLog("ScreenAwake status write failed: %@", error.localizedDescription)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard started else { return }
        timer?.invalidate()
        power.release()
        writeStatus(running: false)
    }
}

let arguments = CommandLine.arguments
if arguments.contains("--self-test") {
    selfTest()
    exit(0)
}
if arguments.contains("--enable-login") {
    do {
        try installLoginAgent()
        let result = runLaunchctl(["bootstrap", "gui/\(getuid())", agentURL.path])
        exit(result)
    } catch {
        fputs("\(error)\n", stderr)
        exit(1)
    }
}
if arguments.contains("--status") {
    do {
        print(String(decoding: try Data(contentsOf: statusURL), as: UTF8.self))
    } catch {
        fputs("No status: \(error)\n", stderr)
        exit(1)
    }
    exit(0)
}
for command in ["pause", "resume", "quit"] where arguments.contains("--\(command)") {
    postCommand(command)
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
