<p align="center">
  <img src="docs/logo.png" width="128" alt="SwiftTempBar logo">
</p>

# SwiftTempBar

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15.0%2B-blue?style=flat-square" alt="macOS 15.0+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-black?style=flat-square" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-6.0-orange?style=flat-square" alt="Swift 6">
  <img src="https://img.shields.io/badge/dependencies-none-brightgreen?style=flat-square" alt="No dependencies">
</p>

> 由 Vibe Coding 生成（DeepSeek V4.1 Flash / OpenCode）

[English](README.md)

一个轻量级的 macOS 菜单栏温度监控工具，专为 Apple Silicon 设计。

![预览](docs/preview-cn.png)

## 功能

**显示**
- 菜单栏实时显示 CPU / GPU 温度；通过菜单切换，或 ⌥-点击图标
- 摄氏 / 华氏
- 可选彩色显示：蓝 < 35°C、绿 35–45°C、橙 46–55°C、红 ≥ 56°C
- 可选图标前缀 / 仅圆点模式
- 可选趋势指示：平稳 ●、上升 ▲、下降 ▼

**菜单**
- 会话峰值——按模式统计自上次睡眠唤醒 / 解锁以来的最高 / 最低温度，显示在菜单顶部
- 风扇转速与 RPM 范围（打开菜单时读取）
- 暂停采样——显示 `--°`；取消勾选或下次启动时恢复
- 「设置」二级菜单——显示选项、单位、语言、刷新间隔、重置会话峰值
- 开机自启、重启、退出、版本号、GitHub、活动监视器

**性能**
- 温度读取在专用串行队列执行，界面不阻塞
- CPU 优先读取 `PMU tdie`，无结果时回退到其它传感器
- 屏幕休眠 / 锁屏时暂停，唤醒 / 解锁后恢复；通知丢失时有 watchdog 兜底
- 定时器带 tolerance，允许系统合并唤醒

**其他**
- 设置持久化；手动暂停不会跨启动保留，下次启动自动恢复采样
- 提供 VoiceOver 无障碍标签
- 中英文菜单，默认英文
- 无 Dock 图标、无第三方依赖

## 系统要求

- macOS 15.0 (Sequoia) 及以上
- 仅 Apple Silicon（M 系列）

## 实现原理

温度通过私有 IOKit/HID 接口读取，风扇转速通过 Apple SMC 读取。

1. 创建 HID 事件系统客户端，按 `UsagePage=0xFF00, Usage=5` 匹配温度传感器。
2. 枚举匹配的服务，读取每个传感器的名称（`Product`）。
3. 只对当前模式匹配的传感器读取温度事件。
4. CPU 优先 `PMU tdie` 核心传感器，其它 CPU 名称兜底；GPU 使用 `GPU MTR Temp Sensor`、`PMU2 tdie` 等名称。
5. 风扇数量来自 `FNum`，当前 / 最低 / 最高转速来自 `F%dAc` / `F%dMn` / `F%dMx`。

读名称很便宜、读事件较贵，因此先筛选再读取。HID 客户端每次读取都重建以保证枚举健壮；读取串行化，上一轮未完成时跳过本轮；私有 API 通过 `dlopen`/`dlsym` 运行时加载，无需桥接头或 ObjC。

## 项目结构

```
Sources/
├── StatusBarController.swift   # 应用入口、菜单栏 UI、设置
├── TemperatureReader.swift     # HID 温度读取
├── FanReader.swift             # SMC 风扇读取
├── Assets.xcassets/            # 应用图标
└── Info.plist
```

仅 3 个 Swift 文件，无 Storyboard、无 ObjC、无第三方依赖。

## 构建

需要支持 Swift 6 的 Xcode 工具链。

```bash
xcodebuild -project SwiftTempBar.xcodeproj -scheme SwiftTempBar -configuration Release build
```

## 说明

- 使用私有 IOKit/HID 与 SMC 接口，仅供本地个人使用，不适合上架 Mac App Store。
- 温度直接读取硬件传感器，仅供参考，未经校准。

## 致谢

灵感来源于并衍生自：

- [SolitaryJune/TempBarApp](https://github.com/SolitaryJune/TempBarApp) (BSD-3)
- [Cliffback/macos-temp-tool](https://github.com/Cliffback/macos-temp-tool) (BSD-3)
- [freedomtan/sensors](https://github.com/freedomtan/sensors) (BSD-3)

## 许可证

参见 [LICENSE](LICENSE)。
