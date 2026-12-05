<p align="center">
  <strong>English</strong> | <a href="./README.zh-CN.md">中文</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/branding/opl-fleet-agent-logo-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/branding/opl-fleet-agent-logo.png" />
    <img src="assets/branding/opl-fleet-agent-logo.png" alt="OPL Fleet Agent app icon" width="128" />
  </picture>
</p>

<h1 align="center">OPL Fleet Agent</h1>

<p align="center"><strong>A quiet menu-bar and system-tray view of local Codex and Antigravity token throughput</strong></p>
<p align="center">macOS menu bar · Windows system tray · OPL Fleet Gateway integration</p>

<p align="center">
  <a href="https://github.com/gaofeng21cn/opl-fleet-agent/actions/workflows/ci.yml"><img src="https://github.com/gaofeng21cn/opl-fleet-agent/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/gaofeng21cn/opl-fleet-agent/releases/latest"><img src="https://img.shields.io/github/v/release/gaofeng21cn/opl-fleet-agent" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue.svg" alt="Apache-2.0 License"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-black.svg" alt="macOS 13 or later">
</p>

<p align="center">
  <a href="#what-it-is">Overview</a> ·
  <a href="#install-on-macos">Install</a> ·
  <a href="#opl-fleet-gateway-integration">Fleet Gateway</a> ·
  <a href="#privacy-boundary">Privacy</a> ·
  <a href="#documentation">Docs</a>
</p>

![OPL Fleet Agent panel](docs/assets/opl-fleet-agent-panel.png)

<table>
  <tr>
    <td width="33%" valign="top">
      <strong>Primary Use</strong><br/>
      See token throughput, request rate, and active sessions from recent Codex and Antigravity activity
    </td>
    <td width="33%" valign="top">
      <strong>Desktop Surfaces</strong><br/>
      A macOS menu bar app and a native Windows 11 system-tray app
    </td>
    <td width="33%" valign="top">
      <strong>Privacy Boundary</strong><br/>
      Reads local usage events, requires no API key, and does not upload conversation bodies
    </td>
  </tr>
</table>

> OPL Fleet Agent is operational telemetry, not billing data. It reports usage visible in local Codex logs and cannot prove which API key was charged or replace the server-side bill.

## For Users

### What it is

OPL Fleet Agent is a local-first desktop utility. It incrementally reads token-usage events
already written under local Codex `sessions` logs (and on macOS, Antigravity desktop/IDE
and `agy` CLI session transcripts) and turns them into a compact macOS menu bar or
Windows system-tray readout.

It does not launch, proxy, or modify agent requests. It only makes the statistics
already present in local session logs easier to see.

### What it shows

- Rolling token rates for `1m`, `5m`, `30m`, and `1h`
- Combined menu-bar rate plus per-source `Codex` and `Antigravity` breakdown and toggles on macOS
- Pluggable, fail-open dual-track fuel & subscription quota windows on macOS across separate `Codex`, `Antigravity`, and `Gemini App` pools (plus active local `Gemini App` task counts; unconfigured or offline external quota plugins hide silently without errors)
- Input, cached-input, output, and reasoning breakdowns
- Requests per minute, active sessions, and cache ratio
- Configurable refresh cadence (`5s`, `15s`, `30s`, or `1min` on macOS)
- Remembered menu-bar window, manual refresh, session-folder access, and launch at login
- Ed25519-verified in-app automatic updates on both desktops (Sparkle 2 plus Homebrew Cask on macOS; WinSparkle plus standalone Inno Setup installer on Windows)
- A JSON snapshot command for scripts and integrations
- OPL Fleet Gateway Direct discovery on macOS, plus optional aggregate-only Gateway pushes

Codex normally records usage after a model request completes, so the readout represents
completion-time throughput rather than per-streaming-chunk speed.

### Install on macOS

Requirements: macOS 13 Ventura or later. OPL Fleet Agent needs no API key of its own.

Install from the unified OPL Homebrew Tap:

```bash
brew tap gaofeng21cn/one-person-lab
brew install --cask opl-fleet-agent
```

You can also download `OPL-Fleet-Agent.dmg` and `OPL-Fleet-Agent.dmg.sha256` from the
[latest release](https://github.com/gaofeng21cn/opl-fleet-agent/releases/latest), verify
the checksum with `shasum -a 256 -c OPL-Fleet-Agent.dmg.sha256`, open the DMG, and drag
`OPL Fleet Agent.app` into `/Applications`.

Once installed, OPL Fleet Agent checks for signed updates automatically in the app
(powered by Sparkle 2, with manual "Check for Updates" in the panel and user confirmation
before installation). You can also upgrade explicitly via Homebrew
(`brew upgrade --cask opl-fleet-agent`).

Release builds are universal for Apple Silicon and Intel, signed with Apple Developer
ID, and notarized.

### Install on Windows

The Windows edition is a native .NET 8 WinForms tray app for Windows 11. Its standard
installer is self-contained and does not require a separate .NET runtime.

Download both files from the
[latest release](https://github.com/gaofeng21cn/opl-fleet-agent/releases/latest):

- `OPL-Fleet-Agent-Windows-win-x64-Setup.exe`
- `OPL-Fleet-Agent-Windows-win-x64-Setup.exe.sha256`

Installs target `%LOCALAPPDATA%\Programs\OPL Fleet Agent` (`OPLFleetAgent.exe`
alongside `WinSparkle.dll`). Once installed, OPL Fleet Agent checks for
Ed25519-signed updates automatically via WinSparkle (`windows-appcast.xml`),
with manual "Check for Updates" controls in the tray menu, dashboard header,
and Settings (plus an automatic-check toggle) and user confirmation before
installation. The installer is not yet Authenticode-signed, so Windows
may show an unknown-publisher or SmartScreen warning. GitHub Release provenance,
Ed25519 appcast signatures, SHA-256, and CI receipts do not replace Windows
code-signing trust.

See [`windows/README.md`](windows/README.md) for checksum verification, portable
installation, WSL paths, and current qualification boundaries.

### Where the data comes from

Default roots:

- Codex (macOS): `~/.codex/sessions`
- Codex (Windows): `%USERPROFILE%\.codex\sessions`
- Antigravity (macOS): `~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl` and `~/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl`

Set `CODEX_HOME`, `ANTIGRAVITY_HOME`, or `ANTIGRAVITY_CLI_HOME` when using custom homes.
Windows currently monitors Codex only and also supports an accessible WSL UNC path such as
`\\wsl.localhost\Ubuntu\home\<user>\.codex`.

### Accounting model

| Metric | Meaning |
| --- | --- |
| `token/s` | `total_tokens` completed inside the selected window, divided by the full window duration |
| Input | Input tokens, including the cached-input subset |
| Cached | Cached input shown separately and never added twice |
| Output | Output tokens, including the reasoning subset |
| Reasoning | Reasoning output shown separately and never added twice |
| Requests/min | Completion rate inside the selected window |
| Active sessions | Session files modified in the last two minutes, including requests still in progress |

### OPL Fleet Gateway integration

[OPL Fleet Gateway](https://github.com/gaofeng21cn/opl-fleet-cockpit) combines aggregate Codex
throughput from multiple computers with trusted-LAN telemetry for browser and Android ambient
displays. On macOS, OPL Fleet Cockpit can discover and view your Mac directly on the local
network without enabling Gateway pushes; in fleet mode, both macOS and Windows discover your
Gateway automatically, generate a per-device key on first connection, and start signed pushes
once you approve the six-digit pairing code (no shared token to copy, and integration can be
disabled or configured anytime in Settings).

Both local Direct reads and Gateway pushes share only allowlisted aggregates (machine label,
collection status, `1m` and `5m` throughput counters, active sessions, optional allowlisted
per-harness aggregates, host CPU/memory/network totals, and selected pet state) — never prompts,
replies, credentials, local paths, session IDs, or raw logs. For Bonjour/mDNS service names, Keychain/DPAPI private-key storage,
the full telemetry field list, and manual endpoints, see
[Agent operations](docs/operations.md#connect-a-desktop-to-fleet-gateway) and
[architecture](docs/architecture.md).

### Privacy boundary

- Parses only structural events required for accounting and deduplication.
- Reads log bytes but does not decode, retain, or render conversation bodies.
- Uses the network for GitHub Release update checks (Sparkle `appcast.xml`/DMG on
  macOS and WinSparkle `windows-appcast.xml`/Inno Setup installer on Windows), the
  macOS aggregate-only local Direct provider on the LAN, and optional Gateway
  discovery/pushes.
- Sends only allowlisted aggregates when OPL Fleet Gateway is enabled.
- Includes no analytics SDK, account system, or cloud session synchronization.
- Treats the Codex log format as an implementation dependency that may evolve.

## Documentation

- [Agent operations](docs/operations.md): configuration, headless push, and installed-runtime acceptance
- [Architecture](docs/architecture.md): collection, accounting, privacy, and Package boundaries
- [Development](docs/development.md): builds, tests, and release qualification
- [Windows installation](windows/README.md): native installer, portable archive, and WSL
- [Contributor instructions](AGENTS.md): editing rules and documentation lifecycle

OPL Fleet Agent is available under the [Apache License 2.0](LICENSE). Its accounting semantics were
informed by the public [Tokscale](https://github.com/junhoyeo/tokscale) project, but
OPL Fleet Agent is an independent implementation and does not embed Tokscale.

OPL Fleet Agent is an unofficial community project and is not affiliated with, endorsed by,
or sponsored by OpenAI.
