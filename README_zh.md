<div align="center">

# MoePeekPlus

**原生 macOS 划词翻译、多视角 AI 解释与离线/自有网关 OCR 效率工作台**

[English](README.md) · [下载 Releases](https://github.com/zhuzhuyule/MoePeekPlus/releases) · [更新日志](CHANGELOG.md) · [问题反馈](https://github.com/zhuzhuyule/MoePeekPlus/issues)

[![GitHub Stars](https://img.shields.io/github/stars/zhuzhuyule/MoePeekPlus?style=flat-square&logo=github&color=F59E0B)](https://github.com/zhuzhuyule/MoePeekPlus/stargazers)
[![macOS 15+](https://img.shields.io/badge/macOS-15.0%2B-0F172A?style=flat-square&logo=apple)](https://github.com/zhuzhuyule/MoePeekPlus/releases)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-2563EB?style=flat-square)](LICENSE)

> ⭐ **觉得好用？** 欢迎点一颗 **[Star](https://github.com/zhuzhuyule/MoePeekPlus)**，这是对开源项目持续迭代最大的鼓励！

</div>

---

**MoePeekPlus** 是一款纯原生 Swift 6 打造的 macOS 菜单栏效率工作台：零 Electron 内存负担，自动跟随 macOS 深浅色外观，把「划词翻译、多视角 AI 解释、截图纯 OCR、离线二维码与开发者微工具」收敛进一套流畅不抢焦点的极简交互里。客户端本体永久开源免费（AGPL-3.0），全功能支持自带 Key / 本地零成本使用。

<div align="center">
  <img src="docs/images/popup-panel@2x.png" width="720" alt="MoePeekPlus 菜单栏弹层 — KISS 透镜解释选中文本（本地 Ollama 模型）">
</div>

## 核心亮点

- **四槽位并发工作台（`翻译 / 解释 / 询问 / 纯 OCR`）**：切换 Tab 不中断后台流式请求，各槽位独立并发完成并自动缓存，切回即看结果。
- **主弹窗顶栏可配置 +「解释 ▾」分段多选下拉**：
  - 内置 **7 大思维视角**（`标准解释`、`ELI5 · 5岁听懂`、`KISS · 极简核心`、`费曼拆解`、`第一性原理`、`批判性挑刺`、`行动清单`），并支持自定义最多 6 个专属视角。
  - 点击视角名立即单选出结果；勾选 **2–3 种视角** 可合并为**单次请求**分段对比输出。
- **截图与纯 OCR 专项工作台**：
  - 默认纯本地 **Apple Vision** 零外发，同时支持自建 OCR 网关（Indra / RapidOCR）与自定义多模态 VLM OCR（失败自动无感回退本地 Vision）。
  - 全 OCR 引擎统一支持**离线二维码 / 条码识别**（链接直开与净链复制、Wi-Fi / TOTP 强制遮罩脱敏与隐蔽剪贴板标记）。
  - 纯 OCR 顶栏内建 **5 项专项后处理**：`表格 → Markdown`、`公式 → LaTeX`、`代码截图还原`、`票据 / 信息抽取`、`智能排版整理`。
- **智能悬浮胶囊与无滚动「更多 ▾」菜单**：
  - 一级悬浮胶囊支持划词 / 截图双模式独立勾选与拖拽排序（可将 `ELI5`、`KISS`、`复制`、`浏览器搜索` 直接放进一级菜单）。
  - 零延迟本地微工具（命中才出现、零冗余）：净链/解码/二维码、汇率与常用单位换算、算式求值、时间戳、HEX 色值、JWT/Cron/Unicode/命名转换、敏感信息脱敏复制。
  - 「更多 ▾」上限 8 项无滚动、按语种与内容类型智能排序、严格非聚焦零蓝框，支持按应用设置 `仅按住 ⌥ 触发` 或禁用。
- **零成本本地接入 + 三档模型路由**：
  - 支持 `快速 / 高级 / 专属翻译 / 独立视觉识图` 路由，支持 OpenAI 兼容接口、Anthropic、Ollama、LM Studio、免费翻译源，以及本地已登录 **ACP CLI**（`agy`、`opencode`、`gemini`、`claude`、`codex`）零成本接入与 Free-First 模型排序。
  - 附带极简查词弹窗与终端命令 `peek <词>`，以及默认关闭、带敏感信息过滤的剪贴板监听模式。
- **高清双层边界平实贴片**：彻底去除厚重 3D 阴影，在纯白、纯黑及高饱和背景下边缘均清晰锐利，完整跟随系统深浅色切换。

## 相比上游 `cosZone/MoePeek` 的主要演进

MoePeekPlus 基于开源项目 [cosZone/MoePeek](https://github.com/cosZone/MoePeek)（AGPL-3.0）深度重构与进化：

| 维度 | 原版 `MoePeek` | `MoePeekPlus` |
| :--- | :--- | :--- |
| **核心交互** | 划词/截图翻译弹窗 | 四槽位并发工作台（翻译 / 解释 / 询问 / 纯 OCR），切 Tab 后台保活并发 |
| **解释与 AI 能力** | 纯翻译为主 | 7 大内置思维视角（含 ELI5 / KISS / 费曼 / 第一性原理 / 批判挑刺 / 行动清单）+ 多选组合（≤3）+ 自定义视角 + 多轮追问 |
| **OCR 与视觉** | Apple Vision OCR | Apple Vision + 自建 OCR 网关 + 自定义 VLM OCR + 全引擎离线二维码 + 5 项 OCR 专项处理（表格/公式/代码/票据/排版） |
| **悬浮胶囊与工具** | 单悬浮图标 | 划词/截图双模式自由排序胶囊 + 本地微工具（汇率/单位/JWT/Cron/色值/算式/脱敏）+ 智能筛选无滚动「更多 ▾」 |
| **模型与成本** | 云端 API / Apple 翻译 | 三档 + 独立视觉路由、Keychain 密钥隔离、本地 **ACP CLI** 免费接入、可选「⚡ 一键官方配置」且支持一键还原自带 Key |
| **更新与隔离** | Sparkle 自动更新 | 零 Sparkle、手动 GitHub Releases 检查更新、独立 Bundle ID `com.zac.MoePeekPlus` |

## 安装与使用

1. 前往 [GitHub Releases](https://github.com/zhuzhuyule/MoePeekPlus/releases) 下载最新版 `MoePeekPlus-v*-macOS.dmg`。
2. 拖入 `/Applications` 文件夹并打开。
3. 首次启动按引导授予 **辅助功能**（用于划词取字）与 **屏幕录制**（用于截图 OCR）权限。
4. *(可选命令行查词)*：`ln -sf /path/to/Scripts/peek /opt/homebrew/bin/peek`，即可在终端直接 `peek ephemeral`。

<div align="center">
  <img src="docs/images/drag-token@2x.png" width="560" alt="将 MoePeekPlus 应用图标拖入系统设置完成辅助功能授权">
</div>

> 若下载的为未公证构建，首次打开前可在终端执行一次 `xattr -cr /Applications/MoePeekPlus.app`。

## 开源与配置模式说明

MoePeekPlus 客户端本体**永久免费开源（AGPL-3.0），没有任何功能付费墙**：

1. **自带 Key / 本地白嫖（默认）**：内置 Apple Vision OCR、本地 Ollama / LM Studio、已登录 ACP CLI 工具及任意自带 API Key，所有密钥严格保存在本机 macOS Keychain。
2. **可选「⚡ 一键官方配置」**：不想折腾 API Key、OCR 网关与 TTS 服务的用户，可在 **设置 → 关于与支持** 粘贴兑换码、一键配置链接（`moepeekplus://configure?...`）或配置 JSON，预览确认后 1 秒配齐；原有自带配置自动备份，随时可一键无损还原。

<div align="center">
  <img src="docs/images/about-settings@2x.png" width="620" alt="关于与设置页 — Sparkle 自动更新与每小时 / 每天 / 每周三档检查频率">
</div>

## 从源码编译

需要 macOS 15+、Xcode 16+ 与 [Tuist](https://tuist.io)（通过 `.mise.toml` 管理）：

```bash
cp Configurations/Signing.xcconfig.example Configurations/Signing.xcconfig
tuist install && tuist generate --no-open
xcodebuild test -workspace MoePeekPlus.xcworkspace -scheme MoePeekPlus -destination 'platform=macOS' CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO
```

## 起源致谢与开源协议

MoePeekPlus 基于开源项目 [cosZone/MoePeek](https://github.com/cosZone/MoePeek)（**GNU AGPL-3.0**）深度重构与演进，诚挚感谢原作者提供的优秀 Swift 6 原生基础。

本客户端全部源码继续遵循 **GNU Affero General Public License v3.0（AGPL-3.0）** 开源，完整条款见 [LICENSE](LICENSE)。

## 支持项目

如果 MoePeekPlus 每天帮你省下了一点时间，顺手点一颗 **⭐ Star**、分享给身边的 macOS 用户，或在 Issues 里提一条建议，就已经是非常大的支持！

<div align="center">
  <img src="docs/images/sponsor-card@2x.png" width="520" alt="自愿打赏 — 微信 / 支付宝赞赏码与 Ko-fi 徽章">
</div>

<details>
<summary>☕ 想请作者喝杯咖啡？点击展开自愿打赏方式（100% 自愿，非必需）</summary>

<br>

MoePeekPlus 客户端永久开源免费，无功能付费墙。如果你愿意自愿赞助支持持续维护与新系统适配：

- **赞助支持页**：https://support.ause.cc/?product=moepeekplus
- **客户端内入口**：打开 App `设置 → 关于与支持 → 自愿打赏 / 赞助`

感谢你的支持与陪伴！

</details>
