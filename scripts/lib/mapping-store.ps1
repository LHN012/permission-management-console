# Functions extracted from api-helper.ps1. Dot-source from api-helper.ps1 only.

function Assert-MappingProjectShape {
    param(
        $Project,
        [int]$Index,
        [hashtable]$SeenProjectKeys
    )

    $projectKey = [string](Get-ObjectFieldValue -Object $Project -Name "projectKey")
    if ([string]::IsNullOrWhiteSpace($projectKey)) {
        throw "projects[$Index].projectKey is required."
    }
    if ($projectKey -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
        throw "projects[$Index].projectKey has invalid characters: $projectKey"
    }
    if ($SeenProjectKeys.ContainsKey($projectKey)) {
        throw "Duplicate projectKey in mapping: $projectKey"
    }
    $SeenProjectKeys[$projectKey] = $true

    $displayName = [string](Get-ObjectFieldValue -Object $Project -Name "displayName")
    if ([string]::IsNullOrWhiteSpace($displayName)) {
        throw "projects[$Index].displayName is required."
    }

    foreach ($requiredField in @("logDir")) {
        $value = [string](Get-ObjectFieldValue -Object $Project -Name $requiredField)
        if ([string]::IsNullOrWhiteSpace($value)) {
            throw "projects[$Index].$requiredField is required."
        }
    }

    $launchMode = Get-ProjectLaunchMode -Project $Project
    if ($launchMode -notin @("standard-permission", "standalone-jar", "custom-script")) {
        throw "projects[$Index].launchMode is unsupported: $launchMode"
    }

    if ($launchMode -eq "standard-permission") {
        foreach ($requiredField in @("configFile", "jarFile")) {
            if ([string]::IsNullOrWhiteSpace([string](Get-ObjectFieldValue -Object $Project -Name $requiredField))) {
                throw "projects[$Index].$requiredField is required for standard-permission."
            }
        }
    }
    elseif ($launchMode -eq "standalone-jar") {
        if ([string]::IsNullOrWhiteSpace([string](Get-ObjectFieldValue -Object $Project -Name "jarFile"))) {
            throw "projects[$Index].jarFile is required for standalone-jar."
        }
    }
    elseif ([string]::IsNullOrWhiteSpace([string](Get-ObjectFieldValue -Object $Project -Name "startScript"))) {
        throw "projects[$Index].startScript is required for custom-script."
    }

    $resourceMode = Get-ProjectResourceMode -Project $Project
    if ($resourceMode -notin @("managed", "external", "legacy")) {
        throw "projects[$Index].resourceMode is unsupported: $resourceMode"
    }

    $readinessMode = Get-ProjectReadinessMode -Project $Project
    if ($readinessMode -notin @("port", "process")) {
        throw "projects[$Index].readinessMode is unsupported: $readinessMode"
    }

    Assert-PortValue -Name "projects[$Index].serverPort" -Value (Get-ObjectFieldValue -Object $Project -Name "serverPort")
}

function Get-ProjectLaunchMode {
    param($Project)

    $launchMode = [string](Get-ObjectFieldValue -Object $Project -Name "launchMode")
    if (-not [string]::IsNullOrWhiteSpace($launchMode)) {
        return $launchMode
    }

    $startupMode = [string](Get-ObjectFieldValue -Object $Project -Name "startupMode")
    switch ($startupMode) {
        "direct-jar" { return "standalone-jar" }
        "custom-script" { return "custom-script" }
        default { return "standard-permission" }
    }
}

function Get-ProjectResourceMode {
    param($Project)

    $resourceMode = [string](Get-ObjectFieldValue -Object $Project -Name "resourceMode")
    if (-not [string]::IsNullOrWhiteSpace($resourceMode)) {
        return $resourceMode
    }

    return "legacy"
}

function Get-ProjectReadinessMode {
    param($Project)

    $readinessMode = [string](Get-ObjectFieldValue -Object $Project -Name "readinessMode")
    if (-not [string]::IsNullOrWhiteSpace($readinessMode)) {
        return $readinessMode
    }

    return "port"
}

function Assert-MappingSchema {
    param(
        $Mapping,
        [string]$SourceName = "project-mapping.json"
    )

    if ($null -eq $Mapping) {
        throw "Mapping is empty: $SourceName"
    }

    $manager = Get-ObjectFieldValue -Object $Mapping -Name "manager"
    if ($null -eq $manager) {
        throw "Missing manager section in mapping: $SourceName"
    }

    Assert-PortValue -Name "manager.port" -Value (Get-ObjectFieldValue -Object $manager -Name "port")

    $minJavaVersion = Get-ObjectFieldValue -Object $manager -Name "minJavaVersion"
    if (-not [string]::IsNullOrWhiteSpace([string]$minJavaVersion)) {
        $parsedMinJavaVersion = 0
        if (-not [int]::TryParse([string]$minJavaVersion, [ref]$parsedMinJavaVersion) -or $parsedMinJavaVersion -lt 8) {
            throw "manager.minJavaVersion must be an integer greater than or equal to 8."
        }
    }

    $hasProjectsProperty = $false
    if ($Mapping -is [System.Collections.IDictionary]) {
        $hasProjectsProperty = $Mapping.Contains("projects")
    }
    elseif ($null -ne $Mapping.PSObject.Properties["projects"]) {
        $hasProjectsProperty = $true
    }
    if (-not $hasProjectsProperty) {
        throw "Missing projects array in mapping: $SourceName"
    }
    $projectsValue = Get-ObjectFieldValue -Object $Mapping -Name "projects"

    $seenProjectKeys = @{}
    $projectIndex = 0
    foreach ($project in @($projectsValue)) {
        Assert-MappingProjectShape -Project $project -Index $projectIndex -SeenProjectKeys $seenProjectKeys
        $projectIndex += 1
    }
}

function Invoke-WithMappingWriteLock {
    param(
        [string]$ResolvedMappingPath,
        [scriptblock]$ScriptBlock,
        [int]$TimeoutSeconds = 15
    )

    $lockPath = "$ResolvedMappingPath.lock"
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $stream = $null

    while ($null -eq $stream) {
        try {
            $stream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        }
        catch {
            if ((Get-Date) -ge $deadline) {
                throw "Timed out waiting for mapping write lock: $lockPath"
            }

            Start-Sleep -Milliseconds 150
        }
    }

    try {
        & $ScriptBlock
    }
    finally {
        $stream.Dispose()
        Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
    }
}

function Get-ManagerConfig {
    param($Mapping)

    $manager = $Mapping.manager
    $managerPort = 18600
    if ($null -ne $manager) {
        [int]::TryParse([string]$manager.port, [ref]$managerPort) | Out-Null
    }

    return [ordered]@{
        host = if ($null -ne $manager -and -not [string]::IsNullOrWhiteSpace([string]$manager.host)) { [string]$manager.host } else { "127.0.0.1" }
        port = $managerPort
        frontendDir = if ($null -ne $manager -and -not [string]::IsNullOrWhiteSpace([string]$manager.frontendDir)) { [string]$manager.frontendDir } else { "frontend" }
        configRoot = if ($null -ne $manager -and -not [string]::IsNullOrWhiteSpace([string]$manager.configRoot)) { [string]$manager.configRoot } else { "external-configs" }
        jarRoot = if ($null -ne $manager -and -not [string]::IsNullOrWhiteSpace([string]$manager.jarRoot)) { [string]$manager.jarRoot } else { "jars" }
        logRoot = if ($null -ne $manager -and -not [string]::IsNullOrWhiteSpace([string]$manager.logRoot)) { [string]$manager.logRoot } else { "logs" }
        scriptRoot = if ($null -ne $manager -and -not [string]::IsNullOrWhiteSpace([string]$manager.scriptRoot)) { [string]$manager.scriptRoot } else { "project-scripts" }
        javaPath = if ($null -ne $manager -and -not [string]::IsNullOrWhiteSpace([string]$manager.javaPath)) { [string]$manager.javaPath } else { "" }
        minJavaVersion = if ($null -ne $manager -and -not [string]::IsNullOrWhiteSpace([string]$manager.minJavaVersion)) { [int]$manager.minJavaVersion } else { 14 }
    }
}

function Get-MappingOrThrow {
    param([string]$ResolvedMappingPath)

    if (-not (Test-Path -LiteralPath $ResolvedMappingPath)) {
        throw "Mapping file not found: $ResolvedMappingPath"
    }

    $raw = Read-TextUtf8 -Path $ResolvedMappingPath
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "Mapping file is empty: $ResolvedMappingPath"
    }

    $mapping = $raw | ConvertFrom-Json
    Assert-MappingSchema -Mapping $mapping -SourceName $ResolvedMappingPath
    $script:LoadedMappingContentHash = Get-StringSha256 -Text $raw
    return $mapping
}

function Get-ProjectOrThrow {
    param(
        [array]$Projects,
        [string]$ProjectKey
    )

    if ([string]::IsNullOrWhiteSpace($ProjectKey)) {
        throw "Missing required argument: ProjectKey"
    }

    $selected = @($Projects | Where-Object { $_.projectKey -eq $ProjectKey })
    if ($selected.Count -eq 0) {
        throw "Project key not found: $ProjectKey"
    }

    return $selected[0]
}

function Get-ResolvedProject {
    param(
        $Project,
        [string]$RepoRoot
    )

    $launchMode = Get-ProjectLaunchMode -Project $Project
    $startupCommand = ""
    if ($launchMode -eq "standard-permission") {
        $startupCommand = "java -jar $($Project.jarFile) --spring.config.location=$($Project.configFile)"
    }
    elseif ($launchMode -eq "standalone-jar") {
        $startupCommand = "java -jar $($Project.jarFile)"
    }
    elseif ($launchMode -eq "custom-script") {
        $startupCommand = [string]$Project.startScript
    }

    return [ordered]@{
        projectKey = [string]$Project.projectKey
        displayName = [string]$Project.displayName
        configDir = [string]$Project.configDir
        configFile = [string]$Project.configFile
        jarDir = [string]$Project.jarDir
        jarFile = [string]$Project.jarFile
        logDir = [string]$Project.logDir
        javaPath = [string]$Project.javaPath
        workDir = [string]$Project.workDir
        serverPort = [int]$Project.serverPort
        startupMode = if ([string]::IsNullOrWhiteSpace([string]$Project.startupMode)) { $launchMode } else { [string]$Project.startupMode }
        launchMode = $launchMode
        resourceMode = Get-ProjectResourceMode -Project $Project
        readinessMode = Get-ProjectReadinessMode -Project $Project
        startScript = [string]$Project.startScript
        stopScript = [string]$Project.stopScript
        resolvedConfigFile = Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$Project.configFile)
        resolvedJarFile = Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$Project.jarFile)
        resolvedStartScript = Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$Project.startScript)
        resolvedStopScript = Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$Project.stopScript)
        resolvedLogDir = Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$Project.logDir)
        resolvedWorkDir = Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$Project.workDir)
        startupCommand = $startupCommand
    }
}

function Get-ResolvedProjectConfigDirectory {
    param(
        $Project,
        [string]$RepoRoot
    )

    if (-not [string]::IsNullOrWhiteSpace([string]$Project.configDir)) {
        return Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$Project.configDir)
    }

    if (-not [string]::IsNullOrWhiteSpace([string]$Project.configFile)) {
        return Split-Path -Parent (Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$Project.configFile))
    }

    return ""
}

function Get-ProjectMappingObject {
    param($Project)

    return [ordered]@{
        projectKey = [string]$Project.projectKey
        displayName = [string]$Project.displayName
        configDir = [string]$Project.configDir
        configFile = [string]$Project.configFile
        jarDir = [string]$Project.jarDir
        jarFile = [string]$Project.jarFile
        logDir = [string]$Project.logDir
        javaPath = [string]$Project.javaPath
        workDir = [string]$Project.workDir
        serverPort = [int]$Project.serverPort
        startupMode = if ([string]::IsNullOrWhiteSpace([string]$Project.startupMode)) { Get-ProjectLaunchMode -Project $Project } else { [string]$Project.startupMode }
        launchMode = Get-ProjectLaunchMode -Project $Project
        resourceMode = Get-ProjectResourceMode -Project $Project
        readinessMode = Get-ProjectReadinessMode -Project $Project
        startScript = [string]$Project.startScript
        stopScript = [string]$Project.stopScript
    }
}

function Write-MappingFile {
    param(
        [string]$ResolvedMappingPath,
        $Mapping,
        [array]$Projects
    )

    $manager = Get-ManagerConfig -Mapping $Mapping
    $version = 3
    [int]::TryParse([string]$Mapping.version, [ref]$version) | Out-Null
    if ($version -lt 3) {
        $version = 3
    }

    $payload = [ordered]@{
        version = $version
        manager = [ordered]@{
            host = $manager.host
            port = $manager.port
            frontendDir = $manager.frontendDir
            configRoot = $manager.configRoot
            jarRoot = $manager.jarRoot
            logRoot = $manager.logRoot
            scriptRoot = $manager.scriptRoot
            javaPath = $manager.javaPath
            minJavaVersion = $manager.minJavaVersion
        }
        projects = @($Projects | ForEach-Object { Get-ProjectMappingObject -Project $_ })
    }

    Assert-MappingSchema -Mapping $payload -SourceName "updated mapping"
    $content = $payload | ConvertTo-Json -Depth 10

    Invoke-WithMappingWriteLock -ResolvedMappingPath $ResolvedMappingPath -ScriptBlock {
        if (-not [string]::IsNullOrWhiteSpace($script:LoadedMappingContentHash) -and (Test-Path -LiteralPath $ResolvedMappingPath)) {
            $currentRaw = Read-TextUtf8 -Path $ResolvedMappingPath
            $currentHash = Get-StringSha256 -Text $currentRaw
            if ($currentHash -ne $script:LoadedMappingContentHash) {
                throw "project-mapping.json changed while this operation was running. Please refresh and retry."
            }
        }

        Write-TextUtf8NoBom -Path $ResolvedMappingPath -Content $content
        $script:LoadedMappingContentHash = Get-StringSha256 -Text $content
    }
}

function Assert-NewProjectArguments {
    param(
        [array]$Projects,
        [string]$ProjectKey,
        [string]$DisplayName,
        [int]$ServerPort
    )

    if ([string]::IsNullOrWhiteSpace($ProjectKey)) {
        throw "Missing required argument: NewProjectKey"
    }
    if ([string]::IsNullOrWhiteSpace($DisplayName)) {
        throw "Missing required argument: NewDisplayName"
    }
    if ($ProjectKey -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
        throw "NewProjectKey must contain only letters, numbers, dot, underscore or hyphen."
    }
    if ($ServerPort -le 0 -or $ServerPort -gt 65535) {
        throw "NewServerPort must be between 1 and 65535."
    }
    if (@($Projects | Where-Object { $_.projectKey -eq $ProjectKey }).Count -gt 0) {
        throw "Project key already exists: $ProjectKey"
    }
}

function Assert-ExistingProjectPortArguments {
    param(
        [array]$Projects,
        [string]$ProjectKey,
        [int]$ServerPort
    )

    if ($ServerPort -le 0 -or $ServerPort -gt 65535) {
        throw "Server port must be between 1 and 65535."
    }
}
