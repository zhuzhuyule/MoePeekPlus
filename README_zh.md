<div align="center">

# MoePeekPlus

**原生 macOS 划词翻译、多视角 AI 解释与离线/自有网关 OCR 效率工作台**

[English](README.md) · [下载 Releases](https://github.com/zhuzhuyule/MoePeekPlus/releases) · [更新日志](CHANGELOG.md) · [问题反馈](https://github.com/zhuzhuyule/MoePeekPlus/issues)

[![GitHub Stars](https://img.shields.io/github/stars/zhuzhuyule/MoePeekPlus?style=flat-square&logo=github&color=F59E0B)](https://github.com/zhuzhuyule/MoePeekPlus/stargazers)
[![macOS 15+](https://img.shields.io/badge/macOS-15.0%2B-0F172A?style=flat-square&logo=apple)](https://github.com/zhuzhuyule/MoePeekPlus/releases)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-2563EB?style=flat-square)](LICENSE)

</div>

---

**MoePeekPlus** 基于纯原生 Swift 6 打造，无 Electron 内存负担，唤起时不抢当前窗口焦点，完整跟随 macOS 深浅色外观。它将「划词翻译、多视角 AI 解释、多轮追问、截图纯 OCR 与本地微工具」收拢进同一个轻量浮窗；客户端永久开源免费（AGPL-3.0），全功能支持自带 Key（BYOK）或本地模型零成本运行。

<div align="center">
  <img src="docs/images/popup-panel@2x.png" width="720" alt="MoePeekPlus 主面板 — 使用本地 Ollama 模型以 KISS 视角解释选中文本">
</div>

## 端到端工作流演示

在任意应用内划选文本后，光标旁会浮现不抢当前窗口焦点的悬浮球入口。你可以在 **设置 → 快捷交互** 中按使用习惯自由切换 **条形悬浮胶囊横幅** 或 **8 向环形转盘** 两种交互形态（划词与截图场景支持独立排序）：

### 形态 A：条形悬浮栏完整链路（划词 → 悬浮球 → 悬停展开横幅 → 翻译与汇率出结果）

在文档中划选 `$2,499 USD with 64GB unified memory` → 悬浮球弹出 → 光标悬停展开横向悬浮胶囊横幅（右侧实时内嵌 `≈ ¥18,120` 汇率徽章）→ 点击「翻译」直接弹出翻译与汇率换算结果面板。

<div align="center">
  <img src="docs/images/selection-banner-flow.gif" width="720" alt="条形悬浮栏完整工作流演示 — 划词触发悬浮球、悬停展开带实时汇率徽章的胶囊横幅并点击翻译出结果">
</div>

### 形态 B：环形转盘完整链路（划词 → 悬浮球 → 悬停展开转盘 → 选扇区出结果）

在代码编辑器中划选 `AsyncThrowingStream(bufferingPolicy: .bufferingNewest(64))` → 悬浮球弹出 → 光标悬停展开 8 向环形转盘 → 滑过并点击「KISS」扇区，直接弹出极简一句话解释结果面板。

<div align="center">
  <img src="docs/images/selection-wheel-flow.gif" width="720" alt="环形转盘完整工作流演示 — Swift 代码划词触发悬浮球、悬停展开转盘并选择 KISS 扇区出结果">
</div>

## 各模块实战演示

### 1. 环形交互转盘 & 悬浮横幅细节

- **怎么用**：在任意应用内划词或触发截图后，光标旁会自动浮现不抢焦点的触发入口；悬停展开 **8 向环形转盘**（点击扇区或轻滑松手即可执行），也可在设置中切换为直接展开的 **横向悬浮胶囊横幅**，并分别针对「划词 / 截图」自定义动作顺序。
- **实际效果**：命中金额、链接或编码时，转盘扇区与横幅右侧会直接嵌入实时换算结果（如 `≈ ¥983.81`），鼠标划过各扇区时中心状态区同步给出操作提示并支持一键复制反馈。

<div align="center">
  <img src="docs/images/wheel-demo.gif" width="420" alt="MoePeekPlus 环形转盘交互演示 — 划词触发转盘并依次高亮翻译、KISS、询问与实时汇率换算">
</div>

<br>

<table align="center">
  <tr>
    <td align="center" width="30%">
      <img src="docs/images/wheel-overview@2x.png" width="190" alt="环形转盘展开全貌">
      <br><sub>环形转盘展开全貌</sub>
    </td>
    <td align="center" width="30%">
      <img src="docs/images/wheel-action@2x.png" width="190" alt="转盘扇区选中态与中心提示">
      <br><sub>扇区选中与中心联动提示</sub>
    </td>
    <td align="center" width="40%">
      <img src="docs/images/banner-actions@2x.png" width="280" alt="顶部悬浮胶囊操作横幅">
      <br><sub>横向悬浮胶囊横幅（含实时汇率）</sub>
    </td>
  </tr>
</table>

### 2. 多引擎并发翻译 + KISS / ELI5 思维透镜

- **怎么用**：点击「翻译」或「解释」进入四槽位工作台（`翻译 / 解释 / 询问 / OCR`）。翻译支持多路引擎同屏并发；点击顶栏「解释 ▾」可在 **7 大内置思维视角**（`标准`、`ELI5`、`KISS`、`费曼`、`第一性`、`挑刺`、`行动项`）间单选切换，或勾选 **2–3 项** 合并为单次请求分段对比，并支持最多 6 个自定义视角。切换 Tab 不中断后台流式输出，切回即看缓存结果。
- **实际效果**：可同时对照 Google 翻译直译与 GPT-4o mini 精译，并在同一段内容上秒切 **KISS**（一句话直击核心）与 **ELI5**（用日常类比讲透概念）。

<div align="center">
  <img src="docs/images/translate-lens-demo.gif" width="720" alt="多引擎并发翻译与解释槽位 KISS / ELI5 思维透镜切换演示">
</div>

### 3. 截图纯 OCR + 智能微数据横幅

- **怎么用**：使用快捷键框选屏幕区域，默认调用本地 **Apple Vision** 零外发识字（可选自建 Indra / RapidOCR 网关或自定义多模态 VLM OCR，失败自动回退本地 Vision）。识别框顶部会自动提取当前文本中的微数据；在文本框内**划选局部内容**，顶栏微数据会实时重算。顶栏还内置 `纯复制`、`智能转写`、`表格 → Markdown`、`公式 → LaTeX`、`代码还原`、`提取关键信息`、`去换行` 等后处理，全引擎统一支持离线二维码/条码扫描（Wi-Fi / TOTP 密钥自动遮罩脱敏）。
- **实际效果**：截图后可自动把 `も7.499,99` 纠偏识别为土耳其里拉并换算为 `≈ ¥983.81`（同步给出美元与欧元参考）、提取收货地址、计算折扣算式 `1280 * 0.85`、识别直开链接，并在划选局部文本时即时刷新横幅结果与复制状态。

<div align="center">
  <img src="docs/images/ocr-microdata-demo.gif" width="720" alt="截图 OCR 识别与顶部微数据横幅实时重算、一键复制演示">
</div>

<br>

<div align="center">
  <img src="docs/images/microdata-banner@2x.png" width="720" alt="纯 OCR 工作台顶部微数据横幅与专项处理工具栏全貌">
</div>

### 4. AI 多轮追问工作台

- **怎么用**：面对代码片段、英文文档或报错日志时切入「询问」槽位，系统先输出结构化要点摘要，随后可在底部输入框连续发起多轮追问，并随时切换 `快速 / 高级` 模型档位（支持 OpenAI 兼容接口、Anthropic、Ollama、LM Studio 及本地已登录 **ACP CLI**：`agy`、`opencode`、`gemini`、`claude`、`codex`）。
- **实际效果**：先收拢核心要点，再结合上下文连续追问边界副作用与重构写法，直接输出带一键复制按钮的代码块；对话上下文**仅本次弹窗有效，关闭即销毁**。

<div align="center">
  <img src="docs/images/ask-followup@2x.png" width="680" alt="AI 多轮追问实例 — Swift 并发代码要点摘要与多轮代码重构回答">
</div>

### 5. 补充工程特性

- **按需出现的本地微工具**：仅在识别特征命中时展示，零冗余占位——覆盖净链/解码/二维码、汇率与单位换算、算式求值、时间戳、HEX 色值、JWT/Cron/Unicode/命名转换、敏感信息脱敏复制。
- **精细触发控制与 CLI 查词**：支持按应用设置 `仅按住 ⌥ 触发` 或禁用；附带终端命令 `peek <词>` 与默认关闭、带敏感信息过滤的剪贴板监听模式。
- **高清双层边界平实贴片**：去除厚重 3D 阴影，在纯白、纯黑与高饱和背景下边缘均清晰锐利。

## 灵活配置与 ACP 生态支持

MoePeekPlus 在保持零付费墙的前提下，把本地 CLI 登录态复用、云端 API 与本地多模态路由收拢在同一套设置面板中（全部密钥严格存放于本机 macOS Keychain）：

- **ACP（Agent Client Protocol）本地 AI CLI 集成**：自动探测本机原生安装目录（`~/.local/bin`、`~/.opencode/bin`、Homebrew 等）中已安装并登录的本地 AI CLI——涵盖 **Antigravity (`agy`)**、**OpenCode**、**Gemini CLI**、**Claude Code** 与 **Codex**，并基于标准 ACP 协议面向 Cursor 等 ACP 生态客户端保持兼容。全程以 **只读安全模式（advisory）** 运行，禁用文件写入与终端执行，通过 ACP `session/new` 零 Token 拉取已授权模型列表并支持 `initialize` 只读握手测试，直接复用本地登录态，免额外配置或提取 API Key。
- **分层模型路由（Fast / Advanced / Vision）**：支持按任务自动分流并随时在「询问」槽位切档——
  - **快速档（Fast）**：用于日常「解释」与默认「询问」摘要，建议绑定低延迟、高性价比模型（如 `gpt-4o-mini`、`deepseek-chat` 或本地 Ollama）。
  - **高级档（Advanced）**：用于复杂代码/报错深度推理或切档后的强推理问答（如 `claude-sonnet`、`gpt-4o`、`deepseek-reasoner`）。
  - **视觉识图档（Vision / VLM）**：与文本路由彻底解耦，专用于「VLM 直识原图」与「自定义 VLM 模型 OCR」（自动排除仅文本的本地 CLI），支持自动选择、指定已有服务商或独立自定义 VLM 接口。
- **开放扩展与多模型并行**：除内置服务商与本地 ACP CLI 外，完整支持自定义 OpenAI 兼容接口、搜索筛选或手输任意自定义模型 ID、本地 Ollama / LM Studio，以及多服务商并行模型编排（Parallel Models）与 Free-First 动态排序。

<div align="center">
  <img src="docs/images/acp-settings@2x.png" width="720" alt="MoePeekPlus 设置面板 — 左侧 ACP 本地 AI CLI 自动探测与只读握手，右侧 Fast / Advanced / Vision 分层模型路由">
</div>

## 相比上游 `cosZone/MoePeek` 的主要演进

MoePeekPlus 基于开源项目 [cosZone/MoePeek](https://github.com/cosZone/MoePeek)（AGPL-3.0）深度重构与演进：

| 维度 | 原版 `MoePeek` | `MoePeekPlus` |
| :--- | :--- | :--- |
| **核心交互** | 划词/截图翻译弹窗 | 四槽位并发工作台（`翻译 / 解释 / 询问 / OCR`），切 Tab 后台保活并发 |
| **解释与 AI 能力** | 纯翻译为主 | 7 大内置思维视角（含 ELI5 / KISS / 费曼 / 第一性 / 挑刺 / 行动项）+ 多选组合（≤3）+ 自定义视角 + 多轮追问 |
| **OCR 与视觉** | Apple Vision OCR | Apple Vision + 自建 OCR 网关 + 自定义 VLM OCR + 全引擎离线二维码 + 5 项 OCR 专项处理（表格/公式/代码/信息抽取/排版） |
| **悬浮触发与微工具** | 单悬浮图标 | 8 向环形转盘 & 可排序悬浮胶囊双形态 + 实时微数据横幅（汇率/地址/算式/URL/JWT/脱敏）+ 局部划选重算 |
| **模型与成本** | 云端 API / Apple 翻译 | 三档 + 独立视觉路由、Keychain 密钥隔离、本地 **ACP CLI** 免费接入、可选「一键官方配置」且支持一键还原自带 Key |
| **更新与隔离** | Sparkle 自动更新 | 内置 Sparkle 自动更新（EdDSA + 代码签名校验、每小时/每天/每周三档频率），独立 Bundle ID `com.zac.MoePeekPlus` |

## 安装与使用

1. 前往 [GitHub Releases](https://github.com/zhuzhuyule/MoePeekPlus/releases) 下载最新版 `MoePeekPlus-v*-macOS.dmg`。
2. 将 `MoePeekPlus.app` 拖入 `/Applications` 文件夹并打开。
3. 首次启动按引导授予 **辅助功能**（用于划词取字）与 **屏幕录制**（用于截图 OCR）权限。
4. *(可选命令行查词)*：`ln -sf /path/to/Scripts/peek /opt/homebrew/bin/peek`，即可在终端直接执行 `peek ephemeral`。

<div align="center">
  <img src="docs/images/drag-token@2x.png" width="560" alt="将 MoePeekPlus 应用图标拖入系统设置完成辅助功能授权">
</div>

> 若下载的为未公证构建，首次打开前可在终端执行一次 `xattr -cr /Applications/MoePeekPlus.app`。

## 开源与配置模式说明

MoePeekPlus 客户端本体**永久免费开源（AGPL-3.0），没有任何功能付费墙**：

1. **自带 Key / 本地白嫖（默认）**：内置 Apple Vision OCR、本地 Ollama / LM Studio、已登录 ACP CLI 工具及任意自带 API Key，所有密钥严格保存在本机 macOS Keychain。
2. **可选「一键官方配置」**：不想自己折腾 API Key、OCR 网关与 TTS 服务的用户，可在 **设置 → 关于与支持** 粘贴兑换码、一键配置链接（`moepeekplus://configure?...`）或配置 JSON，预览确认后即可完成配置；原有自带配置会自动备份，随时可一键无损还原。

<div align="center">
  <img src="docs/images/about-settings@2x.png" width="620" alt="设置与关于页 — Sparkle 自动更新（每小时 / 每天 / 每周三档频率）、开源协议与版本信息">
</div>

## 从源码编译

需要 macOS 15+、Xcode 16+ 与 [Tuist](https://tuist.io)（通过 `.mise.toml` 管理）：

```bash
cp Configurations/Signing.xcconfig.example Configurations/Signing.xcconfig
tuist install && tuist generate --no-open
xcodebuild test -workspace MoePeekPlus.xcworkspace -scheme MoePeekPlus -destination 'platform=macOS' CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO
```

## 起源致谢与开源协议

MoePeekPlus 基于开源项目 [cosZone/MoePeek](https://github.com/cosZone/MoePeek)（**GNU AGPL-3.0**）深度重构与演进，感谢原作者提供的清晰 Swift 6 原生基础。

本客户端全部源码继续遵循 **GNU Affero General Public License v3.0（AGPL-3.0）** 开源，完整条款见 [LICENSE](LICENSE)。

## 支持项目

如果 MoePeekPlus 帮你在日常阅读或开发中省下了时间，欢迎在仓库点一颗 **[Star](https://github.com/zhuzhuyule/MoePeekPlus)**，或通过 [Issues](https://github.com/zhuzhuyule/MoePeekPlus/issues) 反馈改进建议。

<details>
<summary>自愿赞助说明（100% 自愿，非必需）</summary>

<br>

MoePeekPlus 客户端永久开源免费，无功能付费墙。如果你愿意自愿赞助支持持续维护与新系统适配：

- **赞助支持页**：https://support.ause.cc/?product=moepeekplus
- **客户端内入口**：打开 App `设置 → 关于与支持 → 支持开发 / 自愿打赏`

</details>
