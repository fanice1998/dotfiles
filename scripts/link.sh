#!/usr/bin/env bash
# 把這個 dotfiles repo 內各 app 的設定，軟連結到它們該在的位置（多數是 ~/.config/<app>）。
# 可重複執行：已經連好的會略過；碰到實體檔/資料夾會先備份再換成連結。
#
# 用法:
#   ./link.sh                 連結全部項目
#   ./link.sh --list          列出對照表與每個目標的現況
#   ./link.sh --dry-run       只印會做什麼，不動任何檔案
#   ./link.sh --print-rio-config-dir
#   ./link.sh ghostty rio     只連指定的 app
#   ./link.sh --dry-run nvim  預覽單一項目
#
# 連結用絕對路徑指向 repo；repo 位置由腳本自己算出來，所以資料夾改名（dotfile→dotfiles）也不會壞。
# 不處理 ~/.zshrc（維持實體檔手動部署），也不碰 scripts/ 本身。

set -euo pipefail

DRY_RUN=0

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
# repo 根目錄 = scripts/ 的上一層。
REPO_ROOT="$(cd -P -- "$SCRIPT_DIR/.." && pwd)"

# 對照表，欄位用 | 分隔: id|目標(以 $HOME 為基準)|來源(以 $REPO_ROOT 為基準)
# 多數是整個資料夾連到 ~/.config/<app>；starship 是單一檔案。
CATALOG="$(
  cat <<'EOF'
alacritty|.config/alacritty|alacritty
fastfetch|.config/fastfetch|fastfetch
fish|.config/fish|fish
ghostty|.config/ghostty|ghostty
mitos|.config/mitos|mitos
nvim|.config/nvim|nvim
rio|.config/rio|rio
tuios|.config/tuios|tuios
wezterm|.config/wezterm|wezterm
zellij|.config/zellij|zellij
starship|.config/starship.toml|starship/starship.toml
EOF
)"

IDS=()
TARGETS=()
SOURCES=()

load_catalog() {
  local id target source
  while IFS='|' read -r id target source || [ -n "${id:-}" ]; do
    [ -n "${id:-}" ] || continue
    case "$id" in
      \#*)
        id=""
        continue
        ;;
    esac
    IDS+=("$id")
    TARGETS+=("$HOME/$target")
    SOURCES+=("$REPO_ROOT/$source")
    id=""
  done <<EOF
$CATALOG
EOF
}

index_of() {
  local name="$1" i
  for i in "${!IDS[@]}"; do
    if [ "${IDS[$i]}" = "$name" ]; then
      printf '%s\n' "$i"
      return 0
    fi
  done
  return 1
}

# 把家目錄縮寫成 ~，印出來短一點。
tilde() {
  case "$1" in
    "$HOME"/*) printf '~/%s\n' "${1#"$HOME"/}" ;;
    "$HOME") printf '~\n' ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# 目標現況: none（不存在）| real（實體檔/資料夾）| link:<指向>
target_state() {
  local t="$1"
  if [ -L "$t" ]; then
    printf 'link:%s\n' "$(readlink "$t")"
  elif [ -e "$t" ]; then
    printf 'real\n'
  else
    printf 'none\n'
  fi
}

list_catalog() {
  local i src_exist state
  printf 'repo: %s\n\n' "$REPO_ROOT"
  printf '%-10s %-26s %s\n' "ID" "目標" "現況"
  printf '%-10s %-26s %s\n' "----------" "--------------------------" "----------"
  for i in "${!IDS[@]}"; do
    if [ "${IDS[$i]}" = "rio" ]; then
      src_exist=""
      [ -e "$REPO_ROOT/rio/config.toml.tmpl" ] || src_exist="  [樣板不存在!]"
      printf '%-10s %-26s %s%s\n' "rio" "$(tilde "$(rio_config_dir)")" \
        "產生式：config 由樣板產生，fonts/README 連結" "$src_exist"
      continue
    fi
    state="$(target_state "${TARGETS[$i]}")"
    case "$state" in
      none) state="（未連結）" ;;
      real) state="實體檔，會備份" ;;
      link:*)
        if [ "${state#link:}" = "${SOURCES[$i]}" ]; then
          state="已連結 ✓"
        else
          state="連到別處: ${state#link:}"
        fi
        ;;
    esac
    src_exist=""
    [ -e "${SOURCES[$i]}" ] || src_exist="  [來源不存在!]"
    printf '%-10s %-26s %s%s\n' "${IDS[$i]}" "$(tilde "${TARGETS[$i]}")" "$state$src_exist"
  done
}

CREATED=0
RELINKED=0
BACKED=0
SKIPPED=0

# rio 設定依平台而不同的值（Rio 沒有條件語法，只能在產生階段填入）：
#   extras 的 Sarasa 家族名：同一顆 SarasaMonoTC 內建英文/繁中兩個名稱，Windows 只認繁中名。
#   預設家族 OpenMono Nerd 三平台相同，寫在樣板裡，不在這裡替換。
#   Windows 另外關掉 blur、改用 CPU 渲染，背景也較深。
rio_platform_kind() {
  case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN* | Windows_NT) printf '%s\n' windows ;;
    *) printf '%s\n' unix ;;
  esac
}

# Rio 讀設定的目錄。跟 rio-backend config_dir_path() 相同：
#   $RIO_CONFIG_HOME（有設就用，三平台都是）
#   macOS   ~/.config/rio
#   Linux   $XDG_CONFIG_HOME/rio，否則 ~/.config/rio
#   Windows %USERPROFILE%\AppData\Local\rio
# https://rioterm.com/docs/config
rio_config_dir() {
  if [ -n "${RIO_CONFIG_HOME:-}" ]; then
    printf '%s\n' "$RIO_CONFIG_HOME"
    return 0
  fi
  case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN* | Windows_NT)
      local profile="${USERPROFILE:-$HOME}" bs
      if command -v cygpath >/dev/null 2>&1; then
        profile="$(cygpath -u "$profile")"
      else
        # 92 is '\'. Avoid writing a backslash here; shellcheck misreads the quote.
        bs="$(awk 'BEGIN { printf "%c", 92 }')"
        case "$profile" in
          *"$bs"*)
            die "Windows 上需要 cygpath 才能定位 %USERPROFILE%\\AppData\\Local\\rio"
            ;;
        esac
      fi
      printf '%s/AppData/Local/rio\n' "$profile"
      ;;
    Darwin)
      printf '%s/.config/rio\n' "$HOME"
      ;;
    *)
      printf '%s/rio\n' "${XDG_CONFIG_HOME:-$HOME/.config}"
      ;;
  esac
}

# 用法：render_rio_config <windows|unix> <樣板> <輸出檔>
render_rio_config() {
  local kind="$1" tmpl="$2" out="$3"
  local family bg blur use_cpu
  if [ "$kind" = windows ]; then
    family="等距更紗黑體 TC"; bg="#1c1d21"; blur=false; use_cpu=true
  else
    family="Sarasa Mono TC"; bg="#2c2e34"; blur=true; use_cpu=false
  fi
  sed -e "s|@@SARASA_FAMILY@@|$family|g" \
      -e "s|@@BG@@|$bg|g" \
      -e "s|@@BLUR@@|$blur|g" \
      -e "s|@@USE_CPU@@|$use_cpu|g" \
      "$tmpl" >"$out"
}

# WSL 內取得 Windows 端 Rio 設定目錄（%LOCALAPPDATA%\rio）；非 WSL 或失敗時輸出空字串。
wsl_windows_rio_dir() {
  grep -qi microsoft /proc/version 2>/dev/null || return 0
  command -v cmd.exe >/dev/null 2>&1 || return 0
  local winlocal
  winlocal="$(cd /mnt/c 2>/dev/null && cmd.exe /c 'echo %LOCALAPPDATA%' 2>/dev/null | tr -d '\r')"
  [ -n "$winlocal" ] && [ "$winlocal" != "%LOCALAPPDATA%" ] || return 0
  printf '%s/rio\n' "$(wslpath "$winlocal")"
}

# 確保 dst 是指向 src 的 symlink；既有實體檔會先備份，指錯的 symlink 直接重建。
ensure_symlink() {
  local src="$1" dst="$2" label="$3" bak

  if [ ! -e "$src" ]; then
    warn "跳過 ${label}：來源不存在 $(tilde "$src")"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi

  if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
    log "已連結 ${label}，略過：$(tilde "$dst")"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi

  if [ -L "$dst" ]; then
    log "重新指向 ${label}：$(tilde "$dst") → $(tilde "$src")"
    if [ "$DRY_RUN" -eq 0 ]; then
      rm -f "$dst"
      ln -s "$src" "$dst"
    fi
    RELINKED=$((RELINKED + 1))
    return 0
  fi

  if [ -e "$dst" ]; then
    bak="$dst.bak.$(date +%Y%m%d%H%M%S)"
    log "備份並連結 ${label}：$(tilde "$dst") → 備份到 $(tilde "$bak")"
    if [ "$DRY_RUN" -eq 0 ]; then
      mv "$dst" "$bak"
      ln -s "$src" "$dst"
    fi
    BACKED=$((BACKED + 1))
    return 0
  fi

  log "建立連結 ${label}：$(tilde "$dst") → $(tilde "$src")"
  if [ "$DRY_RUN" -eq 0 ]; then
    ln -s "$src" "$dst"
  fi
  CREATED=$((CREATED + 1))
  return 0
}

# rio 特別處理：config.toml 由樣板依平台產生（真實檔），fonts/README 照舊 symlink。
# （Rio 沒有 import/條件語法，平台差異只能在連結階段填入；見 render_rio_config。）
link_rio() {
  local target
  target="$(rio_config_dir)"
  local srcdir="$REPO_ROOT/rio"
  local tmpl="$srcdir/config.toml.tmpl"
  local kind
  kind="$(rio_platform_kind)"

  if [ ! -e "$tmpl" ]; then
    warn "跳過 rio：樣板不存在 $(tilde "$tmpl")"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi

  # 舊版是「整包目錄 symlink 指向 repo」；要放產生式 config 就得改成真實目錄。
  if [ -L "$target" ]; then
    log "rio: 目標原為整包 symlink，改成真實目錄：$(tilde "$target")"
    if [ "$DRY_RUN" -eq 0 ]; then
      rm -f "$target"
    fi
  fi
  if [ "$DRY_RUN" -eq 0 ]; then
    mkdir -p "$target"
  fi

  # Windows 沒開開發人員模式時 ln -s 會失敗。設定檔仍要寫進去。
  local link_fonts=1
  if [ "$DRY_RUN" -eq 0 ] && [ "$kind" = windows ]; then
    local probe
    probe="$(mktemp -d)"
    if ! ln -s "$probe" "$probe/probe-link" 2>/dev/null; then
      link_fonts=0
      warn "rio: 無法建立 symlink，略過 fonts 與 README。config.toml 仍寫入 $(tilde "$target")"
    fi
    rm -rf "$probe"
  fi
  if [ "$link_fonts" -eq 1 ]; then
    ensure_symlink "$srcdir/fonts" "$target/fonts" "rio/fonts"
    ensure_symlink "$srcdir/README.md" "$target/README.md" "rio/README"
  fi

  if [ "$kind" = windows ] && [ -e "$HOME/.config/rio/config.toml" ] && [ "$target" != "$HOME/.config/rio" ]; then
    warn "rio: Windows 的設定在 $(tilde "$target")。舊的 ~/.config/rio/config.toml 不會再被 Rio 讀到。"
  fi

  log "rio: 產生 config.toml（平台 ${kind}）：$(tilde "$target/config.toml")"
  if [ "$DRY_RUN" -eq 0 ]; then
    render_rio_config "$kind" "$tmpl" "$target/config.toml"
  fi
  CREATED=$((CREATED + 1))

  # WSL：Windows 版 Rio 讀不到 Linux symlink，另外產生一份 Windows 版實體設定。
  # 字型檔不在這裡複製。install-openmono.sh 偵測到 WSL 時會呼叫 install-openmono.ps1。
  local windir wincfg tmp
  windir="$(wsl_windows_rio_dir)"
  if [ -n "$windir" ]; then
    wincfg="$windir/config.toml"
    log "rio: [WSL] 產生 Windows 版 config.toml：$wincfg"
    if [ "$DRY_RUN" -eq 0 ]; then
      mkdir -p "$windir"
      tmp="$(mktemp)"
      render_rio_config windows "$tmpl" "$tmp"
      # 既有檔內容不同（例如在 Windows 端手改過）就先備份，避免改動遺失。
      if [ -e "$wincfg" ] && ! cmp -s "$tmp" "$wincfg"; then
        cp "$wincfg" "$wincfg.bak.$(date +%Y%m%d%H%M%S)"
        BACKED=$((BACKED + 1))
      fi
      cp "$tmp" "$wincfg"
      rm -f "$tmp"
    fi
    CREATED=$((CREATED + 1))
  fi
  return 0
}

# 建立一個指向 source 的連結，必要時備份既有實體檔。
link_one() {
  local i="$1"

  # rio 走產生式流程（見 link_rio）。
  if [ "${IDS[$i]}" = "rio" ]; then
    link_rio
    return 0
  fi

  local target="${TARGETS[$i]}" source="${SOURCES[$i]}" id="${IDS[$i]}"
  local state bak

  if [ ! -e "$source" ]; then
    warn "跳過 ${id}：來源不存在 $(tilde "$source")"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi

  state="$(target_state "$target")"
  case "$state" in
    link:"$source")
      log "已連結 ${id}，略過：$(tilde "$target")"
      SKIPPED=$((SKIPPED + 1))
      return 0
      ;;
    link:*)
      # 指到別處或斷掉的連結：移除重建，symlink 沒有資料不必備份。
      log "重新指向 ${id}：$(tilde "$target") → $(tilde "$source")（原本指向 ${state#link:}）"
      if [ "$DRY_RUN" -eq 0 ]; then
        rm -f "$target"
        ln -s "$source" "$target"
      fi
      RELINKED=$((RELINKED + 1))
      return 0
      ;;
    real)
      bak="$target.bak.$(date +%Y%m%d%H%M%S)"
      log "備份並連結 ${id}：$(tilde "$target") → 備份到 $(tilde "$bak")，再連到 $(tilde "$source")"
      if [ "$DRY_RUN" -eq 0 ]; then
        mkdir -p "$(dirname "$target")"
        mv "$target" "$bak"
        ln -s "$source" "$target"
      fi
      BACKED=$((BACKED + 1))
      return 0
      ;;
    none)
      log "建立連結 ${id}：$(tilde "$target") → $(tilde "$source")"
      if [ "$DRY_RUN" -eq 0 ]; then
        mkdir -p "$(dirname "$target")"
        ln -s "$source" "$target"
      fi
      CREATED=$((CREATED + 1))
      return 0
      ;;
  esac
}

usage() {
  cat <<EOF
把 dotfiles repo 內各 app 的設定軟連結到該在的位置（多數是 ~/.config/<app>）。

用法:
  ./link.sh                 連結全部項目
  ./link.sh --list          列出對照表與每個目標的現況
  ./link.sh --dry-run       只印會做什麼，不動任何檔案
  ./link.sh --print-rio-config-dir
                            印出這台機器上 Rio 設定目錄後結束
  ./link.sh ghostty rio     只連指定的 app（id 見 --list）
  ./link.sh --dry-run nvim  預覽單一項目

處理方式（可重複執行）:
  已指向正確來源   → 略過
  連到別處/斷掉    → 移除重建（symlink 無資料，不備份）
  實體檔/資料夾    → 移到 <目標>.bak.<時間戳> 再建連結
  不存在           → 直接建連結

不處理 ~/.zshrc（維持實體檔手動部署），也不碰 scripts/ 本身。
repo 位置由腳本自己算出，資料夾改名也不會壞。
EOF
}

main() {
  local -a names=()
  local list_only=0 i

  while [ $# -gt 0 ]; do
    case "$1" in
      -h | --help)
        usage
        exit 0
        ;;
      --list)
        list_only=1
        shift
        ;;
      --print-rio-config-dir)
        rio_config_dir
        exit 0
        ;;
      --dry-run)
        DRY_RUN=1
        shift
        ;;
      --)
        shift
        if [ "$#" -gt 0 ]; then
          names+=("$@")
        fi
        break
        ;;
      -*)
        die "未知參數: $1（見 --help）"
        ;;
      *)
        names+=("$1")
        shift
        ;;
    esac
  done

  load_catalog

  if [ "$list_only" -eq 1 ]; then
    list_catalog
    return 0
  fi

  log "repo: $REPO_ROOT"

  if [ "${#names[@]}" -gt 0 ]; then
    for name in "${names[@]}"; do
      if ! i="$(index_of "$name")"; then
        die "未知項目: ${name}（見 --list）"
      fi
      link_one "$i"
    done
  else
    for i in "${!IDS[@]}"; do
      link_one "$i"
    done
  fi

  if [ "$DRY_RUN" -eq 1 ]; then
    log "完成（dry-run，沒有真的動檔案）。建立 ${CREATED}、重新指向 ${RELINKED}、備份並連結 ${BACKED}、略過 ${SKIPPED}。"
  else
    log "完成。建立 ${CREATED}、重新指向 ${RELINKED}、備份並連結 ${BACKED}、略過 ${SKIPPED}。"
  fi
  if [ "$BACKED" -gt 0 ]; then
    log "被取代的實體檔已備份成 <目標>.bak.<時間戳>，確認無誤後可自行刪除。"
  fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
