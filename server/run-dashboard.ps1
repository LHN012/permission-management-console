param(
    [switch]$NoBrowser,

    [switch]$ForceRebuild,

    [int]$StartupTimeoutSeconds = 20,

    [string]$MappingFile = "project-mapping.json",

    [switch]$SelfCheck
)

$ErrorActionPreference = "Stop"
$DefaultMinimumJavaMajorVersion = 14
trap {
    Write-Host $_.Exception.Message
    exit 1
}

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

function Read-TextUtf8 {
    param([string]$Path)

    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Get-ManagerSettings {
    param(
        [string]$RepoRoot,
        [string]$MappingFile
    )

    $resolvedMappingPath = Resolve-FromRepo -RepoRoot $RepoRoot -Value $MappingFile
    if (-not (Test-Path -LiteralPath $resolvedMappingPath)) {
        throw "Mapping file not found: $resolvedMappingPath"
    }

    $raw = Read-TextUtf8 -Path $resolvedMappingPath
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "Mapping file is empty: $resolvedMappingPath"
    }

    $mapping = $raw | ConvertFrom-Json
    $manager = $mapping.manager
    $bindHost = if ($manager.host) { [string]$manager.host } else { "127.0.0.1" }
    $port = if ($manager.port) { [int]$manager.port } else { 18600 }
    $javaPath = if ($manager.javaPath) { [string]$manager.javaPath } else { "" }
    $minJavaMajorVersion = $DefaultMinimumJavaMajorVersion
    if ($manager.minJavaVersion) {
        $parsedMinJavaMajorVersion = 0
        if (-not [int]::TryParse([string]$manager.minJavaVersion, [ref]$parsedMinJavaMajorVersion) -or $parsedMinJavaMajorVersion -lt 8) {
            throw "manager.minJavaVersion must be an integer greater than or equal to 8."
        }

        $minJavaMajorVersion = $parsedMinJavaMajorVersion
    }
    $rootUrl = "http://{0}:{1}/" -f $bindHost, $port
    $healthUrl = "http://{0}:{1}/api/health" -f $bindHost, $port

    return [ordered]@{
        host = $bindHost
        port = $port
        frontendDir = if ($manager.frontendDir) { [string]$manager.frontendDir } else { "frontend" }
        configRoot = if ($manager.configRoot) { [string]$manager.configRoot } else { "external-configs" }
        jarRoot = if ($manager.jarRoot) { [string]$manager.jarRoot } else { "jars" }
        logRoot = if ($manager.logRoot) { [string]$manager.logRoot } else { "logs" }
        javaPath = $javaPath
        minJavaVersion = $minJavaMajorVersion
        rootUrl = $rootUrl
        healthUrl = $healthUrl
    }
}

function Test-BridgeHealth {
    param([string]$HealthUrl)

    try {
        $payload = Invoke-RestMethod -Uri $HealthUrl -Method Get -TimeoutSec 3
        return ($null -ne $payload -and $payload.ok -eq $true)
    }
    catch {
        return $false
    }
}

function Get-ListeningProcessId {
    param([int]$Port)

    try {
        $connection = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction Stop | Select-Object -First 1
        if ($connection) {
            return [int]$connection.OwningProcess
        }
    }
    catch {
        foreach ($line in (netstat -ano -p tcp)) {
            if ($line -notmatch "LISTENING") {
                continue
            }

            $parts = $line -split "\s+"
            if ($parts.Length -lt 5) {
                continue
            }

            $address = $parts[2]
            if ($address -notmatch ":(\d+)$") {
                continue
            }

            if ([int]$Matches[1] -ne $Port) {
                continue
            }

            return [int]$parts[-1]
        }
    }

    return 0
}

function Get-ProcessCommandLine {
    param([int]$ProcessId)

    if ($ProcessId -le 0) {
        return ""
    }

    try {
        $process = Get-CimInstance Win32_Process -Filter ("ProcessId = {0}" -f $ProcessId) | Select-Object -First 1
        if ($process -and $process.CommandLine) {
            return [string]$process.CommandLine
        }
    }
    catch {
    }

    return ""
}

function Start-BrowserWhenReady {
    param(
        [string]$HealthUrl,
        [string]$RootUrl,
        [int]$TimeoutSeconds
    )

    return Start-Job -ScriptBlock {
        param($HealthUrl, $RootUrl, $TimeoutSeconds)

        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        while ((Get-Date) -lt $deadline) {
            try {
                $payload = Invoke-RestMethod -Uri $HealthUrl -Method Get -TimeoutSec 3
                if ($null -ne $payload -and $payload.ok -eq $true) {
                    Start-Process $RootUrl | Out-Null
                    return
                }
            }
            catch {
            }

            Start-Sleep -Milliseconds 800
        }
    } -ArgumentList $HealthUrl, $RootUrl, $TimeoutSeconds
}

function Get-JavaTools {
    param(
        [string]$RepoRoot,
        [string]$PreferredJavaPath,
        [int]$MinimumVersion = $DefaultMinimumJavaMajorVersion
    )

    if ($MinimumVersion -le 0) {
        $MinimumVersion = $DefaultMinimumJavaMajorVersion
    }

    $candidateJavaPaths = New-Object System.Collections.Generic.List[string]

    function Add-JavaPathCandidate {
        param([string]$JavaPath)

        if ([string]::IsNullOrWhiteSpace($JavaPath)) {
            return
        }

        try {
            $resolvedPath = [System.IO.Path]::GetFullPath($JavaPath)
        }
        catch {
            return
        }

        if (Test-Path -LiteralPath $resolvedPath) {
            $candidateJavaPaths.Add($resolvedPath)
        }
    }

    function Resolve-ConfiguredJavaPath {
        param(
            [string]$RepoRoot,
            [string]$JavaPath
        )

        $trimmedPath = ([string]$JavaPath).Trim()
        if ([string]::IsNullOrWhiteSpace($trimmedPath)) {
            return ""
        }

        if ($trimmedPath -notmatch '[\\/]' -and -not [System.IO.Path]::IsPathRooted($trimmedPath)) {
            $command = Get-Command $trimmedPath -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($command -and $command.Source) {
                return [System.IO.Path]::GetFullPath([string]$command.Source)
            }
        }

        $resolvedPath = Resolve-FromRepo -RepoRoot $RepoRoot -Value $trimmedPath
        if ((Test-Path -LiteralPath $resolvedPath -PathType Container)) {
            $binJava = Join-Path $resolvedPath "bin\java.exe"
            if (Test-Path -LiteralPath $binJava) {
                return [System.IO.Path]::GetFullPath($binJava)
            }

            $directJava = Join-Path $resolvedPath "java.exe"
            if (Test-Path -LiteralPath $directJava) {
                return [System.IO.Path]::GetFullPath($directJava)
            }
        }

        return $resolvedPath
    }

    function New-JavaToolCandidate {
        param(
            [string]$JavaPath,
            [int]$MajorVersion,
            [string]$Source
        )

        $javaHome = Split-Path -Parent (Split-Path -Parent $JavaPath)
        $javacPath = Join-Path $javaHome "bin\javac.exe"
        if (-not (Test-Path -LiteralPath $javacPath)) {
            $javacPath = ""
        }

        return [ordered]@{
            java = $JavaPath
            javac = $javacPath
            majorVersion = $MajorVersion
            source = $Source
        }
    }

    function Add-JavaHomeCandidate {
        param([string]$HomePath)

        if ([string]::IsNullOrWhiteSpace($HomePath)) {
            return
        }

        try {
            $resolvedHome = [System.IO.Path]::GetFullPath($HomePath)
        }
        catch {
            return
        }

        Add-JavaPathCandidate -JavaPath (Join-Path $resolvedHome "bin\java.exe")
    }

    function Get-JavaMajorVersion {
        param([string]$JavaPath)

        try {
            $quotedJavaPath = '"' + $JavaPath.Replace('"', '""') + '"'
            $versionLines = @(cmd.exe /d /c ($quotedJavaPath + ' -version 2>&1'))
            foreach ($line in $versionLines) {
                $lineText = [string]$line
                if ($lineText -match 'version "([^"]+)"') {
                    $rawVersion = [string]$Matches[1]
                    if ($rawVersion.StartsWith("1.")) {
                        return [int]$rawVersion.Split(".")[1]
                    }

                    return [int]($rawVersion.Split(".")[0])
                }
            }
        }
        catch {
        }

        return 0
    }

    if (-not [string]::IsNullOrWhiteSpace($PreferredJavaPath)) {
        $configuredJavaPath = Resolve-ConfiguredJavaPath -RepoRoot $RepoRoot -JavaPath $PreferredJavaPath
        if ([string]::IsNullOrWhiteSpace($configuredJavaPath) -or -not (Test-Path -LiteralPath $configuredJavaPath)) {
            throw "Configured manager.javaPath was not found: $configuredJavaPath"
        }

        $configuredMajorVersion = Get-JavaMajorVersion -JavaPath $configuredJavaPath
        if ($configuredMajorVersion -le 0) {
            throw "Unable to determine Java version for manager.javaPath: $configuredJavaPath"
        }
        if ($configuredMajorVersion -lt $MinimumVersion) {
            throw "Configured manager.javaPath requires Java $MinimumVersion or newer. Detected Java ${configuredMajorVersion}: $configuredJavaPath"
        }

        return New-JavaToolCandidate -JavaPath $configuredJavaPath -MajorVersion $configuredMajorVersion -Source "manager.javaPath"
    }

    foreach ($envHome in @($env:JAVA_HOME, $env:JDK_HOME)) {
        Add-JavaHomeCandidate -HomePath $envHome
    }

    foreach ($javaCommand in @(Get-Command java -All -ErrorAction SilentlyContinue)) {
        if (-not $javaCommand.Source) {
            continue
        }

        Add-JavaPathCandidate -JavaPath $javaCommand.Source
    }

    $commonRoots = New-Object System.Collections.Generic.List[string]
    foreach ($fixedRoot in @(
        "C:\Program Files\Java",
        "C:\Program Files\Eclipse Adoptium",
        "C:\Program Files\OpenJDK",
        "C:\Program Files\Zulu"
    )) {
        $commonRoots.Add($fixedRoot)
    }

    foreach ($drive in @(Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
        try {
            $commonRoots.Add((Join-Path $drive.Root "environment\java"))
        }
        catch {
        }
    }

    foreach ($root in @($commonRoots | Sort-Object -Unique)) {
        if ([string]::IsNullOrWhiteSpace($root) -or -not (Test-Path -LiteralPath $root)) {
            continue
        }

        Add-JavaHomeCandidate -HomePath $root
        foreach ($child in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
            Add-JavaHomeCandidate -HomePath $child.FullName
        }
    }

    $bestCandidate = $null
    $bestLegacyCandidate = $null
    $discoveredJavaPaths = @($candidateJavaPaths | Sort-Object -Unique)
    foreach ($javaPath in $discoveredJavaPaths) {
        $majorVersion = Get-JavaMajorVersion -JavaPath $javaPath
        if ($majorVersion -le 0) {
            continue
        }

        $candidate = New-JavaToolCandidate -JavaPath $javaPath -MajorVersion $majorVersion -Source "auto-discovery"

        if ($majorVersion -ge $MinimumVersion) {
            if (
                -not $bestCandidate `
                -or $majorVersion -gt [int]$bestCandidate.majorVersion `
                -or ($majorVersion -eq [int]$bestCandidate.majorVersion -and -not [string]::IsNullOrWhiteSpace([string]$candidate.javac) -and [string]::IsNullOrWhiteSpace([string]$bestCandidate.javac))
            ) {
                $bestCandidate = $candidate
            }
            continue
        }

        if (-not $bestLegacyCandidate -or $majorVersion -gt [int]$bestLegacyCandidate.majorVersion) {
            $bestLegacyCandidate = $candidate
        }
    }

    if ($bestCandidate) {
        return $bestCandidate
    }

    if ($bestLegacyCandidate) {
        throw "Dashboard manager requires Java $MinimumVersion or newer. Detected Java $([int]$bestLegacyCandidate.majorVersion): $([string]$bestLegacyCandidate.java)"
    }

    if ($discoveredJavaPaths.Count -gt 0) {
        throw "Dashboard manager requires Java $MinimumVersion or newer, but only unsupported Java installations were found: $([string]::Join(', ', $discoveredJavaPaths))"
    }

    throw "Java was not found. Install Java $MinimumVersion or newer, set JAVA_HOME, or configure manager.javaPath in project-mapping.json."
}

function Get-ClassFileMajorVersion {
    param([string]$ClassFile)

    if (-not (Test-Path -LiteralPath $ClassFile)) {
        return 0
    }

    try {
        $bytes = [System.IO.File]::ReadAllBytes($ClassFile)
        if ($bytes.Length -lt 8) {
            return 0
        }

        return (($bytes[6] -shl 8) -bor $bytes[7])
    }
    catch {
        return 0
    }
}

function Ensure-BridgeCompiled {
    param(
        [string]$RepoRoot,
        [string]$JavacPath,
        [bool]$ForceRebuild,
        [int]$JavaMajorVersion
    )

    $sourceFile = Join-Path $RepoRoot "server\DashboardBridge.java"
    $classFile = Join-Path $RepoRoot "server\DashboardBridge.class"
    $launcherSourceFile = Join-Path $RepoRoot "server\DetachedProcessLauncher.java"
    $launcherClassFile = Join-Path $RepoRoot "server\DetachedProcessLauncher.class"
    $serverDir = Join-Path $RepoRoot "server"

    if (-not (Test-Path -LiteralPath $sourceFile)) {
        throw "Bridge source file not found: $sourceFile"
    }

    $needsCompile = $ForceRebuild -or -not (Test-Path -LiteralPath $classFile)
    if (-not $needsCompile) {
        $sourceLastWrite = @(
            Get-ChildItem -LiteralPath $serverDir -File -Filter "Dashboard*.java" -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTimeUtc -Descending |
                Select-Object -First 1
        )[0].LastWriteTimeUtc
        $classLastWrite = (Get-Item -LiteralPath $classFile).LastWriteTimeUtc
        $needsCompile = $sourceLastWrite -gt $classLastWrite
    }

    if (-not $needsCompile -and $JavaMajorVersion -gt 0) {
        $compiledClassVersion = Get-ClassFileMajorVersion -ClassFile $classFile
        $runtimeClassVersion = $JavaMajorVersion + 44
        if ($compiledClassVersion -gt $runtimeClassVersion) {
            $needsCompile = $true
        }
    }

    $launcherNeedsCompile = $ForceRebuild -or -not (Test-Path -LiteralPath $launcherClassFile)
    if (-not $launcherNeedsCompile -and (Test-Path -LiteralPath $launcherSourceFile)) {
        $launcherNeedsCompile = (Get-Item -LiteralPath $launcherSourceFile).LastWriteTimeUtc -gt (Get-Item -LiteralPath $launcherClassFile).LastWriteTimeUtc
    }

    if (-not $needsCompile -and -not $launcherNeedsCompile) {
        return
    }

    if ([string]::IsNullOrWhiteSpace($JavacPath)) {
        throw "DashboardBridge.class is missing or outdated, and javac was not found."
    }

    if ($needsCompile) {
        Write-Host "Compiling dashboard bridge..."
        $sourceFiles = @(Get-ChildItem -LiteralPath $serverDir -File -Filter "Dashboard*.java" -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        & $JavacPath -encoding UTF-8 @sourceFiles
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to compile dashboard Java sources."
        }
    }

    if ($launcherNeedsCompile) {
        if (-not (Test-Path -LiteralPath $launcherSourceFile)) {
            throw "Detached process launcher source is missing: $launcherSourceFile"
        }
        Write-Host "Compiling Java 8 detached process launcher..."
        & $JavacPath -encoding UTF-8 -source 1.8 -target 1.8 $launcherSourceFile
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to compile detached process launcher."
        }
    }
}

function Wait-ForBridge {
    param(
        [string]$HealthUrl,
        [int]$TimeoutSeconds,
        [int]$ExpectedPid
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-BridgeHealth -HealthUrl $HealthUrl) {
            return $true
        }

        if ($ExpectedPid -gt 0 -and -not (Get-Process -Id $ExpectedPid -ErrorAction SilentlyContinue)) {
            return $false
        }

        Start-Sleep -Milliseconds 800
    }

    return (Test-BridgeHealth -HealthUrl $HealthUrl)
}

function Add-SelfCheckResult {
    param(
        [System.Collections.Generic.List[object]]$Checks,
        [string]$Name,
        [ValidateSet("PASS", "FAIL", "WARN")]
        [string]$Status,
        [string]$Detail = ""
    )

    $Checks.Add([pscustomobject]@{
        Name = $Name
        Status = $Status
        Detail = $Detail
    }) | Out-Null
}

function Test-RequiredPath {
    param(
        [System.Collections.Generic.List[object]]$Checks,
        [string]$Name,
        [string]$Path,
        [switch]$Directory
    )

    $pathType = if ($Directory) { "Container" } else { "Leaf" }
    if (Test-Path -LiteralPath $Path -PathType $pathType) {
        Add-SelfCheckResult -Checks $Checks -Name $Name -Status "PASS" -Detail $Path
        return
    }

    Add-SelfCheckResult -Checks $Checks -Name $Name -Status "FAIL" -Detail "Missing: $Path"
}

function Invoke-SelfCheck {
    param(
        [string]$RepoRoot,
        $ManagerSettings,
        [string]$ResolvedMappingPath
    )

    $checks = New-Object System.Collections.Generic.List[object]
    Add-SelfCheckResult -Checks $checks -Name "mapping json" -Status "PASS" -Detail $ResolvedMappingPath

    foreach ($directoryName in @("frontendDir", "configRoot", "jarRoot", "logRoot")) {
        $directoryPath = Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$ManagerSettings[$directoryName])
        Test-RequiredPath -Checks $checks -Name $directoryName -Path $directoryPath -Directory
    }

    foreach ($relativePath in @(
        "server\DashboardBridge.java",
        "server\DetachedProcessLauncher.java",
        "scripts\api-helper.ps1",
        "scripts\start-project.ps1",
        "scripts\stop-project.ps1",
        "scripts\process-utils.ps1"
    )) {
        Test-RequiredPath -Checks $checks -Name $relativePath -Path (Join-Path $RepoRoot $relativePath)
    }

    try {
        $javaTools = Get-JavaTools `
            -RepoRoot $RepoRoot `
            -PreferredJavaPath ([string]$ManagerSettings.javaPath) `
            -MinimumVersion ([int]$ManagerSettings.minJavaVersion)
        Add-SelfCheckResult -Checks $checks -Name "java runtime" -Status "PASS" -Detail "$([string]$javaTools.java) (Java $([int]$javaTools.majorVersion), $([string]$javaTools.source))"

        if ([string]::IsNullOrWhiteSpace([string]$javaTools.javac)) {
            Add-SelfCheckResult -Checks $checks -Name "javac" -Status "WARN" -Detail "javac was not found for selected Java. Existing class file must be compatible."
        }
        else {
            Add-SelfCheckResult -Checks $checks -Name "javac" -Status "PASS" -Detail ([string]$javaTools.javac)
        }
    }
    catch {
        Add-SelfCheckResult -Checks $checks -Name "java runtime" -Status "FAIL" -Detail $_.Exception.Message
    }

    $listenerPid = Get-ListeningProcessId -Port ([int]$ManagerSettings.port)
    if ($listenerPid -le 0) {
        Add-SelfCheckResult -Checks $checks -Name "manager port" -Status "PASS" -Detail "Port $([int]$ManagerSettings.port) is available."
    }
    else {
        $commandLine = Get-ProcessCommandLine -ProcessId $listenerPid
        if ($commandLine -match "DashboardBridge") {
            Add-SelfCheckResult -Checks $checks -Name "manager port" -Status "WARN" -Detail "Port $([int]$ManagerSettings.port) is already used by DashboardBridge PID $listenerPid."
        }
        else {
            Add-SelfCheckResult -Checks $checks -Name "manager port" -Status "FAIL" -Detail "Port $([int]$ManagerSettings.port) is occupied by PID $listenerPid."
        }
    }

    Write-Host ""
    Write-Host "Dashboard startup self-check"
    Write-Host "Repo: $RepoRoot"
    Write-Host ""
    $checks | Format-Table -AutoSize | Out-String | Write-Host

    $failed = @($checks | Where-Object { $_.Status -eq "FAIL" })
    if ($failed.Count -gt 0) {
        Write-Host "Result: FAIL ($($failed.Count) failed check(s))"
        return 1
    }

    Write-Host "Result: PASS"
    return 0
}

$repoRoot = Get-RepoRoot
$managerSettings = Get-ManagerSettings -RepoRoot $repoRoot -MappingFile $MappingFile
$resolvedMappingPath = Resolve-FromRepo -RepoRoot $repoRoot -Value $MappingFile
$rootUrl = [string]$managerSettings.rootUrl
$healthUrl = [string]$managerSettings.healthUrl
$bindHost = [string]$managerSettings.host
$port = [int]$managerSettings.port
$minimumJavaMajorVersion = [int]$managerSettings.minJavaVersion

if ($SelfCheck) {
    exit (Invoke-SelfCheck -RepoRoot $repoRoot -ManagerSettings $managerSettings -ResolvedMappingPath $resolvedMappingPath)
}

if (Test-BridgeHealth -HealthUrl $healthUrl) {
    Write-Host "Dashboard bridge is already running: $rootUrl"
    if (-not $NoBrowser) {
        Start-Process $rootUrl | Out-Null
    }
    exit 0
}

$listenerPid = Get-ListeningProcessId -Port $port
if ($listenerPid -gt 0) {
    $commandLine = Get-ProcessCommandLine -ProcessId $listenerPid
    if ($commandLine -match "DashboardBridge") {
        Write-Host "Dashboard bridge is already starting on port $port. Waiting for readiness..."
        if (Wait-ForBridge -HealthUrl $healthUrl -TimeoutSeconds $StartupTimeoutSeconds -ExpectedPid $listenerPid) {
            Write-Host "Dashboard bridge ready: $rootUrl"
            if (-not $NoBrowser) {
                Start-Process $rootUrl | Out-Null
            }
            exit 0
        }
    }

    throw "Port $port is already occupied by PID $listenerPid. Stop that process or update manager.port in project-mapping.json."
}

$javaTools = Get-JavaTools `
    -RepoRoot $repoRoot `
    -PreferredJavaPath ([string]$managerSettings.javaPath) `
    -MinimumVersion $minimumJavaMajorVersion
Ensure-BridgeCompiled `
    -RepoRoot $repoRoot `
    -JavacPath ([string]$javaTools.javac) `
    -ForceRebuild $ForceRebuild.IsPresent `
    -JavaMajorVersion ([int]$javaTools.majorVersion)

$serverDir = Join-Path $repoRoot "server"
$argumentList = @(
    "-cp",
    $serverDir,
    "DashboardBridge",
    "--host=$bindHost",
    "--port=$port"
)

Write-Host "Starting dashboard bridge..."
Write-Host "URL          : $rootUrl"
Write-Host "Health check : $healthUrl"
Write-Host "Manager mode : foreground"
Write-Host "Java minimum : $minimumJavaMajorVersion"
Write-Host "Java runtime : $([string]$javaTools.java) (Java $([int]$javaTools.majorVersion))"
Write-Host "Java source  : $([string]$javaTools.source)"
Write-Host "Close this window to stop the manager and the projects started from it."

$browserJob = $null
if (-not $NoBrowser) {
    $browserJob = Start-BrowserWhenReady -HealthUrl $healthUrl -RootUrl $rootUrl -TimeoutSeconds $StartupTimeoutSeconds
}

Push-Location $repoRoot
try {
    & ([string]$javaTools.java) @argumentList
    $bridgeExitCode = $LASTEXITCODE
}
finally {
    Pop-Location

    if ($browserJob) {
        if ($browserJob.State -eq "Running") {
            Stop-Job -Job $browserJob -ErrorAction SilentlyContinue | Out-Null
        }
        Remove-Job -Job $browserJob -Force -ErrorAction SilentlyContinue | Out-Null
    }
}

if ($null -eq $bridgeExitCode) {
    $bridgeExitCode = 0
}

exit $bridgeExitCode
