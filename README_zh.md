# DeckBar

原生 macOS 菜单栏工具：集成显示器亮度与 DDC/CI 控制、系统性能监控、外设与蓝牙耳机音质保护、剪贴板历史、防休眠与 AI 编程额度聚合。基于 Swift 6 构建，单状态所有者与协议化系统后端。

[English README](README.md) · [官方网站](https://deckbar.wangdada8208.xyz/)

## 免费版 vs Pro 买断版（¥30 永久解锁）

免费版与 Pro 版使用同一个官网构建包，通过官网统一更新源（`https://deckbar.wangdada8208.xyz/api/updates/latest.json`）一键更新，无需 GitHub Token。

- **免费版（永久可用）**：菜单栏基础监控（CPU / 内存 / 电池）、软件遮罩调光、剪贴板历史（最近 20 条，点击复制）、蓝牙外设查看、外接硬盘安全推出、亮屏防休眠、应用内一键自动更新。
- **Pro 买断版（¥30 一次买断）**：AI 编程额度聚合与低额提醒（Claude Code / Codex / Cursor / Devin / Antigravity）、通用蓝牙耳机高音质保护与三档麦克风输入调度、USB-C 线缆与端口瓶颈诊断、系统进程占用下钻与安全结束、外接屏 DDC 硬件亮度同步、合盖防休眠、鼠标平滑滚动、剪贴板无限置顶 / 大图 / 一键自动粘贴。

Pro 授权采用纯离线 **Ed25519 数字签名验签**，激活过程不联网、不采集设备指纹、零遥测。

## 源码自编译 vs 官网正式版

本仓库采用 MIT 协议开源，开发者可在 macOS 14+ 与 Swift 6 环境下自行构建：

```sh
swift build -c release
swift test
scripts/build-app.sh
```

正式发布包默认开启 Pro 门控，在「设置 → DeckBar Pro」输入有效密钥即可永久解锁；源码自编译开发者可显式设置 `DECKBAR_SOURCE_BUILD=1` 体验全部功能。开源仓库不发布预编译 DMG/ZIP 成品，官网提供签名正式版下载。

## 隐私承诺

- 零遥测、零统计、零第三方广告或崩溃上报 SDK。
- 密钥保存于本机 `~/Library/Application Support/DeckBar/license.key`（目录 `0700`、文件 `0600`）。
- 剪贴板历史、进程信息与本地凭据绝不上传任何服务器。

## 在 Linux 运行跨平台测试

```sh
bash scripts/check-source-hygiene.sh
swift test -c release
```

## 开源协议

[MIT](LICENSE)。第三方致谢见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
