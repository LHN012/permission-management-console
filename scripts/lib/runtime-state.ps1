# Runtime state is intentionally stored outside project log directories so log cleanup does not lose process ownership.

function Get-PmRuntimeStateDirectory {
    param([string]$RepoRoot)

    return [System.IO.Path]::GetFullPath((Join-Path $RepoRoot "logs\.runtime"))
}

function Get-PmRuntimeStatePath {
    param(
        [string]$RepoRoot,
        [string]$ProjectKey
    )

    if ([string]::IsNullOrWhiteSpace($ProjectKey) -or $ProjectKey -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
        throw "Invalid project key for runtime state: $ProjectKey"
    }

    return Join-Path (Get-PmRuntimeStateDirectory -RepoRoot $RepoRoot) "$ProjectKey.json"
}

function Get-PmProcessStartToken {
    param([int]$ProcessId)

    if ($ProcessId -le 0) {
        return ""
    }

    try {
        return (Get-Process -Id $ProcessId -ErrorAction Stop).StartTime.ToUniversalTime().Ticks.ToString()
    }
    catch {
        return ""
    }
}

function Read-PmRuntimeState {
    param(
        [string]$RepoRoot,
        [string]$ProjectKey
    )

    $statePath = Get-PmRuntimeStatePath -RepoRoot $RepoRoot -ProjectKey $ProjectKey
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        return $null
    }

    try {
        $raw = [System.IO.File]::ReadAllText($statePath, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return $null
        }
        return $raw | ConvertFrom-Json
    }
    catch {
        return $null
    }
}

function Write-PmRuntimeState {
    param(
        [string]$RepoRoot,
        [string]$ProjectKey,
        [int]$ProcessId,
        [string]$LaunchMode,
        [int]$ServerPort,
        [string]$InstanceId
    )

    $startToken = Get-PmProcessStartToken -ProcessId $ProcessId
    if ([string]::IsNullOrWhiteSpace($startToken)) {
        throw "Cannot record runtime state because process $ProcessId is not running."
    }

    $stateDirectory = Get-PmRuntimeStateDirectory -RepoRoot $RepoRoot
    $statePath = Get-PmRuntimeStatePath -RepoRoot $RepoRoot -ProjectKey $ProjectKey
    New-Item -ItemType Directory -Path $stateDirectory -Force | Out-Null

    $payload = [ordered]@{
        projectKey = $ProjectKey
        pid = $ProcessId
        processStartToken = $startToken
        launchMode = $LaunchMode
        serverPort = $ServerPort
        instanceId = $InstanceId
        recordedAt = (Get-Date).ToString("s")
    } | ConvertTo-Json -Depth 5

    [System.IO.File]::WriteAllText($statePath, $payload, (New-Object System.Text.UTF8Encoding($false)))
    return $statePath
}

function Remove-PmRuntimeState {
    param(
        [string]$RepoRoot,
        [string]$ProjectKey
    )

    $statePath = Get-PmRuntimeStatePath -RepoRoot $RepoRoot -ProjectKey $ProjectKey
    Remove-Item -LiteralPath $statePath -Force -ErrorAction SilentlyContinue
}

function Get-PmTrackedProjectProcess {
    param(
        [string]$RepoRoot,
        [string]$ProjectKey,
        $ProcessMap
    )

    $state = Read-PmRuntimeState -RepoRoot $RepoRoot -ProjectKey $ProjectKey
    if ($null -eq $state) {
        return $null
    }

    $processId = 0
    [int]::TryParse([string]$state.pid, [ref]$processId) | Out-Null
    if ($processId -le 0 -or -not $ProcessMap.ContainsKey($processId)) {
        Remove-PmRuntimeState -RepoRoot $RepoRoot -ProjectKey $ProjectKey
        return $null
    }

    $actualToken = Get-PmProcessStartToken -ProcessId $processId
    if ([string]::IsNullOrWhiteSpace($actualToken) -or $actualToken -ne [string]$state.processStartToken) {
        Remove-PmRuntimeState -RepoRoot $RepoRoot -ProjectKey $ProjectKey
        return $null
    }

    return $ProcessMap[$processId]
}
