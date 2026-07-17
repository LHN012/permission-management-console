param()

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$apiHelper = Join-Path $PSScriptRoot "api-helper.ps1"
$testBaseRoot = Join-Path $repoRoot ".runtime-tests"
$testRoot = Join-Path $testBaseRoot ("import-test-" + [guid]::NewGuid().ToString("N"))
$mappingPath = Join-Path $testRoot "project-mapping.json"
$startedCustomProjectKey = ""

function Write-Utf8NoBom {
    param([string]$Path, [string]$Content)
    $directory = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-ImportAction {
    param([array]$Arguments)

    $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $apiHelper @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw (($output | Out-String).Trim())
    }
    return (($output | Out-String).Trim() | ConvertFrom-Json)
}

try {
    New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
    $configRoot = Join-Path $testRoot "configs"
    $jarRoot = Join-Path $testRoot "jars"
    $logRoot = Join-Path $testRoot "logs"
    $scriptRoot = Join-Path $testRoot "scripts"
    $externalRoot = Join-Path $testRoot "external"
    foreach ($directory in @($configRoot, $jarRoot, $logRoot, $scriptRoot, $externalRoot)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }

    $templateJar = Join-Path $testRoot "template.jar"
    $standaloneJar = Join-Path $testRoot "standalone.jar"
    [System.IO.File]::WriteAllBytes($templateJar, [byte[]](1, 2, 3))
    [System.IO.File]::WriteAllBytes($standaloneJar, [byte[]](4, 5, 6))
    $configFile = Join-Path $testRoot "application.properties"
    Write-Utf8NoBom -Path $configFile -Content "server.port=10000`r`nspring.application.name=import-test"
    $managedStart = Join-Path $testRoot "start.ps1"
    $managedStop = Join-Path $testRoot "stop.cmd"
    Write-Utf8NoBom -Path $managedStart -Content "Start-Sleep -Seconds 30"
    Write-Utf8NoBom -Path $managedStop -Content "@echo off`r`nexit /b 0"
    $externalStart = Join-Path $externalRoot "start.ps1"
    $externalListener = Join-Path $externalRoot "listener.ps1"
    Write-Utf8NoBom -Path $externalStart -Content @'
$listenerScript = Join-Path $PSScriptRoot "listener.ps1"
Start-Process -FilePath "powershell.exe" -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $listenerScript, "-Port", "19004") -WindowStyle Hidden
'@
    Write-Utf8NoBom -Path $externalListener -Content @'
param([int]$Port)
$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
$listener.Start()
try {
    while ($true) { Start-Sleep -Seconds 1 }
}
finally {
    $listener.Stop()
}
'@

    $mapping = [ordered]@{
        version = 3
        manager = [ordered]@{
            host = "127.0.0.1"
            port = 18600
            frontendDir = (Join-Path $repoRoot "frontend")
            configRoot = $configRoot
            jarRoot = $jarRoot
            logRoot = $logRoot
            scriptRoot = $scriptRoot
            javaPath = ""
            minJavaVersion = 14
        }
        projects = @()
    }
    Write-Utf8NoBom -Path $mappingPath -Content ($mapping | ConvertTo-Json -Depth 10)

    Invoke-ImportAction -Arguments @(
        "-Action", "import-project", "-MappingFile", $mappingPath,
        "-NewProjectKey", "standard", "-NewDisplayName", "Standard", "-NewServerPort", "19001",
        "-LaunchMode", "standard-permission", "-ResourceMode", "managed", "-ReadinessMode", "port",
        "-JarSourceFile", $templateJar, "-JarTargetFileName", "runtime.jar",
        "-ContentFile", $configFile, "-ConfigFileName", "application.properties"
    ) | Out-Null

    Invoke-ImportAction -Arguments @(
        "-Action", "import-project", "-MappingFile", $mappingPath,
        "-NewProjectKey", "standalone", "-NewDisplayName", "Standalone", "-NewServerPort", "19002",
        "-LaunchMode", "standalone-jar", "-ResourceMode", "managed", "-ReadinessMode", "port",
        "-JarSourceFile", $standaloneJar, "-JarTargetFileName", "standalone.jar"
    ) | Out-Null

    Invoke-ImportAction -Arguments @(
        "-Action", "import-project", "-MappingFile", $mappingPath,
        "-NewProjectKey", "custom-managed", "-NewDisplayName", "Custom Managed", "-NewServerPort", "19003",
        "-LaunchMode", "custom-script", "-ResourceMode", "managed", "-ReadinessMode", "process",
        "-StartScriptSourceFile", $managedStart, "-StartScriptTargetFileName", "start.ps1",
        "-StopScriptSourceFile", $managedStop, "-StopScriptTargetFileName", "stop.cmd",
        "-ContentFile", $configFile, "-ConfigFileName", "application.properties"
    ) | Out-Null

    Invoke-ImportAction -Arguments @(
        "-Action", "import-project", "-MappingFile", $mappingPath,
        "-NewProjectKey", "custom-external", "-NewDisplayName", "Custom External", "-NewServerPort", "19004",
        "-LaunchMode", "custom-script", "-StartScriptPath", $externalStart
    ) | Out-Null

    $updated = [System.IO.File]::ReadAllText($mappingPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    if ([int]$updated.version -ne 3 -or @($updated.projects).Count -ne 4) {
        throw "Import mode test did not produce a version 3 mapping with four projects."
    }

    $standard = @($updated.projects | Where-Object projectKey -eq "standard")[0]
    $standalone = @($updated.projects | Where-Object projectKey -eq "standalone")[0]
    $customManaged = @($updated.projects | Where-Object projectKey -eq "custom-managed")[0]
    $customExternal = @($updated.projects | Where-Object projectKey -eq "custom-external")[0]
    if ($standard.launchMode -ne "standard-permission" -or -not (Test-Path -LiteralPath $standard.jarFile) -or -not (Test-Path -LiteralPath $standard.configFile)) {
        throw "Standard permission import is invalid."
    }
    if ($standalone.launchMode -ne "standalone-jar" -or -not [string]::IsNullOrWhiteSpace([string]$standalone.configFile) -or -not (Test-Path -LiteralPath $standalone.jarFile)) {
        throw "Standalone Jar import is invalid."
    }
    if ($customManaged.resourceMode -ne "managed" -or -not (Test-Path -LiteralPath $customManaged.startScript) -or -not (Test-Path -LiteralPath $customManaged.stopScript)) {
        throw "Managed custom import is invalid."
    }
    if ($customExternal.resourceMode -ne "external" -or $customExternal.readinessMode -ne "port" -or
        -not [string]::IsNullOrWhiteSpace([string]$customExternal.configFile) -or
        [System.IO.Path]::GetFullPath($customExternal.startScript) -ne [System.IO.Path]::GetFullPath($externalStart)) {
        throw "External custom import is invalid."
    }

    $validation = Invoke-ImportAction -Arguments @("-Action", "validate", "-MappingFile", $mappingPath)
    if (@($validation.items | Where-Object { -not $_.ok }).Count -gt 0) {
        throw "Imported projects did not pass validation."
    }

    $startOutput = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "start-project.ps1") -ProjectKey "custom-managed" -MappingFile $mappingPath -Silent 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw (($startOutput | Out-String).Trim())
    }
    $startedCustomProjectKey = "custom-managed"
    $runtimeStatePath = Join-Path $repoRoot "logs\.runtime\custom-managed.json"
    if (-not (Test-Path -LiteralPath $runtimeStatePath -PathType Leaf)) {
        throw "Custom managed project did not write runtime state. Start output: $((($startOutput | Out-String).Trim()))"
    }
    $runtimeState = [System.IO.File]::ReadAllText($runtimeStatePath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    if (-not (Get-Process -Id ([int]$runtimeState.pid) -ErrorAction SilentlyContinue)) {
        throw "Custom managed project recorded a process that already exited: pid=$($runtimeState.pid)."
    }
    $runningSnapshot = Invoke-ImportAction -Arguments @("-Action", "system-snapshot", "-MappingFile", $mappingPath)
    $runningItem = @($runningSnapshot.runtime.items | Where-Object projectKey -eq "custom-managed")[0]
    if ($null -eq $runningItem -or $runningItem.status -ne "running" -or [int]$runningItem.pid -le 0) {
        $statusText = if ($null -eq $runningItem) { "missing" } else { "status=$($runningItem.status), pid=$($runningItem.pid), occupiedBy=$($runningItem.occupiedBy)" }
        throw "Custom managed project was not tracked as running: $statusText"
    }

    $stopOutput = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "stop-project.ps1") -ProjectKey "custom-managed" -MappingFile $mappingPath 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw (($stopOutput | Out-String).Trim())
    }
    $startedCustomProjectKey = ""
    $stoppedSnapshot = Invoke-ImportAction -Arguments @("-Action", "system-snapshot", "-MappingFile", $mappingPath)
    $stoppedItem = @($stoppedSnapshot.runtime.items | Where-Object projectKey -eq "custom-managed")[0]
    if ($null -eq $stoppedItem -or $stoppedItem.status -eq "running") {
        throw "Custom managed project was still tracked after stop."
    }

    $externalStartOutput = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "start-project.ps1") -ProjectKey "custom-external" -MappingFile $mappingPath -Silent 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw (($externalStartOutput | Out-String).Trim())
    }
    $startedCustomProjectKey = "custom-external"
    $externalRuntimeStatePath = Join-Path $repoRoot "logs\.runtime\custom-external.json"
    if (-not (Test-Path -LiteralPath $externalRuntimeStatePath -PathType Leaf)) {
        throw "Daemonizing custom project did not write runtime state. Start output: $((($externalStartOutput | Out-String).Trim()))"
    }
    $externalRuntimeState = [System.IO.File]::ReadAllText($externalRuntimeStatePath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $externalListenerConnection = Get-NetTCPConnection -State Listen -LocalPort 19004 -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $externalListenerConnection -or [int]$externalListenerConnection.OwningProcess -ne [int]$externalRuntimeState.pid) {
        throw "Daemonizing custom project did not track the port listener PID."
    }
    $externalRunningSnapshot = Invoke-ImportAction -Arguments @("-Action", "system-snapshot", "-MappingFile", $mappingPath)
    $externalRunningItem = @($externalRunningSnapshot.runtime.items | Where-Object projectKey -eq "custom-external")[0]
    if ($null -eq $externalRunningItem -or $externalRunningItem.status -ne "running") {
        throw "Daemonizing custom project was not tracked as running."
    }

    $externalStopOutput = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "stop-project.ps1") -ProjectKey "custom-external" -MappingFile $mappingPath 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw (($externalStopOutput | Out-String).Trim())
    }
    $startedCustomProjectKey = ""
    if (Get-Process -Id ([int]$externalRuntimeState.pid) -ErrorAction SilentlyContinue) {
        throw "Daemonizing custom project listener was still running after stop."
    }

    Invoke-ImportAction -Arguments @("-Action", "delete-project", "-MappingFile", $mappingPath, "-ProjectKey", "custom-external") | Out-Null
    if (-not (Test-Path -LiteralPath $externalStart) -or -not (Test-Path -LiteralPath $externalListener)) {
        throw "Deleting an external custom project removed referenced external resources."
    }

    Write-Output "PASS import modes (standard, standalone, legacy custom managed, external daemon custom)"
}
catch {
    $debugStartScript = Join-Path (Join-Path $testRoot "scripts\custom-managed") "start.ps1"
    if (Test-Path -LiteralPath $debugStartScript) {
        Write-Output ("DEBUG " + $debugStartScript)
        Get-Content -LiteralPath $debugStartScript -ErrorAction SilentlyContinue | Write-Output
    }
    $debugLogs = @(Get-ChildItem -LiteralPath (Join-Path $testRoot "logs") -Recurse -File -ErrorAction SilentlyContinue)
    foreach ($debugLog in $debugLogs) {
        Write-Output ("DEBUG " + $debugLog.FullName)
        Get-Content -LiteralPath $debugLog.FullName -ErrorAction SilentlyContinue | Write-Output
    }
    throw
}
finally {
    if (-not [string]::IsNullOrWhiteSpace($startedCustomProjectKey) -and (Test-Path -LiteralPath $mappingPath)) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "stop-project.ps1") -ProjectKey $startedCustomProjectKey -MappingFile $mappingPath 2>&1 | Out-Null
    }
    $resolvedTempRoot = [System.IO.Path]::GetFullPath($testBaseRoot).TrimEnd('\')
    $resolvedTestRoot = [System.IO.Path]::GetFullPath($testRoot).TrimEnd('\')
    if ($resolvedTestRoot.StartsWith($resolvedTempRoot + "\", [System.StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $resolvedTestRoot)) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ((Test-Path -LiteralPath $resolvedTempRoot) -and @(Get-ChildItem -LiteralPath $resolvedTempRoot -Force -ErrorAction SilentlyContinue).Count -eq 0) {
        Remove-Item -LiteralPath $resolvedTempRoot -Force -ErrorAction SilentlyContinue
    }
}
