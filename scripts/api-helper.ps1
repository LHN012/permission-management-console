param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("projects", "runtime", "ports", "system-snapshot", "validate", "assert-valid", "project-config", "project-artifacts", "save-basic-config", "save-raw-config", "logs", "jars", "copy-project", "import-project", "import-jar", "delete-jar", "save-project-jar", "save-project-detail", "clear-logs", "clear-all-logs", "delete-project", "close-port-process")]
    [string]$Action,

    [string]$ProjectKey,

    [string]$NewProjectKey,

    [string]$NewDisplayName,

    [string]$MappingFile = "project-mapping.json",

    [string]$ContentFile,

    [string]$ConfigFileName,

    [string]$DbType,

    [string]$DbUrl,

    [string]$DbUsername,

    [string]$DbPassword,

    [string]$DbSalt,

    [string]$JarSourceFile,

    [string]$JarTargetFileName,

    [string]$LaunchMode,

    [string]$ResourceMode,

    [string]$ReadinessMode,

    [string]$StartScriptSourceFile,

    [string]$StartScriptTargetFileName,

    [string]$StopScriptSourceFile,

    [string]$StopScriptTargetFileName,

    [string]$StartScriptPath,

    [string]$StopScriptPath,

    [string]$ConfigExternalPath,

    [int]$NewServerPort,

    [int]$TargetPid,

    [int]$Port,

    [string]$ProcessName,

    [int]$Tail = 120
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
$script:LoadedMappingContentHash = ""
. (Join-Path $PSScriptRoot "process-utils.ps1")
. (Join-Path $PSScriptRoot "lib\common.ps1")
. (Join-Path $PSScriptRoot "lib\mapping-store.ps1")
. (Join-Path $PSScriptRoot "lib\runtime-state.ps1")
. (Join-Path $PSScriptRoot "lib\runtime-snapshot.ps1")
. (Join-Path $PSScriptRoot "lib\config-store.ps1")
. (Join-Path $PSScriptRoot "lib\project-import.ps1")
. (Join-Path $PSScriptRoot "lib\logs-store.ps1")

$repoRoot = Get-RepoRoot
$resolvedMappingPath = Resolve-FromRepo -RepoRoot $repoRoot -Value $MappingFile
$mapping = Get-MappingOrThrow -ResolvedMappingPath $resolvedMappingPath
$projects = @($mapping.projects)

switch ($Action) {
    "projects" {
        $projectItems = @()
        foreach ($project in $projects) {
            $projectItems += ,(Get-ResolvedProject -Project $project -RepoRoot $repoRoot)
        }

        [ordered]@{
            ok = $true
            manager = $mapping.manager
            projects = $projectItems
            updatedAt = (Get-Date).ToString("s")
        } | ConvertTo-Json -Depth 10
    }
    "runtime" {
        [ordered]@{
            ok = $true
            items = @((Get-RuntimeItems -Projects $projects -RepoRoot $repoRoot))
            updatedAt = (Get-Date).ToString("s")
        } | ConvertTo-Json -Depth 10
    }
    "ports" {
        $items = Get-PortItems
        [ordered]@{
            ok = $true
            items = @($items)
            javaCount = @($items | Where-Object { $_.type -eq "Java" }).Count
            vueCount = @($items | Where-Object { $_.type -eq "VUE" }).Count
            pythonCount = @($items | Where-Object { $_.type -eq "Python" }).Count
            total = @($items).Count
            updatedAt = (Get-Date).ToString("s")
        } | ConvertTo-Json -Depth 10
    }
    "close-port-process" {
        if ($TargetPid -le 0) {
            throw "Invalid process id."
        }
        if ($Port -le 0 -or $Port -gt 65535) {
            throw "Invalid port."
        }
        if ($TargetPid -eq $PID) {
            throw "Refuse to close the current dashboard bridge process."
        }

        $process = Get-Process -Id $TargetPid -ErrorAction SilentlyContinue
        if (-not $process) {
            throw "Process not found: $TargetPid"
        }
        if (-not [string]::IsNullOrWhiteSpace($ProcessName) -and $process.ProcessName -ine ([System.IO.Path]::GetFileNameWithoutExtension($ProcessName))) {
            throw "Process changed before closing. Expected $ProcessName, actual $($process.ProcessName)."
        }

        $listener = @(Get-PmListeningConnections | Where-Object {
            [int]$_.OwningProcess -eq $TargetPid -and [int]$_.LocalPort -eq $Port
        })
        if ($listener.Count -eq 0) {
            throw "Process $TargetPid is no longer listening on port $Port."
        }

        Stop-Process -Id $TargetPid -Force -ErrorAction Stop
        Start-Sleep -Milliseconds 300

        $stillRunning = Get-Process -Id $TargetPid -ErrorAction SilentlyContinue
        [ordered]@{
            ok = $true
            pid = $TargetPid
            port = $Port
            process = [string]$process.ProcessName
            closed = ($null -eq $stillRunning)
            message = "Closed process PID $TargetPid on port $Port."
            updatedAt = (Get-Date).ToString("s")
        } | ConvertTo-Json -Depth 6
    }
    "system-snapshot" {
        (Get-SystemSnapshot -Projects $projects -RepoRoot $repoRoot) | ConvertTo-Json -Depth 10
    }
    "jars" {
        $items = Get-AvailableJarItems -RepoRoot $repoRoot -Mapping $mapping
        [ordered]@{
            ok = $true
            items = @($items)
            updatedAt = (Get-Date).ToString("s")
        } | ConvertTo-Json -Depth 10
    }
    "validate" {
        $selected = @($projects)
        if (-not [string]::IsNullOrWhiteSpace($ProjectKey)) {
            $selected = @($projects | Where-Object { $_.projectKey -eq $ProjectKey })
            if ($selected.Count -eq 0) {
                throw "Project key not found: $ProjectKey"
            }
        }

        $items = @()
        foreach ($project in $selected) {
            $resolved = Get-ResolvedProject -Project $project -RepoRoot $repoRoot
            $javaPath = [string]$project.javaPath
            $javaExists = $true
            if (-not [string]::IsNullOrWhiteSpace($javaPath) -and [System.IO.Path]::IsPathRooted($javaPath)) {
                $javaExists = Test-Path -LiteralPath (Resolve-FromRepo -RepoRoot $repoRoot -Value $javaPath)
            }

            $launchMode = Get-ProjectLaunchMode -Project $project
            $requiresJar = $launchMode -in @("standard-permission", "standalone-jar")
            $requiresConfig = $launchMode -eq "standard-permission"
            $requiresStartScript = $launchMode -eq "custom-script"
            $checks = [ordered]@{
                jarFile = (-not $requiresJar) -or (Test-Path -LiteralPath $resolved.resolvedJarFile -PathType Leaf)
                configFile = (-not $requiresConfig) -or (Test-Path -LiteralPath $resolved.resolvedConfigFile -PathType Leaf)
                startScript = (-not $requiresStartScript) -or (Test-Path -LiteralPath $resolved.resolvedStartScript -PathType Leaf)
                logDir = Test-Path -LiteralPath $resolved.resolvedLogDir
                workDir = Test-Path -LiteralPath $resolved.resolvedWorkDir
                javaPath = ($launchMode -eq "custom-script") -or $javaExists
            }

            $items += ,([ordered]@{
                projectKey = $resolved.projectKey
                launchMode = $launchMode
                ok = ($checks.jarFile -and $checks.configFile -and $checks.startScript -and $checks.logDir -and $checks.workDir -and $checks.javaPath)
                checks = $checks
            })
        }

        [ordered]@{
            ok = $true
            items = @($items)
            updatedAt = (Get-Date).ToString("s")
        } | ConvertTo-Json -Depth 10
    }
    "assert-valid" {
        $project = Get-ProjectOrThrow -Projects $projects -ProjectKey $ProjectKey
        $resolved = Get-ResolvedProject -Project $project -RepoRoot $repoRoot
        $javaPath = [string]$project.javaPath
        $javaExists = $true
        if (-not [string]::IsNullOrWhiteSpace($javaPath) -and [System.IO.Path]::IsPathRooted($javaPath)) {
            $javaExists = Test-Path -LiteralPath (Resolve-FromRepo -RepoRoot $repoRoot -Value $javaPath)
        }

        $launchMode = Get-ProjectLaunchMode -Project $project
        $requiresJar = $launchMode -in @("standard-permission", "standalone-jar")
        $requiresConfig = $launchMode -eq "standard-permission"
        $requiresStartScript = $launchMode -eq "custom-script"
        $checks = [ordered]@{
            jarFile = (-not $requiresJar) -or (Test-Path -LiteralPath $resolved.resolvedJarFile -PathType Leaf)
            configFile = (-not $requiresConfig) -or (Test-Path -LiteralPath $resolved.resolvedConfigFile -PathType Leaf)
            startScript = (-not $requiresStartScript) -or (Test-Path -LiteralPath $resolved.resolvedStartScript -PathType Leaf)
            logDir = Test-Path -LiteralPath $resolved.resolvedLogDir
            workDir = Test-Path -LiteralPath $resolved.resolvedWorkDir
            javaPath = ($launchMode -eq "custom-script") -or $javaExists
        }

        if (-not ($checks.jarFile -and $checks.configFile -and $checks.startScript -and $checks.logDir -and $checks.workDir -and $checks.javaPath)) {
            throw "Project validation failed: $ProjectKey"
        }

        [ordered]@{
            ok = $true
            projectKey = $ProjectKey
            checks = $checks
            updatedAt = (Get-Date).ToString("s")
        } | ConvertTo-Json -Depth 10
    }
    "project-config" {
        $project = Get-ProjectOrThrow -Projects $projects -ProjectKey $ProjectKey
        (Get-ProjectConfigInfo -Project $project -RepoRoot $repoRoot) | ConvertTo-Json -Depth 10
    }
    "project-artifacts" {
        $project = Get-ProjectOrThrow -Projects $projects -ProjectKey $ProjectKey
        (Get-ProjectArtifacts -Project $project -RepoRoot $repoRoot -Tail $Tail) | ConvertTo-Json -Depth 10
    }
    "save-basic-config" {
        $project = Get-ProjectOrThrow -Projects $projects -ProjectKey $ProjectKey
        (Save-BasicProjectConfig -Project $project -RepoRoot $repoRoot -DbType $DbType -DbUrl $DbUrl -DbUsername $DbUsername -DbPassword $DbPassword -DbSalt $DbSalt) | ConvertTo-Json -Depth 10
    }
    "save-raw-config" {
        $project = Get-ProjectOrThrow -Projects $projects -ProjectKey $ProjectKey
        (Save-RawProjectConfig -Project $project -RepoRoot $repoRoot -ContentFile $ContentFile) | ConvertTo-Json -Depth 10
    }
    "logs" {
        $project = Get-ProjectOrThrow -Projects $projects -ProjectKey $ProjectKey
        (Get-ProjectLogs -Project $project -RepoRoot $repoRoot -Tail $Tail) | ConvertTo-Json -Depth 10
    }
    "copy-project" {
        $project = Get-ProjectOrThrow -Projects $projects -ProjectKey $ProjectKey
        (Copy-ProjectDefinition -Mapping $mapping -Projects $projects -SourceProject $project -RepoRoot $repoRoot -ResolvedMappingPath $resolvedMappingPath -NewProjectKey $NewProjectKey -NewDisplayName $NewDisplayName -NewServerPort $NewServerPort -JarSourceFile $JarSourceFile) | ConvertTo-Json -Depth 10
    }
    "import-project" {
        (Import-ProjectDefinition -Mapping $mapping -Projects $projects -RepoRoot $repoRoot -ResolvedMappingPath $resolvedMappingPath -NewProjectKey $NewProjectKey -NewDisplayName $NewDisplayName -NewServerPort $NewServerPort -JarSourceFile $JarSourceFile -JarTargetFileName $JarTargetFileName -ContentFile $ContentFile -ConfigFileName $ConfigFileName -LaunchMode $LaunchMode -ResourceMode $ResourceMode -ReadinessMode $ReadinessMode -StartScriptSourceFile $StartScriptSourceFile -StartScriptTargetFileName $StartScriptTargetFileName -StopScriptSourceFile $StopScriptSourceFile -StopScriptTargetFileName $StopScriptTargetFileName -StartScriptPath $StartScriptPath -StopScriptPath $StopScriptPath -ConfigExternalPath $ConfigExternalPath) | ConvertTo-Json -Depth 10
    }
    "import-jar" {
        (Import-JarAsset -RepoRoot $repoRoot -Mapping $mapping -JarSourceFile $JarSourceFile -JarTargetFileName $JarTargetFileName) | ConvertTo-Json -Depth 10
    }
    "delete-jar" {
        (Remove-JarAsset -RepoRoot $repoRoot -Mapping $mapping -Projects $projects -JarSourceFile $JarSourceFile) | ConvertTo-Json -Depth 10
    }
    "save-project-detail" {
        $project = Get-ProjectOrThrow -Projects $projects -ProjectKey $ProjectKey
        (Save-ProjectDetail -Mapping $mapping -Projects $projects -Project $project -RepoRoot $repoRoot -ResolvedMappingPath $resolvedMappingPath -JarSourceFile $JarSourceFile -NewServerPort $NewServerPort) | ConvertTo-Json -Depth 10
    }
    "save-project-jar" {
        $project = Get-ProjectOrThrow -Projects $projects -ProjectKey $ProjectKey
        (Save-ProjectJarSelection -Mapping $mapping -Projects $projects -Project $project -RepoRoot $repoRoot -ResolvedMappingPath $resolvedMappingPath -JarSourceFile $JarSourceFile) | ConvertTo-Json -Depth 10
    }
    "clear-logs" {
        $project = Get-ProjectOrThrow -Projects $projects -ProjectKey $ProjectKey
        (Clear-ProjectLogs -Project $project -RepoRoot $repoRoot) | ConvertTo-Json -Depth 10
    }
    "clear-all-logs" {
        (Clear-AllProjectLogs -Projects $projects -RepoRoot $repoRoot) | ConvertTo-Json -Depth 10
    }
    "delete-project" {
        $project = Get-ProjectOrThrow -Projects $projects -ProjectKey $ProjectKey
        (Delete-ProjectDefinition -Mapping $mapping -Projects $projects -Project $project -RepoRoot $repoRoot -ResolvedMappingPath $resolvedMappingPath) | ConvertTo-Json -Depth 10
    }
}
