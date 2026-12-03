param(
    [string]$TaskName = 'RemoteHarnessMCPNode',
    [int]$Port = 8096,
    [int]$WaitSeconds = 15
)

$ErrorActionPreference = 'Stop'

$task = Get-ScheduledTask -TaskName $TaskName
$listeners = @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue)
foreach ($ownerPid in @($listeners.OwningProcess | Select-Object -Unique)) {
    $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$ownerPid"
    if ($proc.CommandLine -notmatch 'core\.server') {
        throw "Port $Port belongs to an unrelated process (PID $ownerPid); refusing to stop it."
    }
    Stop-Process -Id $ownerPid -ErrorAction Stop
    Start-Sleep -Milliseconds 300
}

Start-ScheduledTask -TaskName $TaskName
$healthy = $false
$healthCode = $null
for ($i = 0; $i -lt $WaitSeconds; $i++) {
    Start-Sleep -Seconds 1
    try {
        $resp = Invoke-WebRequest -UseBasicParsing -Uri ("http://127.0.0.1:$Port/health") -TimeoutSec 2
        if ($resp.StatusCode -eq 200) {
            $healthy = $true
            $healthCode = $resp.StatusCode
            break
        }
    } catch {}
}
if (-not $healthy) {
    throw "Scheduled task '$TaskName' did not become healthy on 127.0.0.1:$Port within ${WaitSeconds}s."
}

$listener = Get-NetTCPConnection -State Listen -LocalPort $Port | Select-Object -First 1
$liveProc = Get-CimInstance Win32_Process -Filter "ProcessId=$($listener.OwningProcess)"
$task = Get-ScheduledTask -TaskName $TaskName
$info = Get-ScheduledTaskInfo -TaskName $TaskName

[ordered]@{
    ok               = $true
    task             = $task.TaskName
    state            = $task.State.ToString()
    pid              = $liveProc.ProcessId
    session          = $liveProc.SessionId
    executable       = $liveProc.ExecutablePath
    run_level        = $task.Principal.RunLevel.ToString()
    last_task_result = $info.LastTaskResult
    health_status    = $healthCode
} | ConvertTo-Json -Compress
