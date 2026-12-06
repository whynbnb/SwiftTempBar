import AppKit
import ServiceManagement
import CoreGraphics

private enum TempUnit {
    case celsius
    case fahrenheit
}

@main
@MainActor
final class StatusBarController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let reader = TemperatureReader()
    private let fanReader = FanReader()
    private static let fanTag = 999
    private static let peakTag = 998
    private static let loginItemTag = 997
    private static let repoURL = "https://github.com/whynbnb/SwiftTempBar"
    // 胶囊以按钮窗口的几何中心对齐；不同字号的字形默认都略偏高，需要分别补偿基线。
    private static let textBaselineOffset: CGFloat = -1
    private static let dotOnlyBaselineOffset: CGFloat = -0.5
    private static let prefixDotBaselineOffset: CGFloat = 0.5

    // 温度读取在专用串行队列执行：HID 单次读取约 14–20ms，不能占用主线程。
    // 用串行队列（而非全局并发队列）保证私有 API 不会被并发调用。
    private static let readQueue = DispatchQueue(label: "me.whynbnb.SwiftTempBar.temperature", qos: .utility)
    private var readInFlight = false
    // 若在读取途中请求了强制刷新（切换显示选项等），结果返回时仍要立即重绘。
    private var forceRenderPending = false
    // 每次请求递增；结果返回时若已过期（切换了模式或中途强制刷新）就丢弃。
    private var readGeneration = 0
    private var isDisplayAsleep = false
    // 手动暂停：只停轮询，不写 UserDefaults，下次启动自动恢复。
    private var isPaused = false
    private var pauseWatchdog: Timer?

    private var timer: Timer?
    // ⌥-点击拦截器：普通点击交给系统菜单，⌥-点击仅切换模式。
    private var optionClickMonitor: Any?
    private var interval: TimeInterval {
        didSet { UserDefaults.standard.set(interval, forKey: "interval") }
    }
    private var displayMode: DisplayMode {
        didSet { UserDefaults.standard.set(displayMode == .gpu ? "gpu" : "cpu", forKey: "displayMode") }
    }
    private var colorMode: Bool {
        didSet { UserDefaults.standard.set(colorMode, forKey: "colorMode") }
    }
    private var iconStyle: Bool {
        didSet { UserDefaults.standard.set(iconStyle, forKey: "iconStyle") }
    }
    private var dotOnly: Bool {
        didSet { UserDefaults.standard.set(dotOnly, forKey: "dotOnly") }
    }
    private var showTrend: Bool {
        didSet { UserDefaults.standard.set(showTrend, forKey: "trend") }
    }
    private var lang: String {
        didSet { UserDefaults.standard.set(lang, forKey: "lang") }
    }
    private var unit: TempUnit {
        didSet { UserDefaults.standard.set(unit == .fahrenheit ? "f" : "c", forKey: "unit") }
    }

    override init() {
        let ud = UserDefaults.standard
        let saved = ud.double(forKey: "interval")
        self.interval = saved > 0 ? saved : 2
        self.displayMode = ud.string(forKey: "displayMode") == "gpu" ? .gpu : .cpu
        self.colorMode = ud.bool(forKey: "colorMode")
        self.iconStyle = ud.bool(forKey: "iconStyle")
        self.dotOnly = ud.bool(forKey: "dotOnly")
        self.showTrend = ud.bool(forKey: "trend")
        self.lang = ud.string(forKey: "lang") ?? "en"
        self.unit = ud.string(forKey: "unit") == "f" ? .fahrenheit : .celsius
        super.init()
    }

    private enum L {
        // 用枚举而非字符串字典：zh 翻译改为穷尽 switch，漏翻会直接编译失败。
        enum Key: String {
            case activityMonitor = "Activity Monitor"
            case openActivityMonitor = "Open Activity Monitor"
            case colorMode = "Color Mode"
            case dotOnly = "Dot Only"
            case trend = "Trend"
            case fan = "Fan"
            case noFan = "No Fan"
            case gitHub = "GitHub"
            case iconPrefix = "Icon Prefix"
            case interval = "Interval"
            case launchAtLogin = "Launch at Login"
            case launchAtLoginFailed = "Launch at Login Failed"
            case max = "Max"
            case min = "Min"
            case quit = "Quit"
            case restart = "Restart"
            case restartFailed = "Restart Failed"
            case restartFailedDetail = "Could not launch a new instance. The current one is still running."
            case settings = "Settings"
            case minusOneSec = "-1 sec"
            case plusOneSec = "+1 sec"
            case resetSession = "Reset Session"
            case resetSessionDetail = "Clears the session high / low and trend baseline."
            case pause = "Pause Sampling"
            case pauseDetail = "Stops the periodic reads. Resumes when unchecked or at next launch."
            case paused = "Paused"
            case ok = "OK"
            case launchAtLoginApproval = "Approve Launch at Login"
            case launchAtLoginApprovalDetail = "Allow SwiftTempBar in System Settings > General > Login Items."
            case openSystemSettings = "Open System Settings"
            case fanUnavailable = "Fan Unavailable"
        }

        static func sec(_ n: Double, _ lang: String) -> String {
            String(format: lang == "zh" ? "%.0f 秒" : "%.0f sec", n)
        }

        static func t(_ key: Key, _ lang: String) -> String {
            guard lang == "zh" else { return key.rawValue }
            return switch key {
            case .activityMonitor: "活动监视器"
            case .openActivityMonitor: "打开活动监视器"
            case .colorMode: "彩色模式"
            case .dotOnly: "仅圆点"
            case .trend: "趋势指示"
            case .fan: "风扇"
            case .noFan: "无风扇"
            case .gitHub: "GitHub"
            case .iconPrefix: "图标前缀"
            case .interval: "刷新间隔"
            case .launchAtLogin: "开机自启"
            case .launchAtLoginFailed: "开机自启设置失败"
            case .max: "最高"
            case .min: "最低"
            case .quit: "退出"
            case .restart: "重启"
            case .restartFailed: "重启失败"
            case .restartFailedDetail: "无法启动新实例，当前版本仍在运行。"
            case .settings: "设置"
            case .minusOneSec: "-1 秒"
            case .plusOneSec: "+1 秒"
            case .resetSession: "重置会话峰值"
            case .resetSessionDetail: "清空本轮的最高 / 最低温度与趋势基准。"
            case .pause: "暂停采样"
            case .pauseDetail: "停止定时读取温度；取消勾选或下次启动时自动恢复。"
            case .paused: "已暂停"
            case .ok: "好"
            case .launchAtLoginApproval: "开机自启待批准"
            case .launchAtLoginApprovalDetail: "请在「系统设置 › 通用 › 登录项」中允许 SwiftTempBar。"
            case .openSystemSettings: "打开系统设置"
            case .fanUnavailable: "无法读取风扇"
            }
        }
    }

    private static func colorForTemp(_ temp: Double) -> NSColor {
        switch temp {
        case ..<35.0: return NSColor(red: 0.459, green: 0.808, blue: 0.984, alpha: 1)
        case 35.0..<46.0: return NSColor(red: 0.2, green: 0.8, blue: 0.3, alpha: 1)
        case 46.0..<56.0: return NSColor(red: 1.0, green: 0.6, blue: 0.0, alpha: 1)
        default: return NSColor(red: 1.0, green: 0.25, blue: 0.2, alpha: 1)
        }
    }

    // 复用圆点位置表达趋势：平稳 ●、上升 ▲、下降 ▼。
    // 三个字形在 monospacedSystemFont 下等宽，切换方向时布局不抖动；阈值 0.5°C 过滤传感器噪声。
    private static func indicator(previous: Double?, current: Double, enabled: Bool) -> String {
        guard enabled, let previous else { return "●" }
        let delta = current - previous
        if delta > 0.5 { return "▲" }
        if delta < -0.5 { return "▼" }
        return "●"
    }

    // 温度一律以摄氏存储与比较（保证颜色阈值口径不变），仅在展示时按所选单位换算。
    private func formatTemp(_ celsius: Double) -> String {
        let value = unit == .fahrenheit ? celsius * 9.0 / 5.0 + 32.0 : celsius
        return String(format: "%.0f°", value)
    }

    private func peakText() -> String {
        let maxLabel = L.t(.max, lang)
        let minLabel = L.t(.min, lang)
        guard let p = sessionPeaks[displayMode] else {
            return "\(maxLabel) --° · \(minLabel) --°"
        }
        return "\(maxLabel) \(formatTemp(p.max)) · \(minLabel) \(formatTemp(p.min))"
    }

    // 睡眠 / 锁屏时暂停轮询；唤醒 / 解锁时恢复。唤醒与解锁同时视为新会话，清零峰值。
    private func registerSessionObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(systemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(screenDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(screenDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)

        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(
            self, selector: #selector(screenDidLock),
            name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)
        dnc.addObserver(
            self, selector: #selector(screenDidUnlock),
            name: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil)
    }

    @objc private func systemWillSleep() { pausePolling() }
    @objc private func screenDidSleep() { pausePolling() }
    @objc private func screenDidLock() { pausePolling() }
    @objc private func systemDidWake() { resumePolling(resetSession: true) }
    @objc private func screenDidUnlock() { resumePolling(resetSession: true) }
    @objc private func screenDidWake() { resumePolling(resetSession: false) }

    // 睡眠 / 锁屏都可能是最后一次通知：记录暂停状态并装上兜底 watchdog。
    private func pausePolling() {
        if !isDisplayAsleep {
            isDisplayAsleep = true
            timer?.invalidate()
            timer = nil
        }
        if pauseWatchdog == nil {
            schedulePauseWatchdog()
        }
    }

    // 兜底：唤醒 / 解锁通知在部分睡眠、屏保路径下可能丢失，定期自查屏幕电源与会话锁状态，
    // 约 15–20 秒内恢复轮询，避免永久停摆。CGDisplayIsAsleep 无法判断锁屏，需额外查会话标志。
    // 手动暂停时 resumePolling 也不会启用定时器，不会误恢复采样。
    private func schedulePauseWatchdog() {
        pauseWatchdog?.invalidate()
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isDisplayAsleep else { return }
                guard CGDisplayIsAsleep(CGMainDisplayID()) == 0, !Self.isScreenLocked else { return }
                self.resumePolling(resetSession: false)
            }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        pauseWatchdog = t
    }

    // 锁屏时 CGDisplayIsAsleep 仍可能返回 0；会话字典只在锁屏时带该键，缺失即视为未锁屏。
    private static var isScreenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private func resumePolling(resetSession: Bool) {
        let wasPaused = isDisplayAsleep || timer == nil
        isDisplayAsleep = false
        pauseWatchdog?.invalidate()
        pauseWatchdog = nil
        // 唤醒与解锁通知可能先后到达、顺序不定：无论是否已恢复轮询，
        // 只要本次要求清零会话就必须执行，避免靠后到达的通知被提前 return 掉。
        if resetSession {
            resetSessionPeaks()
        } else if wasPaused {
            refresh(force: true)
        }
        if wasPaused { scheduleTimer() }
    }

    private func resetSessionPeaks() {
        sessionPeaks.removeAll()
        lastTemp = nil
        previousTemp = nil
        invalidatePendingRead()
        updateAccessibility()
        refresh(force: true)
    }

    // 菜单入口：重置后重建菜单，避免「最高/最低」停在被清空前的文案上。
    @objc private func resetSessionPeaksFromMenu() {
        resetSessionPeaks()
        rebuildMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // 统一走 attributedTitle：纯色模式也要跟随基线补偿垂直居中。
        statusItem.button?.attributedTitle = Self.placeholderTitle()
        // ⌥-点击菜单栏图标快速在 CPU / GPU 之间切换（普通点击仍打开菜单）。
        installOptionClickMonitor()
        registerSessionObservers()
        refresh()
        rebuildMenu()
        scheduleTimer()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        guard !isDisplayAsleep, !isPaused else { timer = nil; return }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            // Timer 注册在 RunLoop.main，回调必在主线程，故可安全断言主 actor。
            MainActor.assumeIsolated { self?.refresh() }
        }
        // 允许系统合并唤醒：温度显示不需要毫秒级准点，省电且不影响观感。
        t.tolerance = interval * 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private var lastTemp: Double?
    // 趋势基准：保留上一次显示的读数，用于计算 ▲/▼（与 lastTemp 的区别见 apply）。
    private var previousTemp: Double?
    // 当前状态栏是否为占位符。用于在读数为空时清掉旧温度，避免停留在上一模式的读数上。
    private var isShowingPlaceholder = true

    // 会话峰值：自上次睡眠唤醒/解锁（或启动、重启）至今，按显示模式累计的最高/最低温度（摄氏）。
    private var sessionPeaks: [DisplayMode: (max: Double, min: Double)] = [:]

    // 发起一次后台读取。主线程只做参数快照，HID 调用（CPU ~14ms / GPU ~20ms）在专用串行队列执行。
    // 若上一次尚未返回则跳过本轮，避免慢读在队列里堆积。
    private func refresh(force: Bool = false) {
        // 暂停期间不读硬件，也不显示旧读数，统一显示占位符。
        if isPaused {
            statusItem.button?.attributedTitle = Self.placeholderTitle()
            isShowingPlaceholder = true
            updateAccessibility()
            return
        }
        guard !readInFlight else {
            if force { forceRenderPending = true }
            return
        }
        readInFlight = true
        readGeneration += 1
        let generation = readGeneration
        let mode = displayMode
        let reader = self.reader

        Self.readQueue.async { [weak self, reader] in
            let temp = reader.readTemperature(mode: mode)
            Task { @MainActor in
                self?.apply(temp, mode: mode, generation: generation, force: force)
            }
        }
    }

    // 丢弃在途结果：模式切换、单位切换等场景下，旧读数不应再影响 UI 或峰值。
    private func invalidatePendingRead() {
        readGeneration += 1
        readInFlight = false
        forceRenderPending = false
    }

    private func apply(_ temp: Double?, mode: DisplayMode, generation: Int, force: Bool) {
        guard generation == readGeneration else { return }
        readInFlight = false
        let force = force || forceRenderPending
        forceRenderPending = false
        guard let t = temp else {
            // 读数失败或该模式没有传感器：清掉旧温度并显示占位符。
            // 若只依赖 lastTemp，切换模式后旧模式的数字会一直留在状态栏上。
            lastTemp = nil
            previousTemp = nil
            if !isShowingPlaceholder {
                isShowingPlaceholder = true
                statusItem.button?.attributedTitle = Self.placeholderTitle()
            }
            updateAccessibility()
            return
        }
        // 峰值按模式归档：即使本次结果属于刚切换走的模式，也只记入该模式。
        if let p = sessionPeaks[mode] {
            sessionPeaks[mode] = (max: Swift.max(p.max, t), min: Swift.min(p.min, t))
        } else {
            sessionPeaks[mode] = (max: t, min: t)
        }
        // 当前显示的已是新模式时，不允许旧模式读数覆盖状态栏。
        guard mode == displayMode else { return }
        guard force || t != lastTemp else { return }
        let previous = previousTemp
        previousTemp = t
        lastTemp = t
        render(t, previous: previous)
    }

    // 只重绘状态栏，不读取硬件：暂停期间修改显示设置、唤醒重绘都走这里。
    private func render(_ t: Double, previous: Double?) {
        isShowingPlaceholder = false
        updateAccessibility()
        let text = formatTemp(t)
        let textColor: NSColor = colorMode ? Self.colorForTemp(t) : NSColor.controlTextColor
        let dot = Self.indicator(previous: previous, current: t, enabled: showTrend)

        if dotOnly {
            statusItem.button?.attributedTitle = NSAttributedString(string: dot, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                .foregroundColor: Self.colorForTemp(t),
                .baselineOffset: Self.dotOnlyBaselineOffset
            ])
            return
        }

        if iconStyle {
            let attrStr = NSMutableAttributedString(string: dot + " ", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: Self.colorForTemp(t),
                .baselineOffset: Self.prefixDotBaselineOffset
            ])
            attrStr.append(NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular),
                .foregroundColor: textColor,
                .baselineOffset: Self.textBaselineOffset
            ]))
            statusItem.button?.attributedTitle = attrStr
        } else if colorMode {
            statusItem.button?.attributedTitle = NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular),
                .foregroundColor: Self.colorForTemp(t),
                .baselineOffset: Self.textBaselineOffset
            ])
        } else {
            statusItem.button?.attributedTitle = NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular),
                .foregroundColor: NSColor.controlTextColor,
                .baselineOffset: Self.textBaselineOffset
            ])
        }
    }

    private static func placeholderTitle() -> NSAttributedString {
        NSAttributedString(string: "--°", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular),
            .foregroundColor: NSColor.controlTextColor,
            .baselineOffset: textBaselineOffset
        ])
    }

    private func labelItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem()
        item.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.labelColor])
        return item
    }

    private func checkItem(_ title: String, on: Bool, action: Selector, enabled: Bool = true, represented: Any? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        item.isEnabled = enabled
        let color: NSColor = enabled ? .labelColor : .disabledControlTextColor
        item.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: color])
        if let represented { item.representedObject = represented }
        return item
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(checkItem("CPU", on: displayMode == .cpu, action: #selector(switchMode(_:)), represented: "cpu"))
        menu.addItem(checkItem("GPU", on: displayMode == .gpu, action: #selector(switchMode(_:)), represented: "gpu"))
        menu.addItem(.separator())

        let pauseItem = checkItem(L.t(.pause, lang), on: isPaused, action: #selector(togglePause))
        pauseItem.toolTip = L.t(.pauseDetail, lang)
        menu.addItem(pauseItem)

        // 显示选项、单位、语言与刷新间隔均不常改，收进「设置」二级菜单，保持主菜单精简。
        let settingsTitle = L.t(.settings, lang)
        let settingsItem = NSMenuItem(title: settingsTitle, action: nil, keyEquivalent: "")
        settingsItem.attributedTitle = NSAttributedString(string: settingsTitle, attributes: [.foregroundColor: NSColor.labelColor])
        let settingsMenu = NSMenu()
        settingsMenu.autoenablesItems = false
        // 显示相关的四个开关不常改，收进「设置」，主菜单只保留模式与环境信息。
        settingsMenu.addItem(checkItem(L.t(.dotOnly, lang), on: dotOnly, action: #selector(toggleDotOnly)))
        settingsMenu.addItem(checkItem(L.t(.colorMode, lang), on: colorMode, action: #selector(toggleColorMode), enabled: !dotOnly))
        settingsMenu.addItem(checkItem(L.t(.iconPrefix, lang), on: iconStyle, action: #selector(toggleIconStyle), enabled: !dotOnly))
        settingsMenu.addItem(checkItem(L.t(.trend, lang), on: showTrend, action: #selector(toggleTrend)))
        settingsMenu.addItem(.separator())
        settingsMenu.addItem(checkItem("°C", on: unit == .celsius, action: #selector(switchUnit(_:)), represented: "c"))
        settingsMenu.addItem(checkItem("°F", on: unit == .fahrenheit, action: #selector(switchUnit(_:)), represented: "f"))
        settingsMenu.addItem(.separator())
        settingsMenu.addItem(checkItem("English", on: lang == "en", action: #selector(switchLang(_:)), represented: "en"))
        settingsMenu.addItem(checkItem("中文", on: lang == "zh", action: #selector(switchLang(_:)), represented: "zh"))
        settingsMenu.addItem(.separator())

        let intervalTitle = "\(L.t(.interval, lang)): \(L.sec(interval, lang))"
        let intervalItem = NSMenuItem(title: intervalTitle, action: nil, keyEquivalent: "")
        intervalItem.attributedTitle = NSAttributedString(string: intervalTitle, attributes: [.foregroundColor: NSColor.labelColor])
        let intervalMenu = NSMenu()
        intervalMenu.autoenablesItems = false
        var presets: [TimeInterval] = [1, 2, 3, 5, 10, 15, 30, 45, 60]
        // ±1 秒可以调出预设之外的值（例如 12），把它也列出来，避免菜单里没有任何勾选项。
        if !presets.contains(interval) {
            presets.append(interval)
            presets.sort()
        }
        for s in presets {
            intervalMenu.addItem(checkItem(L.sec(s, lang), on: interval == s, action: #selector(setInterval(_:)), represented: NSNumber(value: s)))
        }
        let dec = labelItem(L.t(.minusOneSec, lang)); dec.target = self; dec.action = #selector(decreaseInterval)
        let inc = labelItem(L.t(.plusOneSec, lang)); inc.target = self; inc.action = #selector(increaseInterval)
        intervalMenu.addItem(.separator())
        intervalMenu.addItem(dec)
        intervalMenu.addItem(inc)
        intervalItem.submenu = intervalMenu
        settingsMenu.addItem(intervalItem)
        settingsMenu.addItem(.separator())
        let resetItem = NSMenuItem(title: L.t(.resetSession, lang), action: #selector(resetSessionPeaksFromMenu), keyEquivalent: "")
        resetItem.target = self
        resetItem.attributedTitle = NSAttributedString(string: L.t(.resetSession, lang), attributes: [.foregroundColor: NSColor.labelColor])
        resetItem.toolTip = L.t(.resetSessionDetail, lang)
        settingsMenu.addItem(resetItem)
        settingsItem.submenu = settingsMenu
        menu.addItem(settingsItem)
        let loginItem = checkItem(L.t(.launchAtLogin, lang), on: Self.isLoginItemEnabled, action: #selector(toggleLoginItem))
        loginItem.tag = Self.loginItemTag
        menu.addItem(loginItem)
        menu.addItem(.separator())

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let versionText = version.map { "v\($0)" } ?? "development"
        let versionItem = NSMenuItem()
        versionItem.attributedTitle = NSAttributedString(string: versionText, attributes: [.foregroundColor: NSColor.secondaryLabelColor])
        versionItem.isEnabled = false
        versionItem.toolTip = Bundle.main.bundleIdentifier
        menu.addItem(versionItem)

        let github = labelItem(L.t(.gitHub, lang))
        github.target = self
        github.action = #selector(openGitHub)
        github.toolTip = Self.repoURL
        menu.addItem(github)

        let item = labelItem(L.t(.activityMonitor, lang))
        item.target = self
        item.action = #selector(openActivityMonitor)
        item.toolTip = L.t(.openActivityMonitor, lang)
        menu.addItem(item)
        menu.addItem(.separator())

        let restartText = L.t(.restart, lang)
        let restart = NSMenuItem(title: restartText, action: #selector(restartApp), keyEquivalent: "")
        restart.target = self
        restart.attributedTitle = NSAttributedString(string: restartText, attributes: [.foregroundColor: NSColor.labelColor])
        menu.addItem(restart)

        let quitText = L.t(.quit, lang)
        let quit = NSMenuItem(title: quitText, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.attributedTitle = NSAttributedString(string: quitText, attributes: [.foregroundColor: NSColor.labelColor])
        menu.addItem(quit)

        // 给菜单栏按钮设置无障碍标签（含模式、温度与单位），VoiceOver 才能读出有意义的内容。
        updateAccessibility()

        statusItem.menu = menu
        menu.delegate = self
    }

    private func updateAccessibility() {
        let modeName = displayMode == .cpu ? "CPU" : "GPU"
        var label: String
        if let t = lastTemp {
            label = "\(modeName) \(formatTemp(t))"
        } else {
            label = "\(modeName) --"
        }
        if let peak = sessionPeaks[displayMode] {
            label += ", \(L.t(.max, lang)) \(formatTemp(peak.max))"
            label += ", \(L.t(.min, lang)) \(formatTemp(peak.min))"
        }
        if isPaused {
            label += ", \(L.t(.paused, lang))"
        }
        statusItem.button?.setAccessibilityLabel(label)
    }

    @objc private func switchLang(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        lang = v
        rebuildMenu()
    }

    @objc private func switchUnit(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        unit = v == "f" ? .fahrenheit : .celsius
        refresh(force: true)
        rebuildMenu()
    }

    @objc private func togglePause() {
        isPaused.toggle()
        if isPaused {
            timer?.invalidate()
            timer = nil
            // 暂停后丢弃在途结果，并清掉旧读数，状态栏统一显示占位符。
            invalidatePendingRead()
            lastTemp = nil
            previousTemp = nil
            statusItem.button?.attributedTitle = Self.placeholderTitle()
            isShowingPlaceholder = true
        } else {
            // 跨过一段暂停后，趋势基准已无意义，重新从 ● 开始。
            previousTemp = nil
            refresh(force: true)
            scheduleTimer()
        }
        updateAccessibility()
        rebuildMenu()
    }

    @objc private func toggleColorMode() {
        colorMode.toggle()
        refresh(force: true)
        rebuildMenu()
    }

    @objc private func toggleIconStyle() {
        iconStyle.toggle()
        refresh(force: true)
        rebuildMenu()
    }

    @objc private func toggleDotOnly() {
        dotOnly.toggle()
        refresh(force: true)
        rebuildMenu()
    }

    @objc private func toggleTrend() {
        showTrend.toggle()
        refresh(force: true)
        rebuildMenu()
    }

    @objc private func toggleLoginItem() {
        let enable = !Self.isLoginItemEnabled
        do {
            if enable {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval {
                    showLoginItemApproval()
                }
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            showLoginItemFailure(error)
        }
        rebuildMenu()
    }

    // LSUIElement 应用默认没有焦点，弹窗前先激活，避免提示被其他窗口盖住。
    @discardableResult
    private func showAlert(
        message: String, detail: String, primary: String? = nil, style: NSAlert.Style = .warning
    ) -> NSApplication.ModalResponse {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = message
        alert.informativeText = detail
        if let primary {
            alert.addButton(withTitle: primary)
            alert.addButton(withTitle: L.t(.ok, lang))
        } else {
            alert.addButton(withTitle: L.t(.ok, lang))
        }
        return alert.runModal()
    }

    // register() 成功但系统要求用户去「登录项」批准时不会抛错，状态会停在 requiresApproval。
    private func showLoginItemApproval() {
        let response = showAlert(
            message: L.t(.launchAtLoginApproval, lang),
            detail: L.t(.launchAtLoginApprovalDetail, lang),
            primary: L.t(.openSystemSettings, lang))
        if response == .alertFirstButtonReturn {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    // 未签名或从 DerivedData 直接运行时注册常失败；给出原因，而不是静默保持未勾选。
    private func showLoginItemFailure(_ error: Error) {
        showAlert(message: L.t(.launchAtLoginFailed, lang), detail: error.localizedDescription)
    }

    private static var isLoginItemEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @objc private func openGitHub() {
        if let url = URL(string: Self.repoURL) {
            NSWorkspace.shared.open(url)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        while let item = menu.item(withTag: Self.fanTag) {
            menu.removeItem(item)
        }
        while let item = menu.item(withTag: Self.peakTag) {
            menu.removeItem(item)
        }
        // 登录项状态可能在系统设置里被修改，打开菜单时同步勾选。
        menu.item(withTag: Self.loginItemTag)?.state = Self.isLoginItemEnabled ? .on : .off

        // 会话峰值置顶；风扇信息随后。
        var index = 0
        let peak = labelItem(peakText())
        peak.isEnabled = false
        peak.tag = Self.peakTag
        menu.insertItem(peak, at: index)
        index += 1
        let peakSep = NSMenuItem.separator()
        peakSep.tag = Self.peakTag
        menu.insertItem(peakSep, at: index)
        index += 1

        let fanInfos = fanReader.readFans()
        let fanLabel = L.t(.fan, lang)
        let noFanText = L.t(.noFan, lang)

        if let fanInfos, !fanInfos.isEmpty {
            var itemIndex = index
            for (i, fan) in fanInfos.enumerated() {
                let mainItem = NSMenuItem()
                mainItem.attributedTitle = NSAttributedString(string: "\(fanLabel) \(i + 1): \(fan.current) RPM", attributes: [
                    .foregroundColor: NSColor.labelColor,
                    .font: NSFont.systemFont(ofSize: 13)
                ])
                mainItem.isEnabled = false
                mainItem.tag = Self.fanTag
                menu.insertItem(mainItem, at: itemIndex)
                itemIndex += 1

                let rangeText = fan.max > 0 ? "\(fan.min) - \(fan.max) RPM" : ""
                if !rangeText.isEmpty {
                    let rangeItem = NSMenuItem()
                    rangeItem.attributedTitle = NSAttributedString(string: rangeText, attributes: [
                        .foregroundColor: NSColor.secondaryLabelColor,
                        .font: NSFont.systemFont(ofSize: 11)
                    ])
                    rangeItem.isEnabled = false
                    rangeItem.tag = Self.fanTag
                    menu.insertItem(rangeItem, at: itemIndex)
                    itemIndex += 1
                }
            }
            let sep = NSMenuItem.separator()
            sep.tag = Self.fanTag
            menu.insertItem(sep, at: itemIndex)
        } else {
            // nil 表示 SMC 读取失败，空数组表示机器确实没有风扇，两者不再混为一谈。
            let item = labelItem(fanInfos == nil ? L.t(.fanUnavailable, lang) : noFanText)
            item.isEnabled = false
            item.tag = Self.fanTag
            menu.insertItem(item, at: index)
            let sep = NSMenuItem.separator()
            sep.tag = Self.fanTag
            menu.insertItem(sep, at: index + 1)
        }
    }

    @objc private func openActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.open(url)
    }

    // 通过 LaunchServices 以 -n（新实例）方式重新拉起自身，成功后再退出当前进程。
    // 拉起失败时保留当前实例，避免用户“重启”后彻底没有 App。
    @objc private func restartApp() {
        let url = URL(fileURLWithPath: Bundle.main.bundlePath)
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { [weak self] app, error in
            Task { @MainActor in
                guard app != nil, error == nil else {
                    self?.showRestartFailure()
                    return
                }
                NSApp.terminate(nil)
            }
        }
    }

    private func showRestartFailure() {
        showAlert(message: L.t(.restartFailed, lang), detail: L.t(.restartFailedDetail, lang))
    }

    @objc private func switchMode(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        if v == "cpu" { displayMode = .cpu } else { displayMode = .gpu }
        applyModeSwitch()
    }

    // ⌥-点击菜单栏图标：直接在 CPU / GPU 间切换，不弹菜单。
    // 普通点击仍由 statusItem.menu 交给系统处理，这样菜单定位/高亮完全走系统默认行为。
    private func installOptionClickMonitor() {
        optionClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self,
                  let button = self.statusItem.button,
                  event.window === button.window,
                  event.modifierFlags.contains(.option),
                  button.bounds.contains(button.convert(event.locationInWindow, from: nil))
            else { return event }

            self.displayMode = self.displayMode == .cpu ? .gpu : .cpu
            self.applyModeSwitch()
            return nil // 吞掉事件，避免同时弹出菜单
        }
    }

    private func applyModeSwitch() {
        // 切换温度来源：清空趋势基准，避免跨模式误判升降；丢弃在途的旧模式读数。
        lastTemp = nil
        previousTemp = nil
        invalidatePendingRead()
        refresh(force: true)
        rebuildMenu()
    }

    @objc private func setInterval(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? NSNumber else { return }
        interval = v.doubleValue
        scheduleTimer()
        rebuildMenu()
    }

    @objc private func decreaseInterval() {
        interval = max(1, interval - 1)
        scheduleTimer()
        rebuildMenu()
    }

    @objc private func increaseInterval() {
        interval = min(interval + 1, 3600)
        scheduleTimer()
        rebuildMenu()
    }

    // 手写 main() 而非仅用 @main 合成：需要在 app.run() 前设置 delegate，
    // @main 合成的入口无法插入这步，因此保留手写入口。
    static func main() {
        let app = NSApplication.shared
        let delegate = StatusBarController()
        app.delegate = delegate
        app.run()
    }
}
