<div align="center">

# MoePeekPlus

[![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/E1V62BT4K7)

**Native macOS AI Selection, Multi-Lens Explanation & Offline/Custom-Gateway OCR Workbench**

[简体中文](README_zh.md) · [Releases](https://github.com/zhuzhuyule/MoePeekPlus/releases) · [Changelog](CHANGELOG.md) · [Issues](https://github.com/zhuzhuyule/MoePeekPlus/issues)

[![GitHub Stars](https://img.shields.io/github/stars/zhuzhuyule/MoePeekPlus?style=flat-square&logo=github&color=F59E0B)](https://github.com/zhuzhuyule/MoePeekPlus/stargazers)
[![macOS 15+](https://img.shields.io/badge/macOS-15.0%2B-0F172A?style=flat-square&logo=apple)](https://github.com/zhuzhuyule/MoePeekPlus/releases)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-2563EB?style=flat-square)](LICENSE)

> ⭐ **Like MoePeekPlus?** Leaving a **[Star](https://github.com/zhuzhuyule/MoePeekPlus)** is the easiest way to support the project and help more macOS users discover it.

</div>

---

**MoePeekPlus** is a lightweight, native Swift 6 macOS menu-bar workbench built for instant text selection, screenshot OCR, multi-perspective AI explanation, and offline developer micro-tools — with zero Electron bloat, automatic macOS Light/Dark adaptation, and 100% open-source BYOK (Bring Your Own Key) freedom.

<div align="center">
  <img src="docs/images/popup-panel@2x.png" width="720" alt="MoePeekPlus popup panel — KISS lens explaining selected text via a local Ollama model">
</div>

## Key Highlights

- **4-Slot Concurrent Workbench (`Translate` / `Explain` / `Ask` / `Pure OCR`)**: Switch tabs freely without cancelling in-flight streams; each tab caches and completes independently in the background.
- **Configurable Top Bar & Multi-Lens `Explain ▾` Split Menu**:
  - 7 built-in lenses (`Standard`, `ELI5`, `KISS`, `Feynman`, `First Principles`, `Critical / Devil's Advocate`, `Actionable`) + up to 6 user-defined custom lenses.
  - Click once for instant single-lens output, or check **2–3 lenses** to run a single combined multi-perspective request.
- **Screenshot & Pure OCR Power Tools**:
  - Offline **Apple Vision** by default (zero data leaves your Mac), plus optional self-hosted OCR gateways (Indra / RapidOCR) and custom Vision-LLM (VLM) OCR with automatic Apple Vision fallback.
  - Built-in **universal offline QR/Barcode scanner** across all OCR engines (with Wi-Fi / TOTP secret masking and concealed pasteboard flags).
  - 5 one-click OCR post-processing actions right in the Pure OCR top bar: `Table → Markdown`, `Formula → LaTeX`, `Code Restore`, `Receipt / Info Extract`, `Smart Reflow`.
- **Smart Floating Capsule & Non-Scrolling `More ▾` Menu**:
  - Drag-reorderable first-level capsule actions (independent configs for text selection vs. screenshot), including optional `ELI5`, `KISS`, `Copy & Dismiss`, and `Browser Search`.
  - Zero-latency local micro-tools (only surfaced when relevant): URL clean/decode/QR, FX & unit conversion, math evaluation, timestamp/color/JWT/Cron/Unicode/case conversion, and secret-redacted copy.
  - Context-aware `More ▾` menu capped at 8 items with zero scrolling, zero focus stealing, and per-app `Option (⌥)-only` or disabled rules.
- **Zero-Cost Local & Flexible AI Routing**:
  - 3-tier routing (`Fast` / `Advanced` / `Dedicated Translation` + independent `Vision` tier) across OpenAI-compatible APIs, Anthropic, Ollama, LM Studio, free translators, and local logged-in **ACP CLI** agents (`agy`, `opencode`, `gemini`, `claude`, `codex`) with Free-First dynamic model sorting.
  - Quick lookup window (`peek <word>` CLI & `moepeekplus://lookup?q=...`) and opt-in clipboard monitor with secret filtering.
- **Crisp Flat Patch UI**: Dual-ring high-definition borders visible over any white, black, or vivid background; automatically follows macOS Light / Dark mode with WCAG AA contrast.

## Evolution from `cosZone/MoePeek`

MoePeekPlus is a deeply refactored evolution of the open-source [cosZone/MoePeek](https://github.com/cosZone/MoePeek) project (AGPL-3.0).

| Area | Upstream `MoePeek` | `MoePeekPlus` |
| :--- | :--- | :--- |
| **Core Workflow** | Translation popup + basic OCR | 4-slot concurrent workbench (`Translate / Explain / Ask / Pure OCR`) with background keep-alive |
| **Explain & AI** | Translation only | 7 built-in lenses (`ELI5`, `KISS`, `Feynman`, `First Principles`, `Critical`, `Actionable`) + multi-select combo (`≤3`) + custom lenses + multi-turn follow-up |
| **OCR & Vision** | Apple Vision OCR | Apple Vision + self-hosted OCR gateway + custom VLM OCR + universal offline QR/Barcode scanner + 5 OCR post-processing actions (`Table→MD`, `Formula→LaTeX`, `Code Restore`, etc.) |
| **Floating Capsule** | Single hover/click icon | Customizable first-level capsule + smart trailing micro-tools (FX/Units/JWT/Cron/Color/Math/Redact) + context-aware non-scrolling `More ▾` menu |
| **Model & Cost Options** | Cloud API / Apple Translation | 3-tier + Vision routing, Keychain secret store, local **ACP CLI** zero-cost integration, optional one-click official channel config with 1-click BYOK rollback |
| **Distribution & Updates** | Sparkle auto-updater | Zero Sparkle, manual GitHub Releases check, independent bundle `com.zac.MoePeekPlus` |

## Installation

1. Download the latest `MoePeekPlus-v*-macOS.dmg` from [GitHub Releases](https://github.com/zhuzhuyule/MoePeekPlus/releases).
2. Drag `MoePeekPlus.app` into `/Applications`.
3. Grant **Accessibility** (for text selection) and **Screen Recording** (for screenshot OCR) on first launch.
4. *(Optional CLI)* Link `Scripts/peek` to `/opt/homebrew/bin/peek` for instant terminal lookup (`peek ephemeral`).

<div align="center">
  <img src="docs/images/drag-token@2x.png" width="560" alt="Grant Accessibility by dragging the MoePeekPlus token into System Settings">
</div>

> If a release build is ad-hoc signed rather than notarized, run `xattr -cr /Applications/MoePeekPlus.app` once before opening.

## Configuration & Pricing Model

MoePeekPlus is **100% free and open-source (AGPL-3.0)** with **zero feature paywalls**:

1. **BYOK / Local Free (Default)**: Use Apple Vision OCR, Apple Translation, Ollama/LM Studio, local ACP CLI tools, or your own OpenAI/Anthropic/DeepSeek API keys directly — everything is stored locally in macOS Keychain.
2. **Optional Official One-Click Config**: For users who prefer not to manage API keys, OCR servers, or TTS gateways themselves, **Settings → About → One-Click Official Config** supports pasting a redemption code, `moepeekplus://configure?...` link, or config JSON (with explicit preview confirmation and **1-click rollback to BYOK**).

<div align="center">
  <img src="docs/images/about-settings@2x.png" width="620" alt="About &amp; settings — Sparkle auto-update with hourly / daily / weekly check frequency">
</div>

## Build from Source

Requires macOS 15+, Xcode 16+, and [Tuist](https://tuist.io) (managed via `.mise.toml`):

```bash
cp Configurations/Signing.xcconfig.example Configurations/Signing.xcconfig
tuist install && tuist generate --no-open
xcodebuild test -workspace MoePeekPlus.xcworkspace -scheme MoePeekPlus -destination 'platform=macOS' CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO
```

## Origin & License

MoePeekPlus is derived from and deeply evolved upon [cosZone/MoePeek](https://github.com/cosZone/MoePeek) (licensed under **GNU AGPL-3.0**). We gratefully acknowledge the original author's clean Swift 6 foundation.

The MoePeekPlus desktop client source code is released under the **GNU Affero General Public License v3.0** — see [LICENSE](LICENSE) for full terms.

## Support the Project

If MoePeekPlus saves you time every day, giving this repository a **⭐ Star** or opening an issue with feedback already means a lot!

<div align="center">
  <img src="docs/images/sponsor-card@2x.png" width="520" alt="Voluntary sponsorship — WeChat / Alipay QR codes and Ko-fi badge">
</div>

<details>
<summary>☕ Want to buy the author a coffee? (100% voluntary)</summary>

<br>

MoePeekPlus will always stay free and open-source with zero feature paywalls. If you'd like to voluntarily support ongoing maintenance and macOS compatibility updates:

- **Support Page**: https://support.ause.cc/?product=moepeekplus
- **In-App Support Entry**: `Settings → About → Voluntary Sponsorship`

Thank you for using MoePeekPlus!

</details>
