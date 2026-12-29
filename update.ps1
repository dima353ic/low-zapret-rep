param(
    [switch]$DryRun,
    [switch]$ForceRestart,
    [string]$Repo = 'dima353ic/low-zapret-rep',
    [string]$Branch = 'main'
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Root = $PSScriptRoot
if (-not $Root) { $Root = Split-Path -Parent $MyInvocation.MyCommand.Path }
$Root = $Root.TrimEnd('\', '/')

$UtilsDir  = Join-Path $Root 'utils'
$BackupDir = Join-Path $UtilsDir 'update_backup'
$LogFile   = Join-Path $UtilsDir 'update.log'
$RegPath   = 'HKLM:\SYSTEM\CurrentControlSet\Services\zapret'
$SvcName   = 'zapret'

if (-not (Test-Path $UtilsDir)) { New-Item -ItemType Directory -Path $UtilsDir -Force | Out-Null }

function Write-Log([string]$msg) {
    $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $line = "[$ts] $msg"
    try {
        if ((Test-Path $LogFile) -and (Get-Item $LogFile).Length -gt 102400) {
            Move-Item -Path $LogFile -Destination "$LogFile.old" -Force -EA SilentlyContinue
        }
        Add-Content -Path $LogFile -Value $line -Encoding UTF8
    } catch {}
    Write-Host $line
}

function Get-FileSha256Lower([string]$path) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Encode-GitHubPath([string]$relPath) {
    $parts = ($relPath -replace '\\', '/').Split('/') | ForEach-Object { [Uri]::EscapeDataString($_) }
    return ($parts -join '/')
}

function Test-SafeRelPath([string]$relPath) {
    if ([string]::IsNullOrWhiteSpace($relPath)) { return $false }
    $norm = $relPath -replace '/', '\'
    if ($norm.StartsWith('\') -or $norm -match '^[A-Za-z]:' -or $norm -match '\.\.') { return $false }
    if ($norm -match '\.(exe|dll|sys)$') { return $false }
    $full = [IO.Path]::GetFullPath((Join-Path $Root $norm))
    $base = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
    return $full.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)
}

function Get-RemoteManifest {
    $headers = @{
        'User-Agent'    = 'zapret-kruto-updater/1.0'
        'Cache-Control' = 'no-cache'
    }
    $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    # Try GitHub API first (no Fastly CDN lag), fall back to raw URL
    try {
        $apiUrl = "https://api.github.com/repos/$Repo/contents/manifest.json?ref=$Branch&t=$ts"
        $resp = Invoke-RestMethod -Uri $apiUrl -Headers $headers -TimeoutSec 8 -UseBasicParsing
        if ($resp -and $resp.content) {
            $b64 = $resp.content -replace '\s', ''
            $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
            return ($json | ConvertFrom-Json)
        }
    } catch {
        Write-Log "API manifest fetch skipped/failed ($($_.Exception.Message)); trying raw URL"
    }

    $rawUrl = "https://raw.githubusercontent.com/$Repo/$Branch/manifest.json?t=$ts"
    $raw = (Invoke-WebRequest -Uri $rawUrl -Headers $headers -TimeoutSec 10 -UseBasicParsing).Content
    if ($raw -is [byte[]]) { $raw = [Text.Encoding]::UTF8.GetString($raw) }
    return ($raw | ConvertFrom-Json)
}

function Get-LocalGameFilter {
    $cfg = @{ TCP = '12'; UDP = '12'; All = '12' }
    $f = Join-Path $UtilsDir 'game_filter.enabled'
    if (-not (Test-Path $f)) { return $cfg }
    $mode = 'disabled'
    $tcpR = '1024-65535'
    $udpR = '1024-65535'
    foreach ($line in (Get-Content -LiteralPath $f -EA SilentlyContinue)) {
        if ($line -match '^\s*mode\s*=\s*(.+?)\s*$') { $mode = $Matches[1].ToLowerInvariant() }
        elseif ($line -match '^\s*all\s*$') { $mode = 'all' }
        elseif ($line -match '^\s*tcp\s*=\s*(.+?)\s*$') { $tcpR = $Matches[1] }
        elseif ($line -match '^\s*udp\s*=\s*(.+?)\s*$') { $udpR = $Matches[1] }
    }
    switch ($mode) {
        'all' { $cfg.TCP = $tcpR; $cfg.UDP = $udpR; $cfg.All = '1024-65535' }
        'tcp' { $cfg.TCP = $tcpR; $cfg.UDP = '12';  $cfg.All = $tcpR }
        'udp' { $cfg.TCP = '12';  $cfg.UDP = $udpR; $cfg.All = $udpR }
    }
    return $cfg
}

function Get-LocalYoutubeWS {
    $res = @{ Options = ''; Profile = '' }
    $f = Join-Path $UtilsDir 'youtube_ws.enabled'
    $mode = 'disabled'
    if (Test-Path $f) {
        foreach ($line in (Get-Content -LiteralPath $f -EA SilentlyContinue)) {
            if ($line -match '^\s*mode\s*=\s*([a-z0-9-]+)\s*$') { $mode = $Matches[1].ToLowerInvariant() }
        }
    }
    if ($mode -eq 'disabled') { return $res }
    $actions = $null; $gopt = ''
    switch ($mode) {
        'ws-fake'      { $actions = '--lua-desync=fake:blob=gz:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=5 --lua-desync=multidisorder:pos=1,midsld:ip_id=zero'; $gopt = '--blob=gz:0x00000000' }
        'ws-disorder'  { $actions = '--lua-desync=multidisorder:pos=1,midsld-1:ip_id=zero' }
        'ws-disorder2' { $actions = '--lua-desync=multidisorder:pos=1,sld+2,midsld+2,endhost-3:ip_id=zero' }
    }
    if ($actions) {
        $res.Options = $gopt
        $res.Profile = "--name=`"Youtube WS`" --filter-tcp=443 --hostlist=`"..\lists\list-google.txt`" --payload=tls_client_hello $actions --new"
    }
    return $res
}

function Build-ServiceImagePath([string]$batPath) {
    if (-not (Test-Path -LiteralPath $batPath -PathType Leaf)) {
        throw "Active config bat not found: $batPath"
    }
    $gf = Get-LocalGameFilter
    $ws = Get-LocalYoutubeWS
    $lines = Get-Content -LiteralPath $batPath -Encoding UTF8
    $argsList = New-Object System.Collections.Generic.List[string]
    $argsList.Add('--chdir')
    $capture = 0
    foreach ($raw in $lines) {
        $line = $raw.Trim()
        if ($capture -eq 0) {
            if ($line -match '(?i)^start\s+.*winws2\.exe"\s*(.*)$') {
                $line = $Matches[1]
                $capture = 1
            } else { continue }
        }
        if ($capture -eq 1) {
            if ($line.EndsWith('^')) {
                $line = $line.Substring(0, $line.Length - 1).Trim()
            } else {
                $capture = 2
            }
            if ($line -eq '') { continue }
            $line = $line.Replace('%BIN%', '.\')
            $line = $line.Replace('%LISTS%', '..\lists\')
            $line = $line.Replace('%LUA%', '..\lua\')
            $line = $line.Replace('%GameFilterTCP%', $gf.TCP)
            $line = $line.Replace('%GameFilterUDP%', $gf.UDP)
            $line = $line.Replace('%GameFilter%', $gf.All)
            $line = $line.Replace('%YoutubeWSOptions%', $ws.Options)
            $line = $line.Replace('%YoutubeWSProfile%', $ws.Profile)
            if ($line -ne '') { $argsList.Add($line) }
        }
        if ($capture -eq 2) { break }
    }
    if ($capture -ne 2 -or $argsList.Count -lt 2) {
        throw "Failed to parse winws2.exe command from $batPath"
    }
    $winws = Join-Path $Root 'bin\winws2.exe'
    $joined = ($argsList -join ' ').Trim()
    return "`"$winws`" $joined"
}

function Wait-ZapretHealthy([int]$timeoutSec = 6) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        $svc = Get-Service -Name $SvcName -EA SilentlyContinue
        $proc = Get-Process -Name 'winws2' -EA SilentlyContinue
        if ($svc -and $svc.Status -eq 'Running' -and $proc) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return $false
}

# ---- Main ----
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

try {
    $manifest = Get-RemoteManifest
} catch {
    Write-Log "ERROR: could not fetch manifest: $($_.Exception.Message)"
    exit 1
}

if (-not $manifest -or -not $manifest.files) {
    Write-Log 'ERROR: invalid manifest (missing files section)'
    exit 1
}

$version = [string]$manifest.version
$activeConfig = [string]$manifest.activeConfig
$changed = New-Object System.Collections.Generic.List[object]

foreach ($prop in $manifest.files.PSObject.Properties) {
    $rel = $prop.Name
    $expectedHash = ([string]$prop.Value.sha256).ToLowerInvariant()
    if (-not (Test-SafeRelPath $rel)) {
        Write-Log "SKIP unsafe path in manifest: $rel"
        continue
    }
    $localPath = Join-Path $Root ($rel -replace '/', '\')
    $localHash = Get-FileSha256Lower $localPath
    if ($localHash -ne $expectedHash) {
        $changed.Add([pscustomobject]@{
            RelPath      = $rel
            LocalPath    = $localPath
            ExpectedHash = $expectedHash
            LocalHash    = $localHash
        })
    }
}

$svc = Get-Service -Name $SvcName -EA SilentlyContinue
$curActiveName = $null
$curImagePath = $null
if ($svc -and (Test-Path $RegPath)) {
    $rp = Get-ItemProperty -Path $RegPath -EA SilentlyContinue
    $curActiveName = [string]$rp.'zapret-discord-youtube'
    $curImagePath  = [string]$rp.ImagePath
}
$targetActiveName = if ($activeConfig) { [IO.Path]::GetFileNameWithoutExtension($activeConfig) } else { $null }
$needSwitchConfig = ($svc -and $targetActiveName -and ($curActiveName -ne $targetActiveName))
$activeBatChanged = ($targetActiveName -and ($changed | Where-Object { $_.RelPath -ieq $activeConfig }))

if ($changed.Count -eq 0 -and -not $needSwitchConfig -and -not $ForceRestart) {
    Write-Log "Up to date (v$version, active=$curActiveName)"
    exit 0
}

Write-Log "Update needed (v$version): changed=$($changed.Count) switchConfig=$needSwitchConfig ($curActiveName -> $targetActiveName)"
foreach ($c in $changed) { Write-Log "  CHG: $($c.RelPath)" }

if ($DryRun) {
    Write-Log 'DryRun enabled - no files or services modified.'
    exit 0
}

if (-not $isAdmin) {
    Write-Log 'ERROR: Administrator rights required to apply updates and restart zapret.'
    exit 2
}

$games = Get-Process DeadByDaylight*, Fortnite*, EasyAntiCheat* -EA SilentlyContinue
if ($games) {
    Write-Log "DEFERRED: game/anti-cheat running ($($games.Name -join ', ')) - will apply next run."
    exit 0
}

# Download only changed files into temp dir and verify SHA-256
$tmpDir = Join-Path $env:TEMP ("zapret_upd_" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
$backedUp = New-Object System.Collections.Generic.List[object]

try {
    foreach ($c in $changed) {
        $enc = Encode-GitHubPath $c.RelPath
        $url = "https://raw.githubusercontent.com/$Repo/$Branch/${enc}?v=$([Uri]::EscapeDataString($version))"
        $dst = Join-Path $tmpDir ($c.RelPath -replace '/', '\')
        $dstParent = Split-Path -Parent $dst
        if (-not (Test-Path $dstParent)) { New-Item -ItemType Directory -Path $dstParent -Force | Out-Null }
        Invoke-WebRequest -Uri $url -Headers @{ 'User-Agent' = 'zapret-kruto-updater/1.0'; 'Cache-Control' = 'no-cache' } -OutFile $dst -TimeoutSec 20 -UseBasicParsing
        $gotHash = Get-FileSha256Lower $dst
        if ($gotHash -ne $c.ExpectedHash) {
            throw "SHA-256 mismatch for $($c.RelPath): expected=$($c.ExpectedHash) got=$gotHash"
        }
    }

    # Backup existing files that will be overwritten
    if (Test-Path $BackupDir) { Remove-Item $BackupDir -Recurse -Force -EA SilentlyContinue }
    New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    foreach ($c in $changed) {
        $hadFile = Test-Path -LiteralPath $c.LocalPath -PathType Leaf
        $bakPath = Join-Path $BackupDir ($c.RelPath -replace '/', '\')
        if ($hadFile) {
            $bakParent = Split-Path -Parent $bakPath
            if (-not (Test-Path $bakParent)) { New-Item -ItemType Directory -Path $bakParent -Force | Out-Null }
            Copy-Item -LiteralPath $c.LocalPath -Destination $bakPath -Force
        }
        $backedUp.Add([pscustomobject]@{ LocalPath = $c.LocalPath; BakPath = $bakPath; Existed = $hadFile })
    }

    # Apply verified files
    foreach ($c in $changed) {
        $src = Join-Path $tmpDir ($c.RelPath -replace '/', '\')
        $dstParent = Split-Path -Parent $c.LocalPath
        if (-not (Test-Path $dstParent)) { New-Item -ItemType Directory -Path $dstParent -Force | Out-Null }
        Copy-Item -LiteralPath $src -Destination $c.LocalPath -Force
    }

    # Ensure RFC 1323 TCP timestamps enabled (matches service.bat)
    $tcpGlobal = (netsh interface tcp show global) -join "`n"
    if ($tcpGlobal -notmatch '(?i)timestamps\s*:\s*enabled') {
        netsh interface tcp set global timestamps=enabled | Out-Null
    }

    # Update service ImagePath if active config changed or updated
    if ($svc) {
        $needRestart = $ForceRestart -or $needSwitchConfig -or ($changed | Where-Object { $_.RelPath -notmatch '^(README\.md|AUTOUPDATE_README\.md|install_autoupdate\.bat|remove_autoupdate\.bat|update\.ps1)$' })
        if ($needSwitchConfig -or $activeBatChanged) {
            $activeBatPath = Join-Path $Root ($activeConfig -replace '/', '\')
            $newImagePath = Build-ServiceImagePath $activeBatPath
            Set-ItemProperty -Path $RegPath -Name ImagePath -Value $newImagePath
            Set-ItemProperty -Path $RegPath -Name 'zapret-discord-youtube' -Value $targetActiveName
            Write-Log "Service ImagePath rebuilt from $activeConfig"
        }

        if ($needRestart) {
            Restart-Service -Name $SvcName -Force -EA Stop
            if (-not (Wait-ZapretHealthy 6)) {
                throw 'zapret service / winws2.exe failed health check after restart'
            }
            Write-Log "SUCCESS: updated to v$version (active=$targetActiveName), zapret=Running"
        } else {
            Write-Log "SUCCESS: helper files updated to v$version (no service restart needed)"
        }
    } else {
        Write-Log "Files updated to v$version (no zapret Windows service found)"
    }
} catch {
    Write-Log "ERROR during apply: $($_.Exception.Message) - rolling back..."
    foreach ($b in $backedUp) {
        try {
            if ($b.Existed -and (Test-Path -LiteralPath $b.BakPath)) {
                Copy-Item -LiteralPath $b.BakPath -Destination $b.LocalPath -Force
            } elseif (-not $b.Existed -and (Test-Path -LiteralPath $b.LocalPath)) {
                Remove-Item -LiteralPath $b.LocalPath -Force -EA SilentlyContinue
            }
        } catch {}
    }
    if ($svc -and $curImagePath) {
        try {
            Set-ItemProperty -Path $RegPath -Name ImagePath -Value $curImagePath
            if ($curActiveName) { Set-ItemProperty -Path $RegPath -Name 'zapret-discord-youtube' -Value $curActiveName }
            Restart-Service -Name $SvcName -Force -EA SilentlyContinue
            Wait-ZapretHealthy 5 | Out-Null
            Write-Log "Rollback completed (restored $curActiveName)."
        } catch {}
    }
    exit 3
} finally {
    if (Test-Path $tmpDir) { Remove-Item $tmpDir -Recurse -Force -EA SilentlyContinue }
}
