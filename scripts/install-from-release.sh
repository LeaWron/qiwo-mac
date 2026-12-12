#!/usr/bin/env bash
set -euo pipefail

# BEGIN GENERATED QIWO GRAMMAR
# Generated from qiwo-releases/updates/grammar-models.json; no network at startup.
QIWO_MODEL_FILENAME=wanxiang-lts-zh-hans.gram
QIWO_MODEL_SIZE=383928364
QIWO_MODEL_SHA256=9dee9f9135e46dd953cfd4d233d566d839f2447738503d6047211b2313ef8bf6
QIWO_MODEL_URL=https://github.com/amzxyz/rime-wanxiang-data/releases/download/LTS/wanxiang-lts-zh-hans.gram

qiwo_grammar_init() {
  grammar_owner=""
  grammar_mode=ask
  grammar_explicit=0
  grammar_file="${QIWO_GRAMMAR_FILE:-}"
  grammar_mirror="${QIWO_GRAMMAR_MIRROR:-}"
  grammar_skip_sha256=0
  if [[ -n "$grammar_file" ]]; then
    grammar_mode=file
    grammar_explicit=1
  elif [[ "${QIWO_INSTALL_GRAMMAR:-}" == 1 ]]; then
    grammar_mode=download
    grammar_explicit=1
  elif [[ -n "${QIWO_INSTALL_GRAMMAR:-}" ]]; then
    grammar_mode=off
    grammar_explicit=1
  fi
}

qiwo_grammar_priv() {
  if [[ -n "$grammar_owner" ]]; then
    run_as_login_user "$@"
  elif [[ -w "$grammar_target" || "$(id -u)" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

qiwo_grammar_verified() {
  local file="$1" actual size
  [[ -f "$file" ]] || return 1
  size="$(wc -c < "$file")" || return 1
  [[ "$size" -eq "$QIWO_MODEL_SIZE" ]] || return 1
  if [[ "$grammar_hash_tool" == shasum ]]; then
    actual="$(shasum -a 256 "$file")" || return 1
  else
    actual="$(sha256sum "$file")" || return 1
  fi
  [[ "${actual%% *}" == "$QIWO_MODEL_SHA256" ]]
}

qiwo_grammar_enabled() {
  [[ -f "$1" ]] && grep -Eq "^[[:space:]]*language:[[:space:]]*['\"]?${QIWO_MODEL_FILENAME%.gram}['\"]?([[:space:]]|$)" "$1"
}

qiwo_grammar_prepare() (
  # The subshell owns its cleanup trap, without changing the main installer's traps.
  local work url reuse=0 work_root="${TMPDIR:-/tmp}"
  if [[ -n "$grammar_owner" && "$(id -un)" != "$grammar_owner" ]]; then
    work_root=/tmp
  fi
  work="$(mktemp -d "$work_root/qiwo-grammar.XXXXXX")" || return 1
  trap 'rm -rf "$work"' EXIT
  if [[ "$grammar_mode" == file ]]; then
    cp -- "$grammar_file" "$work/model" || return 1
  elif qiwo_grammar_verified "$grammar_target/$QIWO_MODEL_FILENAME"; then
    echo "Wanxiang grammar already installed (SHA-256 verified), skipping download."
    if qiwo_grammar_enabled "$grammar_target/qiwo_grammar.yaml"; then
      return 0
    fi
    reuse=1
  else
    url="$QIWO_MODEL_URL"
    if [[ -n "$grammar_mirror" ]]; then
      url="${grammar_mirror%/}/$url"
    fi
    curl -fSL --connect-timeout 20 --max-time 1800 --retry 2 \
      --output "$work/model" "$url" || return 1
  fi
  if [[ "$reuse" == 0 ]]; then
    [[ -s "$work/model" ]] || return 1
    if [[ "$grammar_mode" == file && "$grammar_skip_sha256" == 1 ]]; then
      echo "WARNING: skipping SHA-256 for the explicitly supplied local grammar file." >&2
    elif ! qiwo_grammar_verified "$work/model"; then
      echo "ERROR: grammar size or SHA-256 mismatch (expected $QIWO_MODEL_SHA256)" >&2
      return 1
    fi
  fi
  cat > "$work/config" <<'QIWO_GRAMMAR_CONFIG'
grammar:
  language: wanxiang-lts-zh-hans
  collocation_max_length: 6
  collocation_min_length: 2
  collocation_penalty: -14
  non_collocation_penalty: -6
  weak_collocation_penalty: -100
  rear_penalty: -18
QIWO_GRAMMAR_CONFIG
  # A sudo-launched macOS installer must write user data as the login user.
  if [[ -n "$grammar_owner" && "$(id -un)" != "$grammar_owner" ]]; then
    chown "$grammar_owner" "$work"/* "$work" || return 1
  fi
  qiwo_grammar_priv mkdir -p "$grammar_target" || return 1
  # Stage on the destination filesystem. Enable the configuration only after
  # the model is installed; restore an earlier model if the config swap fails.
  qiwo_grammar_priv bash -s -- "$grammar_target" "$QIWO_MODEL_FILENAME" \
    "$work/model" "$work/config" "$reuse" <<'QIWO_GRAMMAR_COMMIT'
set -euo pipefail
root="$1"
name="$2"
txn="$(mktemp -d "$root/.qiwo-grammar.XXXXXX")"
trap 'rm -rf "$txn"' EXIT
cp "$4" "$txn/config"
chmod 644 "$txn/config"
if [[ "$5" == 1 ]]; then
  mv "$txn/config" "$root/qiwo_grammar.yaml"
  exit 0
fi
cp "$3" "$txn/model"
chmod 644 "$txn/model"
if [[ -e "$root/$name" ]]; then
  mv "$root/$name" "$txn/previous-model"
fi
if ! mv "$txn/model" "$root/$name"; then
  [[ ! -e "$txn/previous-model" ]] || mv "$txn/previous-model" "$root/$name"
  exit 1
fi
if ! mv "$txn/config" "$root/qiwo_grammar.yaml"; then
  rm -f "$root/$name"
  [[ ! -e "$txn/previous-model" ]] || mv "$txn/previous-model" "$root/$name"
  exit 1
fi
QIWO_GRAMMAR_COMMIT
)

qiwo_grammar_install() {
  grammar_target="$1"
  local answer=""
  if [[ "$grammar_mode" == ask ]]; then
    grammar_mode=off
    if [[ "$grammar_explicit" == 0 && -t 0 ]]; then
      read -r -p "是否联网下载万象长句语法模型（~366 MB，可显著提升长句准确率）？[y/N] " answer || answer=""
      case "$answer" in y|Y|yes|YES|Yes) grammar_mode=download ;; esac
    fi
  fi
  [[ "$grammar_mode" != off ]] || return 0
  if qiwo_grammar_prepare; then
    echo "==> Wanxiang grammar installed: $grammar_target/$QIWO_MODEL_FILENAME"
  else
    echo "WARNING: 模型安装失败，保留原有语法配置，主程序安装不受影响。" >&2
  fi
  return 0
}
# END GENERATED QIWO GRAMMAR

usage() {
  cat <<'EOF'
Usage: ./install.sh [options]

Install the Qiwo.app bundled in this GitHub Actions artifact.

Options:
  --keep-webdav-settings       Keep existing WebDAV settings and Keychain password
  --reset-webdav-settings      Remove existing WebDAV settings and Keychain password
  --dstroot PATH               Install location, default: /Library/Input Methods
  --with-grammar         Download and enable optional Wanxiang grammar (~366 MB)
  --without-grammar      Skip grammar download/import (default without a TTY)
  --grammar-file PATH    Import a local .gram file; verify the catalog SHA-256
  --grammar-mirror URL   Prefix the original download URL with this mirror
  --skip-grammar-sha256  Allow a custom local model (never bypasses download checks)
  -h, --help                   Show this help

Environment:
  QIWO_INSTALL_WEBDAV_SETTINGS=keep|reset|ask
  QIWO_INSTALL_GRAMMAR=1  Same as --with-grammar (0 skips)
  QIWO_GRAMMAR_FILE       Same as --grammar-file
  QIWO_GRAMMAR_MIRROR     Same as --grammar-mirror
EOF
}

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DSTROOT="${DSTROOT:-/Library/Input Methods}"
WEBDAV_CHOICE="${QIWO_INSTALL_WEBDAV_SETTINGS:-ask}"
qiwo_grammar_init
grammar_hash_tool=shasum

while [ "$#" -gt 0 ]; do
  case "$1" in
    --with-grammar) grammar_mode=download; grammar_explicit=1;;
    --without-grammar) grammar_mode=off; grammar_explicit=1;;
    --grammar-file)
      shift
      grammar_file="${1:?missing value for --grammar-file}"
      grammar_mode=file; grammar_explicit=1;;
    --grammar-mirror)
      shift
      grammar_mirror="${1:?missing value for --grammar-mirror}"
      grammar_explicit=1;;
    --skip-grammar-sha256) grammar_skip_sha256=1; grammar_explicit=1;;
    --keep-webdav|--keep-webdav-settings|--preserve-webdav-settings)
      WEBDAV_CHOICE="keep"
      ;;
    --reset-webdav|--reset-webdav-settings|--discard-webdav-settings)
      WEBDAV_CHOICE="reset"
      ;;
    --dstroot)
      shift
      if [ "$#" -eq 0 ]; then
        echo "--dstroot requires a path" >&2
        exit 2
      fi
      DSTROOT="$1"
      ;;
    --dstroot=*)
      DSTROOT="${1#--dstroot=}"
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

case "${WEBDAV_CHOICE}" in
  keep|reset|ask) ;;
  *)
    echo "QIWO_INSTALL_WEBDAV_SETTINGS must be keep, reset, or ask" >&2
    exit 2
    ;;
esac

APP_SOURCE="${SCRIPT_DIR}/Qiwo.app"
APP_TARGET="${DSTROOT}/Qiwo.app"
LEGACY_TARGET="${DSTROOT}/Squirrel.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
KEYCHAIN_SERVICE="im.rime.inputmethod.Qiwo.webdav"
KEYCHAIN_ACCOUNT="webdav-password"

if [ ! -d "${APP_SOURCE}" ]; then
  echo "Qiwo.app not found next to install.sh; download and extract a Qiwo-macOS-*.tar.gz Actions artifact first." >&2
  exit 1
fi

LOGIN_USER="$(/usr/bin/stat -f%Su /dev/console 2>/dev/null || true)"
if [ -z "${LOGIN_USER}" ] || [ "${LOGIN_USER}" = "root" ]; then
  LOGIN_USER="${SUDO_USER:-$(/usr/bin/id -un)}"
fi
LOGIN_HOME="$(/usr/bin/dscl . -read "/Users/${LOGIN_USER}" NFSHomeDirectory 2>/dev/null | /usr/bin/sed 's/^NFSHomeDirectory: //')"
if [ -z "${LOGIN_HOME}" ] || [ ! -d "${LOGIN_HOME}" ]; then
  LOGIN_HOME="${HOME}"
fi

WEBDAV_SETTINGS_FILE="${LOGIN_HOME}/Library/Rime/.qiwo-sync/webdav.plist"

run_as_login_user() {
  if [ "$(/usr/bin/id -un)" = "${LOGIN_USER}" ]; then
    "$@"
  else
    /usr/bin/sudo -u "${LOGIN_USER}" "$@"
  fi
}

resolve_webdav_choice() {
  if [ "${WEBDAV_CHOICE}" != "ask" ]; then
    return
  fi
  if [ ! -f "${WEBDAV_SETTINGS_FILE}" ]; then
    WEBDAV_CHOICE="keep"
    return
  fi
  if [ -t 0 ]; then
    echo "==> Existing WebDAV settings: ${WEBDAV_SETTINGS_FILE}"
    answer=""
    read -r -p "Keep existing WebDAV settings and Keychain password? [Y/n] " answer || answer=""
    case "${answer}" in
      n|N|no|NO|No)
        WEBDAV_CHOICE="reset"
        ;;
      *)
        WEBDAV_CHOICE="keep"
        ;;
    esac
  else
    WEBDAV_CHOICE="keep"
  fi
}

apply_webdav_choice() {
  if [ "${WEBDAV_CHOICE}" = "reset" ]; then
    echo "==> Resetting WebDAV settings for ${LOGIN_USER}"
    run_as_login_user /bin/rm -f "${WEBDAV_SETTINGS_FILE}" || true
    run_as_login_user /usr/bin/security delete-generic-password \
      -s "${KEYCHAIN_SERVICE}" \
      -a "${KEYCHAIN_ACCOUNT}" >/dev/null 2>&1 || true
  else
    echo "==> Keeping WebDAV settings for ${LOGIN_USER}"
  fi
}

stop_existing_input_method() {
  echo "==> Stopping existing Qiwo processes"
  if [ -x "${APP_TARGET}/Contents/MacOS/Qiwo" ]; then
    run_as_login_user "${APP_TARGET}/Contents/MacOS/Qiwo" --disable-input-source >/dev/null 2>&1 || true
    run_as_login_user "${APP_TARGET}/Contents/MacOS/Qiwo" --quit >/dev/null 2>&1 || true
  fi
  run_as_login_user /usr/bin/killall Qiwo >/dev/null 2>&1 || true
  run_as_login_user /usr/bin/killall Squirrel >/dev/null 2>&1 || true
}

unregister_old_bundle_paths() {
  if [ -x "${LSREGISTER}" ]; then
    /usr/bin/sudo "${LSREGISTER}" -u "${APP_TARGET}" >/dev/null 2>&1 || true
    /usr/bin/sudo "${LSREGISTER}" -u "${LEGACY_TARGET}" >/dev/null 2>&1 || true
  fi
}

refresh_system_caches() {
  local app_path="$1"
  if [ -d "${app_path}" ]; then
    if [ -x "${LSREGISTER}" ]; then
      /usr/bin/sudo "${LSREGISTER}" -f "${app_path}" >/dev/null 2>&1 || true
    fi
    /usr/bin/sudo /usr/bin/mdimport "${app_path}" >/dev/null 2>&1 || true
  fi
  /usr/bin/sudo /usr/bin/touch "${DSTROOT}" >/dev/null 2>&1 || true
  run_as_login_user /usr/bin/killall cfprefsd >/dev/null 2>&1 || true
  run_as_login_user /usr/bin/killall TextInputMenuAgent >/dev/null 2>&1 || true
  run_as_login_user /usr/bin/killall SystemUIServer >/dev/null 2>&1 || true
}

# Migrate the legacy bundle before removing it. An existing user preference
# (including an explicit offline configuration) always wins.
grammar_owner="$LOGIN_USER"
user_data="$LOGIN_HOME/Library/Rime"
migrate_bundle_grammar() (
  local old="$APP_TARGET/Contents/SharedSupport" stage
  [[ -f "$old/$QIWO_MODEL_FILENAME" ]] || return 0
  run_as_login_user mkdir -p "$user_data"
  stage="$(run_as_login_user mktemp -d "$user_data/.qiwo-grammar.XXXXXX")"
  trap 'run_as_login_user rm -rf "$stage"' EXIT
  if ! qiwo_grammar_verified "$user_data/$QIWO_MODEL_FILENAME"; then
    if ! qiwo_grammar_verified "$old/$QIWO_MODEL_FILENAME"; then
      echo "WARNING: old app grammar failed size/SHA-256 verification; not migrating it." >&2
      return 0
    fi
    run_as_login_user cp "$old/$QIWO_MODEL_FILENAME" "$stage/model"
    qiwo_grammar_verified "$stage/model" || exit 1
    run_as_login_user mv "$stage/model" "$user_data/$QIWO_MODEL_FILENAME"
    echo "==> Migrated verified Wanxiang grammar from the old app."
  fi
  if [[ ! -e "$user_data/qiwo_grammar.yaml" ]] && qiwo_grammar_enabled "$old/qiwo_grammar.yaml"; then
    run_as_login_user cp "$old/qiwo_grammar.yaml" "$stage/config"
    run_as_login_user mv "$stage/config" "$user_data/qiwo_grammar.yaml"
  fi
)

echo "==> Installing Qiwo Input Method for macOS from GitHub Actions artifact"
echo "==> Source: ${APP_SOURCE}"
echo "==> Target: ${APP_TARGET}"

resolve_webdav_choice
apply_webdav_choice
migrate_bundle_grammar
stop_existing_input_method
unregister_old_bundle_paths

echo "==> Removing old installed app"
/usr/bin/sudo /bin/mkdir -p "${DSTROOT}"
/usr/bin/sudo /bin/rm -rf "${APP_TARGET}" "${LEGACY_TARGET}"
refresh_system_caches "${APP_TARGET}"

echo "==> Copying new app"
/usr/bin/sudo /usr/bin/ditto "${APP_SOURCE}" "${APP_TARGET}"
/usr/bin/sudo /usr/bin/xattr -dr com.apple.quarantine "${APP_TARGET}" 2>/dev/null || true

# Keep optional data outside the app so subsequent upgrades leave it intact.
qiwo_grammar_install "$user_data"

echo "==> Running postinstall"
/usr/bin/sudo env DSTROOT="${DSTROOT}" bash "${SCRIPT_DIR}/postinstall"
refresh_system_caches "${APP_TARGET}"

echo "==> Done. Select Qiwo from the input method menu."
