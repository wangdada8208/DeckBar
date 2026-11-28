# Mac 状态栏全能工具设计方案（暂定名：DeckBar）

## 1. 产品定位与目标

一款原生、轻量的 macOS 状态栏常驻软件，把日常高频的 6 组能力收敛到一个入口里：

1. 外接与内置显示器控制（亮度、音量、对比度、一键息屏）
2. Mac 系统监控（CPU、内存、储存、温度/风扇/功耗、实时网速）
3. Type-C / 雷雳接口实时识别（协议、速率、供电功率、视频通道与瓶颈提醒）
4. 电源与防休眠控制（一键息屏但继续运行、防休眠定时、合盖不休眠）
5. 本地 Agent 账号额度面板（统一查看各家剩余额度与重置倒计时）
6. 极低常驻开销（目标空闲内存低于 40 MB，空闲 CPU 占用低于 0.5%）

---

## 2. 架构方案对比与选型

### 技术栈
- **语言与界面**：Swift 6 + SwiftUI + AppKit（`NSStatusItem` + `NSPopover`）
- **最低系统**：macOS 14 Sonoma（优先适配 Apple Silicon M1–M4，兼容 Intel Mac）
- **分发方式**：独立签名与公证的 DMG 安装包 + Homebrew（不进 App Store，因为 App Store 沙盒禁止 DDC/CI 硬件控制、系统电源控制、传感器读取与读取本机 Agent 状态目录）

### 方案对比

| 维度 | 方案 A：各功能各自轮询并调用外部命令 | 方案 B（推荐）：单主进程统一引擎 + 按需特权小助手 |
|---|---|---|
| CPU 与续航开销 | 多定时器各自唤醒，掉电明显 | 统一节拍调度，面板收起时自动降频，接口靠热插拔事件驱动 |
| 状态一致性 | 多处改电源或亮度容易互相覆盖 | 每个领域只有一个状态所有者，界面只读统一状态树 |
| 合盖防休眠安全性 | 异常退出时可能残留 `disablesleep 1`，放包里过热 | 特权小助手自带低电量、过温与退出自动恢复保护 |
| 维护难度 | 高，改动容易互相影响 | 低，6 个模块清晰隔离，可按 V1 → V2 → V3 逐步交付 |

**选型结论**：采用 **方案 B**。

---

## 3. 模块划分与核心接口草图

```text
DeckBar.app
├── AppUI/                     # 状态栏图标管理、刘海屏聚合模式、380px 原生毛玻璃弹窗
├── CoreStore/                 # @Observable 统一状态树，界面唯一数据源
├── Modules/
│   ├── DisplayController/     # 显示器列表、亮度/音量/对比度、DDC/CI、软调光兜底、一键息屏
│   ├── TelemetryEngine/       # 统一节拍器 + CPU/内存/磁盘/传感器/网速采集器
│   ├── UsbCInspector/         # IOKit 热插拔监听 + 协议/速率/PD 功率/Alt Mode 解析与瓶颈诊断
│   ├── PowerKeeper/           # 防休眠锁（IOPMAssertion）+ 一键息屏保活 + 合盖不休眠保护阀
│   └── AgentQuotaHub/         # 插件化 Provider 接口 + 各本地 Agent 额度读取器
└── PrivilegedHelper/          # 极简 SMAppService 助手（仅在开启「不插电合盖不休眠」时按需安装）
```

### 核心 Swift 协议与数据模型草图

```swift
// 1. 显示器状态（单一所有者：DisplayController）
struct DisplayItem: Identifiable, Sendable {
    let id: CGDirectDisplayID
    let name: String
    let isBuiltIn: Bool
    let controlMode: DisplayControlMode // .appleNative | .ddcHardware | .softwareDimming
    var brightness: Double              // 0.0 ... 1.0
    var volume: Double?                 // nil 表示该屏不支持音量
    var supportsHardwareDDC: Bool
}

// 2. 系统监控快照（单一所有者：TelemetryEngine）
struct SystemSnapshot: Sendable {
    let cpuTotal: Double
    let cpuPerformanceCores: Double
    let cpuEfficiencyCores: Double
    let memoryUsedBytes: UInt64
    let memoryTotalBytes: UInt64
    let memoryPressure: MemoryPressureLevel
    let diskFreeBytes: UInt64
    let diskReadBytesPerSec: UInt64
    let diskWriteBytesPerSec: UInt64
    let cpuTempCelsius: Double?
    let fanRpm: [Int]
    let systemPowerWatts: Double?
    let netDownBytesPerSec: UInt64
    let netUpBytesPerSec: UInt64
}

// 3. Type-C 接口诊断（单一所有者：UsbCInspector）
struct UsbCPortStatus: Identifiable, Sendable {
    let id: String                      // 物理口标识，如 "左侧前口 / Port 1"
    let connectedDeviceName: String?
    let linkProtocol: String            // USB 2.0 / USB 3.2 Gen2 / USB4 / Thunderbolt 4
    let negotiatedSpeedMbps: Int?       // 实际协商速率
    let pdVoltageVolts: Double?         // 当前协商电压
    let pdCurrentAmps: Double?          // 当前协商电流
    let pdPowerWatts: Double?           // 当前协商功率
    let dpAltModeActive: Bool           // 是否正在传输视频信号
    let bottleneckWarning: String?      // 例如："高速口当前仅 480Mbps，疑似充电线或低速线"
}

// 4. 电源防休眠状态（单一所有者：PowerKeeper）
enum SleepKeepMode: Sendable {
    case off
    case indefinite
    case timed(until: Date)
    case untilBatteryBelow(percent: Int)
}

struct PowerKeepState: Sendable {
    var preventIdleSleep: SleepKeepMode
    var allowClosedLidOnBattery: Bool   // 需特权小助手，附带低电/高温自动关闭保护
    var autoDisableBatteryThreshold: Int // 默认 20%
    var autoDisableTempCelsius: Double   // 默认 85°C
}

// 5. 本地 Agent 额度接口（单一所有者：AgentQuotaHub）
protocol AgentQuotaProvider: Sendable {
    var providerID: String { get }
    var displayName: String { get }
    func isInstalledLocally() -> Bool
    func fetchQuota() async -> AgentQuotaSnapshot
}

struct AgentQuotaSnapshot: Identifiable, Sendable {
    let id: String
    let displayName: String
    let status: QuotaStatus             // .ok | .warning | .exhausted | .signedOut | .unavailable
    let remainingPercent: Double?       // 0.0 ... 100.0
    let usageSummary: String            // 例如："已用 26% · 3 小时后重置"
    let resetsAt: Date?
    let updatedAt: Date
}
```

---

## 4. 必须提前讲清的 2 个硬件与系统边界

### 边界 1：Type-C 线材规格识别
- **软件能直接读到**：当线的另一端接了显示器、移动硬盘、扩展坞或充电器时，macOS IOKit 可以直接读出当前协商协议（USB 2.0 / 3.x / USB4 / 雷雳 3/4/5）、协商速率、PD 供电电压/电流/瓦数、是否启用视频通道，并能自动识别异常瓶颈（例如雷雳口只跑出 480Mbps，直接提示疑似充电线）。
- **纯软件做不到**：如果线只插了一头（另一头悬空），或者用 40Gbps 雷雳线去接一个 USB 2.0 鼠标，macOS 无法绕过硬件芯片读出线材未触发档位的完整 E-Marker 标称上限（这属于 Power-Z 类专用硬件测试仪的能力）。界面会明确标出「当前协商规格」，绝不猜测或编造数字。

### 边界 2：盒盖不休眠
- 插着电源和外接显示器时，macOS 原生就支持合盖运行，不需要额外权限。
- 如果要求**不插电源或不接外接屏也合盖不休眠**，必须通过 `pmset -b disablesleep 1` 实现，这需要一次管理员授权安装极简特权小助手。
- 为防止笔记本放进背包后过热或耗尽电池，设计上强制自带三道保险：电量低于阈值（默认 20%）自动恢复、温度过高（默认 85°C）自动恢复、应用退出或点击关闭时立刻恢复。

---

## 5. 状态栏与弹窗交互设计

### 状态栏顶部（适配刘海屏，支持精简/详细切换）
- **精简模式（默认）**：1 个主图标 + 关键摘要（如 `CPU 16% · ↓1.8M · 🤖78%`），不挤占刘海屏空间。
- **自定义模式**：用户可自由勾选要在顶部常驻的项（CPU、内存、网速、温度、防休眠红点、Agent 最低额度提示）。

### 弹出主面板（宽度 380px，原生毛玻璃风格）
1. **顶部快捷操作条（点开 1 秒直达）**：
   - `一键息屏（继续运行）`
   - `永不休眠`（点击开关，右键/下拉选 15 分钟 / 1 小时 / 4 小时 / 永久）
   - `合盖不休眠`（带电量保护状态徽章）
2. **四个主标签页**：
   - **显示**：内置屏 + 所有外接屏亮度与音量滑块、一键同步亮度、内置屏/外接屏一键开关。
   - **系统**：CPU 性能核/能效核曲线、内存压力、磁盘剩余与读写速度、温度/风扇/功耗、上下行网速。
   - **接口**：按左右接口分组列出每个 Type-C 口的实时速率、供电瓦数、显示通道和低速线提醒。
   - **额度**：按本地已登录的 Agent 自动展示卡片（剩余百分比进度条、重置倒计时、一键刷新、异常状态提示）。

---

## 6. 分期交付路线（小步交付，每期可上真机验收）

| 阶段 | 交付内容 | 验收标准 |
|---|---|---|
| **V1（核心可用）** | 状态栏骨架 + 显示器亮度/音量（Apple 原生 + DDC/CI + 软调光兜底）+ CPU/内存/磁盘/温度/网速 + 永不休眠定时 + 一键息屏继续运行 | 离线单测 + 云端 Mac 编译通过；空闲内存 < 40 MB |
| **V2（硬件差异化）** | Type-C 接口协议/速率/PD 功率/视频通道识别与瓶颈提醒 + 合盖不休眠特权小助手及低电/过温自动恢复保护 | IOKit 解析单测覆盖常见 USB/雷雳/PD 场景 + 云端 Mac 构建通过 |
| **V3（Agent 额度与分发）** | 本地 Agent 额度中心（首批 Claude Code、Codex、Antigravity / Gemini、Devin、Cursor）+ 低额度提醒 + DMG 打包 | 各 Provider 隔离离线单测全绿 + 可安装 DMG 成品 |

---

## 7. 开工前确认项（均附推荐默认）

1. **「一键显示器，咱电脑正常运行」的具体动作**：
   - 推荐默认：**一键熄灭全部屏幕但保持系统不休眠继续运行**（同时在「显示」页顺手提供「单独关闭内置屏，只用外接屏」的快捷开关）。
2. **本地 Agent 额度监控的首批清单**：
   - 推荐默认：**Claude Code、Codex、Antigravity / Gemini、Devin、Cursor**（自动检测本机已装项目，未装的自动隐藏）。
3. **项目名称与是否立即开工**：
   - 暂定名 **DeckBar**（你可指定其他名字）。确认后我即可新建仓库并按 V1 → V2 → V3 推进开发与云端 Mac 构建检查。
