# Functions extracted from api-helper.ps1. Dot-source from api-helper.ps1 only.

function Get-LatestLogFile {
    param(
        [string]$ResolvedLogDir,
        [string]$ProjectKey,
        [string]$Kind
    )

    if (-not (Test-Path -LiteralPath $ResolvedLogDir)) {
        return $null
    }

    $pattern = if ($Kind -eq "stdout") { "$ProjectKey-*.out.log" } else { "$ProjectKey-*.err.log" }
    $fallback = if ($Kind -eq "stdout") { "*.out.log" } else { "*.err.log" }

    $items = @(Get-ChildItem -LiteralPath $ResolvedLogDir -File -Filter $pattern -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($items.Count -eq 0) {
        $items = @(Get-ChildItem -LiteralPath $ResolvedLogDir -File -Filter $fallback -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    }

    if ($items.Count -eq 0) {
        return $null
    }

    return $items[0]
}

function Get-LogPayload {
    param(
        $File,
        [int]$Tail
    )

    if (-not $File) {
        return [ordered]@{
            exists = $false
            fileName = ""
            fullPath = ""
            updatedAt = ""
            size = 0
            content = ""
        }
    }

    $content = ""
    try {
        $content = Read-LogTailText -Path $File.FullName -Tail $Tail
    }
    catch {
        $content = ""
    }

    return [ordered]@{
        exists = $true
        fileName = $File.Name
        fullPath = $File.FullName
        updatedAt = $File.LastWriteTime.ToString("s")
        size = [int64]$File.Length
        content = $content
    }
}

function Read-LogTailText {
    param(
        [string]$Path,
        [int]$Tail
    )

    if ($Tail -le 0) {
        $Tail = 120
    }

    $bufferSize = 8192
    $maxBytes = [Math]::Max(262144, [Math]::Min(4194304, $Tail * 8192))
    $chunks = New-Object System.Collections.Generic.List[byte[]]
    $lineBreaks = 0
    $bytesCollected = 0

    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $position = [int64]$stream.Length
        while ($position -gt 0 -and $lineBreaks -le $Tail -and $bytesCollected -lt $maxBytes) {
            $remainingBudget = $maxBytes - $bytesCollected
            $readSize = [int][Math]::Min($bufferSize, [Math]::Min($position, $remainingBudget))
            if ($readSize -le 0) {
                break
            }

            $position -= $readSize
            [void]$stream.Seek($position, [System.IO.SeekOrigin]::Begin)
            $buffer = New-Object byte[] $readSize
            $read = $stream.Read($buffer, 0, $readSize)
            if ($read -le 0) {
                break
            }

            if ($read -lt $readSize) {
                $trimmed = New-Object byte[] $read
                [Array]::Copy($buffer, 0, $trimmed, 0, $read)
                $buffer = $trimmed
            }

            for ($index = 0; $index -lt $buffer.Length; $index++) {
                if ($buffer[$index] -eq 10) {
                    $lineBreaks += 1
                }
            }

            $chunks.Insert(0, $buffer)
            $bytesCollected += $buffer.Length
        }
    }
    finally {
        $stream.Dispose()
    }

    if ($chunks.Count -eq 0) {
        return ""
    }

    $memory = New-Object System.IO.MemoryStream
    try {
        foreach ($chunk in $chunks) {
            $memory.Write($chunk, 0, $chunk.Length)
        }

        $text = [System.Text.Encoding]::UTF8.GetString($memory.ToArray()).TrimEnd("`r", "`n")
    }
    finally {
        $memory.Dispose()
    }

    if ([string]::IsNullOrEmpty($text)) {
        return ""
    }

    $lines = @($text -split "`r?`n")
    if ($lines.Count -le $Tail) {
        return ($lines -join "`n")
    }

    return (($lines | Select-Object -Last $Tail) -join "`n")
}

function Get-ProjectLogs {
    param(
        $Project,
        [string]$RepoRoot,
        [int]$Tail
    )

    $resolved = Get-ResolvedProject -Project $Project -RepoRoot $RepoRoot
    $stdoutFile = Get-LatestLogFile -ResolvedLogDir $resolved.resolvedLogDir -ProjectKey $resolved.projectKey -Kind "stdout"
    $stderrFile = Get-LatestLogFile -ResolvedLogDir $resolved.resolvedLogDir -ProjectKey $resolved.projectKey -Kind "stderr"

    return [ordered]@{
        ok = $true
        projectKey = $resolved.projectKey
        displayName = $resolved.displayName
        stdout = Get-LogPayload -File $stdoutFile -Tail $Tail
        stderr = Get-LogPayload -File $stderrFile -Tail $Tail
        updatedAt = (Get-Date).ToString("s")
    }
}

function Get-ProjectArtifacts {
    param(
        $Project,
        [string]$RepoRoot,
        [int]$Tail
    )

    $config = $null
    if (-not [string]::IsNullOrWhiteSpace([string]$Project.configFile)) {
        $resolvedConfigFile = Resolve-FromRepo -RepoRoot $RepoRoot -Value ([string]$Project.configFile)
        if (Test-Path -LiteralPath $resolvedConfigFile -PathType Leaf) {
            $config = Get-ProjectConfigInfo -Project $Project -RepoRoot $RepoRoot
        }
    }

    return [ordered]@{
        ok = $true
        projectKey = [string]$Project.projectKey
        displayName = [string]$Project.displayName
        config = $config
        logs = Get-ProjectLogs -Project $Project -RepoRoot $RepoRoot -Tail $Tail
        updatedAt = (Get-Date).ToString("s")
    }
}

function Clear-ProjectLogs {
    param(
        $Project,
        [string]$RepoRoot
    )

    $resolved = Get-ResolvedProject -Project $Project -RepoRoot $RepoRoot
    New-Item -ItemType Directory -Path $resolved.resolvedLogDir -Force | Out-Null

    $entries = @(Get-ChildItem -LiteralPath $resolved.resolvedLogDir -Force -ErrorAction SilentlyContinue)
    $deletedCount = Clear-LogEntries -Entries $entries

    $message = if ($deletedCount -gt 0) { "Logs cleared." } else { "No logs to clear." }
    return [ordered]@{
        ok = $true
        projectKey = $resolved.projectKey
        displayName = $resolved.displayName
        message = $message
        deletedCount = $deletedCount
        updatedAt = (Get-Date).ToString("s")
    }
}

function Clear-LogEntries {
    param(
        [array]$Entries
    )

    $deletedCount = 0
    foreach ($entry in @($Entries)) {
        if ($entry.PSIsContainer) {
            Remove-Item -LiteralPath $entry.FullName -Recurse -Force
        }
        else {
            Remove-Item -LiteralPath $entry.FullName -Force
        }
        $deletedCount += 1
    }

    return $deletedCount
}

function Clear-AllProjectLogs {
    param(
        [array]$Projects,
        [string]$RepoRoot
    )

    $items = @()
    $totalDeletedCount = 0
    foreach ($project in @($Projects)) {
        $result = Clear-ProjectLogs -Project $project -RepoRoot $RepoRoot
        $items += ,$result
        $totalDeletedCount += [int]$result.deletedCount
    }

    $message = if ($totalDeletedCount -gt 0) { "All project logs cleared." } else { "No logs to clear." }
    return [ordered]@{
        ok = $true
        message = $message
        projectCount = @($Projects).Count
        deletedCount = $totalDeletedCount
        items = @($items)
        updatedAt = (Get-Date).ToString("s")
    }
}
