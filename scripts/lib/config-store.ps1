# Functions extracted from api-helper.ps1. Dot-source from api-helper.ps1 only.

function Read-PropertiesDocument {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Config file not found: $Path"
    }

    $raw = Normalize-PropertiesContent -Content (Read-TextUtf8 -Path $Path)
    $lines = @()
    if ($raw.Length -gt 0) {
        $lines = @($raw -split "`r`n|`n")
    }

    $properties = [ordered]@{}
    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith("#") -or $trimmed.StartsWith("!")) {
            continue
        }

        if ($line -match '^\s*([^:=\s]+)\s*[:=]\s*(.*)$') {
            $properties[$matches[1]] = $matches[2]
            continue
        }

        if ($line -match '^\s*([^:=\s]+)\s+(.+)$') {
            $properties[$matches[1]] = $matches[2]
        }
    }

    return [ordered]@{
        raw = $raw
        lines = @($lines)
        properties = $properties
    }
}

function Set-PropertyValue {
    param(
        [string[]]$Lines,
        [string]$Key,
        [string]$Value
    )

    $result = New-Object System.Collections.Generic.List[string]
    foreach ($line in @($Lines)) {
        $result.Add([string]$line)
    }

    $pattern = '^\s*' + [regex]::Escape($Key) + '\s*([:=]|\s)\s*(.*)$'
    for ($index = 0; $index -lt $result.Count; $index++) {
        $line = $result[$index]
        $trimmed = $line.TrimStart()
        if ($trimmed.StartsWith("#") -or $trimmed.StartsWith("!")) {
            continue
        }

        $match = [regex]::Match($line, $pattern)
        if ($match.Success) {
            $separator = if ($match.Groups[1].Value -eq ":") { ":" } else { "=" }
            $result[$index] = "$Key$separator$Value"
            return $result.ToArray()
        }
    }

    $result.Add("$Key=$Value")
    return $result.ToArray()
}

function Get-SaltPropertyKey {
    param($Properties)

    $candidates = @(
        "vseaf.vsafe.encryptor.secret-key",
        "vsafe.encryptor.secret-key",
        "encryptor.secret-key",
        "spring.datasource.salt"
    )

    foreach ($key in $candidates) {
        if ($Properties.Contains($key)) {
            return $key
        }
    }

    foreach ($key in $Properties.Keys) {
        if ($key -match '(?i)(secret-key|salt)') {
            return [string]$key
        }
    }

    return ""
}

function Get-PasswordWrapperInfo {
    param([string]$PasswordValue)

    $prefix = ""
    $suffix = ""
    $wrapped = $false

    if (-not [string]::IsNullOrWhiteSpace($PasswordValue) -and $PasswordValue -match '^([A-Za-z0-9_\-+]+\()(.+?)(\))$') {
        $prefix = $matches[1]
        $suffix = $matches[3]
        $wrapped = $true
    }

    return [ordered]@{
        prefix = $prefix
        suffix = $suffix
        wrapped = $wrapped
    }
}

function Get-DatabaseType {
    param(
        [string]$Url,
        [string]$Driver
    )

    if (-not [string]::IsNullOrWhiteSpace($Url) -and $Url -match '^jdbc:([^:]+):') {
        return $matches[1].ToLowerInvariant()
    }

    $driverValue = [string]$Driver
    if ([string]::IsNullOrWhiteSpace($driverValue)) {
        return ""
    }

    $driverValue = $driverValue.ToLowerInvariant()
    if ($driverValue.Contains("kingbase")) {
        return "kingbase8"
    }
    if ($driverValue.Contains("mysql")) {
        return "mysql"
    }
    if ($driverValue.Contains("oracle")) {
        return "oracle"
    }
    if ($driverValue.Contains("postgres")) {
        return "postgresql"
    }
    if ($driverValue.Contains("sqlserver")) {
        return "sqlserver"
    }

    return ""
}

function Resolve-DriverByType {
    param(
        [string]$DbType,
        [string]$CurrentDriver
    )

    $typeValue = [string]$DbType
    if ([string]::IsNullOrWhiteSpace($typeValue)) {
        return [string]$CurrentDriver
    }

    switch ($typeValue.ToLowerInvariant()) {
        "kingbase8" { return "com.kingbase8.Driver" }
        "mysql" { return "com.mysql.cj.jdbc.Driver" }
        "oracle" { return "oracle.jdbc.OracleDriver" }
        "postgresql" { return "org.postgresql.Driver" }
        "sqlserver" { return "com.microsoft.sqlserver.jdbc.SQLServerDriver" }
        default { return [string]$CurrentDriver }
    }
}

function Get-DatabaseConnectionInfo {
    param([string]$Url)

    $dbHost = ""
    $dbPort = ""
    $databaseName = ""

    if (-not [string]::IsNullOrWhiteSpace($Url) -and $Url -match '^jdbc:[^:]+://([^/:;?]+)(?::(\d+))?(?:/([^?;]+))?(?:[?;].*)?$') {
        $dbHost = $matches[1]
        $dbPort = $matches[2]
        $databaseName = $matches[3]

        if ([string]::IsNullOrWhiteSpace($databaseName) -and $Url -match '(?i)(?:[;?&](?:databaseName|database|schema)=)([^;?&]+)') {
            $databaseName = $matches[1]
        }
    }
    elseif (-not [string]::IsNullOrWhiteSpace($Url) -and $Url -match '^jdbc:oracle:thin:@//([^/:]+):(\d+)/([^?]+)$') {
        $dbHost = $matches[1]
        $dbPort = $matches[2]
        $databaseName = $matches[3]
    }
    elseif (-not [string]::IsNullOrWhiteSpace($Url) -and $Url -match '^jdbc:oracle:thin:@([^:]+):(\d+):([^?]+)$') {
        $dbHost = $matches[1]
        $dbPort = $matches[2]
        $databaseName = $matches[3]
    }

    return [ordered]@{
        host = $dbHost
        port = $dbPort
        databaseName = $databaseName
    }
}

function Decode-JavaEscapes {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ""
    }

    return [regex]::Replace($Value, '\\u([0-9A-Fa-f]{4})', {
        param($match)
        return [char][Convert]::ToInt32($match.Groups[1].Value, 16)
    })
}

function Normalize-PropertiesContent {
    param([string]$Content)

    if ($null -eq $Content) {
        return ""
    }

    return Decode-JavaEscapes -Value ([string]$Content)
}

function Get-ProjectConfigInfo {
    param(
        $Project,
        [string]$RepoRoot
    )

    $resolved = Get-ResolvedProject -Project $Project -RepoRoot $RepoRoot
    $document = Read-PropertiesDocument -Path $resolved.resolvedConfigFile
    $properties = $document.properties
    $saltKey = Get-SaltPropertyKey -Properties $properties
    $saltValue = if (-not [string]::IsNullOrWhiteSpace($saltKey) -and $properties.Contains($saltKey)) { [string]$properties[$saltKey] } else { "" }
    $passwordValue = if ($properties.Contains("spring.datasource.password")) { [string]$properties["spring.datasource.password"] } else { "" }
    $wrapper = Get-PasswordWrapperInfo -PasswordValue $passwordValue
    $dbType = Get-DatabaseType -Url ([string]$properties["spring.datasource.url"]) -Driver ([string]$properties["spring.datasource.driver-class-name"])
    $connectionInfo = Get-DatabaseConnectionInfo -Url ([string]$properties["spring.datasource.url"])
    $configFileItem = Get-Item -LiteralPath $resolved.resolvedConfigFile

    return [ordered]@{
        ok = $true
        projectKey = $resolved.projectKey
        displayName = $resolved.displayName
        configFile = $resolved.configFile
        resolvedConfigFile = $resolved.resolvedConfigFile
        updatedAt = $configFileItem.LastWriteTime.ToString("s")
        summary = [ordered]@{
            springApplicationName = if ($properties.Contains("spring.application.name")) { [string]$properties["spring.application.name"] } else { "" }
            appCode = if ($properties.Contains("app.code")) { [string]$properties["app.code"] } else { "" }
            appName = if ($properties.Contains("app.name")) { Decode-JavaEscapes -Value ([string]$properties["app.name"]) } else { "" }
            serverPort = if ($properties.Contains("server.port")) { [string]$properties["server.port"] } else { "" }
        }
        database = [ordered]@{
            type = $dbType
            driver = if ($properties.Contains("spring.datasource.driver-class-name")) { [string]$properties["spring.datasource.driver-class-name"] } else { "" }
            url = if ($properties.Contains("spring.datasource.url")) { [string]$properties["spring.datasource.url"] } else { "" }
            host = $connectionInfo.host
            port = $connectionInfo.port
            databaseName = $connectionInfo.databaseName
            username = if ($properties.Contains("spring.datasource.username")) { [string]$properties["spring.datasource.username"] } else { "" }
            password = $passwordValue
            salt = $saltValue
            saltKey = $saltKey
            passwordPrefix = $wrapper.prefix
            passwordSuffix = $wrapper.suffix
            passwordWrapped = $wrapper.wrapped
        }
        rawContent = $document.raw
    }
}

function Save-BasicProjectConfig {
    param(
        $Project,
        [string]$RepoRoot,
        [string]$DbType,
        [string]$DbUrl,
        [string]$DbUsername,
        [string]$DbPassword,
        [string]$DbSalt
    )

    $resolved = Get-ResolvedProject -Project $Project -RepoRoot $RepoRoot
    $document = Read-PropertiesDocument -Path $resolved.resolvedConfigFile
    $properties = $document.properties
    $saltKey = Get-SaltPropertyKey -Properties $properties
    if ([string]::IsNullOrWhiteSpace($saltKey) -and -not [string]::IsNullOrWhiteSpace($DbSalt)) {
        $saltKey = "vseaf.vsafe.encryptor.secret-key"
    }

    $currentPassword = if ($properties.Contains("spring.datasource.password")) { [string]$properties["spring.datasource.password"] } else { "" }
    $wrapper = Get-PasswordWrapperInfo -PasswordValue $currentPassword
    $finalPassword = [string]$DbPassword
    $prefixApplied = $false

    if (-not [string]::IsNullOrWhiteSpace($DbSalt) -and -not [string]::IsNullOrWhiteSpace($wrapper.prefix) -and -not $finalPassword.StartsWith($wrapper.prefix)) {
        $finalPassword = $wrapper.prefix + $finalPassword
        if (-not [string]::IsNullOrWhiteSpace($wrapper.suffix) -and -not $finalPassword.EndsWith($wrapper.suffix)) {
            $finalPassword += $wrapper.suffix
        }
        $prefixApplied = $true
    }

    $lines = @($document.lines)
    $driverValue = Resolve-DriverByType -DbType $DbType -CurrentDriver ([string]$properties["spring.datasource.driver-class-name"])
    $lines = Set-PropertyValue -Lines $lines -Key "spring.datasource.driver-class-name" -Value $driverValue
    $lines = Set-PropertyValue -Lines $lines -Key "spring.datasource.url" -Value ([string]$DbUrl)
    $lines = Set-PropertyValue -Lines $lines -Key "spring.datasource.username" -Value ([string]$DbUsername)
    $lines = Set-PropertyValue -Lines $lines -Key "spring.datasource.password" -Value $finalPassword

    if (-not [string]::IsNullOrWhiteSpace($saltKey) -or $properties.Contains("vseaf.vsafe.encryptor.secret-key")) {
        if ([string]::IsNullOrWhiteSpace($saltKey)) {
            $saltKey = "vseaf.vsafe.encryptor.secret-key"
        }
        $lines = Set-PropertyValue -Lines $lines -Key $saltKey -Value ([string]$DbSalt)
    }

    Write-TextUtf8NoBom -Path $resolved.resolvedConfigFile -Content ([string]::Join("`r`n", $lines))

    $message = "Basic database config saved."
    if ($prefixApplied) {
        $message = "Basic database config saved. Existing password prefix was preserved automatically."
    }

    return [ordered]@{
        ok = $true
        projectKey = $resolved.projectKey
        message = $message
        prefixApplied = $prefixApplied
        config = Get-ProjectConfigInfo -Project $Project -RepoRoot $RepoRoot
        updatedAt = (Get-Date).ToString("s")
    }
}

function Save-RawProjectConfig {
    param(
        $Project,
        [string]$RepoRoot,
        [string]$ContentFile
    )

    if ([string]::IsNullOrWhiteSpace($ContentFile)) {
        throw "Missing required argument: ContentFile"
    }

    $resolved = Get-ResolvedProject -Project $Project -RepoRoot $RepoRoot
    $resolvedContentFile = Resolve-FromRepo -RepoRoot $RepoRoot -Value $ContentFile
    if (-not (Test-Path -LiteralPath $resolvedContentFile)) {
        throw "Content file not found: $resolvedContentFile"
    }

    $rawContent = Normalize-PropertiesContent -Content (Read-TextUtf8 -Path $resolvedContentFile)
    Write-TextUtf8NoBom -Path $resolved.resolvedConfigFile -Content $rawContent

    return [ordered]@{
        ok = $true
        projectKey = $resolved.projectKey
        message = "Advanced config saved."
        config = Get-ProjectConfigInfo -Project $Project -RepoRoot $RepoRoot
        updatedAt = (Get-Date).ToString("s")
    }
}
