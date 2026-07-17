param(
    [string]$MappingFile = "project-mapping.json",

    [string]$ProjectKey = "",

    [int]$HealthTimeoutSeconds = 2
)

$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::InputEncoding = $utf8NoBom
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

$script:Checks = New-Object System.Collections.Generic.List[object]
$script:FailureCount = 0
$script:Mapping = $null
$script:ResolvedMappingPath = ""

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

function Add-CheckResult {
    param(
        [string]$Name,
        [ValidateSet("PASS", "FAIL", "SKIP")]
        [string]$Status,
        [string]$Detail = ""
    )

    $script:Checks.Add([pscustomobject]@{
        Name = $Name
        Status = $Status
        Detail = $Detail
    }) | Out-Null

    if ($Status -eq "FAIL") {
        $script:FailureCount += 1
    }
}

function Invoke-Check {
    param(
        [string]$Name,
        [scriptblock]$ScriptBlock
    )

    try {
        $detail = & $ScriptBlock
        Add-CheckResult -Name $Name -Status "PASS" -Detail ([string]$detail)
    }
    catch {
        Add-CheckResult -Name $Name -Status "FAIL" -Detail $_.Exception.Message
    }
}

function Invoke-ApiHelper {
    param(
        [string[]]$Arguments
    )

    $scriptPath = Join-Path $PSScriptRoot "api-helper.ps1"
    $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $scriptPath @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        $message = (($output | Out-String).Trim())
        if ([string]::IsNullOrWhiteSpace($message)) {
            $message = "api-helper.ps1 failed."
        }
        throw $message
    }

    return (($output | Out-String).Trim())
}

function Test-PowerShellParse {
    param([string]$Path)

    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $Path), [ref]$tokens, [ref]$errors) | Out-Null
    if ($errors.Count -gt 0) {
        throw (($errors | ForEach-Object { $_.Message }) -join "; ")
    }
}

function Assert-PortValue {
    param(
        [string]$Name,
        $Value
    )

    $port = 0
    if (-not [int]::TryParse([string]$Value, [ref]$port) -or $port -le 0 -or $port -gt 65535) {
        throw "$Name must be between 1 and 65535."
    }
}

function Assert-MappingSchema {
    param(
        $Mapping,
        [string]$SourceName
    )

    if ($null -eq $Mapping) {
        throw "Mapping is empty: $SourceName"
    }
    if ($null -eq $Mapping.manager) {
        throw "Missing manager section: $SourceName"
    }

    Assert-PortValue -Name "manager.port" -Value $Mapping.manager.port

    $projects = @($Mapping.projects)
    $seenProjectKeys = @{}
    for ($index = 0; $index -lt $projects.Count; $index++) {
        $project = $projects[$index]
        $projectKey = [string]$project.projectKey
        if ([string]::IsNullOrWhiteSpace($projectKey)) {
            throw "projects[$index].projectKey is required."
        }
        if ($projectKey -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
            throw "projects[$index].projectKey has invalid characters: $projectKey"
        }
        if ($seenProjectKeys.ContainsKey($projectKey)) {
            throw "Duplicate projectKey: $projectKey"
        }
        $seenProjectKeys[$projectKey] = $true

        foreach ($field in @("displayName", "logDir")) {
            if ([string]::IsNullOrWhiteSpace([string]$project.$field)) {
                throw "projects[$index].$field is required."
            }
        }

        $launchMode = [string]$project.launchMode
        if ([string]::IsNullOrWhiteSpace($launchMode)) {
            $launchMode = switch ([string]$project.startupMode) {
                "direct-jar" { "standalone-jar" }
                "custom-script" { "custom-script" }
                default { "standard-permission" }
            }
        }
        if ($launchMode -notin @("standard-permission", "standalone-jar", "custom-script")) {
            throw "projects[$index].launchMode is unsupported: $launchMode"
        }
        if ($launchMode -eq "standard-permission" -and ([string]::IsNullOrWhiteSpace([string]$project.configFile) -or [string]::IsNullOrWhiteSpace([string]$project.jarFile))) {
            throw "projects[$index] standard-permission requires configFile and jarFile."
        }
        if ($launchMode -eq "standalone-jar" -and [string]::IsNullOrWhiteSpace([string]$project.jarFile)) {
            throw "projects[$index] standalone-jar requires jarFile."
        }
        if ($launchMode -eq "custom-script" -and [string]::IsNullOrWhiteSpace([string]$project.startScript)) {
            throw "projects[$index] custom-script requires startScript."
        }

        Assert-PortValue -Name "projects[$index].serverPort" -Value $project.serverPort
    }
}

$repoRoot = Get-RepoRoot
$script:ResolvedMappingPath = Resolve-FromRepo -RepoRoot $repoRoot -Value $MappingFile

Invoke-Check -Name "mapping json" -ScriptBlock {
    if (-not (Test-Path -LiteralPath $script:ResolvedMappingPath)) {
        throw "Mapping file not found: $script:ResolvedMappingPath"
    }

    $raw = [System.IO.File]::ReadAllText($script:ResolvedMappingPath, [System.Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "Mapping file is empty."
    }

    $script:Mapping = $raw | ConvertFrom-Json
    $projectCount = @($script:Mapping.projects).Count
    return "projects=$projectCount"
}

$requiredFiles = @(
    "server\DashboardBridge.java",
    "server\DashboardJsonCache.java",
    "server\DashboardScriptRunner.java",
    "server\DashboardProjectLifecycle.java",
    "server\DashboardHttpResponder.java",
    "server\DashboardMultipartParser.java",
    "server\DetachedProcessLauncher.java",
    "server\run-dashboard.ps1",
    "scripts\api-helper.ps1",
    "scripts\process-utils.ps1",
    "scripts\lib\common.ps1",
    "scripts\lib\mapping-store.ps1",
    "scripts\lib\runtime-state.ps1",
    "scripts\lib\runtime-snapshot.ps1",
    "scripts\lib\config-store.ps1",
    "scripts\lib\project-import.ps1",
    "scripts\lib\logs-store.ps1",
    "scripts\start-project.ps1",
    "scripts\stop-project.ps1",
    "scripts\test-import-modes.ps1",
    "frontend\assets\js\dashboard-common.js",
    "frontend\assets\js\dashboard.js",
    "frontend\assets\js\config-editor.js"
)

Invoke-Check -Name "required files" -ScriptBlock {
    $missing = @()
    foreach ($relativePath in $requiredFiles) {
        $resolvedPath = Join-Path $repoRoot $relativePath
        if (-not (Test-Path -LiteralPath $resolvedPath)) {
            $missing += $relativePath
        }
    }

    if ($missing.Count -gt 0) {
        throw "Missing: $([string]::Join(', ', $missing))"
    }

    return "all present"
}

Invoke-Check -Name "edge mapping fixture" -ScriptBlock {
    $fixtureFile = Get-ChildItem -LiteralPath $repoRoot -Recurse -File -Filter "project-mapping.edge-cases.json" -ErrorAction SilentlyContinue |
        Where-Object { $_.DirectoryName -match "fixtures$" } |
        Select-Object -First 1
    $fixturePath = if ($fixtureFile) { $fixtureFile.FullName } else { Join-Path $repoRoot "project-mapping.edge-cases.json" }
    if (-not (Test-Path -LiteralPath $fixturePath)) {
        throw "Fixture not found: $fixturePath"
    }

    $fixture = [System.IO.File]::ReadAllText($fixturePath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    Assert-MappingSchema -Mapping $fixture -SourceName $fixturePath
    return "projects=$(@($fixture.projects).Count)"
}

$powerShellFiles = @(
    "server\run-dashboard.ps1",
    "scripts\api-helper.ps1",
    "scripts\process-utils.ps1",
    "scripts\lib\common.ps1",
    "scripts\lib\mapping-store.ps1",
    "scripts\lib\runtime-state.ps1",
    "scripts\lib\runtime-snapshot.ps1",
    "scripts\lib\config-store.ps1",
    "scripts\lib\project-import.ps1",
    "scripts\lib\logs-store.ps1",
    "scripts\start-project.ps1",
    "scripts\stop-project.ps1",
    "scripts\smoke-test.ps1",
    "scripts\test-import-modes.ps1"
)

foreach ($relativePath in $powerShellFiles) {
    Invoke-Check -Name "ps parse $relativePath" -ScriptBlock {
        Test-PowerShellParse -Path (Join-Path $repoRoot $relativePath)
        return "ok"
    }
}

Invoke-Check -Name "project import modes" -ScriptBlock {
    $testScript = Join-Path $repoRoot "scripts\test-import-modes.ps1"
    $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $testScript 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw (($output | Out-String).Trim())
    }
    return (($output | Out-String).Trim())
}

Invoke-Check -Name "startup self-check" -ScriptBlock {
    $scriptPath = Join-Path $repoRoot "server\run-dashboard.ps1"
    $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $scriptPath -NoBrowser -SelfCheck -MappingFile $MappingFile 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw (($output | Out-String).Trim())
    }

    return "ok"
}

$nodeCommand = Get-Command node -ErrorAction SilentlyContinue | Select-Object -First 1
if ($nodeCommand) {
    foreach ($relativePath in @("frontend\assets\js\dashboard-common.js", "frontend\assets\js\dashboard.js", "frontend\assets\js\config-editor.js")) {
        Invoke-Check -Name "node check $relativePath" -ScriptBlock {
            $resolvedPath = Join-Path $repoRoot $relativePath
            $output = & $nodeCommand.Source --check $resolvedPath 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw (($output | Out-String).Trim())
            }
            return "ok"
        }
    }
}
else {
    Add-CheckResult -Name "node check frontend js" -Status "SKIP" -Detail "node was not found"
}

Invoke-Check -Name "api projects" -ScriptBlock {
    $output = Invoke-ApiHelper -Arguments @("-Action", "projects", "-MappingFile", $MappingFile)
    $payload = $output | ConvertFrom-Json
    if ($payload.ok -ne $true) {
        throw "projects response ok=false"
    }
    return "projects=$(@($payload.projects).Count)"
}

Invoke-Check -Name "api system-snapshot" -ScriptBlock {
    $output = Invoke-ApiHelper -Arguments @("-Action", "system-snapshot", "-MappingFile", $MappingFile)
    $payload = $output | ConvertFrom-Json
    if ($payload.ok -ne $true) {
        throw "system-snapshot response ok=false"
    }
    return "runtime=$(@($payload.runtime.items).Count), ports=$(@($payload.ports.items).Count)"
}

if ($null -ne $script:Mapping) {
    $targetProjectKey = $ProjectKey
    if ([string]::IsNullOrWhiteSpace($targetProjectKey)) {
        $firstProject = @($script:Mapping.projects) | Select-Object -First 1
        if ($firstProject) {
            $targetProjectKey = [string]$firstProject.projectKey
        }
    }

    if ([string]::IsNullOrWhiteSpace($targetProjectKey)) {
        Add-CheckResult -Name "api project-config" -Status "SKIP" -Detail "no project in mapping"
    }
    else {
        Invoke-Check -Name "api project-config" -ScriptBlock {
            $output = Invoke-ApiHelper -Arguments @("-Action", "project-config", "-ProjectKey", $targetProjectKey, "-MappingFile", $MappingFile)
            $payload = $output | ConvertFrom-Json
            if ($payload.ok -ne $true) {
                throw "project-config response ok=false"
            }
            return "projectKey=$targetProjectKey"
        }
    }

    $manager = $script:Mapping.manager
    $hostName = if ($null -ne $manager -and -not [string]::IsNullOrWhiteSpace([string]$manager.host)) { [string]$manager.host } else { "127.0.0.1" }
    $managerPort = 18600
    if ($null -ne $manager) {
        [int]::TryParse([string]$manager.port, [ref]$managerPort) | Out-Null
    }
    $healthUrl = "http://{0}:{1}/api/health" -f $hostName, $managerPort

    try {
        $health = Invoke-RestMethod -Uri $healthUrl -Method Get -TimeoutSec $HealthTimeoutSeconds
        if ($null -ne $health -and $health.ok -eq $true) {
            Add-CheckResult -Name "manager health" -Status "PASS" -Detail $healthUrl
        }
        else {
            Add-CheckResult -Name "manager health" -Status "FAIL" -Detail "health response ok=false"
        }
    }
    catch {
        Add-CheckResult -Name "manager health" -Status "SKIP" -Detail "not running or not reachable: $healthUrl"
    }
}
else {
    Add-CheckResult -Name "api project-config" -Status "SKIP" -Detail "mapping parse failed"
    Add-CheckResult -Name "manager health" -Status "SKIP" -Detail "mapping parse failed"
}

Write-Output ""
Write-Output "Dashboard smoke test"
Write-Output "Repo: $repoRoot"
Write-Output ""
$script:Checks | Format-Table -AutoSize | Out-String | Write-Output

if ($script:FailureCount -gt 0) {
    Write-Output "Result: FAIL ($script:FailureCount failed check(s))"
    exit 1
}

Write-Output "Result: PASS"
exit 0
