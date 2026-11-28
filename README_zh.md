# DeckBar

DeckBar 是一个原生 macOS 菜单栏应用。它把显示器控制、系统监控和防休眠放在一个入口里。V1 使用单主进程、单一状态所有者和协议化系统后端。

[English README](README.md)

## V1 范围

- 内置屏和外接屏亮度控制。
- Apple Silicon 外接屏的 DDC/CI 亮度、对比度、音量和静音协议。
- 不支持硬件 DDC 时自动使用软件调光。
- 一键熄灭屏幕，同时保持系统继续运行。
- 定时或永久防止系统闲置休眠。
- CPU、内存、磁盘、网络、温度、风扇和功耗监控。
- V2 和 V3 只显示明确入口。未启用的功能不展示假数据。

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

DDC/CI 是否可用取决于显示器和连接方式。显示器不回应 DDC/CI 时，DeckBar 使用软件调光遮罩。遮罩不接收鼠标事件，应用退出时会消失。

只在检测到外接屏在线时，DeckBar 才会黑掉内置屏。外接屏消失后，DeckBar 会恢复内置屏。

防休眠使用 `IOPMAssertionCreateWithName`。它只防止系统闲置休眠。它不会让电脑在合盖后继续运行。合盖不休眠属于 V2，因为它需要特权助手和安全保护。

传感器能力因机型而异。某项传感器不可用时，DeckBar 返回空值，不会让整个监控快照失败。
