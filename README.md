<div align="center">

# MoePeekPlus

**Native macOS Selection Translation, Multi-Lens AI Explainer & Offline/Custom-Gateway OCR Workbench**

[简体中文](README_zh.md) · [Releases](https://github.com/zhuzhuyule/MoePeekPlus/releases) · [Changelog](CHANGELOG.md) · [Issues](https://github.com/zhuzhuyule/MoePeekPlus/issues)

[![GitHub Stars](https://img.shields.io/github/stars/zhuzhuyule/MoePeekPlus?style=flat-square&logo=github&color=F59E0B)](https://github.com/zhuzhuyule/MoePeekPlus/stargazers)
[![macOS 15+](https://img.shields.io/badge/macOS-15.0%2B-0F172A?style=flat-square&logo=apple)](https://github.com/zhuzhuyule/MoePeekPlus/releases)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-2563EB?style=flat-square)](LICENSE)

</div>

---

**MoePeekPlus** is a native Swift 6 macOS menu-bar workbench with zero Electron bloat, non-focus-stealing popups, and automatic Light/Dark mode adaptation. It consolidates selection translation, multi-lens AI explanation, multi-turn Q&A, screenshot OCR, and offline micro-tools into one lightweight panel — 100% open-source (AGPL-3.0) with full Bring-Your-Own-Key (BYOK) and local-model support.

<div align="center">
  <img src="docs/images/popup-panel@2x.png" width="720" alt="MoePeekPlus popup panel — KISS lens explaining selected text via a local Ollama model">
</div>

## End-to-End Workflows

Select text in any app to surface a non-focus-stealing floating orb near your cursor. In **Settings → Quick Interactions**, you can switch freely between the **Horizontal Floating Bar** and the **8-Sector Radial Wheel** depending on your habit (with independent action ordering for text selection and screenshot capture):

### Flow A: Floating Action Bar (Select → Orb → Hover Bar → Translation & Live FX)

Select `$2,499 USD with 64GB unified memory` in a document → floating orb appears → hover to expand the horizontal capsule bar (showing a live `≈ ¥18,120` FX badge) → click **Translate** to open the translation and currency conversion popup.

<div align="center">
  <img src="docs/images/selection-banner-flow.gif" width="720" alt="Floating action bar end-to-end flow — select text, expand bar with live FX badge, and click Translate for results">
</div>

### Flow B: Radial Action Wheel (Select → Orb → Hover Wheel → Sector Action)

Select `AsyncThrowingStream(bufferingPolicy: .bufferingNewest(64))` in Swift code → floating orb appears → hover to expand the 8-sector radial wheel → sweep over and click the **KISS** sector to open a concise one-line explanation popup.

<div align="center">
  <img src="docs/images/selection-wheel-flow.gif" width="720" alt="Radial action wheel end-to-end flow — select Swift code, expand wheel, and trigger the KISS sector">
</div>

## Feature Modules in Action

### 1. Radial Action Wheel & Floating Bar Details

- **How to Use**: Select text or capture a screenshot in any app to surface a non-focus-stealing trigger near your cursor. Hover to expand the **8-sector radial wheel** (click a slice or flick-release to trigger), or switch to the **horizontal floating action bar** in settings — both support independent action ordering for text selection and screenshot modes.
- **What You Get**: When prices, links, or structured tokens are detected, live conversions (such as `≈ ¥983.81`) appear directly inside the wheel sector and floating bar, with synchronized center prompts and instant copy feedback.

<div align="center">
  <img src="docs/images/wheel-demo.gif" width="420" alt="MoePeekPlus radial wheel demo — hovering across Translate, KISS, Ask, and live FX conversion">
</div>

<br>

<table align="center">
  <tr>
    <td align="center" width="30%">
      <img src="docs/images/wheel-overview@2x.png" width="190" alt="Radial wheel overview">
      <br><sub>Radial wheel overview</sub>
    </td>
    <td align="center" width="30%">
      <img src="docs/images/wheel-action@2x.png" width="190" alt="Selected wheel sector and center action hint">
      <br><sub>Active sector &amp; center hint</sub>
    </td>
    <td align="center" width="40%">
      <img src="docs/images/banner-actions@2x.png" width="280" alt="Horizontal floating action bar with live FX pill">
      <br><sub>Floating action bar with live FX</sub>
    </td>
  </tr>
</table>

### 2. Concurrent Multi-Engine Translation & KISS / ELI5 Lenses

- **How to Use**: Click **Translate** or **Explain** to enter the 4-slot concurrent workbench (`Translate / Explain / Ask / OCR`). Translation runs multiple configured engines concurrently side-by-side. Open **Explain ▾** to switch across **7 built-in lenses** (`Standard`, `ELI5`, `KISS`, `Feynman`, `First Principles`, `Critical`, `Actionable`) in one click, or check **2–3 lenses** together to compare them in a single combined request (plus up to 6 custom lenses). Switching tabs keeps background streams alive and caches every result.
- **What You Get**: Compare literal Google Translate output alongside GPT-4o mini side-by-side, then switch straight into **KISS** (one-sentence core takeaway) or **ELI5** (plain everyday analogy) without re-selecting text.

<div align="center">
  <img src="docs/images/translate-lens-demo.gif" width="720" alt="Concurrent multi-engine translation and Explain tab switching between KISS and ELI5 lenses">
</div>

### 3. Screenshot Pure OCR & Live Micro-Data Banner

- **How to Use**: Press the screenshot shortcut to capture any screen region offline via **Apple Vision** by default (or route through a self-hosted Indra/RapidOCR gateway or custom VLM with automatic Vision fallback). Detected entities appear immediately in an interactive micro-data banner above the editor; dragging a partial selection inside the OCR text **recalculates** amounts, formulas, or URLs in real time. Built-in post-processing includes `Plain Copy`, `Smart Reflow`, `Table → Markdown`, `Formula → LaTeX`, `Code Restore`, `Info Extract`, and `Unwrap Lines`, alongside universal offline QR/Barcode scanning with Wi-Fi / TOTP secret masking.
- **What You Get**: Capturing mixed text automatically corrects `も7.499,99` to Turkish Lira (TRY → `≈ ¥983.81`, `$147.15`, `€135.94`), surfaces map-ready addresses, evaluates math like `1280 * 0.85`, extracts clickable URLs, and updates the banner live as you highlight sub-selections.

<div align="center">
  <img src="docs/images/ocr-microdata-demo.gif" width="720" alt="Screenshot OCR demo — TRY currency correction, live micro-data banner, partial-selection recalculation, and copy">
</div>

<br>

<div align="center">
  <img src="docs/images/microdata-banner@2x.png" width="720" alt="Pure OCR workbench showing the top micro-data banner and post-processing toolbar">
</div>

### 4. Multi-Turn AI Follow-Up Workbench

- **How to Use**: Switch to the **Ask** tab on unfamiliar code, stack traces, or dense documentation. It starts with a structured bullet summary and opens a multi-turn input box below, with quick toggling between `Fast` and `Advanced` tiers (supporting OpenAI-compatible APIs, Anthropic, Ollama, LM Studio, and local logged-in **ACP CLIs**: `agy`, `opencode`, `gemini`, `claude`, `codex`).
- **What You Get**: Review the initial summary, ask follow-up questions across multiple turns (such as lifecycle edge cases or Swift 6 refactors), and copy runnable code blocks directly — conversation state lives strictly inside the active popup and is discarded on close.

<div align="center">
  <img src="docs/images/ask-followup@2x.png" width="680" alt="Multi-turn AI follow-up workbench — Swift concurrency summary and two-turn refactor Q&A">
</div>

### 5. Additional Engineering Highlights

- **On-Demand Offline Micro-Tools**: Only surfaced when input matches — URL clean/decode/QR, FX & unit conversion, math evaluation, timestamp/HEX color/JWT/Cron/Unicode/case conversion, and secret-redacted copy.
- **Per-App Trigger Control & CLI Lookup**: Configure `Option (⌥)-only` or disabled rules per app, look up terms from Terminal via `peek <word>`, and opt into secret-filtered clipboard monitoring.
- **Crisp Dual-Border Flat UI**: Dual-ring borders stay legible over pure white, pure black, or vivid wallpapers without heavy drop shadows.

## Flexible Configuration & ACP Ecosystem

MoePeekPlus consolidates local CLI session reuse, cloud APIs, and multimodal routing into one clean settings panel — with zero feature paywalls and all secrets stored strictly in macOS Keychain:

- **ACP (Agent Client Protocol) Local AI CLI Integration**: Automatically discovers installed and logged-in local AI CLIs across native install paths (`~/.local/bin`, `~/.opencode/bin`, Homebrew, etc.) — including **Antigravity (`agy`)**, **OpenCode**, **Gemini CLI**, **Claude Code**, and **Codex**, while maintaining compatibility with standard ACP ecosystem clients such as Cursor. Runs strictly in **read-only advisory mode** (file writes and shell execution disabled), fetches authorized model lists via zero-token ACP `session/new`, supports `initialize` read-only handshake checks, and reuses existing local logins with no extra API key extraction or setup.
- **Tiered Model Routing (`Fast` / `Advanced` / `Vision`)**: Route tasks automatically or toggle tiers inside the **Ask** tab —
  - **Fast Tier**: Handles everyday **Explain** and default **Ask** summaries using low-latency, cost-efficient models (e.g., `gpt-4o-mini`, `deepseek-chat`, or local Ollama).
  - **Advanced Tier**: Handles deep code/stack-trace reasoning and escalated follow-up queries (e.g., `claude-sonnet`, `gpt-4o`, `deepseek-reasoner`).
  - **Vision Tier (`Vision / VLM`)**: Completely decoupled from text routing and dedicated to direct VLM image understanding and custom VLM OCR (automatically excluding text-only local CLIs), with Auto, Existing Provider, or Standalone VLM endpoint modes.
- **Open Extensibility & Parallel Orchestration**: Supports custom OpenAI-compatible endpoints, searchable presets or manual arbitrary model IDs, local Ollama / LM Studio, Free-First dynamic ordering, and multi-provider **Parallel Models**.

<div align="center">
  <img src="docs/images/acp-settings@2x.png" width="720" alt="MoePeekPlus Settings — ACP local AI CLI auto-discovery & read-only handshake on the left, Fast / Advanced / Vision tiered routing on the right">
</div>

## Evolution from `cosZone/MoePeek`

MoePeekPlus is derived from and refactored on top of the open-source [cosZone/MoePeek](https://github.com/cosZone/MoePeek) project (AGPL-3.0):

| Area | Upstream `MoePeek` | `MoePeekPlus` |
| :--- | :--- | :--- |
| **Core Workflow** | Translation popup + basic OCR | 4-slot concurrent workbench (`Translate / Explain / Ask / OCR`) with background keep-alive |
| **Explain & AI** | Translation only | 7 built-in lenses (`ELI5`, `KISS`, `Feynman`, `First Principles`, `Critical`, `Actionable`) + multi-select (`≤3`) + custom lenses + multi-turn follow-up |
| **OCR & Vision** | Apple Vision OCR | Apple Vision + self-hosted OCR gateway + custom VLM OCR + universal offline QR/Barcode scanner + 5 OCR post-processing actions |
| **Floating Controls & Tools** | Single hover/click icon | 8-sector radial wheel & customizable floating bar + live micro-data banner (FX/Address/Math/URL/JWT/Redact) + partial-selection recalculation |
| **Model & Cost Options** | Cloud API / Apple Translation | 3-tier + Vision routing, Keychain secret store, local **ACP CLI** zero-cost integration, optional one-click official channel config with 1-click BYOK rollback |
| **Distribution & Updates** | Sparkle auto-updater | Built-in Sparkle auto-updater (EdDSA + code-signature verified, hourly/daily/weekly cadence), independent bundle `com.zac.MoePeekPlus` |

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

1. **BYOK / Local Free (Default)**: Use Apple Vision OCR, Apple Translation, Ollama/LM Studio, local ACP CLI tools, or your own OpenAI/Anthropic/DeepSeek API keys directly — all secrets are stored locally in macOS Keychain.
2. **Optional Official One-Click Config**: For users who prefer not to manage API keys, OCR servers, or TTS gateways themselves, **Settings → About** supports pasting a redemption code, `moepeekplus://configure?...` link, or config JSON (with explicit preview confirmation and **1-click rollback to BYOK**).

<div align="center">
  <img src="docs/images/about-settings@2x.png" width="620" alt="Settings &amp; About — Sparkle auto-update cadence (hourly / daily / weekly), license, and version info">
</div>

## Build from Source

Requires macOS 15+, Xcode 16+, and [Tuist](https://tuist.io) (managed via `.mise.toml`):

```bash
cp Configurations/Signing.xcconfig.example Configurations/Signing.xcconfig
tuist install && tuist generate --no-open
xcodebuild test -workspace MoePeekPlus.xcworkspace -scheme MoePeekPlus -destination 'platform=macOS' CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO
```

## Origin & License

MoePeekPlus is derived from [cosZone/MoePeek](https://github.com/cosZone/MoePeek) (**GNU AGPL-3.0**). Thanks to the original author for the clean Swift 6 foundation.

The MoePeekPlus desktop client source code is released under the **GNU Affero General Public License v3.0** — see [LICENSE](LICENSE) for full terms.

## Support the Project

If MoePeekPlus saves you time in daily reading or coding, giving the repository a **[Star](https://github.com/zhuzhuyule/MoePeekPlus)** or sharing feedback via [Issues](https://github.com/zhuzhuyule/MoePeekPlus/issues) is greatly appreciated.

<details>
<summary>Voluntary sponsorship options (100% optional)</summary>

<br>

MoePeekPlus will always stay free and open-source with zero feature paywalls. If you'd like to voluntarily support ongoing maintenance and macOS compatibility updates:

- **Support Page**: https://support.ause.cc/?product=moepeekplus
- **In-App Support Entry**: `Settings → About → Voluntary Sponsorship`

</details>
