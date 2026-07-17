# Functions extracted from api-helper.ps1. Dot-source from api-helper.ps1 only.

function Get-ProcessSnapshot {
    return Get-PmProcessSnapshot
}

function Get-ListeningConnections {
    return @(Get-PmListeningConnections)
}

function Get-PortMap {
    param([array]$Connections)

    return Get-PmPortMap -Connections $Connections
}

function Resolve-ProjectProcess {
    param(
        $Project,
        $ProcessMap,
        $PortMap,
        [string]$ResolvedJarFile,
        [string]$ResolvedConfigFile,
        [string]$ResolvedStartScript,
        [string]$ProjectKey,
        [string]$RepoRoot
    )

    return Resolve-PmProjectProcess -ProcessMap $ProcessMap -ResolvedConfigFile $ResolvedConfigFile -ResolvedStartScript $ResolvedStartScript -ProjectKey $ProjectKey -RepoRoot $RepoRoot
}

function Get-RuntimeItems {
    param(
        [array]$Projects,
        [string]$RepoRoot,
        $ProcessMap = $null,
        $PortMap = $null
    )

    if ($null -eq $ProcessMap) {
        $ProcessMap = Get-ProcessSnapshot
    }
    if ($null -eq $PortMap) {
        $PortMap = Get-PortMap -Connections (Get-ListeningConnections)
    }
    $projectProcessIndex = Get-PmProjectProcessIndex -Projects $Projects -RepoRoot $RepoRoot -ProcessMap $ProcessMap
    $items = @()

    foreach ($project in $Projects) {
        $resolved = Get-ResolvedProject -Project $project -RepoRoot $RepoRoot
        $process = Resolve-ProjectProcess -Project $project -ProcessMap $ProcessMap -PortMap $PortMap -ResolvedJarFile $resolved.resolvedJarFile -ResolvedConfigFile $resolved.resolvedConfigFile -ResolvedStartScript $resolved.resolvedStartScript -ProjectKey ([string]$project.projectKey) -RepoRoot $RepoRoot
        $occupancy = Get-PmProjectPortOccupancy -Project $project -Projects $Projects -RepoRoot $RepoRoot -ProcessMap $ProcessMap -PortMap $PortMap -ProjectProcessIndex $projectProcessIndex

        $status = "stopped"
        if ($process) {
            $status = "running"
        }
        elseif ([string]$occupancy.type -eq "project") {
            $status = "project-port-occupied"
        }
        elseif ([string]$occupancy.type -eq "external") {
            $status = "external-port-occupied"
        }

        $resolvedProcessId = if ($process) { [int]$process.pid } elseif ([string]$occupancy.type -ne "none") { [int]$occupancy.pid } else { 0 }
        $items += ,([ordered]@{
            projectKey = $resolved.projectKey
            displayName = $resolved.displayName
            status = $status
            pid = $resolvedProcessId
            serverPort = [int]$project.serverPort
            configFile = $resolved.configFile
            jarFile = $resolved.jarFile
            logDir = $resolved.logDir
            commandLine = if ($process) { $process.commandLine } else { "" }
            portOccupancy = $occupancy
            occupiedBy = if ([string]$occupancy.type -ne "none") { Format-PmPortOccupancyOwner -Occupancy $occupancy } else { "" }
        })
    }

    return $items
}

function Get-PortType {
    param($Process)

    if ($Process.processName -match "^java(w)?(\.exe)?$" -or (Contains-IgnoreCase -Source $Process.commandLine -Value ".jar")) {
        return "Java"
    }

    if ($Process.processName -match "^(node|npm|pnpm|yarn)(\.exe)?$" -and (
        (Contains-IgnoreCase -Source $Process.commandLine -Value "vite") -or
        (Contains-IgnoreCase -Source $Process.commandLine -Value "@vue/cli-service") -or
        (Contains-IgnoreCase -Source $Process.commandLine -Value "vue-cli-service") -or
        (Contains-IgnoreCase -Source $Process.commandLine -Value "webpack-dev-server") -or
        (Contains-IgnoreCase -Source $Process.commandLine -Value "npm run dev") -or
        (Contains-IgnoreCase -Source $Process.commandLine -Value "pnpm dev") -or
        (Contains-IgnoreCase -Source $Process.commandLine -Value "yarn dev")
    )) {
        return "VUE"
    }

    if ($Process.processName -match "^(python|pythonw)(\.exe)?$" -or (
        Contains-IgnoreCase -Source $Process.commandLine -Value ".py"
    ) -or (
        Contains-IgnoreCase -Source $Process.commandLine -Value "uvicorn"
    ) -or (
        Contains-IgnoreCase -Source $Process.commandLine -Value "gunicorn"
    ) -or (
        Contains-IgnoreCase -Source $Process.commandLine -Value "flask"
    ) -or (
        Contains-IgnoreCase -Source $Process.commandLine -Value "django"
    )) {
        return "Python"
    }

    return ""
}

function Get-PortItems {
    param(
        $ProcessMap = $null,
        [array]$Connections = $null
    )

    if ($null -eq $ProcessMap) {
        $ProcessMap = Get-ProcessSnapshot
    }
    if ($null -eq $Connections) {
        $Connections = @(Get-ListeningConnections)
    }

    $items = @()

    foreach ($listener in $Connections) {
        $processId = [int]$listener.OwningProcess
        if (-not $ProcessMap.ContainsKey($processId)) {
            continue
        }

        $process = $ProcessMap[$processId]
        $category = Get-PortType -Process $process
        if ([string]::IsNullOrWhiteSpace($category)) {
            continue
        }

        $items += ,([ordered]@{
            type = $category
            process = $process.processName
            pid = $processId
            port = [int]$listener.LocalPort
            host = [string]$listener.LocalAddress
            startedAt = $process.startedAt
            commandLine = $process.commandLine
        })
    }

    return @($items | Sort-Object type, port, pid)
}

function Get-SystemSnapshot {
    param(
        [array]$Projects,
        [string]$RepoRoot
    )

    $connections = @(Get-ListeningConnections)
    $processMap = Get-ProcessSnapshot
    $portMap = Get-PortMap -Connections $connections
    $runtimeItems = @(
        Get-RuntimeItems -Projects $Projects -RepoRoot $RepoRoot -ProcessMap $processMap -PortMap $portMap
    )
    $portItems = @(
        Get-PortItems -ProcessMap $processMap -Connections $connections
    )
    $runtimeSummaryItems = @()
    foreach ($item in $runtimeItems) {
        $runtimeSummaryItems += ,([ordered]@{
            projectKey = [string]$item.projectKey
            displayName = [string]$item.displayName
            status = [string]$item.status
            pid = [int]$item.pid
            serverPort = [int]$item.serverPort
            occupiedBy = [string]$item.occupiedBy
            portOccupancy = $item.portOccupancy
        })
    }
    $portSummaryItems = @()
    foreach ($item in $portItems) {
        $portSummaryItems += ,([ordered]@{
            type = [string]$item.type
            process = [string]$item.process
            pid = [int]$item.pid
            port = [int]$item.port
            host = [string]$item.host
        })
    }

    return [ordered]@{
        ok = $true
        runtime = [ordered]@{
            items = $runtimeSummaryItems
        }
        ports = [ordered]@{
            items = $portSummaryItems
            javaCount = @($portSummaryItems | Where-Object { $_.type -eq "Java" }).Count
            vueCount = @($portSummaryItems | Where-Object { $_.type -eq "VUE" }).Count
            pythonCount = @($portSummaryItems | Where-Object { $_.type -eq "Python" }).Count
            total = @($portSummaryItems).Count
        }
        updatedAt = (Get-Date).ToString("s")
    }
}
