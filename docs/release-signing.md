# MoePeekPlus macOS 签名、公证与 CI 发版指南

本文档说明 MoePeekPlus 在 GitHub Actions（`.github/workflows/release.yml`）与本地 / Mac mini 自托管环境下（`Scripts/release-sign.sh`）执行 **Developer ID 签名 + Apple 公证（Notarization）+ 票据钉扎（Stapling）** 的完整配置与运维策略。

---

## 1. 安全警告：立即吊销已泄露的应用专用密码

> **高危安全提醒**
> 此前在聊天记录中出现过的 Apple ID 应用专用密码（App-Specific Password）**必须立即吊销**，严禁继续用于本地命令或写入 GitHub Secrets。
>
> 吊销步骤：
> 1. 登录 [account.apple.com](https://account.apple.com) → **登录与安全（Sign-In and Security）** → **App 专用密码（App-Specific Passwords）**。
> 2. 找到并撤销（Revoke）对应旧密码。
> 3. **公证凭据统一迁移至 App Store Connect API Key（`.p8`）**：支持最小权限隔离、无需绑定个人 Apple ID 主账号密码、可随时单独吊销且不触发二次验证。

---

## 2. GitHub Secrets 清单与配置指引

在 GitHub 仓库 **Settings → Secrets and variables → Actions → New repository secret** 中按需配置以下 Secrets：

### 2.1 Developer ID 证书签名组（必需才能产出正式签名包）

| Secret 名称 | 说明 | 必需性 |
| :--- | :--- | :--- |
| `SIGNING_CERTIFICATE_P12` | `Developer ID Application` 证书（含私钥）导出的 `.p12` 文件的 Base64 编码 | 正式签名必需 |
| `SIGNING_CERTIFICATE_PASSWORD` | 导出 `.p12` 时设置的保护密码 | 正式签名必需 |

**导出 `.p12` 与生成 Base64 命令（macOS）：**

1. 打开「钥匙串访问（Keychain Access）」→ 选择左侧「登录（login）」→ 顶部「我的证书（My Certificates）」。
2. 找到 `Developer ID Application: <Name> (<TEAM_ID>)`，确认其下方展开包含对应私钥。
3. 右键证书 → **导出（Export）**，格式选 **个人信息交换（`.p12`）**，保存为 `/tmp/developer-id.p12` 并设置强密码。
4. 在终端生成单行 Base64 并复制到剪贴板，随后立即删除临时 `.p12`：
   ```bash
   base64 -i /tmp/developer-id.p12 | tr -d '\n' | pbcopy
   rm -f /tmp/developer-id.p12
   ```
5. 将剪贴板内容粘贴到 `SIGNING_CERTIFICATE_P12`，导出密码填入 `SIGNING_CERTIFICATE_PASSWORD`。

### 2.2 Apple 公证组（首选：App Store Connect API Key）

| Secret 名称 | 说明 | 必需性 |
| :--- | :--- | :--- |
| `APPLE_API_KEY_P8_BASE64` | App Store Connect API Key（`AuthKey_<KEY_ID>.p8`）的 Base64 编码 | 公证首选 |
| `APPLE_API_KEY_ID` | 10 位 Key ID（例如 `ABC123DEF4`） | 公证首选 |
| `APPLE_API_ISSUER` | App Store Connect Issuer ID（UUID 格式） | 公证首选 |

**创建 `.p8` 与生成 Base64 命令：**

1. 登录 [App Store Connect](https://appstoreconnect.apple.com) → **用户和访问（Users and Access）** → **集成（Integrations）** → **App Store Connect API** → **团队密钥（Team Keys）**。
2. 点击 **+** 创建新密钥，名称如 `MoePeekPlus-CI-Notary`，角色选 **Developer**（足以调用 `notarytool` 公证）。
3. 下载一次性 `AuthKey_<KEY_ID>.p8` 文件（妥善备份至 1Password），记录页面上的 **Issuer ID** 与 **Key ID**。
4. 在终端生成单行 Base64 并复制到剪贴板：
   ```bash
   base64 -i ~/Downloads/AuthKey_<KEY_ID>.p8 | tr -d '\n' | pbcopy
   ```

### 2.3 Apple 公证组（备选兼容：Apple ID + 应用专用密码，不推荐长期使用）

仅在未配置 API Key 三件套时作为兼容降级路径生效：

| Secret 名称 | 说明 |
| :--- | :--- |
| `APPLE_ID` | Apple Developer 账号邮箱 |
| `APPLE_APP_SPECIFIC_PASSWORD` | 新生成的专用密码（严禁复用已泄露密码） |
| `APPLE_TEAM_ID`（或 `DEVELOPMENT_TEAM`） | 10 位 Apple Team ID（如 `R995VCL4V9`） |

### 2.4 密钥门禁与自动降级矩阵

| Secrets 配置状态 | 签名方式 | 公证与钉扎 | CI 行为与产物 |
| :--- | :--- | :--- | :--- |
| 未配 P12 | Ad-hoc（`-`，带 `--options runtime`，无 `get-task-allow`） | 跳过 | 输出 `::warning::`，跑通构建、单测、打包、上传 Artifact 与创建 Draft Release |
| 已配 P12，未配公证 | Developer ID（`--options runtime --timestamp`）+ `--verify --deep --strict` | 跳过 | 输出 `::warning::`，产出 Developer ID 签名的 `.zip`/`.dmg` + Draft Release |
| 已配 P12 + 公证凭据 | Developer ID（由内向外逐层签名 + `.dmg` 签名） | 完整执行 `notarytool --wait` + `stapler staple` + `spctl -a -vv` + `stapler validate` | 产出全量通过 Gatekeeper 的 `.zip`/`.dmg` + Draft Release |

---

## 3. Runner 选型对比：GitHub 托管 `macos-15` vs Mac mini 自托管

| 对比维度 | GitHub 托管 Runner（`macos-15`） | Mac mini 自托管 Runner / 本地直跑 |
| :--- | :--- | :--- |
| **分钟计费成本** | 公开仓免费；**私有仓按 ~10× 分钟倍率计费**（一次 15 分钟发版 ≈ 消耗 150 分钟额度） | **零分钟成本**（自有硬件电费/常驻） |
| **证书与密钥管理** | 每次构建创建临时钥匙串导入 P12，结束 `if: always()` 销毁 | 可直接复用本机登录钥匙串中的 `Developer ID Application` 证书，无需频繁导出 P12 |
| **构建速度与缓存** | 每次全新冷机，Tuist / SwiftPM 依赖需重新拉取与编译 | 本地 SwiftPM / DerivedData 缓存热命中，编译显著更快 |
| **隔离与可复现性** | 纯净环境、强隔离、开箱即用 | 需注意隔离工作目录与无头打包（`Scripts/release-sign.sh` 默认使用纯无头 `hdiutil`，不拉起 Finder 窗口、零键鼠干扰） |
| **推荐场景** | 公开仓库正式发版 / 多人协作标准流水线 | 私有仓库高频发版、预发布验证、或无托管分钟预算时 |

---

## 4. 本地与 Mac mini 自托管执行（`Scripts/release-sign.sh`）

`Scripts/release-sign.sh` 与 `.github/workflows/release.yml` 共用同一套打包、由内向外签名、entitlements 断言、公证与钉扎逻辑。仓库中脚本位于大写 `Scripts/` 目录（与现有 `Scripts/peek` 一致，避免 macOS APFS 大小写不敏感引发 Git 索引冲突）。

### 4.1 常用命令

```bash
# 1. 无证书降级干跑（仅打印计划步骤，不构建）
Scripts/release-sign.sh --ad-hoc --no-notarize --dry-run

# 2. 本机 Developer ID 实测签名打包（跳过单测与公证，输出到临时目录）
Scripts/release-sign.sh \
  --identity "Developer ID Application: Pengfei Zhu (R995VCL4V9)" \
  --no-notarize \
  --skip-tests \
  --output-dir /tmp/mpp-release-out

# 3. 完整正式发版（Developer ID + App Store Connect API Key 公证与钉扎）
APPLE_API_KEY_PATH=~/secure/AuthKey_XXXXXXXXXX.p8 \
APPLE_API_KEY_ID=XXXXXXXXXX \
APPLE_API_ISSUER=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx \
Scripts/release-sign.sh \
  --identity "Developer ID Application: Pengfei Zhu (R995VCL4V9)" \
  --version 0.21.0 \
  --arch universal \
  --output-dir dist
```

### 4.2 关键校验门禁

脚本与 CI 自动执行以下强校验，任意一项失败即中止发版：
1. **零 Sparkle 断言**：`find MoePeekPlus.app -iname "*sparkle*"` 结果必须为 `0`。
2. **通用二进制校验**：`lipo -info` 必须包含 `arm64` 与 `x86_64`（当 `--arch universal`）。
3. **签名完整性**：`codesign --verify --deep --strict --verbose=2`。
4. **Release Entitlements 安全门禁**：断言 `codesign -d --entitlements :-` **不包含** `com.apple.security.get-task-allow`。
5. **无头 DMG 打包**：在非 CI 环境或未安装 `create-dmg` 时自动使用纯无头 `hdiutil create -format UDZO`，严禁拉起 Finder 窗口或抢占键鼠。
6. **公证与双校验**（启用公证时）：先公证 ZIP → `stapler staple` `.app` → 重打含 stapled `.app` 的 ZIP → 用 stapled `.app` 打包并签名 DMG → 公证并 `stapler staple` DMG → 执行 `spctl -a -vv` 与 `xcrun stapler validate`。

---

## 5. Sparkle 与自动更新框架核查结论

### 5.1 当前架构结论（零 Sparkle）

已核查 `Package.swift`、`Project.swift` 与 `Sources/Core/UpdaterController.swift`：
- MoePeekPlus **未引入 Sparkle**，应用内更新检查由轻量级 `UpdaterController` 直接请求 GitHub Releases API 并引导用户手动下载更新包。
- `.github/workflows/release.yml` 与 `Scripts/release-sign.sh` 均内置 `zero Sparkle` 断言。
- 因此当前**无需** Sparkle 嵌套组件签名，也**无需** EdDSA 私钥与 `appcast.xml` 签名流程。

### 5.2 未来若引入 Sparkle 2 的参考清单

若后续版本决定接入 Sparkle 2 自动更新，须同步完成以下两项改造：

1. **由内向外嵌套签名顺序**（所有组件统一加 `--force --options runtime --timestamp --sign "$IDENTITY"`，其中 XPC 需保留其自身 entitlements）：
   1. `Sparkle.framework/Versions/B/XPCServices/Installer.xpc`
   2. `Sparkle.framework/Versions/B/XPCServices/Downloader.xpc`
   3. `Sparkle.framework/Versions/B/Autoupdate`
   4. `Sparkle.framework/Versions/B/Updater.app`
   5. `Sparkle.framework`
   6. 主应用 `MoePeekPlus.app`（携带 `Entitlements/MoePeekPlus.entitlements`）
2. **EdDSA 更新包签名与 `appcast.xml`**：
   - 使用 Sparkle 提供的 `generate_keys` 生成 EdDSA 密钥对：公钥写入 `Info.plist` 的 `SUPublicEDKey`，私钥存入 GitHub Secret（如 `SPARKLE_EDDSA_PRIVATE_KEY`）。
   - 发版后使用 `sign_update` 对最终公证后的 `.dmg`/`.zip` 生成 `sparkle:edSignature` 与 `length`，更新并托管 `appcast.xml`。
