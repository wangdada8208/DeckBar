# DeckBar

DeckBar 是一个原生 macOS 菜单栏应用。它把显示器控制、系统监控和防休眠放在一个入口里。V1 使用单主进程、单一状态所有者和协议化系统后端。

[English README](README.md)

## 集成版 v1.0 范围

- 内置屏和外接屏亮度控制。
- Apple Silicon 外接屏的 DDC/CI 亮度、对比度、音量和静音协议。
- 不支持硬件 DDC 时自动使用软件调光。
- 一键熄灭屏幕，同时保持系统继续运行。
- 定时或永久防止系统闲置休眠。
- CPU、内存、磁盘、网络、温度、风扇和功耗监控。
- USB-C 和雷雳接口检查。它显示当前协商速率、供电、视频通道和瓶颈提醒。
- 通过特权助手控制合盖不休眠。它包含低电量、高温、心跳租约和退出恢复保护。
- 本地检查 Claude Code、Codex、Antigravity / Gemini、Devin 和 Cursor 的额度。
- 硬件或账号不可用时，DeckBar 不展示假数据。

## 目录结构

```text
Sources/DeckBarCore      跨平台领域逻辑和统一状态协调器
Sources/DeckBarMacOS     macOS 系统后端和菜单栏界面
Sources/DeckBar          可执行程序入口
Tests/DeckBarCoreTests   可在 Linux 运行的单元测试
scripts/build-app.sh     macOS 应用组装脚本
docs/DESIGN.md           产品和架构设计
```

`DeckBarCore` 不依赖 AppKit 或 IOKit。它可以在 Linux 编译和测试。macOS 专用代码都在 `#if os(macOS)` 中。

## 在 Linux 编译和测试

安装 Swift 6.0.3 或更新版本，然后运行：

```sh
swift build
swift test
```

## 在 macOS 组装应用

使用 macOS 14 或更新版本，并使用 Swift 6 或更新版本：

```sh
swift build
swift test
scripts/build-app.sh
```

脚本会生成 `dist/DeckBar.app`。Bundle ID 是 `com.wangdada8208.deckbar`。

## 硬件边界

USB-C 检查只报告当前协商结果。它不会猜线材或设备的最高规格。

DDC/CI 是否可用取决于显示器和连接方式。显示器不回应 DDC/CI 时，DeckBar 使用软件调光遮罩。遮罩不接收鼠标事件，应用退出时会消失。

只在检测到外接屏在线时，DeckBar 才会黑掉内置屏。外接屏消失后，DeckBar 会恢复内置屏。

防休眠使用 `IOPMAssertionCreateWithName`。合盖不休眠使用可选的 `DeckBarPowerHelper` 系统助手。macOS 批准助手后，才能关闭合盖睡眠。租约到期、触发安全限制或应用退出时，助手会恢复正常睡眠。

传感器能力因机型而异。某项传感器不可用时，DeckBar 返回空值，不会让整个监控快照失败。
