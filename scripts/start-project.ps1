param(
    [Parameter(Position = 0)]
    [string]$ProjectKey,

    [string]$MappingFile = "project-mapping.json",

    [switch]$ListProjects,

    [switch]$Silent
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

function Get-ListeningConnections {
    return @(Get-PmListeningConnections)
}

function Find-ProjectJavaProcess {
    param(
        $Processes,
        [string]$ResolvedJarPath,
        [string]$ResolvedConfigPath,
        [string]$ResolvedStartScript,
        [string]$ProjectKey,
        [string]$RepoRoot
    )

    return Resolve-PmProjectProcess -ProcessMap $Processes -ResolvedConfigFile $ResolvedConfigPath -ResolvedStartScript $ResolvedStartScript -ProjectKey $ProjectKey -RepoRoot $RepoRoot
}

function Get-LaunchMode {
    param($Project)

    if (-not [string]::IsNullOrWhiteSpace([string]$Project.launchMode)) {
        return [string]$Project.launchMode
    }

    switch ([string]$Project.startupMode) {
        "direct-jar" { return "standalone-jar" }
        "custom-script" { return "custom-script" }
        default { return "standard-permission" }
    }
}

function Get-CustomScriptCommand {
    param([string]$ScriptPath)

    $extension = [System.IO.Path]::GetExtension($ScriptPath).ToLowerInvariant()
    switch ($extension) {
        ".ps1" {
            return [ordered]@{
                executable = "powershell.exe"
                arguments = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $ScriptPath)
            }
        }
        ".cmd" {
            return [ordered]@{
                executable = "cmd.exe"
                arguments = @("/d", "/c", $ScriptPath)
            }
        }
        ".bat" {
            return [ordered]@{
                executable = "cmd.exe"
                arguments = @("/d", "/c", $ScriptPath)
            }
        }
        default { throw "Unsupported custom start script type: $extension" }
    }
}

function Quote-CmdToken {
    param([string]$Value)

    if ($null -eq $Value) {
        return '""'
    }

    return '"' + ([string]$Value).Replace('"', '""') + '"'
}

function Start-DetachedLoggedProcess {
    param(
        [string]$Executable,
        [array]$ArgumentList,
        [string]$WorkingDirectory,
        [string]$StdoutLog,
        [string]$StderrLog,
        [switch]$Hidden
    )

    $commandSegments = @()
    $commandSegments += Quote-CmdToken -Value $Executable
    foreach ($argument in @($ArgumentList)) {
        $commandSegments += Quote-CmdToken -Value ([string]$argument)
    }
    $commandSegments += "1>" + (Quote-CmdToken -Value $StdoutLog)
    $commandSegments += "2>" + (Quote-CmdToken -Value $StderrLog)

    $commandLine = 'cmd.exe /d /c "' + ($commandSegments -join " ") + '"'
    $startup = ([wmiclass]"Win32_ProcessStartup").CreateInstance()
    if ($Hidden) {
        $startup.ShowWindow = 0
    }

    $processClass = [wmiclass]"Win32_Process"
    $result = $processClass.Create($commandLine, $WorkingDirectory, $startup)
    if ($result.ReturnValue -ne 0 -or [int]$result.ProcessId -le 0) {
        throw "Failed to create detached process. WMI return code: $($result.ReturnValue)"
    }

    return [pscustomobject]@{
        Id = [int]$result.ProcessId
        CommandLine = $commandLine
    }
}

function Start-CustomDetachedLoggedProcess {
    param(
        [string]$RepoRoot,
        [string]$ScriptPath,
        [string]$Executable,
        [array]$ArgumentList,
        [string]$WorkingDirectory,
        [string]$StdoutLog,
        [string]$StderrLog
    )

    $launcherClass = Join-Path $RepoRoot "server\DetachedProcessLauncher.class"
    if (-not (Test-Path -LiteralPath $launcherClass -PathType Leaf)) {
        throw "Detached process launcher is missing: $launcherClass"
    }

    $launcherJava = Get-Command java.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $launcherJava) {
        $launcherJava = Get-Command java -ErrorAction Stop | Select-Object -First 1
    }

    $launcherArgs = @(
        "-cp",
        (Join-Path $RepoRoot "server"),
        "DetachedProcessLauncher",
        $WorkingDirectory,
        $StdoutLog,
        $StderrLog,
        "--",
        $Executable
    ) + @($ArgumentList)
    $commandSegments = @((Quote-CmdToken -Value $launcherJava.Source))
    foreach ($launcherArgument in $launcherArgs) {
        $commandSegments += Quote-CmdToken -Value ([string]$launcherArgument)
    }
    $launcherCommandLine = $commandSegments -join " "
    $startup = ([wmiclass]"Win32_ProcessStartup").CreateInstance()
    $startup.ShowWindow = 0
    $launcherResult = ([wmiclass]"Win32_Process").Create($launcherCommandLine, $RepoRoot, $startup)
    if ($launcherResult.ReturnValue -ne 0 -or [int]$launcherResult.ProcessId -le 0) {
        throw "Failed to start detached Java launcher. WMI return code: $($launcherResult.ReturnValue)"
    }

    $expectedProcessName = [System.IO.Path]::GetFileName($Executable)
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        Start-Sleep -Milliseconds 150
        $process = @(Get-PmProcessSnapshot).Values |
            Where-Object {
                [string]::Equals([string]$_.processName, $expectedProcessName, [System.StringComparison]::OrdinalIgnoreCase) -and
                (Test-PmContainsIgnoreCase -Source $_.commandLine -Value $ScriptPath)
            } |
            Sort-Object pid -Descending |
            Select-Object -First 1
        if ($process) {
            return [pscustomobject]@{
                Id = [int]$process.pid
                CommandLine = [string]$process.commandLine
            }
        }
    }

    # Daemonizing scripts can finish before their server process starts listening.
    return [pscustomobject]@{
        Id = [int]$launcherResult.ProcessId
        CommandLine = $launcherCommandLine
    }
}

$repoRoot = Get-RepoRoot
$resolvedMappingPath = Resolve-FromRepo -RepoRoot $repoRoot -Value $MappingFile
$projects = Get-ProjectsOrThrow -ResolvedMappingPath $resolvedMappingPath

if ($ListProjects) {
    Show-Projects -Projects $projects
    exit 0
}

if ([string]::IsNullOrWhiteSpace($ProjectKey)) {
    Show-Projects -Projects $projects
    throw "Missing required argument: ProjectKey"
}

$project = $projects | Where-Object { $_.projectKey -eq $ProjectKey } | Select-Object -First 1
if (-not $project) {
    Show-Projects -Projects $projects
    throw "Project key not found: $ProjectKey"
}

$projectKey = [string]$project.projectKey
$jarFile = [string]$project.jarFile
$configFile = [string]$project.configFile
$logDir = [string]$project.logDir
$javaPath = [string]$project.javaPath
$workDir = [string]$project.workDir
$serverPortText = [string]$project.serverPort
$startupMode = [string]$project.startupMode
$launchMode = Get-LaunchMode -Project $project
$readinessMode = if ([string]::IsNullOrWhiteSpace([string]$project.readinessMode)) { "port" } else { [string]$project.readinessMode }
$startScript = [string]$project.startScript

if ([string]::IsNullOrWhiteSpace($logDir)) {
    throw "Missing logDir for project: $projectKey"
}
if ([string]::IsNullOrWhiteSpace($javaPath)) {
    $javaPath = "java"
}
if ([string]::IsNullOrWhiteSpace($workDir)) {
    $workDir = "."
}
if ($launchMode -notin @("standard-permission", "standalone-jar", "custom-script")) {
    throw "Unsupported launchMode for project $projectKey : $launchMode"
}
if ($readinessMode -notin @("port", "process")) {
    throw "Unsupported readinessMode for project $projectKey : $readinessMode"
}
if ($launchMode -eq "standard-permission" -and [string]::IsNullOrWhiteSpace($configFile)) {
    throw "Missing configFile for standard permission project: $projectKey"
}
if ($launchMode -in @("standard-permission", "standalone-jar") -and [string]::IsNullOrWhiteSpace($jarFile)) {
    throw "Missing jarFile for Java project: $projectKey"
}
if ($launchMode -eq "custom-script" -and [string]::IsNullOrWhiteSpace($startScript)) {
    throw "Missing startScript for custom script project: $projectKey"
}

$serverPort = 0
if (-not [int]::TryParse($serverPortText, [ref]$serverPort)) {
    throw "Invalid serverPort for project $projectKey : $serverPortText"
}
if ($serverPort -le 0 -or $serverPort -gt 65535) {
    throw "serverPort out of range for project $projectKey : $serverPort"
}

$resolvedJarPath = Resolve-FromRepo -RepoRoot $repoRoot -Value $jarFile
$resolvedConfigPath = Resolve-FromRepo -RepoRoot $repoRoot -Value $configFile
$resolvedLogDir = Resolve-FromRepo -RepoRoot $repoRoot -Value $logDir
$resolvedWorkDir = Resolve-FromRepo -RepoRoot $repoRoot -Value $workDir
$resolvedStartScript = Resolve-FromRepo -RepoRoot $repoRoot -Value $startScript

if ($launchMode -in @("standard-permission", "standalone-jar") -and -not (Test-Path -LiteralPath $resolvedJarPath -PathType Leaf)) {
    throw "Jar file not found: $resolvedJarPath"
}
if ($launchMode -eq "standard-permission" -and -not (Test-Path -LiteralPath $resolvedConfigPath -PathType Leaf)) {
    throw "Config file not found: $resolvedConfigPath"
}
if ($launchMode -eq "custom-script" -and -not (Test-Path -LiteralPath $resolvedStartScript -PathType Leaf)) {
    throw "Start script not found: $resolvedStartScript"
}
if (-not (Test-Path -LiteralPath $resolvedWorkDir)) {
    throw "Work directory not found: $resolvedWorkDir"
}

$javaExec = $javaPath
if ($launchMode -ne "custom-script" -and [System.IO.Path]::IsPathRooted($javaPath)) {
    $javaExec = Resolve-FromRepo -RepoRoot $repoRoot -Value $javaPath
    if (-not (Test-Path -LiteralPath $javaExec)) {
        throw "Java executable not found: $javaExec"
    }
}

$processes = Get-ProcessSnapshot
$existingProcess = Find-ProjectJavaProcess -Processes $processes -ResolvedJarPath $resolvedJarPath -ResolvedConfigPath $resolvedConfigPath -ResolvedStartScript $resolvedStartScript -ProjectKey $projectKey -RepoRoot $repoRoot
if ($existingProcess) {
    throw "Project is already running: $projectKey (PID=$($existingProcess.pid))"
}

$connections = @(Get-ListeningConnections)
$portMap = Get-PmPortMap -Connections $connections
$portOccupancy = Get-PmProjectPortOccupancy -Project $project -Projects $projects -RepoRoot $repoRoot -ProcessMap $processes -PortMap $portMap
if ([string]$portOccupancy.type -ne "none") {
    $ownerText = Format-PmPortOccupancyOwner -Occupancy $portOccupancy
    throw "Project cannot start because port $serverPort is occupied by $ownerText."
}

New-Item -ItemType Directory -Path $resolvedLogDir -Force | Out-Null

$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$stdoutLog = Join-Path $resolvedLogDir "$projectKey-$timestamp.out.log"
$stderrLog = Join-Path $resolvedLogDir "$projectKey-$timestamp.err.log"

$instanceId = [guid]::NewGuid().ToString("N")
$launchExecutable = $javaExec
$argumentList = @()
if ($launchMode -eq "standard-permission") {
    $argumentList = @(
        "-Dpermission.management.projectKey=$projectKey",
        "-Dpermission.management.instanceId=$instanceId",
        "-jar",
        $resolvedJarPath,
        "--spring.config.location=$resolvedConfigPath"
    )
}
elseif ($launchMode -eq "standalone-jar") {
    $argumentList = @(
        "-Dpermission.management.projectKey=$projectKey",
        "-Dpermission.management.instanceId=$instanceId",
        "-jar",
        $resolvedJarPath
    )
}
else {
    $customCommand = Get-CustomScriptCommand -ScriptPath $resolvedStartScript
    $launchExecutable = [string]$customCommand.executable
    $argumentList = @($customCommand.arguments)
}

Write-Host "Starting project: $projectKey"
Write-Host "Launch mode    : $launchMode"
Write-Host "Readiness mode : $readinessMode"
Write-Host "Server port    : $serverPort"
Write-Host "Executable     : $launchExecutable"
Write-Host "Work directory : $resolvedWorkDir"
if (-not [string]::IsNullOrWhiteSpace($resolvedJarPath)) { Write-Host "Jar file       : $resolvedJarPath" }
if (-not [string]::IsNullOrWhiteSpace($resolvedConfigPath)) { Write-Host "Config file    : $resolvedConfigPath" }
if (-not [string]::IsNullOrWhiteSpace($resolvedStartScript)) { Write-Host "Start script   : $resolvedStartScript" }
Write-Host "Stdout log     : $stdoutLog"
Write-Host "Stderr log     : $stderrLog"
Write-Host ""
Write-Host "Launch command : $launchExecutable $($argumentList -join ' ')"
Write-Host ""

Push-Location $resolvedWorkDir
try {
    if ($Silent) {
        if ($launchMode -eq "custom-script") {
            $startedProcess = Start-CustomDetachedLoggedProcess `
                -RepoRoot $repoRoot `
                -ScriptPath $resolvedStartScript `
                -Executable $launchExecutable `
                -ArgumentList $argumentList `
                -WorkingDirectory $resolvedWorkDir `
                -StdoutLog $stdoutLog `
                -StderrLog $stderrLog
        }
        else {
            $startedProcess = Start-DetachedLoggedProcess `
                -Executable $launchExecutable `
                -ArgumentList $argumentList `
                -WorkingDirectory $resolvedWorkDir `
                -StdoutLog $stdoutLog `
                -StderrLog $stderrLog `
                -Hidden
        }
    }
    else {
        $startedProcess = Start-Process `
            -FilePath $launchExecutable `
            -ArgumentList $argumentList `
            -WorkingDirectory $resolvedWorkDir `
            -RedirectStandardOutput $stdoutLog `
            -RedirectStandardError $stderrLog `
            -PassThru
    }
}
finally {
    Pop-Location
}

if (-not $startedProcess) {
    throw "Failed to create Java process for project: $projectKey"
}

$portReady = $false
$processReady = $false
$trackedProcessId = 0
for ($attempt = 0; $attempt -lt 20; $attempt++) {
    Start-Sleep -Seconds 1

    $activeLauncher = Get-Process -Id $startedProcess.Id -ErrorAction SilentlyContinue
    $activeProjectProcess = Find-ProjectJavaProcess -Processes (Get-ProcessSnapshot) -ResolvedJarPath $resolvedJarPath -ResolvedConfigPath $resolvedConfigPath -ResolvedStartScript $resolvedStartScript -ProjectKey $projectKey -RepoRoot $repoRoot

    if ($readinessMode -eq "process" -and ($activeProjectProcess -or $activeLauncher)) {
        $trackedProcessId = if ($activeProjectProcess) { [int]$activeProjectProcess.pid } else { [int]$startedProcess.Id }
        $processReady = $true
        break
    }

    $portListener = Get-ListeningConnections | Where-Object {
        [int]$_.LocalPort -eq $serverPort
    } | Select-Object -First 1

    if ($portListener) {
        $listenerPid = [int]$portListener.OwningProcess
        if ($launchMode -eq "custom-script" -or $listenerPid -eq $startedProcess.Id -or ($activeProjectProcess -and $listenerPid -eq [int]$activeProjectProcess.pid)) {
            $trackedProcessId = $listenerPid
            $portReady = $true
            break
        }
    }

    if (-not $activeLauncher -and -not $activeProjectProcess) {
        if ($launchMode -eq "custom-script" -and $readinessMode -eq "port") {
            continue
        }
        throw "Project process exited during startup. See logs: $stdoutLog and $stderrLog"
    }
}

$finalProjectProcess = Find-ProjectJavaProcess -Processes (Get-ProcessSnapshot) -ResolvedJarPath $resolvedJarPath -ResolvedConfigPath $resolvedConfigPath -ResolvedStartScript $resolvedStartScript -ProjectKey $projectKey -RepoRoot $repoRoot
if ($trackedProcessId -le 0) {
    $trackedProcessId = if ($finalProjectProcess) { [int]$finalProjectProcess.pid } else { [int]$startedProcess.Id }
}
$reportedPid = $trackedProcessId

if (Get-Process -Id $trackedProcessId -ErrorAction SilentlyContinue) {
    Write-PmRuntimeState -RepoRoot $repoRoot -ProjectKey $projectKey -ProcessId $trackedProcessId -LaunchMode $launchMode -ServerPort $serverPort -InstanceId $instanceId | Out-Null
}

if ($portReady -or $processReady) {
    Write-Host "Project started: $projectKey (PID=$reportedPid, Port=$serverPort)"
    exit 0
}

if ($launchMode -eq "custom-script" -and $readinessMode -eq "port" -and -not $finalProjectProcess) {
    throw "Custom start script completed, but port $serverPort did not start listening within 20 seconds. See logs: $stdoutLog and $stderrLog"
}
if ($finalProjectProcess) {
    throw "Project process is running, but port $serverPort did not start listening within 20 seconds. See logs: $stdoutLog and $stderrLog"
}
throw "Project launcher did not make port $serverPort listen within 20 seconds. See logs: $stdoutLog and $stderrLog"
