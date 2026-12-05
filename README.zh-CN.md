<p align="center">
  <a href="./README.md">English</a> | <strong>中文</strong>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/branding/opl-fleet-agent-logo-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/branding/opl-fleet-agent-logo.png" />
    <img src="assets/branding/opl-fleet-agent-logo.png" alt="OPL Fleet Agent 应用图标" width="128" />
  </picture>
</p>

<h1 align="center">OPL Fleet Agent</h1>

<p align="center"><strong>在菜单栏或系统托盘中，安静地查看本机 Codex 与 Antigravity Token 吞吐</strong></p>
<p align="center">macOS 菜单栏 · Windows 系统托盘 · OPL Fleet Gateway 协同</p>

<p align="center">
  <a href="https://github.com/gaofeng21cn/opl-fleet-agent/actions/workflows/ci.yml"><img src="https://github.com/gaofeng21cn/opl-fleet-agent/actions/workflows/ci.yml/badge.svg" alt="持续集成"></a>
  <a href="https://github.com/gaofeng21cn/opl-fleet-agent/releases/latest"><img src="https://img.shields.io/github/v/release/gaofeng21cn/opl-fleet-agent" alt="最新版本"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue.svg" alt="Apache-2.0 许可证"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-black.svg" alt="macOS 13 或更高版本">
</p>

<p align="center">
  <a href="#这是什么">概览</a> ·
  <a href="#macos-安装">安装</a> ·
  <a href="#与-opl-fleet-gateway-协同">Fleet Gateway</a> ·
  <a href="#隐私边界">隐私</a> ·
  <a href="#文档导航">文档</a>
</p>

![OPL Fleet Agent 面板](docs/assets/opl-fleet-agent-panel.png)

<table>
  <tr>
    <td width="33%" valign="top">
      <strong>主要用途</strong><br/>
      查看最近一段时间内 Codex 与 Antigravity 已完成请求对应的 Token 吞吐、请求频率和活跃会话
    </td>
    <td width="33%" valign="top">
      <strong>桌面入口</strong><br/>
      macOS 菜单栏应用与 Windows 11 原生系统托盘应用
    </td>
    <td width="33%" valign="top">
      <strong>隐私边界</strong><br/>
      默认只读取本机统计事件，不需要 API Key，也不上传对话正文
    </td>
  </tr>
</table>

> OPL Fleet Agent 是运行观察工具，不是账单系统。它展示本机 Codex 日志中可见的用量，不能证明具体由哪个 API Key 计费，也不等同于服务端账单。

## 给用户

### 这是什么

OPL Fleet Agent 是一个本机优先的桌面小工具。它增量读取本机 Codex
`sessions` 目录（以及 macOS 上 Antigravity 桌面/IDE 与 `agy` CLI 的会话转录）中
已经写入的 Token 用量事件，把最近一段时间的吞吐显示在 macOS 菜单栏或 Windows 系统托盘中。

它不会启动或代理模型请求，也不会改变请求行为。它只是把原本分散在本地会话日志里的
统计信息整理成一个随时可见的本机仪表盘。

### 它能显示什么

- 最近 `1 分钟 / 5 分钟 / 30 分钟 / 1 小时` 的 Token 每秒吞吐
- macOS 菜单栏展示合并总速度，面板内提供 `Codex / Antigravity` 分源速度与独立开关
- macOS 插件化 Fail-Open 双轨燃料与订阅窗口面板：严格区分 `Codex`、`Antigravity` 与 `Gemini App` 三套独立额度池（并统计 `Gemini App` 本机活跃任务数；当 `CodexBar` 或本地探针未启动时自动静默收起对应项，零报错打扰）
- 输入、缓存输入、输出和推理 Token 分项
- 每分钟请求数、活跃会话数和缓存占比
- 可配置刷新频率（macOS 为 `5 秒 / 15 秒 / 30 秒 / 1 分钟`）
- 菜单栏统计区间记忆、手动刷新、会话目录快捷入口和登录时启动
- 双桌面均支持 Ed25519 验签的应用内自动更新（macOS 为 Sparkle 2 + Homebrew Cask，Windows 为 WinSparkle + 独立 Inno Setup 安装器）
- 面向脚本和自动化的 JSON 快照命令
- macOS 的 Direct 局域网发现，以及可选的 OPL Fleet Gateway 汇总指标上报

Codex 通常在一次模型请求完成后才写入用量，因此这里显示的是“完成时吞吐”，
不是按流式输出分片实时变化的瞬时速度。

### macOS 安装

系统要求为 macOS 13 Ventura 或更高版本。应用本身不需要 API Key。

通过统一的 OPL Homebrew Tap 安装：

```bash
brew tap gaofeng21cn/one-person-lab
brew install --cask opl-fleet-agent
```

也可以从[最新发布版本](https://github.com/gaofeng21cn/opl-fleet-agent/releases/latest)下载
`OPL-Fleet-Agent.dmg` 与 `OPL-Fleet-Agent.dmg.sha256`，运行
`shasum -a 256 -c OPL-Fleet-Agent.dmg.sha256` 校验后，打开 DMG 将
`OPL Fleet Agent.app` 拖入 `/Applications`。

安装完成后，macOS 端支持**应用内自动检查与确认更新**（基于 Sparkle 2，面板底部也提供手动「检查更新」入口）；同时你也可以随时通过 Homebrew 手动升级（`brew upgrade --cask opl-fleet-agent`）。

正式版同时支持 Apple Silicon 和 Intel Mac，使用 Apple Developer ID 签名并经过公证。

### Windows 安装

Windows 版是基于 .NET 8 WinForms 的 Windows 11 原生系统托盘应用。标准安装器
是自包含的，不需要额外安装 .NET 运行时。

从[最新发布版本](https://github.com/gaofeng21cn/opl-fleet-agent/releases/latest)下载：

- `OPL-Fleet-Agent-Windows-win-x64-Setup.exe`
- `OPL-Fleet-Agent-Windows-win-x64-Setup.exe.sha256`

安装会写入 `%LOCALAPPDATA%\Programs\OPL Fleet Agent`（包含 `OPLFleetAgent.exe` 与 `WinSparkle.dll`）。
安装完成后，Windows 端通过 **WinSparkle** 自动检查 Ed25519 签名的 `windows-appcast.xml` 更新，托盘菜单、主面板顶栏与设置页均提供手动「检查更新」与「自动检查更新」开关，安装前需用户确认并完成公钥验签。
当前安装器尚未使用 Authenticode 签名，因此 Windows 可能显示未知发布者
或 SmartScreen 提示；发布页、Ed25519 appcast 签名、SHA-256 和持续集成记录可以证明仓库来源，但不能替代
Windows 代码签名信任。

完整校验、便携版安装、WSL 目录选择和当前验证边界见
[`windows/README.md`](windows/README.md)。

### 数据从哪里来

默认目录：

- Codex（macOS）：`~/.codex/sessions`
- Codex（Windows）：`%USERPROFILE%\.codex\sessions`
- Antigravity（macOS）：`~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl` 与 `~/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl`

如果数据目录不在默认位置，可通过 `CODEX_HOME`、`ANTIGRAVITY_HOME` 或 `ANTIGRAVITY_CLI_HOME`
指定。Windows 版目前仅监控 Codex，也支持可访问的 WSL UNC 路径，例如
`\\wsl.localhost\Ubuntu\home\<user>\.codex`。

### 统计口径

| 指标 | 含义 |
| --- | --- |
| `Token/s` | 选定时间窗内已完成请求的 `total_tokens`，除以完整时间窗长度 |
| 输入 | 输入 Token，包含缓存输入子集 |
| 缓存 | 缓存输入 Token，单独展示但不会重复加总 |
| 输出 | 输出 Token，包含推理输出子集 |
| 推理 | 推理输出 Token，单独展示但不会重复加总 |
| 请求/分钟 | 选定窗口内完成请求的频率 |
| 活跃会话 | 最近两分钟修改过的会话文件数，包括尚未完成的请求 |

### 与 OPL Fleet Gateway 协同

[OPL Fleet Gateway](https://github.com/gaofeng21cn/opl-fleet-cockpit) 用于把多台电脑上的 Codex
汇总指标与局域网网络状态集中展示在浏览器或 Android 常驻屏上。在 macOS 上，OPL Fleet Cockpit
无需开启 Gateway 推送即可在局域网内直接发现并查看本机只读状态；开启舰队模式后，macOS 与
Windows 桌面端均会自动发现局域网内的 Gateway、在首次连接时生成独立设备密钥，并在你核对六位配对码
批准后开始签名上报（无需手动复制共享令牌，也可随时在设置中停用或配置）。

无论是局域网直连还是 Gateway 上报，都只发送允许清单内的汇总指标（机器标签、采集状态、
`1 分钟 / 5 分钟` 吞吐计数、活跃会话数、可选的允许清单内多 Harness 汇总与主机 CPU/内存/网络汇总、
以及宠物状态），绝不包含提示词、回复正文、凭据、本地路径、会话标识或原始日志。关于 Bonjour/mDNS 服务名、Keychain/DPAPI
私钥存储、完整上报字段与手工连接方式，请参阅[Agent 运维](docs/operations.md#connect-a-desktop-to-fleet-gateway)与[架构](docs/architecture.md)。

### 隐私边界

- 只解析统计和去重所需的结构化事件；扫描器读取日志字节，但不解码、保留或展示对话正文。
- 网络访问仅用于检查和下载 GitHub 发布版本（macOS 的 Sparkle `appcast.xml`/DMG 更新与 Windows 的 WinSparkle `windows-appcast.xml`/安装器更新）、macOS 局域网只含汇总数据的 Direct 服务，以及可选的 Gateway 发现和上报。
- 启用 OPL Fleet Gateway 后，只在用户选择的局域网服务端上报允许清单内的汇总指标。
- 没有分析 SDK、账户系统或云端会话同步。
- 本机日志格式属于实现依赖；未来 Codex 版本变化可能需要更新解析器。

## 文档导航

- [Agent 运维](docs/operations.md)：配置、无界面上报与安装后验收
- [架构](docs/architecture.md)：采集、统计口径、隐私与 Package 边界
- [开发](docs/development.md)：构建、测试与发布验证
- [Windows 安装](windows/README.md)：标准安装器、便携包与 WSL
- [贡献者规则](AGENTS.md)：编辑约束与文档生命周期

项目采用 [Apache License 2.0](LICENSE)。统计口径参考了公开的
[Tokscale](https://github.com/junhoyeo/tokscale) 项目，但 OPL Fleet Agent 是独立实现，
不包含 Tokscale 代码。

OPL Fleet Agent 是非官方社区项目，与 OpenAI 不存在隶属、赞助或背书关系。
