import AppKit
import ServiceManagement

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
    private static let repoURL = "https://github.com/whynbnb/SwiftTempBar"
    private var timer: Timer?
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
        static func sec(_ n: Double, _ lang: String) -> String {
            String(format: lang == "zh" ? "%.0f 秒" : "%.0f sec", n)
        }
        private static let zh: [String: String] = [
            "Activity Monitor": "活动监视器",
            "Color Mode": "彩色模式",
            "Dot Only": "仅圆点",
            "Trend": "趋势指示",
            "Fan": "风扇",
            "No Fan": "无风扇",
            "GitHub": "GitHub",
            "Icon Prefix": "图标前缀",
            "Interval": "刷新间隔",
            "Launch at Login": "开机自启",
            "Max": "最高",
            "Min": "最低",
            "Quit": "退出",
            "Restart": "重启",
            "Settings": "设置",
            "-1 sec": "-1 秒",
            "+1 sec": "+1 秒",
        ]
        static func t(_ key: String, _ lang: String) -> String {
            lang == "zh" ? (zh[key] ?? key) : key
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
        let maxLabel = L.t("Max", lang)
        let minLabel = L.t("Min", lang)
        guard let p = sessionPeaks[displayMode] else {
            return "\(maxLabel) --° · \(minLabel) --°"
        }
        return "\(maxLabel) \(formatTemp(p.max)) · \(minLabel) \(formatTemp(p.min))"
    }

    // 睡眠唤醒 / 解锁即视为新会话：清空峰值与趋势基准。
    private func registerSessionResetObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(screenDidUnlock),
            name: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil)
    }

    @objc private func systemDidWake() { resetSessionPeaks() }
    @objc private func screenDidUnlock() { resetSessionPeaks() }

    private func resetSessionPeaks() {
        sessionPeaks.removeAll()
        lastTemp = nil
        refresh(force: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        registerSessionResetObservers()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "--°"
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        refresh()
        rebuildMenu()
        scheduleTimer()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            // Timer 注册在 RunLoop.main，回调必在主线程，故可安全断言主 actor。
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private var lastTemp: Double?

    // 会话峰值：自上次睡眠唤醒/解锁（或启动、重启）至今，按显示模式累计的最高/最低温度（摄氏）。
    private var sessionPeaks: [DisplayMode: (max: Double, min: Double)] = [:]

    // 温度读取在主线程同步执行：单次 HID 调用很快（<1ms），实测无卡顿。
    // 若未来传感器增多导致延迟，可考虑移至后台队列 + 回主线程更新 UI。
    private func refresh(force: Bool = false) {
        let temp = reader.readTemperature(mode: displayMode)
        guard let t = temp else {
            if lastTemp != nil {
                lastTemp = nil
                statusItem.button?.title = "--°"
            }
            return
        }
        if let p = sessionPeaks[displayMode] {
            sessionPeaks[displayMode] = (max: Swift.max(p.max, t), min: Swift.min(p.min, t))
        } else {
            sessionPeaks[displayMode] = (max: t, min: t)
        }
        guard force || t != lastTemp else { return }
        let previous = lastTemp
        lastTemp = t
        let text = formatTemp(t)
        let textColor: NSColor = colorMode ? Self.colorForTemp(t) : NSColor.controlTextColor
        let dot = Self.indicator(previous: previous, current: t, enabled: showTrend)

        if dotOnly {
            statusItem.button?.attributedTitle = NSAttributedString(string: dot, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                .foregroundColor: Self.colorForTemp(t)
            ])
            return
        }

        if iconStyle {
            let attrStr = NSMutableAttributedString(string: dot + " ", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: Self.colorForTemp(t),
                .baselineOffset: 1.5
            ])
            attrStr.append(NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular),
                .foregroundColor: textColor
            ]))
            statusItem.button?.attributedTitle = attrStr
        } else if colorMode {
            statusItem.button?.attributedTitle = NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular),
                .foregroundColor: Self.colorForTemp(t)
            ])
        } else {
            statusItem.button?.title = text
        }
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

        // 单位、语言与刷新间隔均不常改，收进「设置」二级菜单，保持主菜单精简。
        let settingsTitle = L.t("Settings", lang)
        let settingsItem = NSMenuItem(title: settingsTitle, action: nil, keyEquivalent: "")
        settingsItem.attributedTitle = NSAttributedString(string: settingsTitle, attributes: [.foregroundColor: NSColor.labelColor])
        let settingsMenu = NSMenu()
        settingsMenu.autoenablesItems = false
        settingsMenu.addItem(checkItem("°C", on: unit == .celsius, action: #selector(switchUnit(_:)), represented: "c"))
        settingsMenu.addItem(checkItem("°F", on: unit == .fahrenheit, action: #selector(switchUnit(_:)), represented: "f"))
        settingsMenu.addItem(.separator())
        settingsMenu.addItem(checkItem("English", on: lang == "en", action: #selector(switchLang(_:)), represented: "en"))
        settingsMenu.addItem(checkItem("中文", on: lang == "zh", action: #selector(switchLang(_:)), represented: "zh"))
        settingsMenu.addItem(.separator())

        let intervalTitle = "\(L.t("Interval", lang)): \(L.sec(interval, lang))"
        let intervalItem = NSMenuItem(title: intervalTitle, action: nil, keyEquivalent: "")
        intervalItem.attributedTitle = NSAttributedString(string: intervalTitle, attributes: [.foregroundColor: NSColor.labelColor])
        let intervalMenu = NSMenu()
        intervalMenu.autoenablesItems = false
        for s in [1, 2, 3, 5, 10, 15, 30, 45, 60] as [TimeInterval] {
            intervalMenu.addItem(checkItem(L.sec(s, lang), on: interval == s, action: #selector(setInterval(_:)), represented: NSNumber(value: s)))
        }
        let dec = labelItem(L.t("-1 sec", lang)); dec.target = self; dec.action = #selector(decreaseInterval)
        let inc = labelItem(L.t("+1 sec", lang)); inc.target = self; inc.action = #selector(increaseInterval)
        intervalMenu.addItem(.separator())
        intervalMenu.addItem(dec)
        intervalMenu.addItem(inc)
        intervalItem.submenu = intervalMenu
        settingsMenu.addItem(intervalItem)
        settingsItem.submenu = settingsMenu
        menu.addItem(settingsItem)
        menu.addItem(checkItem(L.t("Launch at Login", lang), on: Self.isLoginItemEnabled, action: #selector(toggleLoginItem)))
        menu.addItem(.separator())

        menu.addItem(checkItem(L.t("Dot Only", lang), on: dotOnly, action: #selector(toggleDotOnly)))
        menu.addItem(checkItem(L.t("Color Mode", lang), on: colorMode, action: #selector(toggleColorMode), enabled: !dotOnly))
        menu.addItem(checkItem(L.t("Icon Prefix", lang), on: iconStyle, action: #selector(toggleIconStyle), enabled: !dotOnly))
        menu.addItem(checkItem(L.t("Trend", lang), on: showTrend, action: #selector(toggleTrend)))
        menu.addItem(.separator())

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let versionText = version.map { "v\($0)" } ?? "development"
        let versionItem = labelItem(versionText)
        versionItem.isEnabled = false
        versionItem.toolTip = Bundle.main.bundleIdentifier
        menu.addItem(versionItem)

        let github = labelItem(L.t("GitHub", lang))
        github.target = self
        github.action = #selector(openGitHub)
        github.toolTip = Self.repoURL
        menu.addItem(github)

        let item = labelItem(L.t("Activity Monitor", lang))
        item.target = self
        item.action = #selector(openActivityMonitor)
        menu.addItem(item)
        menu.addItem(.separator())

        let restartText = L.t("Restart", lang)
        let restart = NSMenuItem(title: restartText, action: #selector(restartApp), keyEquivalent: "")
        restart.target = self
        restart.attributedTitle = NSAttributedString(string: restartText, attributes: [.foregroundColor: NSColor.labelColor])
        menu.addItem(restart)

        let quitText = L.t("Quit", lang)
        let quit = NSMenuItem(title: quitText, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.attributedTitle = NSAttributedString(string: quitText, attributes: [.foregroundColor: NSColor.labelColor])
        menu.addItem(quit)

        statusItem.menu = menu
        menu.delegate = self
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
        if enable {
            try? SMAppService.mainApp.register()
        } else {
            try? SMAppService.mainApp.unregister()
        }
        rebuildMenu()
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
        let fanLabel = L.t("Fan", lang)
        let noFanText = L.t("No Fan", lang)

        if fanInfos.isEmpty {
            let item = labelItem(noFanText)
            item.isEnabled = false
            item.tag = Self.fanTag
            menu.insertItem(item, at: index)
            let sep = NSMenuItem.separator()
            sep.tag = Self.fanTag
            menu.insertItem(sep, at: index + 1)
        } else {
            for (i, fan) in fanInfos.enumerated() {
                let mainItem = NSMenuItem()
                mainItem.attributedTitle = NSAttributedString(string: "\(fanLabel) \(i + 1): \(fan.current) RPM", attributes: [
                    .foregroundColor: NSColor.labelColor,
                    .font: NSFont.systemFont(ofSize: 13)
                ])
                mainItem.isEnabled = false
                mainItem.tag = Self.fanTag
                menu.insertItem(mainItem, at: index + i * 2)

                let rangeItem = NSMenuItem()
                let rangeText = fan.max > 0 ? "\(fan.min) - \(fan.max) RPM" : ""
                rangeItem.attributedTitle = NSAttributedString(string: rangeText, attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .font: NSFont.systemFont(ofSize: 11)
                ])
                rangeItem.isEnabled = false
                rangeItem.tag = Self.fanTag
                menu.insertItem(rangeItem, at: index + i * 2 + 1)
            }
            let sep = NSMenuItem.separator()
            sep.tag = Self.fanTag
            menu.insertItem(sep, at: index + fanInfos.count * 2)
        }
    }

    @objc private func openActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.open(url)
    }

    // 通过 LaunchServices 以 -n（新实例）方式重新拉起自身，成功后再退出当前进程。
    @objc private func restartApp() {
        let url = URL(fileURLWithPath: Bundle.main.bundlePath)
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    @objc private func switchMode(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        if v == "cpu" { displayMode = .cpu } else { displayMode = .gpu }
        lastTemp = nil // 切换温度来源，重置趋势基准，避免跨模式误判升降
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
