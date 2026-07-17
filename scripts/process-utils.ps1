$ErrorActionPreference = "Stop"

function Resolve-PmFromRepo {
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

function Test-PmContainsIgnoreCase {
    param(
        [string]$Source,
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Source) -or [string]::IsNullOrWhiteSpace($Value)) {
        return $false
    }

    return $Source.IndexOf($Value, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
}

function Test-PmJavaProcessName {
    param([string]$Name)

    return [string]$Name -match "^java(w)?(\.exe)?$"
}

function Get-PmProcessSnapshot {
    $items = @{}
    foreach ($process in Get-CimInstance Win32_Process | Select-Object ProcessId, Name, CommandLine, CreationDate) {
        $createdAt = ""
        $commandLine = ""
        if ($process.CreationDate) {
            try {
                $createdAt = ([System.Management.ManagementDateTimeConverter]::ToDateTime($process.CreationDate)).ToString("s")
            }
            catch {
                $createdAt = ""
            }
        }
        if ($null -ne $process.CommandLine) {
            $commandLine = [string]$process.CommandLine
        }

        $items[[int]$process.ProcessId] = [ordered]@{
            pid = [int]$process.ProcessId
            processName = [string]$process.Name
            commandLine = $commandLine
            startedAt = $createdAt
            CreationDate = $process.CreationDate
        }
    }

    return $items
}

function Get-PmListeningConnections {
    try {
        return @(Get-NetTCPConnection -State Listen | Select-Object LocalAddress, LocalPort, OwningProcess)
    }
    catch {
        $items = @()
        foreach ($line in (netstat -ano -p tcp)) {
            if ($line -notmatch "LISTENING") {
                continue
            }

            $parts = $line -split "\s+"
            if ($parts.Length -lt 5) {
                continue
            }

            $address = $parts[2]
            $owningProcessId = $parts[-1]
            $segments = $address.Split(":")
            if ($segments.Length -lt 2) {
                continue
            }

            $port = $segments[-1]
            $localAddress = $address.Substring(0, $address.Length - $port.Length - 1)
            $items += ,([ordered]@{
                LocalAddress = $localAddress
                LocalPort = [int]$port
                OwningProcess = [int]$owningProcessId
            })
        }

        return $items
    }
}

function Get-PmPortMap {
    param([array]$Connections)

    $items = @{}
    foreach ($connection in $Connections) {
        $port = [int]$connection.LocalPort
        if (-not $items.ContainsKey($port)) {
            $items[$port] = @()
        }

        $items[$port] += ,([ordered]@{
            localAddress = [string]$connection.LocalAddress
            localPort = $port
            owningProcess = [int]$connection.OwningProcess
        })
    }

    return $items
}

function Get-PmProjectProcesses {
    param(
        $ProcessMap,
        [string]$ResolvedConfigFile,
        [string]$ResolvedStartScript,
        [string]$ProjectKey,
        [string]$RepoRoot
    )

    $matched = @()
    if (-not [string]::IsNullOrWhiteSpace($RepoRoot) -and -not [string]::IsNullOrWhiteSpace($ProjectKey) -and (Get-Command Get-PmTrackedProjectProcess -ErrorAction SilentlyContinue)) {
        $tracked = Get-PmTrackedProjectProcess -RepoRoot $RepoRoot -ProjectKey $ProjectKey -ProcessMap $ProcessMap
        if ($null -ne $tracked) {
            $matched += ,$tracked
        }
    }

    $projectMarker = if ([string]::IsNullOrWhiteSpace($ProjectKey)) { "" } else { "-Dpermission.management.projectKey=$ProjectKey" }
    foreach ($process in $ProcessMap.Values) {
        if (-not [string]::IsNullOrWhiteSpace($ResolvedStartScript) -and (Test-PmContainsIgnoreCase -Source $process.commandLine -Value $ResolvedStartScript)) {
            $matched += ,$process
            continue
        }
        if (-not (Test-PmJavaProcessName -Name $process.processName)) {
            continue
        }

        $matchesMarker = -not [string]::IsNullOrWhiteSpace($projectMarker) -and (Test-PmContainsIgnoreCase -Source $process.commandLine -Value $projectMarker)
        $matchesLegacyConfig = -not [string]::IsNullOrWhiteSpace($ResolvedConfigFile) -and (Test-PmContainsIgnoreCase -Source $process.commandLine -Value $ResolvedConfigFile)
        if ($matchesMarker -or $matchesLegacyConfig) {
            $matched += ,$process
        }
    }

    return @($matched | Sort-Object pid -Unique)
}

function Resolve-PmProjectProcess {
    param(
        $ProcessMap,
        [string]$ResolvedConfigFile,
        [string]$ResolvedStartScript,
        [string]$ProjectKey,
        [string]$RepoRoot
    )

    return @(Get-PmProjectProcesses -ProcessMap $ProcessMap -ResolvedConfigFile $ResolvedConfigFile -ResolvedStartScript $ResolvedStartScript -ProjectKey $ProjectKey -RepoRoot $RepoRoot | Select-Object -First 1)[0]
}

function Get-PmProjectProcessIndex {
    param(
        [array]$Projects,
        [string]$RepoRoot,
        $ProcessMap
    )

    $byProjectKey = @{}
    $byPid = @{}

    foreach ($project in $Projects) {
        $projectKey = [string]$project.projectKey
        $resolvedConfigFile = Resolve-PmFromRepo -RepoRoot $RepoRoot -Value ([string]$project.configFile)
        $resolvedStartScript = Resolve-PmFromRepo -RepoRoot $RepoRoot -Value ([string]$project.startScript)
        $process = Resolve-PmProjectProcess -ProcessMap $ProcessMap -ResolvedConfigFile $resolvedConfigFile -ResolvedStartScript $resolvedStartScript -ProjectKey $projectKey -RepoRoot $RepoRoot
        if ($null -eq $process) {
            continue
        }

        $item = [ordered]@{
            projectKey = $projectKey
            displayName = [string]$project.displayName
            configFile = [string]$project.configFile
            resolvedConfigFile = $resolvedConfigFile
            pid = [int]$process.pid
            process = $process
        }
        $byProjectKey[$projectKey] = $item
        $byPid[[int]$process.pid] = $item
    }

    return [ordered]@{
        byProjectKey = $byProjectKey
        byPid = $byPid
    }
}

function Get-PmProjectPortOccupancy {
    param(
        $Project,
        [array]$Projects,
        [string]$RepoRoot,
        $ProcessMap,
        $PortMap,
        $ProjectProcessIndex = $null
    )

    $port = [int]$Project.serverPort
    if ($port -le 0 -or -not $PortMap.ContainsKey($port)) {
        return [ordered]@{
            type = "none"
            port = $port
            pid = 0
            processName = ""
            localAddress = ""
            projectKey = ""
            displayName = ""
            commandLine = ""
        }
    }

    if ($null -eq $ProjectProcessIndex) {
        $ProjectProcessIndex = Get-PmProjectProcessIndex -Projects $Projects -RepoRoot $RepoRoot -ProcessMap $ProcessMap
    }

    $listener = @($PortMap[$port] | Select-Object -First 1)[0]
    $ownerProcessId = [int]$listener.owningProcess
    $process = if ($ProcessMap.ContainsKey($ownerProcessId)) { $ProcessMap[$ownerProcessId] } else { $null }
    $owner = if ($ProjectProcessIndex.byPid.ContainsKey($ownerProcessId)) { $ProjectProcessIndex.byPid[$ownerProcessId] } else { $null }

    if ($null -ne $owner) {
        $ownerType = if ([string]$owner.projectKey -eq [string]$Project.projectKey) { "self" } else { "project" }
        return [ordered]@{
            type = $ownerType
            port = $port
            pid = $ownerProcessId
            processName = if ($process) { [string]$process.processName } else { "" }
            localAddress = [string]$listener.localAddress
            projectKey = [string]$owner.projectKey
            displayName = [string]$owner.displayName
            commandLine = if ($process) { [string]$process.commandLine } else { "" }
        }
    }

    return [ordered]@{
        type = "external"
        port = $port
        pid = $ownerProcessId
        processName = if ($process) { [string]$process.processName } else { "unknown" }
        localAddress = [string]$listener.localAddress
        projectKey = ""
        displayName = ""
        commandLine = if ($process) { [string]$process.commandLine } else { "" }
    }
}

function Format-PmPortOccupancyOwner {
    param($Occupancy)

    if ($null -eq $Occupancy -or [string]$Occupancy.type -eq "none") {
        return ""
    }

    if ([string]$Occupancy.type -eq "self") {
        return "current project $($Occupancy.projectKey) (PID=$($Occupancy.pid))"
    }

    if ([string]$Occupancy.type -eq "project") {
        $name = if ([string]::IsNullOrWhiteSpace([string]$Occupancy.displayName)) { [string]$Occupancy.projectKey } else { [string]$Occupancy.displayName }
        return "project $name ($($Occupancy.projectKey), PID=$($Occupancy.pid))"
    }

    return "external process $($Occupancy.processName) (PID=$($Occupancy.pid))"
}
