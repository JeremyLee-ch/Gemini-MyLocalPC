param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'RemoteHarnessMCP'),
    [string]$WorkspaceDir = (Join-Path $env:USERPROFILE 'RHM-Workspace'),
    [string]$ServerName = 'MyLocalPC',
    [int]$Port = 8096,
    [string]$ConfirmTools = 'bash_exec,run_script,run_job',
    [switch]$DisableSensitiveGuard,
    [switch]$SkipFunnel,
    [switch]$SkipTask,
    [string]$UpstreamZipPath = ''
)

$ErrorActionPreference = 'Stop'

function Find-RealPython {
    $candidates = New-Object System.Collections.Generic.List[string]
    foreach ($cmdName in @('python', 'python3')) {
        foreach ($cmd in @(Get-Command $cmdName -All -ErrorAction SilentlyContinue)) {
            $src = $cmd.Source
            if ($src -and $src -notlike '*\WindowsApps\*') {
                [void]$candidates.Add($src)
            }
        }
    }
    foreach ($dir in @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python313'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python311'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python310'),
        'C:\Program Files\Python313',
        'C:\Program Files\Python312',
        'C:\Program Files\Python311',
        'C:\Program Files\Python310'
    )) {
        $py = Join-Path $dir 'python.exe'
        if (Test-Path -LiteralPath $py) { [void]$candidates.Add($py) }
    }
    foreach ($py in ($candidates | Select-Object -Unique)) {
        try {
            $info = (& $py -c "import sys; print(f'{sys.version_info[0]}.{sys.version_info[1]}|{sys.executable}')" 2>$null).Trim()
            if (-not $info -or $info -notmatch '^(\d+)\.(\d+)\|(.+)$') { continue }
            $maj = [int]$matches[1]; $min = [int]$matches[2]; $exe = $matches[3]
            if ($exe -like '*\WindowsApps\*') { continue }
            if ($maj -eq 3 -and $min -ge 10) {
                $dir = Split-Path -Parent $exe
                $pw = Join-Path $dir 'pythonw.exe'
                if (Test-Path -LiteralPath $pw) {
                    return @{ Python = $exe; PythonW = $pw; Dir = $dir; Version = "$maj.$min" }
                }
            }
        } catch {}
    }
    throw '[ACTION_REQUIRED: PYTHON] Could not find Python 3.10+ (with pythonw.exe) outside WindowsApps. Install Python 3.12 from https://www.python.org/downloads/windows/ and re-run.'
}

function Find-TailscaleExe {
    $cmd = Get-Command tailscale -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source)) { return $cmd.Source }
    foreach ($cand in @('C:\Program Files\Tailscale\tailscale.exe', 'C:\Program Files (x86)\Tailscale\tailscale.exe')) {
        if (Test-Path -LiteralPath $cand) { return $cand }
    }
    return $null
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$patchesDir = Join-Path $repoRoot 'patches'
$pinPath = Join-Path $patchesDir 'UPSTREAM_PIN.json'
if (-not (Test-Path -LiteralPath $pinPath)) {
    throw "Missing UPSTREAM_PIN.json at $pinPath"
}
$pin = Get-Content -LiteralPath $pinPath -Raw -Encoding utf8 | ConvertFrom-Json

# 1. Locate Python
$pyInfo = Find-RealPython
$env:PATH = "$($pyInfo.Dir);$env:PATH"

# 2. Check Tailscale
$tsHost = ''
$tsExe = Find-TailscaleExe
if (-not $SkipFunnel) {
    if (-not $tsExe) {
        throw '[ACTION_REQUIRED: TAILSCALE] Tailscale for Windows is not installed. Install from https://tailscale.com/download/windows, sign in, and re-run.'
    }
    $tsRaw = (& $tsExe status --json 2>&1)
    if ($LASTEXITCODE -ne 0) {
        throw "[ACTION_REQUIRED: TAILSCALE] Tailscale status check failed: $tsRaw"
    }
    $ts = $tsRaw | ConvertFrom-Json
    if ($ts.BackendState -ne 'Running') {
        throw "[ACTION_REQUIRED: TAILSCALE] Tailscale BackendState is '$($ts.BackendState)'. Please sign in to Tailscale on this PC and re-run."
    }
    $tsHost = ([string]$ts.Self.DNSName).TrimEnd('.')
    if ($tsHost -notmatch '^[a-z0-9.-]+\.ts\.net$') {
        throw "[ACTION_REQUIRED: TAILSCALE] Unexpected Tailscale DNSName: '$tsHost'. Ensure MagicDNS / HTTPS is enabled in your tailnet."
    }
}

# 3. Stage upstream v0.7.6 & apply patches
$stageRoot = Join-Path ([IO.Path]::GetTempPath()) ('rhm-stage-' + [Guid]::NewGuid().ToString('N').Substring(0, 10))
New-Item -ItemType Directory -Path $stageRoot -Force | Out-Null
try {
    $zipFile = $UpstreamZipPath
    if (-not $zipFile) {
        $zipFile = Join-Path $stageRoot 'upstream.zip'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri $pin.archive_zip_url -OutFile $zipFile -TimeoutSec 60
    } elseif (-not (Test-Path -LiteralPath $zipFile)) {
        throw "Specified UpstreamZipPath not found: $zipFile"
    }
    $extractDir = Join-Path $stageRoot 'src'
    Expand-Archive -LiteralPath $zipFile -DestinationPath $extractDir -Force
    $installerFile = Get-ChildItem -LiteralPath $extractDir -Filter 'install.ps1' -Recurse | Select-Object -First 1
    if (-not $installerFile) {
        throw 'Upstream archive did not contain install.ps1.'
    }
    $srcTree = $installerFile.DirectoryName

    $applyScript = Join-Path $PSScriptRoot 'apply_patches.py'
    $patchOut = & $pyInfo.Python $applyScript --target $srcTree --patches-dir $patchesDir 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to apply patches: $patchOut"
    }

    # 4. Run upstream installer in non-interactive standalone mode
    $tmpLog = Join-Path $stageRoot 'install-tmp.log'
    function Clear-Host { }
    try {
        & $installerFile.FullName -Mode standalone -InstallDir $InstallDir -Port $Port -Autostart none -AddToPath $false -Lang en *> $tmpLog
        if ($LASTEXITCODE -ne 0) {
            throw "install.ps1 exited with code $LASTEXITCODE"
        }
    } finally {
        if (Test-Path -LiteralPath $tmpLog) {
            Remove-Item -LiteralPath $tmpLog -Force -ErrorAction SilentlyContinue
        }
    }
} finally {
    if (Test-Path -LiteralPath $stageRoot) {
        Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# 5. Lock InstallDir NTFS ACL
$resolvedInstall = (Resolve-Path -LiteralPath $InstallDir).Path
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
& icacls.exe $resolvedInstall /inheritance:r /grant:r ("*" + $sid + ":(OI)(CI)F") '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw "Failed to restrict NTFS ACL on $resolvedInstall"
}

# 6. Configure standalone.env & WorkspaceDir
New-Item -ItemType Directory -Path $WorkspaceDir -Force | Out-Null
$resolvedWorkspace = (Resolve-Path -LiteralPath $WorkspaceDir).Path
$cfgDir = Join-Path $env:USERPROFILE '.config\remote-harness-mcp'
$envPath = Join-Path $cfgDir 'standalone.env'
if (-not (Test-Path -LiteralPath $envPath)) {
    throw "Expected configuration file was not created: $envPath"
}

$values = [ordered]@{}
foreach ($line in [IO.File]::ReadAllLines($envPath)) {
    if ($line -match '^([A-Z0-9_]+)=(.*)$') { $values[$matches[1]] = $matches[2] }
}
if (-not $values['MESH_TOKEN']) {
    throw "MESH_TOKEN is missing in $envPath"
}
if ($tsHost) {
    $values['MESH_PUBLIC_URL'] = 'https://' + $tsHost
    $values['MESH_ALLOWED_HOSTS'] = $tsHost
}
$values['MESH_WORKSPACE'] = $resolvedWorkspace
$values['MESH_SERVER_NAME'] = $ServerName
$values['MESH_ENABLE_SHELL'] = '1'
$values['MESH_ENABLE_DESKTOP_INPUT'] = '1'
$values['MESH_READ_ONLY'] = '0'
$values['MESH_UPDATE_CHECK'] = '0'
$values['MESH_UPDATE_AUTO'] = '0'
$values['MESH_CONFIRM_TOOLS'] = $ConfirmTools
$values['MESH_PROTECT_SENSITIVE_PATHS'] = $(if ($DisableSensitiveGuard) { '0' } else { '1' })

[IO.File]::WriteAllLines(
    $envPath,
    @($values.GetEnumerator() | ForEach-Object { $_.Key + '=' + $_.Value }),
    [Text.UTF8Encoding]::new($false)
)
& icacls.exe $envPath /inheritance:r /grant:r ("*" + $sid + ":F") '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw "Failed to restrict NTFS ACL on $envPath"
}

# 7. Write private connector URL file (never printed to stdout)
$encodedToken = [Uri]::EscapeDataString($values['MESH_TOKEN'])
$baseUrl = if ($tsHost) { 'https://' + $tsHost } else { "http://127.0.0.1:$Port" }
$connectorUrlFile = Join-Path $cfgDir 'connector-url.txt'
[IO.File]::WriteAllText($connectorUrlFile, ($baseUrl + '/sse?token=' + $encodedToken + "`r`n"), [Text.UTF8Encoding]::new($false))
& icacls.exe $connectorUrlFile /inheritance:r /grant:r ("*" + $sid + ":F") '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw "Failed to restrict NTFS ACL on $connectorUrlFile"
}

# 8. Enable Tailscale Funnel
$funnelEnabled = $false
if (-not $SkipFunnel) {
    $funnelOut = (& $tsExe funnel --bg --https=443 ("http://127.0.0.1:$Port") 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) {
        throw "[ACTION_REQUIRED: TAILSCALE_FUNNEL] Tailscale Funnel failed to start. If Funnel is not enabled on your tailnet yet, open the link below in a browser to enable it, then re-run deploy.ps1:`n$funnelOut"
    }
    $funnelEnabled = $true
}

# 9. Register logon task & start healthy node
$taskResult = $null
if (-not $SkipTask) {
    $regOut = & (Join-Path $PSScriptRoot 'register_task.ps1') -InstallDir $resolvedInstall -PythonWPath $pyInfo.PythonW -Port $Port
    $restartOut = & (Join-Path $PSScriptRoot 'restart_node.ps1') -Port $Port
    $taskResult = $restartOut | ConvertFrom-Json
}

[ordered]@{
    ok                      = $true
    install_dir             = $resolvedInstall
    workspace_dir           = $resolvedWorkspace
    server_name             = $ServerName
    port                    = $Port
    public_base             = $baseUrl
    funnel_enabled          = $funnelEnabled
    confirm_tools           = $ConfirmTools
    protect_sensitive_paths = ($values['MESH_PROTECT_SENSITIVE_PATHS'] -eq '1')
    connector_url_file      = $connectorUrlFile
    node_pid                = $(if ($taskResult) { $taskResult.pid } else { $null })
    health_status           = $(if ($taskResult) { $taskResult.health_status } else { $null })
    credentials_printed     = $false
} | ConvertTo-Json -Compress
