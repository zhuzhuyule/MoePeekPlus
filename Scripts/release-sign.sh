#!/usr/bin/env bash
set -euo pipefail

# MoePeekPlus macOS Release Build, Developer ID Codesign, Package & Notarize Script
# Mirrors .github/workflows/release.yml for both GitHub Actions and local / Mac mini runners.
# Headless by default (never opens Finder or steals mouse/keyboard focus).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

IDENTITY="${APPLE_SIGNING_IDENTITY:-}"
VERSION=""
BUILD_NUMBER="${GITHUB_RUN_NUMBER:-1}"
ARCH="universal"
NO_NOTARIZE=false
SKIP_TESTS=false
OUTPUT_DIR="$REPO_ROOT/dist"
DRY_RUN=false
AD_HOC=false
WORK_DIR=""

TEMP_API_KEY_FILE=""
TEMP_STAGING_DIR=""

log() {
  printf '[release-sign] %s\n' "$*"
}

warn() {
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    printf '::warning::%s\n' "$*"
  else
    printf '[release-sign][WARN] %s\n' "$*" >&2
  fi
}

err() {
  printf '[release-sign][ERROR] %s\n' "$*" >&2
}

cleanup() {
  if [[ -n "$TEMP_API_KEY_FILE" && -f "$TEMP_API_KEY_FILE" ]]; then
    rm -f "$TEMP_API_KEY_FILE"
  fi
  if [[ -n "$TEMP_STAGING_DIR" && -d "$TEMP_STAGING_DIR" ]]; then
    rm -rf "$TEMP_STAGING_DIR"
  fi
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
Usage: Scripts/release-sign.sh [options]

Options:
  --identity <name>      Code signing identity (Developer ID Application name or SHA-1).
                         Defaults to $APPLE_SIGNING_IDENTITY if set.
  --version <ver>        Marketing version (e.g. 0.21.0). Defaults to Project.swift MARKETING_VERSION.
  --build-number <num>   CFBundleVersion / CURRENT_PROJECT_VERSION (default: $GITHUB_RUN_NUMBER or 1).
  --arch <mode>          Target architecture: universal | arm64 | x86_64 (default: universal).
  --no-notarize          Skip Apple notarization and stapling.
  --skip-tests           Skip offline xcodebuild test suite.
  --output-dir <dir>     Directory for final .zip, .dmg, and SHA256SUMS.txt (default: ./dist).
  --dry-run              Print planned build/sign/package/notarize actions without mutating or building.
  --ad-hoc               Degrade to ad-hoc signing (-) without Developer ID certificate; implies --no-notarize.
  -h, --help             Show this help message.

Notarization Environment Variables (used when neither --no-notarize nor --ad-hoc is set):
  Preferred (App Store Connect API Key):
    APPLE_API_KEY_P8_BASE64  Base64-encoded .p8 private key (or APPLE_API_KEY_PATH pointing to .p8 file)
    APPLE_API_KEY_ID         App Store Connect API Key ID
    APPLE_API_ISSUER         App Store Connect Issuer ID (UUID)

  Fallback (Apple ID + App-Specific Password, deprecated in favor of API Key):
    APPLE_ID
    APPLE_APP_SPECIFIC_PASSWORD
    APPLE_TEAM_ID (or DEVELOPMENT_TEAM)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --identity)
      [[ $# -ge 2 ]] || { err "--identity requires a value"; exit 2; }
      IDENTITY="$2"
      shift 2
      ;;
    --version)
      [[ $# -ge 2 ]] || { err "--version requires a value"; exit 2; }
      VERSION="$2"
      shift 2
      ;;
    --build-number)
      [[ $# -ge 2 ]] || { err "--build-number requires a value"; exit 2; }
      BUILD_NUMBER="$2"
      shift 2
      ;;
    --arch)
      [[ $# -ge 2 ]] || { err "--arch requires a value"; exit 2; }
      ARCH="$2"
      shift 2
      ;;
    --no-notarize)
      NO_NOTARIZE=true
      shift
      ;;
    --skip-tests)
      SKIP_TESTS=true
      shift
      ;;
    --output-dir)
      [[ $# -ge 2 ]] || { err "--output-dir requires a value"; exit 2; }
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --ad-hoc)
      AD_HOC=true
      NO_NOTARIZE=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      err "Unknown argument: $1"
      usage >&2
      exit 2
      ;;
  esac
done

case "$ARCH" in
  universal)
    XCODE_ARCHS="arm64 x86_64"
    ;;
  arm64)
    XCODE_ARCHS="arm64"
    ;;
  x86_64)
    XCODE_ARCHS="x86_64"
    ;;
  *)
    err "Invalid --arch '$ARCH'. Expected universal, arm64, or x86_64."
    exit 2
    ;;
esac

if [[ -z "$VERSION" ]]; then
  VERSION="$(sed -nE 's/.*"MARKETING_VERSION":[[:space:]]*"([^"]+)".*/\1/p' "$REPO_ROOT/Project.swift" | head -n 1)"
  VERSION="${VERSION:-0.0.0-dev}"
fi

if [[ "$AD_HOC" == "true" ]]; then
  SIGN_MODE="ad-hoc"
  EFFECTIVE_IDENTITY="-"
elif [[ -n "$IDENTITY" ]]; then
  SIGN_MODE="developer-id"
  EFFECTIVE_IDENTITY="$IDENTITY"
else
  err "No signing identity specified. Pass --identity <name>, set APPLE_SIGNING_IDENTITY, or use --ad-hoc."
  exit 2
fi

ENTITLEMENTS="$REPO_ROOT/Entitlements/MoePeekPlus.entitlements"
if [[ ! -f "$ENTITLEMENTS" ]]; then
  err "Entitlements file not found: $ENTITLEMENTS"
  exit 1
fi

find_tuist() {
  if command -v tuist >/dev/null 2>&1; then
    command -v tuist
  elif [[ -x "$HOME/.local/bin/tuist" ]]; then
    printf '%s\n' "$HOME/.local/bin/tuist"
  elif [[ -x "$HOME/.local/share/mise/shims/tuist" ]]; then
    printf '%s\n' "$HOME/.local/share/mise/shims/tuist"
  else
    return 1
  fi
}

detect_notary_mode() {
  if [[ "$NO_NOTARIZE" == "true" || "$AD_HOC" == "true" ]]; then
    printf 'disabled\n'
  elif [[ ( -n "${APPLE_API_KEY_P8_BASE64:-}" || -n "${APPLE_API_KEY_PATH:-}" ) && -n "${APPLE_API_KEY_ID:-}" && -n "${APPLE_API_ISSUER:-}" ]]; then
    printf 'api-key\n'
  elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" && ( -n "${APPLE_TEAM_ID:-}" || -n "${DEVELOPMENT_TEAM:-}" ) ]]; then
    printf 'apple-id\n'
  else
    printf 'missing-secrets\n'
  fi
}

NOTARY_MODE="$(detect_notary_mode)"

ZIP_NAME="MoePeekPlus-v${VERSION}-macOS.zip"
DMG_NAME="MoePeekPlus-v${VERSION}-macOS.dmg"
SUMS_NAME="MoePeekPlus-v${VERSION}-SHA256SUMS.txt"

log "Configuration:"
log "  repo_root     : $REPO_ROOT"
log "  version       : $VERSION (build $BUILD_NUMBER)"
log "  arch          : $ARCH ($XCODE_ARCHS)"
log "  sign_mode     : $SIGN_MODE ($EFFECTIVE_IDENTITY)"
log "  entitlements  : $ENTITLEMENTS"
log "  notary_mode   : $NOTARY_MODE"
log "  skip_tests    : $SKIP_TESTS"
log "  output_dir    : $OUTPUT_DIR"
log "  dry_run       : $DRY_RUN"

if [[ "$DRY_RUN" == "true" ]]; then
  log "[DRY-RUN] Would verify Tuist & Configurations/Signing.xcconfig"
  if [[ "$SKIP_TESTS" == "false" ]]; then
    log "[DRY-RUN] Would run offline xcodebuild test suite"
  else
    log "[DRY-RUN] Would skip unit tests (--skip-tests)"
  fi
  log "[DRY-RUN] Would archive Release with ARCHS=\"$XCODE_ARCHS\" ONLY_ACTIVE_ARCH=NO"
  log "[DRY-RUN] Would assert Sparkle 2 framework presence, SUFeedURL allowlist, and SUPublicEDKey"
  log "[DRY-RUN] Would prune unused fonts from mathFonts.bundle (keeping latinmodern-math only)"
  log "[DRY-RUN] Would verify lipo architectures for $ARCH"
  if [[ "$SIGN_MODE" == "developer-id" ]]; then
    log "[DRY-RUN] Would inside-out codesign with --force --options runtime --timestamp --sign \"$EFFECTIVE_IDENTITY\" and Release entitlements"
  else
    log "[DRY-RUN] Would inside-out ad-hoc codesign with --force --options runtime --sign \"-\" and Release entitlements"
  fi
  log "[DRY-RUN] Would assert codesign --verify --deep --strict and absence of com.apple.security.get-task-allow"
  log "[DRY-RUN] Would package $OUTPUT_DIR/$ZIP_NAME via ditto"
  if [[ "$NOTARY_MODE" == "api-key" || "$NOTARY_MODE" == "apple-id" ]]; then
    log "[DRY-RUN] Would notarize ZIP via $NOTARY_MODE, staple .app, and re-pack $ZIP_NAME"
  else
    log "[DRY-RUN] Would skip ZIP notarization (mode=$NOTARY_MODE)"
  fi
  log "[DRY-RUN] Would package $OUTPUT_DIR/$DMG_NAME in ULMO (lzfse) format (headless hdiutil fallback when create-dmg unavailable or non-CI)"
  if [[ "$SIGN_MODE" == "developer-id" ]]; then
    log "[DRY-RUN] Would codesign $DMG_NAME with Developer ID"
  fi
  if [[ "$NOTARY_MODE" == "api-key" || "$NOTARY_MODE" == "apple-id" ]]; then
    log "[DRY-RUN] Would notarize & staple $DMG_NAME, then run spctl -a -vv and xcrun stapler validate"
  else
    log "[DRY-RUN] Would skip DMG notarization (mode=$NOTARY_MODE)"
  fi
  log "[DRY-RUN] Would generate $OUTPUT_DIR/$SUMS_NAME"
  exit 0
fi

cd "$REPO_ROOT"

# 1. Ensure Signing.xcconfig exists without clobbering an existing local file
if [[ ! -f "$REPO_ROOT/Configurations/Signing.xcconfig" ]]; then
  log "Creating Configurations/Signing.xcconfig from example template"
  cp "$REPO_ROOT/Configurations/Signing.xcconfig.example" "$REPO_ROOT/Configurations/Signing.xcconfig"
fi

# 2. Generate Xcode workspace via Tuist if missing
if [[ ! -d "$REPO_ROOT/MoePeekPlus.xcworkspace" ]]; then
  TUIST_BIN="$(find_tuist || true)"
  if [[ -z "$TUIST_BIN" ]]; then
    err "MoePeekPlus.xcworkspace not found and tuist is not installed in PATH or ~/.local/bin."
    exit 1
  fi
  log "Generating workspace via Tuist ($TUIST_BIN)"
  "$TUIST_BIN" install
  "$TUIST_BIN" generate --no-open
fi

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
WORK_DIR="$REPO_ROOT/build/release-sign"
ARCHIVE_PATH="$WORK_DIR/MoePeekPlus.xcarchive"
TEST_RESULT_PATH="$WORK_DIR/Tests.xcresult"
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"

# 3. Optional offline unit tests
if [[ "$SKIP_TESTS" == "false" ]]; then
  log "Running offline unit test suite..."
  xcodebuild test \
    -workspace "$REPO_ROOT/MoePeekPlus.xcworkspace" \
    -scheme MoePeekPlus \
    -destination 'platform=macOS' \
    -resultBundlePath "$TEST_RESULT_PATH" \
    MACOSX_DEPLOYMENT_TARGET=15.0 \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO
fi

# 4. Build Release archive (unsigned during archive; deterministic inside-out codesign follows)
log "Archiving Release build (ARCHS=$XCODE_ARCHS)..."
xcodebuild archive \
  -workspace "$REPO_ROOT/MoePeekPlus.xcworkspace" \
  -scheme MoePeekPlus \
  -configuration Release \
  -archivePath "$ARCHIVE_PATH" \
  ARCHS="$XCODE_ARCHS" \
  ONLY_ACTIVE_ARCH=NO \
  VALIDATE_STRINGS_FILES_WHILE_COPYING=NO \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO

ARCHIVE_APP="$ARCHIVE_PATH/Products/Applications/MoePeekPlus.app"
if [[ ! -d "$ARCHIVE_APP" ]]; then
  err "Archived app not found at $ARCHIVE_APP"
  exit 1
fi

TEMP_STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mpp-release-stage.XXXXXX")"
APP_PATH="$TEMP_STAGING_DIR/MoePeekPlus.app"
ditto "$ARCHIVE_APP" "$APP_PATH"

# 5. Assert Sparkle 2 framework presence & upstream isolation
EXPECTED_FEED_URL="https://github.com/zhuzhuyule/MoePeekPlus/releases/latest/download/appcast.xml"
SPARKLE_FRAMEWORK="$APP_PATH/Contents/Frameworks/Sparkle.framework"
if [[ ! -d "$SPARKLE_FRAMEWORK" ]]; then
  err "Sparkle.framework not found at $SPARKLE_FRAMEWORK"
  exit 1
fi

APP_INFO_PLIST="$APP_PATH/Contents/Info.plist"
ACTUAL_FEED_URL="$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$APP_INFO_PLIST" 2>/dev/null || true)"
ACTUAL_ED_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP_INFO_PLIST" 2>/dev/null || true)"

if [[ "$ACTUAL_FEED_URL" != "$EXPECTED_FEED_URL" ]]; then
  err "SUFeedURL mismatch: expected '$EXPECTED_FEED_URL', got '${ACTUAL_FEED_URL:-<empty>}'"
  exit 1
fi
if printf '%s' "$ACTUAL_FEED_URL" | grep -qi "coszone"; then
  err "SUFeedURL must never reference upstream cosZone: $ACTUAL_FEED_URL"
  exit 1
fi
if [[ -z "$ACTUAL_ED_KEY" ]]; then
  err "SUPublicEDKey is missing or empty in $APP_INFO_PLIST"
  exit 1
fi
log "Sparkle 2 compliance & upstream isolation verified (SUFeedURL=$ACTUAL_FEED_URL, SUPublicEDKey=${ACTUAL_ED_KEY:0:8}...)"

# 5b. Prune unused math fonts from SwiftUIMath's mathFonts.bundle (before codesign)
# Textual/SwiftUIMath defaults to latinmodern-math and MoePeekPlus never switches math fonts.
MATH_FONTS_BUNDLE=""
for candidate in \
  "$APP_PATH/Contents/Resources/swiftui-math_SwiftUIMath.bundle/Contents/Resources/mathFonts.bundle" \
  "$APP_PATH/Contents/Resources/swiftui-math_SwiftUIMath.bundle/mathFonts.bundle"
do
  if [[ -d "$candidate" ]]; then
    MATH_FONTS_BUNDLE="$candidate"
    break
  fi
done

if [[ -n "$MATH_FONTS_BUNDLE" ]]; then
  if [[ ! -f "$MATH_FONTS_BUNDLE/latinmodern-math.otf" || ! -f "$MATH_FONTS_BUNDLE/latinmodern-math.plist" ]]; then
    err "Required default math font (latinmodern-math.otf / .plist) missing in $MATH_FONTS_BUNDLE"
    exit 1
  fi

  MATH_BEFORE_BYTES="$(find "$MATH_FONTS_BUNDLE" -type f -exec stat -f '%z' {} + | awk '{s+=$1} END {print s+0}')"
  MATH_BEFORE_KB="$(du -sk "$MATH_FONTS_BUNDLE" | awk '{print $1}')"

  while IFS= read -r -d '' entry; do
    base="$(basename "$entry")"
    case "$base" in
      latinmodern-math.otf|latinmodern-math.plist|GUST-FONT-LICENSE.txt|LICENSE)
        ;;
      *)
        rm -rf "$entry"
        ;;
    esac
  done < <(find "$MATH_FONTS_BUNDLE" -mindepth 1 -maxdepth 1 -print0)

  if [[ ! -f "$MATH_FONTS_BUNDLE/latinmodern-math.otf" || ! -f "$MATH_FONTS_BUNDLE/latinmodern-math.plist" ]]; then
    err "Post-prune check failed: latinmodern-math.otf or .plist missing in $MATH_FONTS_BUNDLE"
    exit 1
  fi

  MATH_AFTER_BYTES="$(find "$MATH_FONTS_BUNDLE" -type f -exec stat -f '%z' {} + | awk '{s+=$1} END {print s+0}')"
  MATH_AFTER_KB="$(du -sk "$MATH_FONTS_BUNDLE" | awk '{print $1}')"
  MATH_SAVED_BYTES=$((MATH_BEFORE_BYTES - MATH_AFTER_BYTES))
  MATH_SAVED_KB=$((MATH_BEFORE_KB - MATH_AFTER_KB))
  log "Pruned mathFonts.bundle: ${MATH_BEFORE_BYTES} B (${MATH_BEFORE_KB} KB) -> ${MATH_AFTER_BYTES} B (${MATH_AFTER_KB} KB), saved ${MATH_SAVED_BYTES} B (${MATH_SAVED_KB} KB)"
else
  warn "mathFonts.bundle not found under $APP_PATH; skipping math font pruning."
fi

# 6. Verify Mach-O architectures
MAIN_BIN="$APP_PATH/Contents/MacOS/MoePeekPlus"
LIPO_OUT="$(lipo -info "$MAIN_BIN")"
log "Binary architectures: $LIPO_OUT"
if [[ "$ARCH" == "universal" ]]; then
  if [[ "$LIPO_OUT" != *"arm64"* || "$LIPO_OUT" != *"x86_64"* ]]; then
    err "Expected universal binary (arm64 + x86_64), got: $LIPO_OUT"
    exit 1
  fi
elif [[ "$LIPO_OUT" != *"$ARCH"* ]]; then
  err "Expected architecture $ARCH, got: $LIPO_OUT"
  exit 1
fi

# 7. Inside-out codesign
if [[ "$SIGN_MODE" == "developer-id" ]]; then
  BASE_SIGN_ARGS=(--force --options runtime --timestamp --sign "$EFFECTIVE_IDENTITY")
else
  BASE_SIGN_ARGS=(--force --options runtime --sign "-")
fi

sign_item() {
  local target="$1"
  log "Signing nested item: ${target#$APP_PATH/}"
  codesign "${BASE_SIGN_ARGS[@]}" "$target"
}

log "Starting inside-out codesign ($SIGN_MODE)..."

# 7a. Sign nested dynamic libraries
while IFS= read -r -d '' dylib; do
  sign_item "$dylib"
done < <(find "$APP_PATH/Contents" -type f \( -name "*.dylib" -o -name "*.so" \) -print0)

# 7b. Sign nested XPC services, App Extensions, and helper apps (deepest first)
while IFS= read -r nested_bundle; do
  [[ -n "$nested_bundle" ]] || continue
  sign_item "$nested_bundle"
done < <(
  find "$APP_PATH/Contents" -depth -type d \( -name "*.xpc" -o -name "*.appex" -o -name "*.app" \) 2>/dev/null || true
)

# 7b2. Sign Sparkle 2 standalone helper executable(s) (e.g. Versions/B/Autoupdate) before signing Sparkle.framework
while IFS= read -r -d '' autoupdate_bin; do
  sign_item "$autoupdate_bin"
done < <(find "$APP_PATH/Contents/Frameworks/Sparkle.framework" -type f -name "Autoupdate" -print0 2>/dev/null || true)

# 7c. Sign nested frameworks (deepest first)
while IFS= read -r framework; do
  [[ -n "$framework" ]] || continue
  sign_item "$framework"
done < <(
  find "$APP_PATH/Contents" -depth -type d -name "*.framework" 2>/dev/null || true
)

# 7d. Sign any helper executables under Contents/Helpers or extra binaries under Contents/MacOS
if [[ -d "$APP_PATH/Contents/Helpers" ]]; then
  while IFS= read -r -d '' helper; do
    sign_item "$helper"
  done < <(find "$APP_PATH/Contents/Helpers" -type f -perm +111 -print0)
fi

while IFS= read -r -d '' bin; do
  if [[ "$bin" != "$MAIN_BIN" ]]; then
    sign_item "$bin"
  fi
done < <(find "$APP_PATH/Contents/MacOS" -type f -perm +111 -print0)

# 7e. Sign main .app bundle with Release entitlements
log "Signing main app bundle: MoePeekPlus.app"
codesign "${BASE_SIGN_ARGS[@]}" --entitlements "$ENTITLEMENTS" "$APP_PATH"

# 8. Verify codesign integrity & absence of get-task-allow
log "Verifying codesign (--verify --deep --strict)..."
codesign --verify --deep --strict --verbose=2 "$APP_PATH"

log "Inspecting codesign metadata (-dvvv)..."
codesign -dvvv "$APP_PATH" 2>&1

log "Checking entitlements (must NOT contain com.apple.security.get-task-allow)..."
ENTITLEMENTS_DUMP="$(codesign -d --entitlements :- "$APP_PATH" 2>/dev/null || true)"
printf '%s\n' "$ENTITLEMENTS_DUMP"
if printf '%s\n' "$ENTITLEMENTS_DUMP" | grep -q "com.apple.security.get-task-allow"; then
  err "Release app unexpectedly contains com.apple.security.get-task-allow!"
  exit 1
fi
log "Entitlements check passed: com.apple.security.get-task-allow is absent."

# Helper for notarytool authentication arguments
NOTARY_ARGS=()
prepare_notary_auth() {
  NOTARY_ARGS=()
  if [[ "$NOTARY_MODE" == "api-key" ]]; then
    local key_path="${APPLE_API_KEY_PATH:-}"
    if [[ -z "$key_path" ]]; then
      TEMP_API_KEY_FILE="$(mktemp "${TMPDIR:-/tmp}/AuthKey_${APPLE_API_KEY_ID}.XXXXXX.p8")"
      chmod 600 "$TEMP_API_KEY_FILE"
      printf '%s' "$APPLE_API_KEY_P8_BASE64" | base64 --decode > "$TEMP_API_KEY_FILE"
      key_path="$TEMP_API_KEY_FILE"
    fi
    NOTARY_ARGS=(--key "$key_path" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER")
  elif [[ "$NOTARY_MODE" == "apple-id" ]]; then
    local team_id="${APPLE_TEAM_ID:-${DEVELOPMENT_TEAM:-}}"
    NOTARY_ARGS=(--apple-id "$APPLE_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD" --team-id "$team_id")
  fi
}

# 9. Package initial ZIP
ZIP_PATH="$OUTPUT_DIR/$ZIP_NAME"
rm -f "$ZIP_PATH"
log "Creating ZIP archive: $ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

# 10. Optional notarization & stapling for .app (via ZIP)
if [[ "$NOTARY_MODE" == "api-key" || "$NOTARY_MODE" == "apple-id" ]]; then
  prepare_notary_auth
  log "Submitting ZIP for notarization ($NOTARY_MODE)..."
  xcrun notarytool submit "$ZIP_PATH" "${NOTARY_ARGS[@]}" --wait

  log "Stapling notarization ticket to MoePeekPlus.app..."
  xcrun stapler staple "$APP_PATH"
  xcrun stapler validate "$APP_PATH"

  log "Re-packaging ZIP with stapled MoePeekPlus.app..."
  rm -f "$ZIP_PATH"
  ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"
elif [[ "$NOTARY_MODE" == "missing-secrets" ]]; then
  warn "Notarization secrets not configured; skipping notarization and stapling."
else
  log "Notarization skipped (mode=$NOTARY_MODE)."
fi

# 11. Package DMG (headless hdiutil by default on local machines; create-dmg on CI if installed)
DMG_PATH="$OUTPUT_DIR/$DMG_NAME"
rm -f "$DMG_PATH"

DMG_SRC="$TEMP_STAGING_DIR/dmg-root"
mkdir -p "$DMG_SRC"
ditto "$APP_PATH" "$DMG_SRC/MoePeekPlus.app"

if [[ "${GITHUB_ACTIONS:-}" == "true" ]] && command -v create-dmg >/dev/null 2>&1; then
  log "Creating DMG via create-dmg (CI runner), then converting to ULMO (lzfse)..."
  RAW_DMG_PATH="$TEMP_STAGING_DIR/MoePeekPlus-raw.dmg"
  rm -f "$RAW_DMG_PATH"
  create-dmg \
    --volname "MoePeekPlus" \
    --window-pos 200 120 \
    --window-size 660 400 \
    --icon-size 160 \
    --icon "MoePeekPlus.app" 180 170 \
    --app-drop-link 480 170 \
    --hide-extension "MoePeekPlus.app" \
    --no-internet-enable \
    "$RAW_DMG_PATH" \
    "$DMG_SRC" \
    || { rc=$?; [[ "$rc" -eq 1 ]] || exit "$rc"; }
  if [[ ! -f "$RAW_DMG_PATH" ]]; then
    err "create-dmg failed: $RAW_DMG_PATH not found"
    exit 1
  fi
  hdiutil convert "$RAW_DMG_PATH" -format ULMO -o "$DMG_PATH"
  rm -f "$RAW_DMG_PATH"
else
  log "Creating ULMO (lzfse) DMG via headless hdiutil (zero GUI / Finder interference)..."
  ln -s /Applications "$DMG_SRC/Applications"
  hdiutil create \
    -volname "MoePeekPlus" \
    -srcfolder "$DMG_SRC" \
    -ov \
    -format ULMO \
    "$DMG_PATH"
fi

if [[ ! -f "$DMG_PATH" ]]; then
  err "DMG creation failed: $DMG_PATH not found"
  exit 1
fi

DMG_FORMAT="$(hdiutil imageinfo "$DMG_PATH" 2>/dev/null | sed -nE 's/^[[:space:]]*Format:[[:space:]]*(.+)$/\1/p' | head -n 1)"
log "DMG format verified: ${DMG_FORMAT:-unknown}"
if [[ "$DMG_FORMAT" != "ULMO" ]]; then
  err "Expected DMG format ULMO, got: ${DMG_FORMAT:-unknown}"
  exit 1
fi

# 12. Codesign DMG when Developer ID is active
if [[ "$SIGN_MODE" == "developer-id" ]]; then
  log "Codesigning DMG with Developer ID..."
  codesign --force --timestamp --sign "$EFFECTIVE_IDENTITY" "$DMG_PATH"
  codesign --verify --verbose=2 "$DMG_PATH"
fi

# 13. Optional notarization, stapling & Gatekeeper validation for DMG
if [[ "$NOTARY_MODE" == "api-key" || "$NOTARY_MODE" == "apple-id" ]]; then
  log "Submitting DMG for notarization ($NOTARY_MODE)..."
  xcrun notarytool submit "$DMG_PATH" "${NOTARY_ARGS[@]}" --wait

  log "Stapling notarization ticket to DMG..."
  xcrun stapler staple "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"

  log "Running Gatekeeper assessment (spctl) on .app and .dmg..."
  spctl -a -vv -t exec "$APP_PATH"
  spctl -a -vv -t open --context context:primary-signature "$DMG_PATH"
fi

# 14. Generate SHA256SUMS.txt
SUMS_PATH="$OUTPUT_DIR/$SUMS_NAME"
log "Generating checksums: $SUMS_PATH"
(
  cd "$OUTPUT_DIR"
  shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > "$SUMS_NAME"
)
cat "$SUMS_PATH"

log "Release packaging completed successfully:"
log "  DMG       : $DMG_PATH"
log "  ZIP       : $ZIP_PATH"
log "  SHA256SUMS: $SUMS_PATH"
