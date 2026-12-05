#!/usr/bin/env bash
set -euo pipefail

# Generate a Sparkle 2 EdDSA-signed appcast.xml for MoePeekPlus.
# Reads the Ed25519 private key from --key-file or $SPARKLE_PRIVATE_ED_KEY (never prints it).

SPARKLE_CLI_VERSION="${SPARKLE_CLI_VERSION:-2.10.1}"
REPO="zhuzhuyule/MoePeekPlus"
ZIP_PATH=""
VERSION=""
BUILD_NUMBER="1"
MIN_SYSTEM_VERSION="15.0"
OUTPUT_PATH="dist/appcast.xml"
KEY_FILE=""
SIGN_UPDATE_BIN=""
PUB_DATE=""

TEMP_KEY_FILE=""
TEMP_SPARKLE_DIR=""

log() {
  printf '[generate-appcast] %s\n' "$*"
}

err() {
  printf '[generate-appcast][ERROR] %s\n' "$*" >&2
}

cleanup() {
  if [[ -n "$TEMP_KEY_FILE" && -f "$TEMP_KEY_FILE" ]]; then
    dd if=/dev/zero of="$TEMP_KEY_FILE" bs=1 count=128 conv=notrunc 2>/dev/null || true
    rm -f "$TEMP_KEY_FILE"
  fi
  if [[ -n "$TEMP_SPARKLE_DIR" && -d "$TEMP_SPARKLE_DIR" ]]; then
    rm -rf "$TEMP_SPARKLE_DIR"
  fi
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
Usage: Scripts/generate-appcast.sh --zip <path> --version <ver> [options]

Options:
  --zip <path>                 Path to the final notarized/stapled macOS .zip archive (required).
  --version <ver>              Marketing version / sparkle:shortVersionString (e.g. 0.22.0) (required).
  --build-number <num>         CFBundleVersion / sparkle:version (default: 1).
  --min-system-version <ver>   sparkle:minimumSystemVersion (default: 15.0).
  --output <path>              Output appcast XML path (default: dist/appcast.xml).
  --repo <owner/name>          GitHub repository slug (default: zhuzhuyule/MoePeekPlus).
  --key-file <path>            Path to Ed25519 private key file (default: read from $SPARKLE_PRIVATE_ED_KEY).
  --sign-update <path>         Path to Sparkle 2 sign_update binary (auto-downloaded if omitted).
  --pub-date <rfc2822>         Override RSS pubDate (default: current UTC time).
  -h, --help                   Show this help message.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --zip)
      [[ $# -ge 2 ]] || { err "--zip requires a value"; exit 2; }
      ZIP_PATH="$2"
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
    --min-system-version)
      [[ $# -ge 2 ]] || { err "--min-system-version requires a value"; exit 2; }
      MIN_SYSTEM_VERSION="$2"
      shift 2
      ;;
    --output)
      [[ $# -ge 2 ]] || { err "--output requires a value"; exit 2; }
      OUTPUT_PATH="$2"
      shift 2
      ;;
    --repo)
      [[ $# -ge 2 ]] || { err "--repo requires a value"; exit 2; }
      REPO="$2"
      shift 2
      ;;
    --key-file)
      [[ $# -ge 2 ]] || { err "--key-file requires a value"; exit 2; }
      KEY_FILE="$2"
      shift 2
      ;;
    --sign-update)
      [[ $# -ge 2 ]] || { err "--sign-update requires a value"; exit 2; }
      SIGN_UPDATE_BIN="$2"
      shift 2
      ;;
    --pub-date)
      [[ $# -ge 2 ]] || { err "--pub-date requires a value"; exit 2; }
      PUB_DATE="$2"
      shift 2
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

if [[ -z "$ZIP_PATH" || ! -f "$ZIP_PATH" ]]; then
  err "ZIP archive not found: ${ZIP_PATH:-<empty>}"
  exit 2
fi

if [[ -z "$VERSION" ]]; then
  err "--version is required"
  exit 2
fi

VERSION="${VERSION#v}"
ZIP_BASENAME="$(basename "$ZIP_PATH")"
PUB_DATE="${PUB_DATE:-$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')}"

# Guard against upstream leakage
if printf '%s' "$REPO" | grep -qi "coszone"; then
  err "Refusing to generate appcast for upstream repository: $REPO"
  exit 1
fi

# Resolve Ed25519 private key file securely
if [[ -z "$KEY_FILE" ]]; then
  if [[ -z "${SPARKLE_PRIVATE_ED_KEY:-}" ]]; then
    err "SPARKLE_PRIVATE_ED_KEY is not set and --key-file was not provided."
    exit 1
  fi
  umask 077
  TEMP_KEY_FILE="$(mktemp "${TMPDIR:-/tmp}/mpp-sparkle-edkey.XXXXXX")"
  chmod 600 "$TEMP_KEY_FILE"
  printf '%s' "$SPARKLE_PRIVATE_ED_KEY" > "$TEMP_KEY_FILE"
  KEY_FILE="$TEMP_KEY_FILE"
elif [[ ! -f "$KEY_FILE" ]]; then
  err "Key file not found: $KEY_FILE"
  exit 2
fi

# Locate or download Sparkle 2 sign_update binary
if [[ -z "$SIGN_UPDATE_BIN" ]]; then
  if command -v sign_update >/dev/null 2>&1; then
    SIGN_UPDATE_BIN="$(command -v sign_update)"
  else
    TEMP_SPARKLE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mpp-sparkle-cli.XXXXXX")"
    SPARKLE_TARBALL="$TEMP_SPARKLE_DIR/Sparkle-${SPARKLE_CLI_VERSION}.tar.xz"
    log "Downloading Sparkle ${SPARKLE_CLI_VERSION} sign_update CLI..."
    curl -fsSL "https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_CLI_VERSION}/Sparkle-${SPARKLE_CLI_VERSION}.tar.xz" -o "$SPARKLE_TARBALL"
    tar -xf "$SPARKLE_TARBALL" -C "$TEMP_SPARKLE_DIR" ./bin/sign_update
    SIGN_UPDATE_BIN="$TEMP_SPARKLE_DIR/bin/sign_update"
  fi
fi

if [[ ! -x "$SIGN_UPDATE_BIN" ]]; then
  err "sign_update binary is not executable: $SIGN_UPDATE_BIN"
  exit 1
fi

log "Signing $ZIP_BASENAME with Sparkle EdDSA..."
SIGN_OUT="$("$SIGN_UPDATE_BIN" --ed-key-file "$KEY_FILE" "$ZIP_PATH")"
ED_SIGNATURE="$(printf '%s\n' "$SIGN_OUT" | sed -nE 's/.*sparkle:edSignature="([^"]+)".*/\1/p' | head -n 1)"
ZIP_LENGTH="$(printf '%s\n' "$SIGN_OUT" | sed -nE 's/.*length="([0-9]+)".*/\1/p' | head -n 1)"

if [[ -z "$ED_SIGNATURE" || -z "$ZIP_LENGTH" ]]; then
  err "Failed to extract sparkle:edSignature or length from sign_update output."
  exit 1
fi

# Cryptographic self-verification before writing appcast
"$SIGN_UPDATE_BIN" --ed-key-file "$KEY_FILE" --verify "$ZIP_PATH" "$ED_SIGNATURE" >/dev/null
log "Verified EdDSA signature for $ZIP_BASENAME (length=$ZIP_LENGTH bytes)"

DOWNLOAD_URL="https://github.com/${REPO}/releases/download/v${VERSION}/${ZIP_BASENAME}"
RELEASE_NOTES_URL="https://github.com/${REPO}/releases/tag/v${VERSION}"
FEED_LINK="https://github.com/${REPO}/releases"

mkdir -p "$(dirname "$OUTPUT_PATH")"
cat > "$OUTPUT_PATH" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>MoePeekPlus</title>
    <link>${FEED_LINK}</link>
    <description>MoePeekPlus macOS software updates</description>
    <language>zh-CN</language>
    <item>
      <title>MoePeekPlus v${VERSION}</title>
      <pubDate>${PUB_DATE}</pubDate>
      <sparkle:version>${BUILD_NUMBER}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>${MIN_SYSTEM_VERSION}</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>${RELEASE_NOTES_URL}</sparkle:releaseNotesLink>
      <enclosure url="${DOWNLOAD_URL}" sparkle:edSignature="${ED_SIGNATURE}" length="${ZIP_LENGTH}" type="application/octet-stream" />
    </item>
  </channel>
</rss>
EOF

if command -v xmllint >/dev/null 2>&1; then
  xmllint --noout "$OUTPUT_PATH"
fi

log "Generated appcast: $OUTPUT_PATH"
