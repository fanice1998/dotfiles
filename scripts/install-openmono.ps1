# Install the latest OpenMono Nerd for the current user (no admin) and write
# Rio's config.toml to the official Windows path.
#
# Always queries GitHub releases/latest and picks the OpenMonoNerd-*.zip asset.
# Safe to re-run: the same asset is not downloaded again.
# Set GITHUB_TOKEN to avoid unauthenticated API rate limits. If the API is
# rate-limited and the font is already installed, the existing files are kept.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\install-openmono.ps1
#   .\install-openmono.ps1 -DryRun
#   .\install-openmono.ps1 -Force
#   .\install-openmono.ps1 -FontsOnly
#
# Windows PowerShell 5.1 and PowerShell 7. Comments stay ASCII so Windows
# PowerShell 5 reads this file without a UTF-8 BOM.

[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Force,
    [switch]$FontsOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# Windows PowerShell 5.1 still defaults to TLS 1.0. GitHub requires TLS 1.2.
$tls12 = [Net.SecurityProtocolType]::Tls12
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor $tls12

$Repo = 'anomalyco/openmono'
$Api = "https://api.github.com/repos/$Repo/releases/latest"

function Write-Log([string]$Message) {
    Write-Host "==> $Message"
}

function Write-Warn([string]$Message) {
    Write-Warning $Message
}

function Get-FontDest {
    Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts\OpenMonoNerd'
}

function Get-StampPath {
    Join-Path (Get-FontDest) '.installed-version'
}

function Get-RioConfigPath {
    # Same order as rio-backend config_dir_path() on Windows:
    # $RIO_CONFIG_HOME, otherwise %USERPROFILE%\AppData\Local\rio\config.toml
    # https://rioterm.com/docs/config
    if ($env:RIO_CONFIG_HOME) {
        return (Join-Path $env:RIO_CONFIG_HOME 'config.toml')
    }
    Join-Path $env:USERPROFILE 'AppData\Local\rio\config.toml'
}

function Get-SarasaWindowsFamily {
    # 等距更紗黑體 TC — char codes so the file can stay ASCII.
    # Keep in sync with scripts/link.sh render_rio_config (windows).
    -join @(
        [char]0x7B49, [char]0x8DDD, [char]0x66F4, [char]0x7D17,
        [char]0x9ED1, [char]0x9AD4, [char]0x0020, [char]0x0054, [char]0x0043
    )
}

function Read-UInt16BE([byte[]]$Bytes, [int]$Offset) {
    return ([int]$Bytes[$Offset] -shl 8) -bor [int]$Bytes[$Offset + 1]
}

function Read-UInt32BE([byte[]]$Bytes, [int]$Offset) {
    return ([uint32]$Bytes[$Offset] -shl 24) -bor ([uint32]$Bytes[$Offset + 1] -shl 16) -bor ([uint32]$Bytes[$Offset + 2] -shl 8) -bor [uint32]$Bytes[$Offset + 3]
}

# English (Windows, lang 0x409) name IDs from the font name table.
function Get-FontNameIds([string]$Path) {
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 12) {
        throw "font file is too small: $Path"
    }
    $numTables = Read-UInt16BE $bytes 4
    $nameOff = -1
    for ($i = 0; $i -lt $numTables; $i++) {
        $rec = 12 + ($i * 16)
        $tag = [System.Text.Encoding]::ASCII.GetString($bytes, $rec, 4)
        if ($tag -eq 'name') {
            $nameOff = [int](Read-UInt32BE $bytes ($rec + 8))
            break
        }
    }
    if ($nameOff -lt 0) {
        throw "font has no name table: $Path"
    }
    $count = Read-UInt16BE $bytes ($nameOff + 2)
    $stringOffset = Read-UInt16BE $bytes ($nameOff + 4)
    $names = @{}
    for ($i = 0; $i -lt $count; $i++) {
        $r = $nameOff + 6 + ($i * 12)
        $plat = Read-UInt16BE $bytes $r
        $enc = Read-UInt16BE $bytes ($r + 2)
        $lang = Read-UInt16BE $bytes ($r + 4)
        $id = Read-UInt16BE $bytes ($r + 6)
        $len = Read-UInt16BE $bytes ($r + 8)
        $off = Read-UInt16BE $bytes ($r + 10)
        $wanted = ($id -eq 1 -or $id -eq 2 -or $id -eq 4 -or $id -eq 16)
        if ($plat -eq 3 -and $enc -eq 1 -and $lang -eq 0x409 -and $wanted) {
            $start = $nameOff + $stringOffset + $off
            $raw = New-Object byte[] $len
            [Array]::Copy($bytes, $start, $raw, 0, $len)
            $names[$id] = [System.Text.Encoding]::BigEndianUnicode.GetString($raw)
        }
    }
    return $names
}

# Value name matches the usual per-user font registration:
# "Family (TrueType)" when the subfamily is Regular, otherwise
# "Family Subfamily (TrueType)". Data is the full file path.
function Get-FontRegistryName($NameIds) {
    $family = [string]$NameIds[1]
    $sub = [string]$NameIds[2]
    if (-not $family) {
        $family = [string]$NameIds[16]
    }
    if (-not $family) {
        throw 'font is missing name ID 1 (family)'
    }
    if (-not $sub -or $sub -eq 'Regular') {
        return "$family (TrueType)"
    }
    return "$family $sub (TrueType)"
}

function Invoke-GitHubLatest {
    param([bool]$UseToken = $true)
    $headers = @{
        Accept                 = 'application/vnd.github+json'
        'User-Agent'           = 'dotfiles-openmono'
        'X-GitHub-Api-Version' = '2022-11-28'
    }
    if ($UseToken -and $env:GITHUB_TOKEN) {
        $headers['Authorization'] = "Bearer $($env:GITHUB_TOKEN)"
    }
    try {
        $resp = Invoke-WebRequest -Uri $Api -Headers $headers -UseBasicParsing
        return @{ Code = [int]$resp.StatusCode; Body = [string]$resp.Content }
    } catch {
        $code = 0
        $body = ''
        $resp = $_.Exception.Response
        if ($resp) {
            try { $code = [int]$resp.StatusCode } catch { $code = 0 }
            try {
                $stream = $resp.GetResponseStream()
                if ($stream) {
                    $reader = New-Object System.IO.StreamReader($stream)
                    $body = $reader.ReadToEnd()
                    $reader.Close()
                }
            } catch {
                $body = ''
            }
        }
        if (-not $body -and $_.ErrorDetails -and $_.ErrorDetails.Message) {
            $body = [string]$_.ErrorDetails.Message
        }
        return @{ Code = $code; Body = $body }
    }
}

function Test-RateLimited([int]$Code, [string]$Body) {
    if ($Code -eq 429) { return $true }
    if ($Code -eq 403 -and $Body -match 'rate limit') { return $true }
    return $false
}

function Test-FontReady([string]$Dest) {
    Test-Path -LiteralPath (Join-Path $Dest 'OpenMonoNerd-Regular.ttf')
}

function Get-OpenMonoFiles([string]$Dest) {
    @(Get-ChildItem -LiteralPath $Dest -Filter 'OpenMonoNerd-*.ttf' -File -ErrorAction SilentlyContinue)
}

function Test-AlreadyCurrent([string]$Dest, [string]$Stamp, [string]$Asset) {
    if ($Force) { return $false }
    if (-not (Test-Path -LiteralPath $Stamp)) { return $false }
    $text = [System.IO.File]::ReadAllText($Stamp)
    $got = ''
    $files = ''
    foreach ($line in ($text -split "`n")) {
        $line = $line.Trim()
        if ($line.StartsWith('asset=')) { $got = $line.Substring(6) }
        if ($line.StartsWith('files=')) { $files = $line.Substring(6) }
    }
    if ($got -ne $Asset -or -not $files) { return $false }
    foreach ($name in ($files -split '\s+')) {
        if (-not $name) { continue }
        if (-not (Test-Path -LiteralPath (Join-Path $Dest $name))) { return $false }
    }
    return $true
}

function Expand-FontZip([string]$Zip, [string]$Dest) {
    # .NET, not tar.exe. Git Bash puts its own tar.exe first on PATH, and that
    # tar treats "C:" in a Windows path as a hostname ("Cannot connect to C:").
    # ZipFile.ExtractToDirectory also requires the destination to not exist yet.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if (Test-Path -LiteralPath $Dest) {
        Remove-Item -LiteralPath $Dest -Recurse -Force
    }
    [System.IO.Compression.ZipFile]::ExtractToDirectory($Zip, $Dest)
}

function Install-FontFiles([string]$Url, [string]$Tag, [string]$Asset, [string]$Dest, [string]$Stamp) {
    $work = Join-Path ([System.IO.Path]::GetTempPath()) ("openmono-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    try {
        $zip = Join-Path $work 'OpenMonoNerd.zip'
        Write-Log "download $Asset"
        Invoke-WebRequest -Uri $Url -OutFile $zip -UseBasicParsing
        $unz = Join-Path $work 'unz'
        Expand-FontZip $zip $unz
        $found = @(Get-ChildItem -Path $unz -Recurse -Filter 'OpenMonoNerd-*.ttf' -File)
        if ($found.Count -lt 1) {
            throw 'zip has no OpenMonoNerd-*.ttf'
        }
        New-Item -ItemType Directory -Force -Path $Dest | Out-Null
        $names = @()
        foreach ($file in $found) {
            if ($file.Length -lt 100000) {
                throw "font file looks too small ($($file.Length) bytes): $($file.Name)"
            }
            Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $Dest $file.Name) -Force
            $names += $file.Name
        }
        $keep = @{}
        foreach ($name in $names) { $keep[$name] = $true }
        Get-ChildItem -LiteralPath $Dest -Filter 'OpenMonoNerd-*.ttf' -File | ForEach-Object {
            if (-not $keep.ContainsKey($_.Name)) {
                Remove-Item -LiteralPath $_.FullName -Force
                Write-Log "removed old file $($_.Name)"
            }
        }
        $stampText = "tag=$Tag`r`nasset=$Asset`r`nfiles=$($names -join ' ')`r`n"
        $utf8 = New-Object System.Text.UTF8Encoding $false
        [System.IO.File]::WriteAllText($Stamp, $stampText, $utf8)
        Write-Log "installed to $Dest"
        Write-Log ("files: " + ($names -join ' '))
        return $true
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Register-UserFonts([string]$Dest) {
    $regPath = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts'
    if (-not (Test-Path -LiteralPath $regPath)) {
        New-Item -Path $regPath -Force | Out-Null
    }
    $prefix = [System.IO.Path]::GetFullPath($Dest).TrimEnd('\') + '\'
    $key = Get-Item -LiteralPath $regPath
    foreach ($name in @($key.GetValueNames())) {
        $value = [string]$key.GetValue($name)
        if ($value.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            Remove-ItemProperty -LiteralPath $regPath -Name $name
        }
    }
    $installed = @()
    foreach ($file in (Get-OpenMonoFiles $Dest)) {
        $full = [System.IO.Path]::GetFullPath($file.FullName)
        $ids = Get-FontNameIds $full
        $regName = Get-FontRegistryName $ids
        New-ItemProperty -LiteralPath $regPath -Name $regName -PropertyType String -Value $full -Force | Out-Null
        Write-Log "registry $regName"
        $installed += $full
    }
    return $installed
}

function Add-FontsToSession([string[]]$Paths) {
    if (-not ('Win32.FontInstall' -as [type])) {
        Add-Type -Namespace Win32 -Name FontInstall -MemberDefinition @'
[DllImport("gdi32.dll", CharSet = CharSet.Unicode)]
public static extern int AddFontResource(string lpFileName);
[DllImport("gdi32.dll", CharSet = CharSet.Unicode)]
public static extern bool RemoveFontResource(string lpFileName);
[DllImport("user32.dll", CharSet = CharSet.Auto)]
public static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
public static readonly IntPtr HWND_BROADCAST = (IntPtr)0xffff;
public const uint WM_FONTCHANGE = 0x001D;
'@
    }
    foreach ($path in $Paths) {
        [void][Win32.FontInstall]::RemoveFontResource($path)
        $added = [Win32.FontInstall]::AddFontResource($path)
        if ($added -lt 1) {
            Write-Warn "AddFontResource returned $added for $path. The file and registry entry are in place; a new sign-in will load the font."
        }
    }
    [void][Win32.FontInstall]::SendMessage(
        [Win32.FontInstall]::HWND_BROADCAST,
        [Win32.FontInstall]::WM_FONTCHANGE,
        [IntPtr]::Zero,
        [IntPtr]::Zero
    )
}

function Write-RioConfig {
    $tmpl = Join-Path $PSScriptRoot '..\rio\config.toml.tmpl'
    $tmpl = [System.IO.Path]::GetFullPath($tmpl)
    if (-not (Test-Path -LiteralPath $tmpl)) {
        throw "missing Rio template: $tmpl"
    }
    $text = [System.IO.File]::ReadAllText($tmpl)
    $text = $text.Replace('@@SARASA_FAMILY@@', (Get-SarasaWindowsFamily))
    $text = $text.Replace('@@BG@@', '#1c1d21')
    $text = $text.Replace('@@BLUR@@', 'false')
    $text = $text.Replace('@@USE_CPU@@', 'true')
    if ($text.Contains('@@')) {
        throw 'Rio template still has unreplaced @@ placeholders'
    }
    $out = Get-RioConfigPath
    $dir = Split-Path -Parent $out
    if ($DryRun) {
        Write-Log "dry-run: would write $out"
        return
    }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($out, $text, $utf8)
    Write-Log "wrote $out"
}

$dest = Get-FontDest
$stamp = Get-StampPath
Write-Log "platform: Windows"

$result = Invoke-GitHubLatest -UseToken:$true
if ($result.Code -eq 401 -and $env:GITHUB_TOKEN) {
    Write-Warn 'GITHUB_TOKEN was rejected (HTTP 401); retrying without it'
    $result = Invoke-GitHubLatest -UseToken:$false
}

if (Test-RateLimited $result.Code $result.Body) {
    if (Test-FontReady $dest) {
        Write-Warn "GitHub API rate limit (HTTP $($result.Code)). Keeping the installed OpenMono Nerd. Set GITHUB_TOKEN and rerun to check for a newer release."
        if (-not $DryRun) {
            $paths = Register-UserFonts $dest
            if (-not $FontsOnly) { Write-RioConfig }
        }
        exit 0
    }
    throw "GitHub API rate limit (HTTP $($result.Code)) and OpenMono Nerd is not installed. Set GITHUB_TOKEN or retry later."
}

if ($result.Code -ne 200) {
    throw "GitHub releases/latest failed (HTTP $($result.Code)). Set GITHUB_TOKEN and retry."
}

$release = $result.Body | ConvertFrom-Json
$assets = @($release.assets | Where-Object { $_.name -match '^OpenMonoNerd-.+\.zip$' })
if ($assets.Count -lt 1) {
    throw 'latest release has no OpenMonoNerd-*.zip asset'
}
$versioned = @($assets | Where-Object { $_.name -match '^OpenMonoNerd-[0-9].+\.zip$' })
if ($versioned.Count -ge 1) {
    $assets = $versioned
}
$asset = $assets | Sort-Object -Property name | Select-Object -Last 1
if ($assets.Count -gt 1) {
    Write-Warn "multiple OpenMonoNerd zips; using $($asset.name)"
}
$tag = [string]$release.tag_name
Write-Log "latest: $tag ($($asset.name))"

$copied = $false
if (Test-AlreadyCurrent $dest $stamp $asset.name) {
    Write-Log "already $asset; skipping download"
} elseif ($DryRun) {
    Write-Log "dry-run: would download $($asset.browser_download_url)"
    Write-Log "dry-run: would install to $dest"
} else {
    $copied = Install-FontFiles $asset.browser_download_url $tag $asset.name $dest $stamp
}

if (-not $DryRun) {
    $paths = @(Register-UserFonts $dest)
    if ($copied) {
        Add-FontsToSession $paths
    }
}

if (-not $FontsOnly) {
    Write-RioConfig
}
