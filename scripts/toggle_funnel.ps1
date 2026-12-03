param(
    [ValidateSet('on', 'off', 'status')]
    [string]$Action = 'status',
    [int]$Port = 8096
)

$ErrorActionPreference = 'Stop'

function Find-TailscaleExe {
    $cmd = Get-Command tailscale -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source)) {
        return $cmd.Source
    }
    foreach ($cand in @(
        'C:\Program Files\Tailscale\tailscale.exe',
        'C:\Program Files (x86)\Tailscale\tailscale.exe'
    )) {
        if (Test-Path -LiteralPath $cand) { return $cand }
    }
    throw 'Tailscale CLI (tailscale.exe) was not found. Install Tailscale for Windows first.'
}

$ts = Find-TailscaleExe
if ($Action -eq 'on') {
    & $ts funnel --bg --https=443 ("http://127.0.0.1:$Port")
} elseif ($Action -eq 'off') {
    & $ts funnel --https=443 off
} else {
    & $ts funnel status
}
if ($LASTEXITCODE -ne 0) {
    throw "tailscale funnel $Action failed with exit code $LASTEXITCODE"
}
