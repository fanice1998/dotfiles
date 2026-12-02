#!/usr/bin/env bash
# 確認 OpenMono Nerd 裝在每使用者的位置、系統看得到家族名，
# 而且 Rio 的 config.toml 是合法 TOML、fonts.family 是 OpenMono Nerd。
# 也核對 starship.toml 裡的圖示有沒有落在這個字型的 cmap。
#
# 給本機與 GitHub Actions 用。先跑 scripts/install-openmono.sh（Windows 用 ps1）。

set -euo pipefail

have() {
  command -v "$1" >/dev/null 2>&1
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

log() {
  printf '==> %s\n' "$*"
}

script_dir() {
  cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd
}

SCRIPT_DIR="$(script_dir)"
REPO_ROOT="$(cd -P -- "$SCRIPT_DIR/.." && pwd)"

os_name() {
  case "$(uname -s)" in
    Darwin) printf 'macos\n' ;;
    Linux) printf 'linux\n' ;;
    MINGW* | MSYS* | CYGWIN* | Windows_NT) printf 'windows\n' ;;
    *) die "不支援的系統: $(uname -s)" ;;
  esac
}

python_bin() {
  if have python3; then
    printf 'python3\n'
  elif have python; then
    printf 'python\n'
  else
    die "需要 python3（3.11+，內建 tomllib）才能檢查 config.toml"
  fi
}

# 給 Windows 上的 CPython 用的路徑。Git Bash 的 /c/... Python 讀不到。
native_path() {
  local path="$1"
  if have cygpath; then
    cygpath -w "$path"
  else
    printf '%s\n' "$path"
  fi
}

font_dir() {
  case "$(os_name)" in
    macos) printf '%s\n' "$HOME/Library/Fonts" ;;
    linux) printf '%s\n' "$HOME/.local/share/fonts/OpenMonoNerd" ;;
    windows)
      local base
      base="$(cygpath -u "$LOCALAPPDATA")"
      printf '%s/Microsoft/Windows/Fonts/OpenMonoNerd\n' "$base"
      ;;
  esac
}

REQUIRED="OpenMonoNerd-Regular.ttf OpenMonoNerd-Bold.ttf OpenMonoNerd-Italic.ttf OpenMonoNerd-BoldItalic.ttf"

# 暫存 venv。只在系統 Python 沒有 fontTools 時建立，結束就刪掉。
# 不對使用者的 Python 做 pip install，也不用 --break-system-packages（PEP 668）。
# 路徑放在全域變數：這個函式若在 $() 裡跑，trap 只會活在子 shell，venv 會先被砍掉。
FONTTOOLS_VENV=""
FONTTOOLS_PY=""

cleanup_fonttools_venv() {
  if [ -n "${FONTTOOLS_VENV:-}" ]; then
    rm -rf "$FONTTOOLS_VENV"
    FONTTOOLS_VENV=""
  fi
}

prepare_fonttools_python() {
  FONTTOOLS_PY="$(python_bin)"
  if "$FONTTOOLS_PY" -c 'import fontTools' >/dev/null 2>&1; then
    return 0
  fi
  log "系統 Python 沒有 fontTools，改在暫存 venv 安裝，不改動使用者的 Python"
  FONTTOOLS_VENV="$(mktemp -d)"
  trap cleanup_fonttools_venv EXIT
  if ! "$FONTTOOLS_PY" -m venv "$FONTTOOLS_VENV"; then
    die "python -m venv 失敗。需要帶 venv 的 Python（Homebrew 的 python3 可以）。不會用 --break-system-packages。"
  fi
  if ! "$FONTTOOLS_VENV/bin/python" -m pip install --disable-pip-version-check fonttools; then
    die "暫存 venv 安裝 fonttools 失敗"
  fi
  FONTTOOLS_PY="$FONTTOOLS_VENV/bin/python"
}

assert_files() {
  local dest="$1" name
  [ -d "$dest" ] || die "字型目錄不存在: $dest"
  for name in $REQUIRED; do
    [ -f "$dest/$name" ] || die "缺少字型檔: $dest/$name"
    log "檔案在: $dest/$name"
  done
}

assert_linux_family() {
  local dest="$1" out
  have fc-list || die "找不到 fc-list"
  out="$(fc-list "OpenMono Nerd" file family style)"
  printf '%s\n' "$out" | grep -F 'OpenMono Nerd' >/dev/null || die "fc-list 找不到家族 OpenMono Nerd"
  printf '%s\n' "$out" | grep -F 'OpenMonoNerd-Regular.ttf' >/dev/null || die "fc-list 沒有列出 OpenMonoNerd-Regular.ttf"
  log "fc-list 看得到家族 OpenMono Nerd"
}

assert_macos_family() {
  local dest="$1" name
  prepare_fonttools_python
  "$FONTTOOLS_PY" -c 'import fontTools' >/dev/null 2>&1 || die "fontTools 沒裝起來"
  for name in $REQUIRED; do
    "$FONTTOOLS_PY" - "$dest/$name" <<'PY'
import sys
from fontTools.ttLib import TTFont
path = sys.argv[1]
font = TTFont(path)
family = None
for rec in font["name"].names:
    if rec.nameID == 1 and rec.platformID == 3 and rec.langID == 0x409:
        family = rec.toUnicode()
        break
if family != "OpenMono Nerd":
    sys.stderr.write("fontTools: %s family is %r\n" % (path, family))
    sys.exit(1)
print("fontTools:", path, "->", family)
PY
  done
  cleanup_fonttools_venv
}

assert_windows_registry() {
  local tmp
  have powershell.exe || die "找不到 powershell.exe"
  tmp="$(mktemp).ps1"
  cat >"$tmp" <<'PS'
$ErrorActionPreference = 'Stop'
$dest = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts\OpenMonoNerd'
$need = @(
  'OpenMonoNerd-Regular.ttf',
  'OpenMonoNerd-Bold.ttf',
  'OpenMonoNerd-Italic.ttf',
  'OpenMonoNerd-BoldItalic.ttf'
)
foreach ($name in $need) {
  $path = Join-Path $dest $name
  if (-not (Test-Path -LiteralPath $path)) {
    Write-Error "missing font file $path"
    exit 1
  }
}
$regPath = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts'
$item = Get-Item -LiteralPath $regPath
$values = @{}
foreach ($entry in @($item.GetValueNames())) {
  $values[$entry] = [string]$item.GetValue($entry)
}
foreach ($name in $need) {
  $full = [System.IO.Path]::GetFullPath((Join-Path $dest $name))
  $hit = $false
  foreach ($entry in $values.Keys) {
    $data = $values[$entry]
    if ($data.Equals($full, [System.StringComparison]::OrdinalIgnoreCase) -and $entry -like '*OpenMono Nerd*') {
      Write-Output "registry $entry -> $data"
      $hit = $true
      break
    }
  }
  if (-not $hit) {
    Write-Error "no HKCU font value for $full whose name contains OpenMono Nerd"
    exit 1
  }
}
PS
  if ! powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(native_path "$tmp")"; then
    rm -f "$tmp"
    die "Windows 字型登錄檢查失敗"
  fi
  rm -f "$tmp"
}

assert_rio_config() {
  local py cfg native
  py="$(python_bin)"
  cfg="$("$SCRIPT_DIR/link.sh" --print-rio-config-dir)/config.toml"
  [ -f "$cfg" ] || die "找不到 Rio 設定: $cfg"
  native="$(native_path "$cfg")"
  "$py" - "$native" <<'PY'
import sys
try:
    import tomllib
except ImportError:
    sys.stderr.write("python is too old for tomllib; need 3.11+\n")
    sys.exit(1)
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
if "@@" in text:
    sys.stderr.write("unreplaced placeholder in %s\n" % path)
    sys.exit(1)
data = tomllib.loads(text)
family = data.get("fonts", {}).get("family")
if family != "OpenMono Nerd":
    sys.stderr.write("fonts.family is %r\n" % (family,))
    sys.exit(1)
print("rio config ok:", path)
print("fonts.family =", family)
PY
}

assert_starship_glyphs() {
  local py font native star
  py="$(python_bin)"
  font="$1"
  native="$(native_path "$font")"
  star="$(native_path "$REPO_ROOT/starship/starship.toml")"
  "$py" - "$native" "$star" <<'PY'
import re, struct, sys
font_path, star_path = sys.argv[1], sys.argv[2]
data = open(font_path, "rb").read()
num = struct.unpack(">H", data[4:6])[0]
cmap_off = cmap_len = None
for i in range(num):
    tag, _csum, offset, length = struct.unpack(">4sIII", data[12 + i * 16:12 + (i + 1) * 16])
    if tag == b"cmap":
        cmap_off, cmap_len = offset, length
        break
if cmap_off is None:
    sys.exit("font has no cmap")
table = data[cmap_off:cmap_off + cmap_len]
_version, ntab = struct.unpack(">HH", table[:4])
cps = set()
for i in range(ntab):
    plat, enc, offset = struct.unpack(">HHI", table[4 + i * 8:4 + (i + 1) * 8])
    if plat != 3:
        continue
    fmt = struct.unpack(">H", table[offset:offset + 2])[0]
    if fmt == 4:
        seg_count = struct.unpack(">H", table[offset + 6:offset + 8])[0] // 2
        end_at = offset + 14
        ends = struct.unpack(">%dH" % seg_count, table[end_at:end_at + seg_count * 2])
        start_at = end_at + seg_count * 2 + 2
        starts = struct.unpack(">%dH" % seg_count, table[start_at:start_at + seg_count * 2])
        delta_at = start_at + seg_count * 2
        deltas = struct.unpack(">%dh" % seg_count, table[delta_at:delta_at + seg_count * 2])
        range_at = delta_at + seg_count * 2
        range_offs = struct.unpack(">%dH" % seg_count, table[range_at:range_at + seg_count * 2])
        for idx in range(seg_count):
            if ends[idx] == 0xFFFF and starts[idx] == 0xFFFF:
                continue
            for cp in range(starts[idx], ends[idx] + 1):
                if range_offs[idx] == 0:
                    gid = (cp + deltas[idx]) & 0xFFFF
                else:
                    pos = range_at + idx * 2 + range_offs[idx] + (cp - starts[idx]) * 2
                    gid = struct.unpack(">H", table[pos:pos + 2])[0]
                    if gid:
                        gid = (gid + deltas[idx]) & 0xFFFF
                if gid:
                    cps.add(cp)
    elif fmt == 12:
        groups = struct.unpack(">I", table[offset + 12:offset + 16])[0]
        pos = offset + 16
        for _g in range(groups):
            start, end, glyph = struct.unpack(">III", table[pos:pos + 12])
            pos += 12
            for cp in range(start, end + 1):
                if glyph + (cp - start):
                    cps.add(cp)
text = open(star_path, encoding="utf-8").read()
symbols = re.findall(r'(?m)^(?:symbol|tag_symbol|read_only|ssh_symbol)\s*=\s*([\'"])(.*)\1', text)
os_symbols = re.findall(r'(?m)^[A-Za-z0-9]+\s*=\s*"([^"]*)"', text)
missing = []
seen = set()
for _q, value in symbols:
    for ch in value:
        if ch.isspace() or ord(ch) < 0x20 or ch in seen:
            continue
        seen.add(ch)
        if ord(ch) not in cps:
            missing.append(ch)
for value in os_symbols:
    for ch in value:
        if ch.isspace() or ord(ch) < 0x20 or ch in seen:
            continue
        seen.add(ch)
        if ord(ch) not in cps:
            missing.append(ch)
if missing:
    sys.stderr.write("starship glyphs missing from OpenMono Nerd:\n")
    for ch in missing:
        sys.stderr.write("  U+%04X %s\n" % (ord(ch), ch))
    sys.exit(1)
print("starship glyphs: %d non-space symbols, all present in OpenMono Nerd" % len(seen))
PY
}

main() {
  local os dest regular
  os="$(os_name)"
  log "檢查平台: $os"
  if [ "$os" = "windows" ] && [ -z "${LOCALAPPDATA:-}" ]; then
    die "LOCALAPPDATA 沒有設"
  fi
  dest="$(font_dir)"
  assert_files "$dest"
  case "$os" in
    linux) assert_linux_family "$dest" ;;
    macos) assert_macos_family "$dest" ;;
    windows) assert_windows_registry ;;
  esac
  assert_rio_config
  regular="$dest/OpenMonoNerd-Regular.ttf"
  assert_starship_glyphs "$regular"
  log "通過"
}

main "$@"
