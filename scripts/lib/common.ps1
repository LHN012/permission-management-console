# Functions extracted from api-helper.ps1. Dot-source from api-helper.ps1 only.

function Get-RepoRoot {
    $moduleRoot = [System.IO.Path]::GetFullPath($PSScriptRoot)
    if ([string]::Equals((Split-Path -Leaf $moduleRoot), "lib", [System.StringComparison]::OrdinalIgnoreCase)) {
        return (Split-Path -Parent (Split-Path -Parent $moduleRoot))
    }

    return (Split-Path -Parent $moduleRoot)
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

function Write-TextUtf8NoBom {
    param(
        [string]$Path,
        [string]$Content
    )

    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $encoding)
}

function Get-StringSha256 {
    param([string]$Text)

    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Text)
        return [System.BitConverter]::ToString($sha256.ComputeHash($bytes)).Replace("-", "").ToLowerInvariant()
    }
    finally {
        $sha256.Dispose()
    }
}

function Get-ObjectFieldValue {
    param(
        $Object,
        [string]$Name
    )

    if ($null -eq $Object) {
        return $null
    }

    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) {
            return $Object[$Name]
        }

        return $null
    }

    return $Object.$Name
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

function Join-RelativePath {
    param(
        [string]$Left,
        [string]$Right
    )

    $leftValue = [string]$Left
    $rightValue = [string]$Right

    if ([string]::IsNullOrWhiteSpace($leftValue)) {
        return ($rightValue -replace '\\', '/').Trim('/')
    }
    if ([string]::IsNullOrWhiteSpace($rightValue)) {
        return ($leftValue -replace '\\', '/').Trim('/')
    }

    return ((($leftValue -replace '\\', '/').TrimEnd('/')) + "/" + (($rightValue -replace '\\', '/').TrimStart('/')))
}

function Get-SafeConfigFileName {
    param(
        [string]$PreferredName,
        [string]$FallbackName = "application.properties"
    )

    $fileName = [System.IO.Path]::GetFileName([string]$PreferredName)
    if ([string]::IsNullOrWhiteSpace($fileName)) {
        $fileName = [System.IO.Path]::GetFileName([string]$FallbackName)
    }
    if ([string]::IsNullOrWhiteSpace($fileName)) {
        $fileName = "application.properties"
    }

    return $fileName
}

function Get-UniqueFilePath {
    param(
        [string]$DirectoryPath,
        [string]$PreferredName,
        [string]$FallbackName = "imported.jar"
    )

    $safeName = Get-SafeConfigFileName -PreferredName $PreferredName -FallbackName $FallbackName
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($safeName)
    $extension = [System.IO.Path]::GetExtension($safeName)
    if ([string]::IsNullOrWhiteSpace($extension)) {
        $extension = [System.IO.Path]::GetExtension($FallbackName)
    }

    $candidate = Join-Path $DirectoryPath ($baseName + $extension)
    $index = 2
    while (Test-Path -LiteralPath $candidate) {
        $candidate = Join-Path $DirectoryPath ($baseName + "-" + $index + $extension)
        $index += 1
    }

    return $candidate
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

function Test-PathUnderBase {
    param(
        [string]$BasePath,
        [string]$TargetPath
    )

    if ([string]::IsNullOrWhiteSpace($BasePath) -or [string]::IsNullOrWhiteSpace($TargetPath)) {
        return $false
    }

    $resolvedBase = [System.IO.Path]::GetFullPath($BasePath).TrimEnd('\')
    $resolvedTarget = [System.IO.Path]::GetFullPath($TargetPath).TrimEnd('\')
    if ($resolvedTarget.Length -lt $resolvedBase.Length) {
        return $false
    }

    return $resolvedTarget.Equals($resolvedBase, [System.StringComparison]::OrdinalIgnoreCase) -or
        $resolvedTarget.StartsWith($resolvedBase + "\", [System.StringComparison]::OrdinalIgnoreCase)
}

function Remove-DirectoryIfSafe {
    param(
        [string]$BasePath,
        [string]$TargetPath
    )

    if ([string]::IsNullOrWhiteSpace($TargetPath)) {
        return $false
    }

    $resolvedBase = [System.IO.Path]::GetFullPath($BasePath).TrimEnd('\')
    $resolvedTarget = [System.IO.Path]::GetFullPath($TargetPath).TrimEnd('\')

    if (-not (Test-PathUnderBase -BasePath $resolvedBase -TargetPath $resolvedTarget)) {
        throw "Refusing to delete path outside allowed root: $resolvedTarget"
    }
    if ($resolvedTarget.Equals($resolvedBase, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to delete managed root directly: $resolvedTarget"
    }
    if (-not (Test-Path -LiteralPath $resolvedTarget)) {
        return $false
    }

    Remove-Item -LiteralPath $resolvedTarget -Recurse -Force
    return $true
}
