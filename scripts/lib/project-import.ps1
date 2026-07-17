# Functions extracted from api-helper.ps1. Dot-source from api-helper.ps1 only.

function Get-AvailableJarItems {
    param(
        [string]$RepoRoot,
        $Mapping
    )

    $manager = Get-ManagerConfig -Mapping $Mapping
    $resolvedJarRoot = Resolve-FromRepo -RepoRoot $RepoRoot -Value $manager.jarRoot
    if (-not (Test-Path -LiteralPath $resolvedJarRoot)) {
        return @()
    }

    $items = @()
    foreach ($file in @(Get-ChildItem -LiteralPath $resolvedJarRoot -Recurse -File -Filter "*.jar" | Sort-Object FullName)) {
        $relativePath = [System.Uri]::UnescapeDataString(
            (New-Object System.Uri(($RepoRoot.TrimEnd('\') + "\"))).MakeRelativeUri((New-Object System.Uri($file.FullName))).ToString()
        ).Replace('\', '/')

        $items += ,([ordered]@{
            relativePath = $relativePath
            fileName = $file.Name
            directory = Split-Path -Path $relativePath -Parent
            fullPath = $file.FullName
        })
    }

    return $items
}

function Resolve-SelectedJar {
    param(
        [string]$RepoRoot,
        [string]$JarSource
    )

    if ([string]::IsNullOrWhiteSpace($JarSource)) {
        throw "Missing required argument: JarSourceFile"
    }

    $resolvedJar = Resolve-FromRepo -RepoRoot $RepoRoot -Value $JarSource
    if (-not (Test-Path -LiteralPath $resolvedJar)) {
        throw "Selected jar file not found: $resolvedJar"
    }

    return $resolvedJar
}

function Ensure-ConfigServerPort {
    param(
        [string]$ConfigPath,
        [int]$ServerPort
    )

    $document = Read-PropertiesDocument -Path $ConfigPath
    $lines = Set-PropertyValue -Lines @($document.lines) -Key "server.port" -Value ([string]$ServerPort)
    Write-TextUtf8NoBom -Path $ConfigPath -Content ([string]::Join("`r`n", $lines))
}

function Copy-JarToProjectFolder {
    param(
        [string]$RepoRoot,
        $Mapping,
        [string]$TargetProjectKey,
        [string]$JarSourceFile,
        [string]$JarTargetFileName
    )

    $manager = Get-ManagerConfig -Mapping $Mapping
    $resolvedSourceJar = Resolve-SelectedJar -RepoRoot $RepoRoot -JarSource $JarSourceFile
    $targetJarDir = Join-RelativePath -Left $manager.jarRoot -Right $TargetProjectKey
    $resolvedTargetJarDir = Resolve-FromRepo -RepoRoot $RepoRoot -Value $targetJarDir
    $targetJarFileName = Get-SafeConfigFileName -PreferredName $JarTargetFileName -FallbackName ([System.IO.Path]::GetFileName($resolvedSourceJar))
    $resolvedTargetJarFile = Join-Path $resolvedTargetJarDir $targetJarFileName

    New-Item -ItemType Directory -Path $resolvedTargetJarDir -Force | Out-Null
    if ([System.IO.Path]::GetFullPath($resolvedSourceJar) -ne [System.IO.Path]::GetFullPath($resolvedTargetJarFile)) {
        Copy-Item -LiteralPath $resolvedSourceJar -Destination $resolvedTargetJarFile -Force
    }

    return [ordered]@{
        jarDir = $targetJarDir
        jarFile = Join-RelativePath -Left $targetJarDir -Right $targetJarFileName
    }
}

function Find-ExistingJarReferenceByFileName {
    param(
        [string]$RepoRoot,
        $Mapping,
        [string]$JarFileName
    )

    $expectedName = Get-SafeConfigFileName -PreferredName $JarFileName -FallbackName ""
    if ([string]::IsNullOrWhiteSpace($expectedName)) {
        return $null
    }

    foreach ($item in @(Get-AvailableJarItems -RepoRoot $RepoRoot -Mapping $Mapping)) {
        if ([string]::Equals([string]$item.fileName, $expectedName, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $item
        }
    }

    return $null
}

function Resolve-ImportedJarReference {
    param(
        [string]$RepoRoot,
        $Mapping,
        [string]$TargetProjectKey,
        [string]$JarSourceFile,
        [string]$JarTargetFileName
    )

    $manager = Get-ManagerConfig -Mapping $Mapping
    $resolvedJarRoot = Resolve-FromRepo -RepoRoot $RepoRoot -Value $manager.jarRoot
    $resolvedSourceJar = Resolve-SelectedJar -RepoRoot $RepoRoot -JarSource $JarSourceFile

    if (Test-PathUnderBase -BasePath $resolvedJarRoot -TargetPath $resolvedSourceJar) {
        return Get-SelectedJarReference -RepoRoot $RepoRoot -JarSourceFile $JarSourceFile
    }

    $existingJar = Find-ExistingJarReferenceByFileName -RepoRoot $RepoRoot -Mapping $Mapping -JarFileName $JarTargetFileName
    if ($null -ne $existingJar -and -not [string]::IsNullOrWhiteSpace([string]$existingJar.relativePath)) {
        return Get-SelectedJarReference -RepoRoot $RepoRoot -JarSourceFile ([string]$existingJar.relativePath)
    }

    return Copy-JarToProjectFolder `
        -RepoRoot $RepoRoot `
        -Mapping $Mapping `
        -TargetProjectKey $TargetProjectKey `
        -JarSourceFile $JarSourceFile `
        -JarTargetFileName $JarTargetFileName
}

function Get-SelectedJarReference {
    param(
        [string]$RepoRoot,
        [string]$JarSourceFile
    )

    $resolvedJar = Resolve-SelectedJar -RepoRoot $RepoRoot -JarSource $JarSourceFile
    $repoUri = New-Object System.Uri(($RepoRoot.TrimEnd('\') + "\"))
    $jarUri = New-Object System.Uri($resolvedJar)
    $relativeJarFile = [System.Uri]::UnescapeDataString($repoUri.MakeRelativeUri($jarUri).ToString()).Replace('\', '/')

    return [ordered]@{
        jarDir = (Split-Path -Path $relativeJarFile -Parent) -replace '\\', '/'
        jarFile = $relativeJarFile
    }
}

function Import-JarAsset {
    param(
        [string]$RepoRoot,
        $Mapping,
        [string]$JarSourceFile,
        [string]$JarTargetFileName
    )

    $manager = Get-ManagerConfig -Mapping $Mapping
    $resolvedSourceJar = Resolve-SelectedJar -RepoRoot $RepoRoot -JarSource $JarSourceFile
    $relativeImportDir = Join-RelativePath -Left $manager.jarRoot -Right "imported"
    $resolvedImportDir = Resolve-FromRepo -RepoRoot $RepoRoot -Value $relativeImportDir
    $targetFileName = Get-SafeConfigFileName -PreferredName $JarTargetFileName -FallbackName ([System.IO.Path]::GetFileName($resolvedSourceJar))

    New-Item -ItemType Directory -Path $resolvedImportDir -Force | Out-Null

    $resolvedTargetJarFile = Get-UniqueFilePath -DirectoryPath $resolvedImportDir -PreferredName $targetFileName -FallbackName ([System.IO.Path]::GetFileName($resolvedSourceJar))
    Copy-Item -LiteralPath $resolvedSourceJar -Destination $resolvedTargetJarFile -Force

    $repoUri = New-Object System.Uri(($RepoRoot.TrimEnd('\') + "\"))
    $jarUri = New-Object System.Uri($resolvedTargetJarFile)
    $relativeJarFile = [System.Uri]::UnescapeDataString($repoUri.MakeRelativeUri($jarUri).ToString()).Replace('\', '/')

    return [ordered]@{
        ok = $true
        message = "Jar imported."
        item = [ordered]@{
            relativePath = $relativeJarFile
            fileName = [System.IO.Path]::GetFileName($resolvedTargetJarFile)
            directory = (Split-Path -Path $relativeJarFile -Parent) -replace '\\', '/'
            fullPath = $resolvedTargetJarFile
        }
        updatedAt = (Get-Date).ToString("s")
    }
}

function Remove-JarAsset {
    param(
        [string]$RepoRoot,
        $Mapping,
        [array]$Projects,
        [string]$JarSourceFile
    )

    $manager = Get-ManagerConfig -Mapping $Mapping
    $resolvedJarRoot = Resolve-FromRepo -RepoRoot $RepoRoot -Value $manager.jarRoot
    $resolvedJar = Resolve-SelectedJar -RepoRoot $RepoRoot -JarSource $JarSourceFile
    $resolvedJarFullPath = [System.IO.Path]::GetFullPath($resolvedJar)

    if (-not (Test-PathUnderBase -BasePath $resolvedJarRoot -TargetPath $resolvedJarFullPath)) {
        throw "Refusing to delete jar outside managed jar root: $resolvedJarFullPath"
    }

    if ([System.IO.Path]::GetFullPath($resolvedJarRoot).TrimEnd('\').Equals($resolvedJarFullPath.TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to delete managed jar root directly: $resolvedJarFullPath"
    }

    if (-not [string]::Equals([System.IO.Path]::GetExtension($resolvedJarFullPath), ".jar", [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Only .jar files can be deleted from the jar manager."
    }

    $referencingProjects = @()
    foreach ($project in @($Projects)) {
        $resolvedProject = Get-ResolvedProject -Project $project -RepoRoot $RepoRoot
        $projectJarPath = [System.IO.Path]::GetFullPath([string]$resolvedProject.resolvedJarFile)
        if ([string]::Equals($projectJarPath, $resolvedJarFullPath, [System.StringComparison]::OrdinalIgnoreCase)) {
            $referencingProjects += ,([ordered]@{
                projectKey = [string]$project.projectKey
                displayName = [string]$project.displayName
            })
        }
    }

    if ($referencingProjects.Count -gt 0) {
        $projectLabels = @($referencingProjects | ForEach-Object {
            if ([string]::IsNullOrWhiteSpace([string]$_.displayName)) {
                [string]$_.projectKey
            }
            else {
                "$($_.displayName) ($($_.projectKey))"
            }
        })
        throw "Jar is used by project(s): $([string]::Join(', ', $projectLabels)). Switch those projects to another Jar before deleting."
    }

    $repoUri = New-Object System.Uri(($RepoRoot.TrimEnd('\') + "\"))
    $jarUri = New-Object System.Uri($resolvedJarFullPath)
    $relativeJarFile = [System.Uri]::UnescapeDataString($repoUri.MakeRelativeUri($jarUri).ToString()).Replace('\', '/')

    Remove-Item -LiteralPath $resolvedJarFullPath -Force

    return [ordered]@{
        ok = $true
        message = "Jar deleted."
        item = [ordered]@{
            relativePath = $relativeJarFile
            fileName = [System.IO.Path]::GetFileName($resolvedJarFullPath)
            directory = (Split-Path -Path $relativeJarFile -Parent) -replace '\\', '/'
            fullPath = $resolvedJarFullPath
        }
        deletedAt = (Get-Date).ToString("s")
    }
}

function New-ProjectEntry {
    param(
        $Mapping,
        [string]$ProjectKey,
        [string]$DisplayName,
        [string]$ConfigFileName,
        [string]$JarDir,
        [string]$JarFile,
        [int]$ServerPort,
        [string]$JavaPath,
        [string]$WorkDir,
        [string]$StartupMode
    )

    $manager = Get-ManagerConfig -Mapping $Mapping
    $configDir = Join-RelativePath -Left $manager.configRoot -Right $ProjectKey
    $logDir = Join-RelativePath -Left $manager.logRoot -Right $ProjectKey

    return [ordered]@{
        projectKey = $ProjectKey
        displayName = $DisplayName
        configDir = $configDir
        configFile = Join-RelativePath -Left $configDir -Right $ConfigFileName
        jarDir = $JarDir
        jarFile = $JarFile
        logDir = $logDir
        javaPath = if ([string]::IsNullOrWhiteSpace($JavaPath)) { "java" } else { $JavaPath }
        workDir = if ([string]::IsNullOrWhiteSpace($WorkDir)) { "." } else { $WorkDir }
        serverPort = $ServerPort
        startupMode = if ([string]::IsNullOrWhiteSpace($StartupMode)) { "spring-config-location" } else { $StartupMode }
        launchMode = "standard-permission"
        resourceMode = "managed"
        readinessMode = "port"
        startScript = ""
        stopScript = ""
    }
}

function Copy-ProjectDefinition {
    param(
        $Mapping,
        [array]$Projects,
        $SourceProject,
        [string]$RepoRoot,
        [string]$ResolvedMappingPath,
        [string]$NewProjectKey,
        [string]$NewDisplayName,
        [int]$NewServerPort,
        [string]$JarSourceFile
    )

    Assert-NewProjectArguments -Projects $Projects -ProjectKey $NewProjectKey -DisplayName $NewDisplayName -ServerPort $NewServerPort

    if ((Get-ProjectLaunchMode -Project $SourceProject) -ne "standard-permission") {
        throw "Only standard permission projects can be copied. Use project import for other launch modes."
    }

    $sourceResolved = Get-ResolvedProject -Project $SourceProject -RepoRoot $RepoRoot
    $configFileName = Get-SafeConfigFileName -PreferredName (Split-Path -Path $sourceResolved.resolvedConfigFile -Leaf)
    $newJar = Copy-JarToProjectFolder -RepoRoot $RepoRoot -Mapping $Mapping -TargetProjectKey $NewProjectKey -JarSourceFile $JarSourceFile -JarTargetFileName ([System.IO.Path]::GetFileName($JarSourceFile))
    $newProject = New-ProjectEntry `
        -Mapping $Mapping `
        -ProjectKey $NewProjectKey `
        -DisplayName $NewDisplayName `
        -ConfigFileName $configFileName `
        -JarDir $newJar.jarDir `
        -JarFile $newJar.jarFile `
        -ServerPort $NewServerPort `
        -JavaPath ([string]$SourceProject.javaPath) `
        -WorkDir ([string]$SourceProject.workDir) `
        -StartupMode ([string]$SourceProject.startupMode)

    $resolvedNew = Get-ResolvedProject -Project $newProject -RepoRoot $RepoRoot
    New-Item -ItemType Directory -Path (Split-Path -Parent $resolvedNew.resolvedConfigFile) -Force | Out-Null
    New-Item -ItemType Directory -Path $resolvedNew.resolvedLogDir -Force | Out-Null
    $sourceContent = Normalize-PropertiesContent -Content (Read-TextUtf8 -Path $sourceResolved.resolvedConfigFile)
    Write-TextUtf8NoBom -Path $resolvedNew.resolvedConfigFile -Content $sourceContent
    Ensure-ConfigServerPort -ConfigPath $resolvedNew.resolvedConfigFile -ServerPort $NewServerPort

    $updatedProjects = @($Projects | ForEach-Object { Get-ProjectMappingObject -Project $_ })
    $updatedProjects += ,$newProject
    Write-MappingFile -ResolvedMappingPath $ResolvedMappingPath -Mapping $Mapping -Projects $updatedProjects

    return [ordered]@{
        ok = $true
        projectKey = $NewProjectKey
        message = "Project copied."
        project = Get-ResolvedProject -Project $newProject -RepoRoot $RepoRoot
        config = Get-ProjectConfigInfo -Project $newProject -RepoRoot $RepoRoot
        updatedAt = (Get-Date).ToString("s")
    }
}

function Get-RelativePathFromRepo {
    param(
        [string]$RepoRoot,
        [string]$FullPath
    )

    $repoUri = New-Object System.Uri(($RepoRoot.TrimEnd('\') + "\"))
    $fileUri = New-Object System.Uri([System.IO.Path]::GetFullPath($FullPath))
    return [System.Uri]::UnescapeDataString($repoUri.MakeRelativeUri($fileUri).ToString()).Replace('\', '/')
}

function Copy-ProjectScriptToManagedFolder {
    param(
        [string]$RepoRoot,
        $Mapping,
        [string]$ProjectKey,
        [string]$SourceFile,
        [string]$FallbackName,
        [string]$PreferredName
    )

    $resolvedSource = Resolve-FromRepo -RepoRoot $RepoRoot -Value $SourceFile
    if (-not (Test-Path -LiteralPath $resolvedSource -PathType Leaf)) {
        throw "Script file not found: $resolvedSource"
    }

    $extension = [System.IO.Path]::GetExtension($resolvedSource).ToLowerInvariant()
    if ($extension -notin @(".ps1", ".cmd", ".bat")) {
        throw "Only .ps1, .cmd and .bat scripts are supported: $resolvedSource"
    }

    $manager = Get-ManagerConfig -Mapping $Mapping
    $relativeDirectory = Join-RelativePath -Left $manager.scriptRoot -Right $ProjectKey
    $resolvedDirectory = Resolve-FromRepo -RepoRoot $RepoRoot -Value $relativeDirectory
    $requestedName = if ([string]::IsNullOrWhiteSpace($PreferredName)) { [System.IO.Path]::GetFileName($resolvedSource) } else { [System.IO.Path]::GetFileName($PreferredName) }
    $fileName = Get-SafeConfigFileName -PreferredName $requestedName -FallbackName ($FallbackName + $extension)
    $resolvedTarget = Join-Path $resolvedDirectory $fileName
    New-Item -ItemType Directory -Path $resolvedDirectory -Force | Out-Null
    Copy-Item -LiteralPath $resolvedSource -Destination $resolvedTarget -Force
    return Join-RelativePath -Left $relativeDirectory -Right $fileName
}

function Import-ProjectDefinition {
    param(
        $Mapping,
        [array]$Projects,
        [string]$RepoRoot,
        [string]$ResolvedMappingPath,
        [string]$NewProjectKey,
        [string]$NewDisplayName,
        [int]$NewServerPort,
        [string]$JarSourceFile,
        [string]$JarTargetFileName,
        [string]$ContentFile,
        [string]$ConfigFileName,
        [string]$LaunchMode,
        [string]$ResourceMode,
        [string]$ReadinessMode,
        [string]$StartScriptSourceFile,
        [string]$StartScriptTargetFileName,
        [string]$StopScriptSourceFile,
        [string]$StopScriptTargetFileName,
        [string]$StartScriptPath,
        [string]$StopScriptPath,
        [string]$ConfigExternalPath
    )

    Assert-NewProjectArguments -Projects $Projects -ProjectKey $NewProjectKey -DisplayName $NewDisplayName -ServerPort $NewServerPort

    if ([string]::IsNullOrWhiteSpace($LaunchMode)) { $LaunchMode = "standard-permission" }
    if ([string]::IsNullOrWhiteSpace($ResourceMode)) {
        $ResourceMode = if ($LaunchMode -eq "custom-script") { "external" } else { "managed" }
    }
    if ([string]::IsNullOrWhiteSpace($ReadinessMode)) { $ReadinessMode = "port" }
    if ($LaunchMode -notin @("standard-permission", "standalone-jar", "custom-script")) {
        throw "Unsupported launch mode: $LaunchMode"
    }
    if ($ReadinessMode -notin @("port", "process")) {
        throw "Unsupported readiness mode: $ReadinessMode"
    }
    if ($LaunchMode -ne "custom-script") {
        $ResourceMode = "managed"
    }
    if ($ResourceMode -notin @("managed", "external")) {
        throw "Unsupported resource mode: $ResourceMode"
    }

    $manager = Get-ManagerConfig -Mapping $Mapping
    $configDir = ""
    $configFile = ""
    $jarDir = ""
    $jarFile = ""
    $startScript = ""
    $stopScript = ""
    $workDir = "."

    if ($LaunchMode -eq "standard-permission") {
        if ([string]::IsNullOrWhiteSpace($JarSourceFile)) {
            throw "Standard permission projects require a runtime template Jar."
        }
        if ([string]::IsNullOrWhiteSpace($ContentFile)) {
            throw "Standard permission projects require an imported config file."
        }

        $newJar = Copy-JarToProjectFolder -RepoRoot $RepoRoot -Mapping $Mapping -TargetProjectKey $NewProjectKey -JarSourceFile $JarSourceFile -JarTargetFileName $JarTargetFileName
        $jarDir = [string]$newJar.jarDir
        $jarFile = [string]$newJar.jarFile
        $configDir = Join-RelativePath -Left $manager.configRoot -Right $NewProjectKey
        $configFile = Join-RelativePath -Left $configDir -Right (Get-SafeConfigFileName -PreferredName $ConfigFileName)
        $resolvedConfigFile = Resolve-FromRepo -RepoRoot $RepoRoot -Value $configFile
        $resolvedContentFile = Resolve-FromRepo -RepoRoot $RepoRoot -Value $ContentFile
        if (-not (Test-Path -LiteralPath $resolvedContentFile -PathType Leaf)) {
            throw "Config file not found: $resolvedContentFile"
        }
        New-Item -ItemType Directory -Path (Split-Path -Parent $resolvedConfigFile) -Force | Out-Null
        Write-TextUtf8NoBom -Path $resolvedConfigFile -Content (Normalize-PropertiesContent -Content (Read-TextUtf8 -Path $resolvedContentFile))
        Ensure-ConfigServerPort -ConfigPath $resolvedConfigFile -ServerPort $NewServerPort
    }
    elseif ($LaunchMode -eq "standalone-jar") {
        if ([string]::IsNullOrWhiteSpace($JarSourceFile)) {
            throw "Standalone Jar projects require an imported Jar file."
        }
        $newJar = Copy-JarToProjectFolder -RepoRoot $RepoRoot -Mapping $Mapping -TargetProjectKey $NewProjectKey -JarSourceFile $JarSourceFile -JarTargetFileName $JarTargetFileName
        $jarDir = [string]$newJar.jarDir
        $jarFile = [string]$newJar.jarFile
    }
    elseif ($ResourceMode -eq "managed") {
        if ([string]::IsNullOrWhiteSpace($StartScriptSourceFile)) {
            throw "Managed custom projects require an imported start script."
        }
        $startScript = Copy-ProjectScriptToManagedFolder -RepoRoot $RepoRoot -Mapping $Mapping -ProjectKey $NewProjectKey -SourceFile $StartScriptSourceFile -FallbackName "start" -PreferredName $StartScriptTargetFileName
        if (-not [string]::IsNullOrWhiteSpace($StopScriptSourceFile)) {
            $stopScript = Copy-ProjectScriptToManagedFolder -RepoRoot $RepoRoot -Mapping $Mapping -ProjectKey $NewProjectKey -SourceFile $StopScriptSourceFile -FallbackName "stop" -PreferredName $StopScriptTargetFileName
        }
        $workDir = Split-Path -Path $startScript -Parent

        if (-not [string]::IsNullOrWhiteSpace($ContentFile)) {
            $configDir = Join-RelativePath -Left $manager.configRoot -Right $NewProjectKey
            $configFile = Join-RelativePath -Left $configDir -Right (Get-SafeConfigFileName -PreferredName $ConfigFileName)
            $resolvedConfigFile = Resolve-FromRepo -RepoRoot $RepoRoot -Value $configFile
            $resolvedContentFile = Resolve-FromRepo -RepoRoot $RepoRoot -Value $ContentFile
            if (-not (Test-Path -LiteralPath $resolvedContentFile -PathType Leaf)) {
                throw "Config file not found: $resolvedContentFile"
            }
            New-Item -ItemType Directory -Path (Split-Path -Parent $resolvedConfigFile) -Force | Out-Null
            Copy-Item -LiteralPath $resolvedContentFile -Destination $resolvedConfigFile -Force
        }
    }
    else {
        if ([string]::IsNullOrWhiteSpace($StartScriptPath)) {
            throw "External custom projects require a start script path."
        }
        $startScript = [System.IO.Path]::GetFullPath((Resolve-FromRepo -RepoRoot $RepoRoot -Value $StartScriptPath))
        if (-not (Test-Path -LiteralPath $startScript -PathType Leaf)) {
            throw "Start script not found: $startScript"
        }
        if ([System.IO.Path]::GetExtension($startScript).ToLowerInvariant() -notin @(".ps1", ".cmd", ".bat")) {
            throw "Only .ps1, .cmd and .bat scripts are supported."
        }
        $workDir = Split-Path -Parent $startScript

        if (-not [string]::IsNullOrWhiteSpace($StopScriptPath)) {
            $stopScript = [System.IO.Path]::GetFullPath((Resolve-FromRepo -RepoRoot $RepoRoot -Value $StopScriptPath))
            if (-not (Test-Path -LiteralPath $stopScript -PathType Leaf)) {
                throw "Stop script not found: $stopScript"
            }
            if ([System.IO.Path]::GetExtension($stopScript).ToLowerInvariant() -notin @(".ps1", ".cmd", ".bat")) {
                throw "Only .ps1, .cmd and .bat stop scripts are supported."
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($ConfigExternalPath)) {
            $configFile = [System.IO.Path]::GetFullPath((Resolve-FromRepo -RepoRoot $RepoRoot -Value $ConfigExternalPath))
            if (-not (Test-Path -LiteralPath $configFile -PathType Leaf)) {
                throw "Config file not found: $configFile"
            }
            $configDir = Split-Path -Parent $configFile
        }
    }

    $logDir = Join-RelativePath -Left $manager.logRoot -Right $NewProjectKey
    $newProject = [ordered]@{
        projectKey = $NewProjectKey
        displayName = $NewDisplayName
        configDir = $configDir
        configFile = $configFile
        jarDir = $jarDir
        jarFile = $jarFile
        logDir = $logDir
        javaPath = "java"
        workDir = $workDir
        serverPort = $NewServerPort
        startupMode = switch ($LaunchMode) { "standard-permission" { "spring-config-location" } "standalone-jar" { "direct-jar" } default { "custom-script" } }
        launchMode = $LaunchMode
        resourceMode = $ResourceMode
        readinessMode = $ReadinessMode
        startScript = $startScript
        stopScript = $stopScript
    }

    New-Item -ItemType Directory -Path (Resolve-FromRepo -RepoRoot $RepoRoot -Value $logDir) -Force | Out-Null
    $updatedProjects = @($Projects | ForEach-Object { Get-ProjectMappingObject -Project $_ })
    $updatedProjects += ,$newProject
    Write-MappingFile -ResolvedMappingPath $ResolvedMappingPath -Mapping $Mapping -Projects $updatedProjects

    $result = [ordered]@{
        ok = $true
        projectKey = $NewProjectKey
        message = "Project imported."
        project = Get-ResolvedProject -Project $newProject -RepoRoot $RepoRoot
        updatedAt = (Get-Date).ToString("s")
    }
    if (-not [string]::IsNullOrWhiteSpace($configFile)) {
        $result.config = Get-ProjectConfigInfo -Project $newProject -RepoRoot $RepoRoot
    }
    return $result
}

function Save-ProjectJarSelection {
    param(
        $Mapping,
        [array]$Projects,
        $Project,
        [string]$RepoRoot,
        [string]$ResolvedMappingPath,
        [string]$JarSourceFile
    )

    $updatedProject = Get-ProjectMappingObject -Project $Project
    $selectedJar = if ((Get-ProjectResourceMode -Project $Project) -eq "managed") {
        Copy-JarToProjectFolder -RepoRoot $RepoRoot -Mapping $Mapping -TargetProjectKey ([string]$Project.projectKey) -JarSourceFile $JarSourceFile -JarTargetFileName ([System.IO.Path]::GetFileName($JarSourceFile))
    }
    else {
        Get-SelectedJarReference -RepoRoot $RepoRoot -JarSourceFile $JarSourceFile
    }
    $updatedProject.jarDir = $selectedJar.jarDir
    $updatedProject.jarFile = $selectedJar.jarFile

    $updatedProjects = @()
    foreach ($item in $Projects) {
        if ([string]$item.projectKey -eq [string]$Project.projectKey) {
            $updatedProjects += ,$updatedProject
        }
        else {
            $updatedProjects += ,(Get-ProjectMappingObject -Project $item)
        }
    }

    Write-MappingFile -ResolvedMappingPath $ResolvedMappingPath -Mapping $Mapping -Projects $updatedProjects

    return [ordered]@{
        ok = $true
        projectKey = [string]$Project.projectKey
        message = "Project jar updated."
        project = Get-ResolvedProject -Project $updatedProject -RepoRoot $RepoRoot
        updatedAt = (Get-Date).ToString("s")
    }
}

function Save-ProjectDetail {
    param(
        $Mapping,
        [array]$Projects,
        $Project,
        [string]$RepoRoot,
        [string]$ResolvedMappingPath,
        [string]$JarSourceFile,
        [int]$NewServerPort
    )

    $projectKey = [string]$Project.projectKey
    $finalServerPort = if ($NewServerPort -gt 0) { $NewServerPort } else { [int]$Project.serverPort }
    Assert-ExistingProjectPortArguments -Projects $Projects -ProjectKey $projectKey -ServerPort $finalServerPort

    $updatedProject = Get-ProjectMappingObject -Project $Project
    $updatedProject.serverPort = $finalServerPort

    if (-not [string]::IsNullOrWhiteSpace($JarSourceFile)) {
        $selectedJar = if ((Get-ProjectResourceMode -Project $Project) -eq "managed") {
            Copy-JarToProjectFolder -RepoRoot $RepoRoot -Mapping $Mapping -TargetProjectKey $projectKey -JarSourceFile $JarSourceFile -JarTargetFileName ([System.IO.Path]::GetFileName($JarSourceFile))
        }
        else {
            Get-SelectedJarReference -RepoRoot $RepoRoot -JarSourceFile $JarSourceFile
        }
        $updatedProject.jarDir = $selectedJar.jarDir
        $updatedProject.jarFile = $selectedJar.jarFile
    }

    $resolvedUpdatedProject = Get-ResolvedProject -Project $updatedProject -RepoRoot $RepoRoot
    if (-not [string]::IsNullOrWhiteSpace([string]$resolvedUpdatedProject.resolvedConfigFile) -and (Test-Path -LiteralPath $resolvedUpdatedProject.resolvedConfigFile -PathType Leaf)) {
        Ensure-ConfigServerPort -ConfigPath $resolvedUpdatedProject.resolvedConfigFile -ServerPort $finalServerPort
    }

    $updatedProjects = @()
    foreach ($item in $Projects) {
        if ([string]$item.projectKey -eq $projectKey) {
            $updatedProjects += ,$updatedProject
        }
        else {
            $updatedProjects += ,(Get-ProjectMappingObject -Project $item)
        }
    }

    Write-MappingFile -ResolvedMappingPath $ResolvedMappingPath -Mapping $Mapping -Projects $updatedProjects

    return [ordered]@{
        ok = $true
        projectKey = $projectKey
        message = "Project detail updated."
        project = Get-ResolvedProject -Project $updatedProject -RepoRoot $RepoRoot
        config = Get-ProjectConfigInfo -Project $updatedProject -RepoRoot $RepoRoot
        updatedAt = (Get-Date).ToString("s")
    }
}

function Delete-ProjectDefinition {
    param(
        $Mapping,
        [array]$Projects,
        $Project,
        [string]$RepoRoot,
        [string]$ResolvedMappingPath
    )

    $runtimeItem = @((Get-RuntimeItems -Projects @($Project) -RepoRoot $RepoRoot))[0]
    if ($null -ne $runtimeItem -and [string]$runtimeItem.status -eq "running") {
        throw "Project is still running. Stop it before deleting."
    }

    $manager = Get-ManagerConfig -Mapping $Mapping
    $resolvedConfigRoot = Resolve-FromRepo -RepoRoot $RepoRoot -Value $manager.configRoot
    $resolvedLogRoot = Resolve-FromRepo -RepoRoot $RepoRoot -Value $manager.logRoot
    $resolvedJarRoot = Resolve-FromRepo -RepoRoot $RepoRoot -Value $manager.jarRoot
    $resolvedScriptRoot = Resolve-FromRepo -RepoRoot $RepoRoot -Value $manager.scriptRoot
    $resolvedConfigDir = Get-ResolvedProjectConfigDirectory -Project $Project -RepoRoot $RepoRoot
    $resolvedLogDir = Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$Project.logDir)
    $deletedPaths = New-Object System.Collections.Generic.List[string]

    $projectResourceMode = Get-ProjectResourceMode -Project $Project
    if ($projectResourceMode -ne "external" -and (Remove-DirectoryIfSafe -BasePath $resolvedConfigRoot -TargetPath $resolvedConfigDir)) {
        $deletedPaths.Add($resolvedConfigDir)
    }

    $sameAsConfigDir = $false
    if (-not [string]::IsNullOrWhiteSpace($resolvedConfigDir) -and -not [string]::IsNullOrWhiteSpace($resolvedLogDir)) {
        $sameAsConfigDir = [System.IO.Path]::GetFullPath($resolvedConfigDir).TrimEnd('\').Equals(
            [System.IO.Path]::GetFullPath($resolvedLogDir).TrimEnd('\'),
            [System.StringComparison]::OrdinalIgnoreCase
        )
    }

    if (-not $sameAsConfigDir -and (Remove-DirectoryIfSafe -BasePath $resolvedLogRoot -TargetPath $resolvedLogDir)) {
        $deletedPaths.Add($resolvedLogDir)
    }

    if ($projectResourceMode -eq "managed") {
        $resolvedJarDir = Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$Project.jarDir)
        if (Remove-DirectoryIfSafe -BasePath $resolvedJarRoot -TargetPath $resolvedJarDir) {
            $deletedPaths.Add($resolvedJarDir)
        }

        $resolvedStartScript = Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$Project.startScript)
        $resolvedScriptDir = if ([string]::IsNullOrWhiteSpace($resolvedStartScript)) { "" } else { Split-Path -Parent $resolvedStartScript }
        if (Remove-DirectoryIfSafe -BasePath $resolvedScriptRoot -TargetPath $resolvedScriptDir) {
            $deletedPaths.Add($resolvedScriptDir)
        }
    }

    if (Get-Command Remove-PmRuntimeState -ErrorAction SilentlyContinue) {
        Remove-PmRuntimeState -RepoRoot $RepoRoot -ProjectKey ([string]$Project.projectKey)
    }

    $updatedProjects = @()
    foreach ($item in $Projects) {
        if ([string]$item.projectKey -ne [string]$Project.projectKey) {
            $updatedProjects += ,(Get-ProjectMappingObject -Project $item)
        }
    }

    Write-MappingFile -ResolvedMappingPath $ResolvedMappingPath -Mapping $Mapping -Projects $updatedProjects

    return [ordered]@{
        ok = $true
        projectKey = [string]$Project.projectKey
        displayName = [string]$Project.displayName
        message = "Project deleted."
        deletedCount = $deletedPaths.Count
        deletedPaths = @($deletedPaths)
        updatedAt = (Get-Date).ToString("s")
    }
}
