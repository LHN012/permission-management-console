param(
    [Parameter(Position = 0)]
    [string]$ProjectKey,

    [string]$MappingFile = "project-mapping.json"
)

$ErrorActionPreference = "Stop"
trap {
    Write-Output $_.Exception.Message
    exit 1
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::InputEncoding = $utf8NoBom
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom
. (Join-Path $PSScriptRoot "process-utils.ps1")
. (Join-Path $PSScriptRoot "lib\runtime-state.ps1")

function Get-RepoRoot {
    return (Split-Path -Parent $PSScriptRoot)
}

function Resolve-FromRepo {
    param(
        [string]$RepoRoot,
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ""
    }

    if ([System.IO.Path]::IsPathRooted($Value)) {
        return [System.IO.Path]::GetFullPath($Value)
    }

    return [System.IO.Path]::GetFullPath((Join-Path $RepoRoot $Value))
}

function Get-ProjectsOrThrow {
    param([string]$ResolvedMappingPath)

    if (-not (Test-Path -LiteralPath $ResolvedMappingPath)) {
        throw "Mapping file not found: $ResolvedMappingPath"
    }

    $raw = [System.IO.File]::ReadAllText($ResolvedMappingPath, [System.Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "Mapping file is empty: $ResolvedMappingPath"
    }

    $mapping = $raw | ConvertFrom-Json
    $projects = @($mapping.projects)
    if ($projects.Count -eq 0) {
        throw "No projects defined in mapping file: $ResolvedMappingPath"
    }

    return $projects
}

function Show-Projects {
    param([array]$Projects)

    Write-Host "Available project keys:"
    foreach ($project in $Projects) {
        Write-Host "  - $($project.projectKey)"
    }
}

function Contains-IgnoreCase {
    param(
        [string]$Source,
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Source) -or [string]::IsNullOrWhiteSpace($Value)) {
        return $false
    }

    return $Source.IndexOf($Value, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
}

function Get-ProcessSnapshot {
    return Get-PmProcessSnapshot
}

function Find-ProjectJavaProcesses {
    param(
        $Processes,
        [string]$ResolvedJarPath,
        [string]$ResolvedConfigPath,
        [string]$ResolvedStartScript,
        [int]$ServerPort,
        [string]$ProjectKey,
        [string]$RepoRoot
    )

    return @(Get-PmProjectProcesses -ProcessMap $Processes -ResolvedConfigFile $ResolvedConfigPath -ResolvedStartScript $ResolvedStartScript -ProjectKey $ProjectKey -RepoRoot $RepoRoot)
}

function Invoke-CustomStopScript {
    param(
        [string]$ScriptPath,
        [string]$WorkingDirectory
    )

    if ([string]::IsNullOrWhiteSpace($ScriptPath)) {
        return
    }
    if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
        throw "Stop script not found: $ScriptPath"
    }

    $extension = [System.IO.Path]::GetExtension($ScriptPath).ToLowerInvariant()
    Push-Location $WorkingDirectory
    try {
        $global:LASTEXITCODE = 0
        switch ($extension) {
            ".ps1" { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ScriptPath }
            ".cmd" { & cmd.exe /d /c $ScriptPath }
            ".bat" { & cmd.exe /d /c $ScriptPath }
            default { throw "Unsupported custom stop script type: $extension" }
        }
        if ($LASTEXITCODE -ne 0) {
            throw "Custom stop script failed with exit code $LASTEXITCODE."
        }
    }
    finally {
        Pop-Location
    }
}

function Stop-TrackedProcess {
    param(
        [int]$ProcessId,
        [switch]$IncludeChildren,
        [switch]$Force
    )

    if ($IncludeChildren) {
        $arguments = @("/PID", [string]$ProcessId, "/T", "/F")
        & taskkill.exe @arguments 2>&1 | Out-Null
        $global:LASTEXITCODE = 0
        return
    }

    Stop-Process -Id $ProcessId -Force:$Force -ErrorAction SilentlyContinue
}

$repoRoot = Get-RepoRoot
$resolvedMappingPath = Resolve-FromRepo -RepoRoot $repoRoot -Value $MappingFile
$projects = Get-ProjectsOrThrow -ResolvedMappingPath $resolvedMappingPath

if ([string]::IsNullOrWhiteSpace($ProjectKey)) {
    Show-Projects -Projects $projects
    throw "Missing required argument: ProjectKey"
}

$project = $projects | Where-Object { $_.projectKey -eq $ProjectKey } | Select-Object -First 1
if (-not $project) {
    Show-Projects -Projects $projects
    throw "Project key not found: $ProjectKey"
}

$resolvedJarPath = Resolve-FromRepo -RepoRoot $repoRoot -Value ([string]$project.jarFile)
$resolvedConfigPath = Resolve-FromRepo -RepoRoot $repoRoot -Value ([string]$project.configFile)
$resolvedStartScript = Resolve-FromRepo -RepoRoot $repoRoot -Value ([string]$project.startScript)
$resolvedStopScript = Resolve-FromRepo -RepoRoot $repoRoot -Value ([string]$project.stopScript)
$resolvedWorkDir = Resolve-FromRepo -RepoRoot $repoRoot -Value ([string]$project.workDir)
$serverPort = 0
[int]::TryParse([string]$project.serverPort, [ref]$serverPort) | Out-Null
$launchMode = if (-not [string]::IsNullOrWhiteSpace([string]$project.launchMode)) { [string]$project.launchMode } elseif ([string]$project.startupMode -eq "custom-script") { "custom-script" } else { "standard-permission" }

$targets = Find-ProjectJavaProcesses -Processes (Get-ProcessSnapshot) -ResolvedJarPath $resolvedJarPath -ResolvedConfigPath $resolvedConfigPath -ResolvedStartScript $resolvedStartScript -ServerPort $serverPort -ProjectKey $ProjectKey -RepoRoot $repoRoot
if ($targets.Count -eq 0) {
    Remove-PmRuntimeState -RepoRoot $repoRoot -ProjectKey $ProjectKey
    Write-Host "Project is not running: $ProjectKey"
    exit 0
}

Write-Host "Stopping project: $ProjectKey"
if ($launchMode -eq "custom-script" -and -not [string]::IsNullOrWhiteSpace($resolvedStopScript)) {
    Write-Host "  - Running custom stop script: $resolvedStopScript"
    Invoke-CustomStopScript -ScriptPath $resolvedStopScript -WorkingDirectory $resolvedWorkDir
    Start-Sleep -Milliseconds 1200
    $targets = Find-ProjectJavaProcesses -Processes (Get-ProcessSnapshot) -ResolvedJarPath $resolvedJarPath -ResolvedConfigPath $resolvedConfigPath -ResolvedStartScript $resolvedStartScript -ServerPort $serverPort -ProjectKey $ProjectKey -RepoRoot $repoRoot
}

foreach ($target in $targets) {
    Write-Host "  - PID=$($target.pid)"
    Stop-TrackedProcess -ProcessId ([int]$target.pid) -IncludeChildren:($launchMode -eq "custom-script")
}

Start-Sleep -Milliseconds 1200

foreach ($target in $targets) {
    if (Get-Process -Id $target.pid -ErrorAction SilentlyContinue) {
        Stop-TrackedProcess -ProcessId ([int]$target.pid) -IncludeChildren:($launchMode -eq "custom-script") -Force
    }
}

Remove-PmRuntimeState -RepoRoot $repoRoot -ProjectKey $ProjectKey
Write-Host "Stop request completed for: $ProjectKey"
