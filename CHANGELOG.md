# Changelog

All notable changes to **MoePeekPlus** are documented in this file.

## [1.0.0] - 2026-12-02

### Added
- **4-Slot Concurrent Workbench (`Translate / Explain / Ask / Pure OCR`)**: Independent background keep-alive streaming per tab, isolated stop controls, and session caching.
- **Configurable Popup Top Bar & Multi-Lens `Explain ▾` Split Menu**:
  - Toggle and drag-reorder main popup top-bar tabs (shared across Translate, Explain, Ask, and Pure OCR).
  - 7 built-in explanation lenses (`Standard`, `ELI5`, `KISS`, `Feynman`, `First Principles`, `Critical / Devil's Advocate`, `Actionable`) plus up to 6 user-defined custom lenses.
  - Supports instant single-lens switching and multi-select combined analysis (2–3 lenses merged into one structured LLM call).
- **Screenshot & Pure OCR Power Workbench**:
  - 3-layer slim Pure OCR layout with editable text selection handoff, controlled original image popover, and privacy badges.
  - 5 one-click OCR post-processing actions (`Table → Markdown`, `Formula → LaTeX`, `Code Restore`, `Receipt / Info Extract`, `Smart Reflow`).
  - Universal offline QR/Barcode detection across all OCR engines with Wi-Fi / TOTP secret masking and concealed pasteboard markers.
  - Optional self-hosted OCR gateway (Indra / RapidOCR) and custom Vision-LLM (VLM) OCR with automatic Apple Vision fallback.
- **Smart Floating Capsule & Context-Aware `More ▾` Menu**:
  - Independent first-level capsule customization for selection vs. screenshot modes (including optional `ELI5`, `KISS`, `Copy & Dismiss`, and `Browser Search`).
  - Non-scrolling, non-key `More ▾` menu capped at 8 items with zero focus rings, zero height drift, and local language/code/length adaptation.
  - Offline micro-tools: URL clean/decode/QR/Markdown link, FX & unit conversion, math evaluation, timestamp/HEX color/JWT/Cron/Unicode/case conversion, and secret-redacted copy.
  - Per-app `Option (⌥)-only` trigger rules alongside disabled apps.
- **Local Zero-Cost AI & 3-Tier + Vision Routing**:
  - Read-only local ACP CLI integration (`agy`, `opencode`, `gemini`, `claude`, `codex`) with background discovery and Free-First searchable model picker.
  - Independent `Fast`, `Advanced`, `Dedicated Translation`, and `Vision` routing tiers with Keychain secret storage.
  - Lightweight lookup mode (`peek` CLI & `moepeekplus://lookup?q=...`) and opt-in clipboard monitor.
- **Open-Source Release & Optional Official One-Click Config**:
  - Flat HD dual-border UI with automatic macOS Light / Dark mode adaptation (WCAG AA contrast).
  - Manual GitHub Releases update checker (zero Sparkle dependency).
  - Settings → About **One-Click Official Config** (`moepeekplus://configure?...` / redemption code / JSON) with explicit preview confirmation, HTTPS/SSRF validation, Keychain isolation, and 1-click lossless BYOK rollback.
