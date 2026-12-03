param(
    [string]$TaskName = 'RemoteHarnessMCPNode',
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'RemoteHarnessMCP'),
    [string]$PythonWPath = '',
    [int]$Port = 8096
)

$ErrorActionPreference = 'Stop'

function Find-RealPythonW {
    param([string]$Explicit)
    if ($Explicit) {
        if (-not (Test-Path -LiteralPath $Explicit)) {
            throw "Specified pythonw.exe not found: $Explicit"
        }
        return (Resolve-Path -LiteralPath $Explicit).Path
    }
    $candidates = New-Object System.Collections.Generic.List[string]
    foreach ($cmdName in @('pythonw', 'python')) {
        foreach ($cmd in @(Get-Command $cmdName -All -ErrorAction SilentlyContinue)) {
            $src = $cmd.Source
            if (-not $src -or $src -like '*\WindowsApps\*') { continue }
            $dir = Split-Path -Parent $src
            $pw = Join-Path $dir 'pythonw.exe'
            if (Test-Path -LiteralPath $pw) { [void]$candidates.Add($pw) }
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
        $pw = Join-Path $dir 'pythonw.exe'
        if (Test-Path -LiteralPath $pw) { [void]$candidates.Add($pw) }
    }
    foreach ($cand in ($candidates | Select-Object -Unique)) {
        $py = Join-Path (Split-Path -Parent $cand) 'python.exe'
        if (-not (Test-Path -LiteralPath $py)) { continue }
        try {
            $ver = (& $py -c "import sys; print(f'{sys.version_info[0]}.{sys.version_info[1]}')" 2>$null).Trim()
            $parts = $ver.Split('.')
            if ($parts.Count -eq 2 -and [int]$parts[0] -eq 3 -and [int]$parts[1] -ge 10) {
                return $cand
            }
        } catch {}
    }
    throw 'Could not locate a real Python 3.10+ pythonw.exe outside WindowsApps.'
}

$resolvedDir = (Resolve-Path -LiteralPath $InstallDir).Path
if (-not (Test-Path -LiteralPath (Join-Path $resolvedDir 'core\server.py'))) {
    throw "InstallDir does not contain core\server.py: $resolvedDir"
}
$resolvedPythonW = Find-RealPythonW -Explicit $PythonWPath

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$action = New-ScheduledTaskAction -Execute $resolvedPythonW `
    -Argument ("-u -m core.server --host 127.0.0.1 --port=$Port") `
    -WorkingDirectory $resolvedDir
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $identity.Name
$principal = New-ScheduledTaskPrincipal -UserId $identity.User.Value -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero)
$settings.Priority = 4

$task = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal `
    -Settings $settings -Description 'Remote Harness MCP node in the signed-in user desktop session.' -Force
$xml = Export-ScheduledTask -TaskName $TaskName
if ($xml -notmatch '<Priority>4</Priority>') {
    if ($xml -match '<Priority>\d+</Priority>') {
        $xml = [regex]::Replace($xml, '<Priority>\d+</Priority>', '<Priority>4</Priority>')
    } else {
        $xml = $xml -replace '</Settings>', "  <Priority>4</Priority>`r`n  </Settings>"
    }
    $task = Register-ScheduledTask -TaskName $TaskName -Xml $xml -Force
    $xml = Export-ScheduledTask -TaskName $TaskName
}
$priority = if ($xml -match '<Priority>(\d+)</Priority>') { [int]$matches[1] } else { [int]$task.Settings.Priority }

[ordered]@{
    ok                        = $true
    task                      = $task.TaskName
    state                     = $task.State.ToString()
    run_level                 = $task.Principal.RunLevel.ToString()
    logon_type                = $task.Principal.LogonType.ToString()
    priority                  = $priority
    working_directory         = $task.Actions[0].WorkingDirectory
    executable                = $task.Actions[0].Execute
    credentials_on_cmdline    = $false
} | ConvertTo-Json -Compress
