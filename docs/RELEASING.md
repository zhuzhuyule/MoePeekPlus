# Releasing MoePeekPlus

MoePeekPlus releases are built and published automatically via GitHub Actions (`.github/workflows/release.yml`) with **zero Sparkle dependency**. For full Developer ID signing, App Store Connect API Key notarization, Mac mini self-hosted usage (`Scripts/release-sign.sh`), and security rotation guidance, see [docs/release-signing.md](release-signing.md).

## Prerequisites (Optional Signing & Notarization Secrets)

In GitHub **Settings → Secrets and variables → Actions**, you may optionally configure:

| Secret | Purpose |
| :--- | :--- |
| `SIGNING_CERTIFICATE_P12` | Base64-encoded Developer ID Application `.p12` certificate |
| `SIGNING_CERTIFICATE_PASSWORD` | Password for the `.p12` archive |
| `DEVELOPMENT_TEAM` | 10-character Apple Team ID |
| `APPLE_ID` | Apple ID email for `xcrun notarytool` notarization |
| `APPLE_APP_SPECIFIC_PASSWORD` | App-specific password for notarization |

> When signing secrets are omitted, the workflow falls back cleanly to an ad-hoc signed build so draft releases and dry-runs still succeed.

## Cutting a Release

1. Ensure `main` passes all offline unit tests cleanly:
   ```bash
   xcodebuild test -workspace MoePeekPlus.xcworkspace -scheme MoePeekPlus -destination 'platform=macOS' CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO
   ```
2. Update `CHANGELOG.md` and `MARKETING_VERSION` in `Project.swift` (if bumping).
3. Tag and push:
   ```bash
   git tag v1.0.0
   git push origin main --tags
   ```
4. GitHub Actions will automatically run the full test suite, build `MoePeekPlus.app`, package `MoePeekPlus-v1.0.0-macOS.dmg` + `.zip` + `SHA256SUMS.txt`, notarize (if configured), and publish the GitHub Release.
