#!/usr/bin/env bash
# 安裝最新的 OpenMono Nerd（每使用者，不需要 sudo），再把 Rio 設定寫到官方路徑。
#
# 每次都查 GitHub releases/latest，挑 OpenMonoNerd-*.zip，不鎖版本。
# 已經裝過同一個 asset、檔案都在，就略過下載。
# 未登入的 API 速率限制：有設 GITHUB_TOKEN 會帶上；被限流且字型已經在，就沿用並繼續寫 Rio 設定。
#
# 用法:
#   ./install-openmono.sh
#   ./install-openmono.sh --dry-run
#   ./install-openmono.sh --force
#
# Windows 會轉去 scripts/install-openmono.ps1。
# Bash 3.2（macOS /bin/bash）可用。

set -euo pipefail

REPO="anomalyco/openmono"
API="https://api.github.com/repos/${REPO}/releases/latest"

DRY_RUN=0
FORCE=0

have() {
  command -v "$1" >/dev/null 2>&1
}

log() {
  printf '==> %s\n' "$*"
}

warn() {
  printf '警告: %s\n' "$*" >&2
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

script_dir() {
  cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd
}

SCRIPT_DIR="$(script_dir)"

usage() {
  cat <<EOF
安裝最新的 OpenMono Nerd 到每使用者字型目錄（不需要 sudo），
並用 scripts/link.sh 把 Rio 的 config.toml 寫到官方路徑。

用法:
  ./install-openmono.sh
  ./install-openmono.sh --dry-run     只查最新版、印出會做什麼
  ./install-openmono.sh --force       即使同一個 asset 已裝過也重新下載

位置:
  macOS    ~/Library/Fonts/OpenMonoNerd-*.ttf
  Linux    ~/.local/share/fonts/OpenMonoNerd/（然後 fc-cache -f）
  Windows  轉去 scripts/install-openmono.ps1

每次都查 https://api.github.com/repos/${REPO}/releases/latest ，
挑名稱符合 OpenMonoNerd-*.zip 的 asset，不鎖版本。
有設 GITHUB_TOKEN 時會拿來呼叫 API。被限流、而且字型已經在，就沿用現有檔案。
EOF
}

os_name() {
  case "$(uname -s)" in
    Darwin) printf 'macos\n' ;;
    Linux) printf 'linux\n' ;;
    MINGW* | MSYS* | CYGWIN* | Windows_NT) printf 'windows\n' ;;
    *) die "不支援的系統: $(uname -s)。Windows 請執行 scripts/install-openmono.ps1" ;;
  esac
}

font_dir() {
  case "$(os_name)" in
    macos) printf '%s\n' "$HOME/Library/Fonts" ;;
    linux) printf '%s\n' "$HOME/.local/share/fonts/OpenMonoNerd" ;;
    windows) die "內部錯誤: Windows 應改走 PowerShell" ;;
  esac
}

# macOS 的字型跟別的家族放在同一個目錄，戳記不要丟進去。
stamp_file() {
  case "$(os_name)" in
    macos) printf '%s\n' "$HOME/.local/share/openmono-nerd/installed-version" ;;
    linux) printf '%s\n' "$HOME/.local/share/fonts/OpenMonoNerd/.installed-version" ;;
    *) die "內部錯誤: 沒有戳記路徑" ;;
  esac
}

is_termux() {
  [ -n "${TERMUX_VERSION:-}" ] && return 0
  [ -n "${PREFIX:-}" ] && [ -x "${PREFIX}/bin/pkg" ] && return 0
  return 1
}

fetch_latest() {
  local out="$1" use_token="$2"
  local -a hdr
  hdr=(
    -H "Accept: application/vnd.github+json"
    -H "User-Agent: dotfiles-openmono"
    -H "X-GitHub-Api-Version: 2022-11-28"
  )
  if [ "$use_token" = 1 ] && [ -n "${GITHUB_TOKEN:-}" ]; then
    hdr+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
  fi
  local code
  code="$(curl -sS -o "$out" -w '%{http_code}' "${hdr[@]}" "$API")" || code="000"
  printf '%s\n' "$code"
}

is_rate_limited() {
  local code="$1" body="$2"
  [ "$code" = "429" ] && return 0
  [ "$code" = "403" ] || return 1
  grep -qi 'rate limit' "$body"
}

# 印出三行: tag、asset 檔名、下載網址。失敗則非 0。
parse_release() {
  local json="$1"
  if have python3; then
    python3 - "$json" <<'PY'
import json, re, sys
path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    data = json.load(fh)
tag = data.get("tag_name") or ""
assets = []
for item in data.get("assets") or []:
    name = item.get("name") or ""
    url = item.get("browser_download_url") or ""
    if name.startswith("OpenMonoNerd-") and name.endswith(".zip") and url:
        assets.append((name, url))
if not tag or not assets:
    sys.stderr.write("error: latest release 沒有 tag 或 OpenMonoNerd-*.zip\n")
    sys.exit(2)
versioned = [a for a in assets if re.match(r"^OpenMonoNerd-[0-9].*\.zip$", a[0])]
pool = versioned or assets
pool.sort()
name, url = pool[-1]
if len(assets) > 1:
    sys.stderr.write("warning: 多個 OpenMonoNerd zip，使用 %s\n" % name)
print(tag)
print(name)
print(url)
PY
    return
  fi

  local url tag
  url="$(grep -oE 'https://github.com/anomalyco/openmono/releases/download/[^"]+/OpenMonoNerd-[^"]+\.zip' "$json" | sort | tail -n 1)"
  tag="$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$json" | head -n 1)"
  if [ -z "$url" ] || [ -z "$tag" ]; then
    die "解析不到 OpenMonoNerd-*.zip（也沒有 python3 可解析 JSON）"
  fi
  printf '%s\n' "$tag"
  printf '%s\n' "${url##*/}"
  printf '%s\n' "$url"
}

font_ready() {
  local dest="$1"
  [ -f "$dest/OpenMonoNerd-Regular.ttf" ]
}

already_current() {
  local dest="$1" stamp="$2" asset="$3"
  [ "$FORCE" -eq 0 ] || return 1
  [ -f "$stamp" ] || return 1
  local got files name
  got="$(sed -n 's/^asset=//p' "$stamp" | head -n 1)"
  [ "$got" = "$asset" ] || return 1
  files="$(sed -n 's/^files=//p' "$stamp" | head -n 1)"
  [ -n "$files" ] || return 1
  for name in $files; do
    [ -f "$dest/$name" ] || return 1
  done
  return 0
}

extract_zip() {
  local zip="$1" dest="$2"
  mkdir -p "$dest"
  if have unzip; then
    unzip -q "$zip" -d "$dest"
  elif have python3; then
    python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$zip" "$dest"
  else
    die "需要 unzip 或 python3 才能解開字型 zip"
  fi
}

list_ttfs() {
  local root="$1" path
  find "$root" -type f -name 'OpenMonoNerd-*.ttf' | sort | while IFS= read -r path; do
    printf '%s\n' "$path"
  done
}

prune_stale_ttfs() {
  local dest="$1" stamp="$2" dedicated="$3" new_names="$4"
  local name path old
  if [ "$dedicated" = 1 ]; then
    find "$dest" -maxdepth 1 -type f -name 'OpenMonoNerd-*.ttf' 2>/dev/null | while IFS= read -r path; do
      name="$(basename "$path")"
      case " $new_names " in
        *" $name "*) ;;
        *)
          rm -f "$path"
          log "移除舊檔 $name"
          ;;
      esac
    done
    return 0
  fi
  [ -f "$stamp" ] || return 0
  old="$(sed -n 's/^files=//p' "$stamp" | head -n 1)"
  for name in $old; do
    case " $new_names " in
      *" $name "*) ;;
      *)
        if [ -f "$dest/$name" ]; then
          rm -f "$dest/$name"
          log "移除舊檔 $name"
        fi
        ;;
    esac
  done
}

install_ttfs() {
  local url="$1" tag="$2" asset="$3" dest="$4" stamp="$5" dedicated="$6"
  local work zip path base size names
  work="$(mktemp -d)"
  zip="$work/OpenMonoNerd.zip"
  log "下載 $asset"
  curl -fL --retry 3 --retry-delay 2 -o "$zip" "$url"
  extract_zip "$zip" "$work/unz"
  names=""
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    size="$(wc -c <"$path" | tr -d ' ')"
    if [ "$size" -lt 100000 ]; then
      rm -rf "$work"
      die "字型檔太小（${size} bytes）: $(basename "$path")"
    fi
    base="$(basename "$path")"
    names="$names $base"
  done <<EOF
$(list_ttfs "$work/unz")
EOF
  names="${names# }"
  if [ -z "$names" ]; then
    rm -rf "$work"
    die "zip 裡沒有 OpenMonoNerd-*.ttf"
  fi
  mkdir -p "$dest"
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    base="$(basename "$path")"
    cp -f "$path" "$dest/$base"
    chmod 644 "$dest/$base"
  done <<EOF
$(list_ttfs "$work/unz")
EOF
  rm -rf "$work"
  prune_stale_ttfs "$dest" "$stamp" "$dedicated" "$names"
  mkdir -p "$(dirname "$stamp")"
  {
    printf 'tag=%s\n' "$tag"
    printf 'asset=%s\n' "$asset"
    printf 'files=%s\n' "$names"
  } >"$stamp"
  log "已安裝到 $dest"
  log "檔案: $names"
}

refresh_fontconfig() {
  [ "$(os_name)" = "linux" ] || return 0
  if ! have fc-cache; then
    warn "找不到 fc-cache。字型檔已放好；Rio 會掃描 ~/.local/share/fonts。fontconfig 要有 fc-cache 才更新得到。"
    return 0
  fi
  log "fc-cache -f"
  fc-cache -f
}

link_rio() {
  if [ "$DRY_RUN" -eq 1 ]; then
    bash "$SCRIPT_DIR/link.sh" --dry-run rio
  else
    bash "$SCRIPT_DIR/link.sh" rio
  fi
}

install_wsl_windows_font() {
  [ "$(os_name)" = "linux" ] || return 0
  grep -qi microsoft /proc/version 2>/dev/null || return 0
  if ! have powershell.exe || ! have wslpath; then
    warn "這是 WSL，但沒有 powershell.exe。Windows 上的 Rio 還看不到 OpenMono Nerd，請在 Windows 執行 scripts/install-openmono.ps1。"
    return 0
  fi
  local win extra=""
  win="$(wslpath -w "$SCRIPT_DIR/install-openmono.ps1")"
  [ "$DRY_RUN" -eq 1 ] && extra="$extra -DryRun"
  [ "$FORCE" -eq 1 ] && extra="$extra -Force"
  log "WSL: 安裝字型到 Windows 使用者目錄"
  # extra 可能是空的；不要用空陣列，bash 3.2 在 set -u 下會炸。
  # shellcheck disable=SC2086
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$win" -FontsOnly $extra
}

dispatch_windows() {
  local ps1="$SCRIPT_DIR/install-openmono.ps1"
  local exe="" file extra=""
  if have powershell.exe; then
    exe="powershell.exe"
  elif have pwsh; then
    exe="pwsh"
  else
    die "Windows 請用 PowerShell 執行 scripts/install-openmono.ps1"
  fi
  file="$ps1"
  if have cygpath; then
    file="$(cygpath -w "$ps1")"
  fi
  [ "$DRY_RUN" -eq 1 ] && extra="$extra -DryRun"
  [ "$FORCE" -eq 1 ] && extra="$extra -Force"
  # shellcheck disable=SC2086
  exec "$exe" -NoProfile -ExecutionPolicy Bypass -File "$file" $extra
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -h | --help)
        usage
        exit 0
        ;;
      --dry-run)
        DRY_RUN=1
        shift
        ;;
      --force)
        FORCE=1
        shift
        ;;
      *)
        die "未知參數: $1（見 --help）"
        ;;
    esac
  done

  if [ "$(os_name)" = "windows" ]; then
    dispatch_windows
  fi

  if is_termux; then
    warn "Termux 的終端機讀的是 ~/.termux/font.ttf，不是這個 fontconfig 目錄。這個腳本仍會裝到 ~/.local/share/fonts，給 Rio / fontconfig 用。"
  fi

  local os dest stamp json code tag asset url parsed
  os="$(os_name)"
  dest="$(font_dir)"
  stamp="$(stamp_file)"
  json="$(mktemp)"
  # shellcheck disable=SC2064
  trap "rm -f '$json'" EXIT

  log "平台: $os"
  code="$(fetch_latest "$json" 1)"
  if [ "$code" = "401" ] && [ -n "${GITHUB_TOKEN:-}" ]; then
    warn "GITHUB_TOKEN 被拒（HTTP 401），改以未登入方式再查一次"
    code="$(fetch_latest "$json" 0)"
  fi

  if is_rate_limited "$code" "$json"; then
    if font_ready "$dest"; then
      warn "GitHub API 速率限制（HTTP ${code}）。已安裝的 OpenMono Nerd 會繼續用。可設定 GITHUB_TOKEN 再試。"
      link_rio
      install_wsl_windows_font
      exit 0
    fi
    die "GitHub API 速率限制（HTTP ${code}），而且還沒裝過字型。請設定 GITHUB_TOKEN，或稍後再執行。"
  fi

  if [ "$code" != "200" ]; then
    die "查詢 latest release 失敗（HTTP ${code}）。可設定 GITHUB_TOKEN 再試。"
  fi

  parsed="$(parse_release "$json")" || die "無法解析 latest release"
  tag="$(printf '%s\n' "$parsed" | sed -n '1p')"
  asset="$(printf '%s\n' "$parsed" | sed -n '2p')"
  url="$(printf '%s\n' "$parsed" | sed -n '3p')"
  if [ -z "$tag" ] || [ -z "$asset" ] || [ -z "$url" ]; then
    die "latest release 解析結果不完整"
  fi
  log "最新版: $tag ($asset)"

  local dedicated=0
  [ "$os" = "linux" ] && dedicated=1

  if already_current "$dest" "$stamp" "$asset"; then
    log "已是 $asset，略過下載"
  elif [ "$DRY_RUN" -eq 1 ]; then
    log "dry-run: 會下載 $url"
    log "dry-run: 會安裝到 $dest"
  else
    install_ttfs "$url" "$tag" "$asset" "$dest" "$stamp" "$dedicated"
  fi
  if [ "$DRY_RUN" -eq 0 ]; then
    refresh_fontconfig
  fi

  install_wsl_windows_font
  link_rio
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
