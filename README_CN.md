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

> Vibe Coding而成（DeepSeek V4.1 Flash / OpenCode）

一个轻量级的 macOS 菜单栏温度监控工具，专为 Apple Silicon（M 系列芯片）设计。

![预览](docs/preview-cn.png)

## 功能特性

- 菜单栏实时显示 CPU / GPU 温度
- 可切换 CPU 和 GPU 显示模式
- 摄氏 / 华氏单位切换
- 彩色温度显示（可选）：
  - 蓝色：< 35°C（低温）
  - 绿色：35–45°C（正常）
  - 橙色：46–55°C（偏高）
  - 红色：≥ 56°C（过热）
- 图标前缀模式（可选）——温度前显示彩色圆点 ●，提升辨识度
- 仅圆点模式（可选）——只显示彩色圆点 ●，不显示数字
- 趋势指示（可选）——复用圆点：平稳 ●、上升 ▲、下降 ▼（等宽字形，不引起布局抖动）
- 风扇转速显示，含 RPM 范围（打开菜单时读取）
- 会话峰值——自上次睡眠唤醒 / 解锁至今的最高 / 最低温度（按模式统计），显示在菜单顶部
- 一键打开系统活动监视器
- 一键打开 GitHub 仓库
- 菜单内可直接重启或退出
- 菜单内显示版本号
- 可配置刷新间隔，提供预设（1秒 / 2秒 / 3秒 / 5秒 / 10秒 / 15秒 / 30秒 / 45秒 / 60秒）及微调（±1秒）
- 单位和语言切换收在「设置」二级菜单，主菜单保持精简
- 可在「设置」中手动重置会话峰值
- ⌥-点击菜单栏图标可在 CPU / GPU 之间快速切换
- 睡眠 / 锁屏时自动暂停采样，唤醒 / 解锁后恢复并重新开始统计
- 采样在后台串行队列进行，不阻塞界面；CPU 优先读取核心 die 传感器以降低开销
- 菜单栏图标提供无障碍标签，VoiceOver 可朗读当前温度与峰值
- 设置自动持久化，重启后保留
- 开机自启选项
- 中英文菜单语言切换（默认英文）
- 无 Dock 图标，仅驻留菜单栏

## 系统要求

- macOS 15.0 (Sequoia) 及以上
- 仅支持 Apple Silicon Mac（M 系列芯片），不支持 Intel Mac

## 实现原理

SwiftTempBar 通过 macOS 私有 IOKit/HID API 读取硬件温度传感器，通过 Apple SMC（系统管理控制器）读取风扇转速：

### 温度

1. **IOHIDEventSystemClientCreate** — 创建 HID 系统客户端
2. **IOHIDEventSystemClientSetMatching** — 按 `UsagePage=0xFF00, Usage=5` 过滤温度传感器
3. **IOHIDEventSystemClientCopyServices** — 枚举所有匹配的传感器服务
4. **IOHIDServiceClientCopyProperty** — 读取传感器名称（"Product"）
5. **IOHIDServiceClientCopyEvent** — 仅对与当前模式匹配的传感器获取温度事件（`kIOHIDEventTypeTemperature = 15`）
6. **IOHIDEventGetFloatValue** — 提取温度浮点值

传感器按名称前缀分类：
- **CPU**：`PMU tdie`（核心 die，优先），`PMU tdev`、`pACC MTR Temp`、`eACC MTR Temp` 作为兜底
- **GPU**：`GPU MTR Temp Sensor`、`PMU2 tdie`、`PMU2 tdev` 等

读取名称几乎不耗时，而获取事件相对昂贵，因此先匹配名称、只查询命中的传感器。CPU 先用一轮只读核心 die 传感器（`PMU tdie*`），只有在没有 die 传感器时才扫描更宽的兜底集合。

整个读取在专用串行队列执行，且上一次未完成时跳过本轮，主线程不会等待 HID。HID 客户端每次读取都重建而不缓存，以很低的代价保证传感器枚举的健壮性。

私有 API 通过 `dlopen`/`dlsym` 在运行时动态加载，无需桥接头文件或 ObjC。

### 风扇转速

1. **IOServiceMatching("AppleSMC")** — 打开 SMC 服务连接
2. **IOConnectCallStructMethod** — 发送 SMC 命令（读取键信息 / 读取数据）
3. **FNum** — 读取风扇数量（`ui8` 类型）
4. **F%dAc / F%dMn / F%dMx** — 读取每个风扇的当前 / 最小 / 最大转速（`flt` 或 `fpe2` 类型）

## 项目结构

```
Sources/
├── StatusBarController.swift   # 应用入口（@main）、菜单栏 UI、设置管理
├── TemperatureReader.swift     # HID 传感器读取（纯 Swift）
├── FanReader.swift             # SMC 风扇转速读取（纯 Swift）
├── Assets.xcassets/            # 应用图标
└── Info.plist
```

仅 3 个 Swift 源文件，无 Storyboard、无 ObjC、无第三方依赖。

## 构建

需要支持 Swift 6 的 Xcode 工具链。项目目标为 macOS 15.0，产物为 arm64-only 二进制。

```bash
xcodebuild -project SwiftTempBar.xcodeproj -scheme SwiftTempBar -configuration Release build
```

也可直接用 Xcode 打开 `SwiftTempBar.xcodeproj` 运行。

## 说明

- SwiftTempBar 使用了私有的 IOKit/HID 与 SMC 接口，仅供本地个人使用，不适合上架 Mac App Store。
- 温度直接读取硬件传感器，仅供参考，未经校准。

## 致谢

本项目灵感来源于并衍生自以下项目：

- [SolitaryJune/TempBarApp](https://github.com/SolitaryJune/TempBarApp) (BSD-3)
- [Cliffback/macos-temp-tool](https://github.com/Cliffback/macos-temp-tool) (BSD-3)
- [freedomtan/sensors](https://github.com/freedomtan/sensors) (BSD-3)

## 许可证

参见 [LICENSE](LICENSE)。
