[CmdletBinding()]
param(
    [switch]$Push,
    [switch]$Pull,
    [switch]$Query,
    [switch]$Delete,
    [switch]$Changed,
    [switch]$Workspace,
    [switch]$Project,
    [switch]$DevKit,
    [switch]$Docs,
    [switch]$Core,
    [string]$CoreSdkDirectory,
    [string]$HistoricalSdkTag,
    [switch]$Contract,
    [switch]$SDK,
    [switch]$Libraries,
    [switch]$Kernel,
    [switch]$Recovery,
    [switch]$Distribution,
    [switch]$Organization,
    [string]$App,
    [string]$Service,
    [string]$Diagnostic,
    [string]$Driver,
    [string]$Protocol,
    [string]$Subsystem,
    [Parameter(Position = 0)]
    [AllowEmptyString()]
    [string]$CommitMessage = '',
    [switch]$Preview
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$organizationName = 'R4OSDev'
$credentialFile = Join-Path $PSScriptRoot 'Credentials/Github.json'
$changedScript = Join-Path $PSScriptRoot 'GithubChanged.ps1'

function Invoke-GitCommand {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot,

        [Parameter(Mandatory = $true)]
        [string[]]$Arguments
    )

    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = @(& git -C $RepositoryRoot @Arguments 2>&1)
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorAction
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        Output = @($output | ForEach-Object { [string]$_ })
    }
}

function Write-CommandOutput([object[]]$Output) {
    foreach ($line in $Output) {
        Write-Host ([string]$line)
    }
}

function Assert-GitSuccess([psobject]$Result, [string]$Message) {
    if ($Result.ExitCode -eq 0) { return }
    Write-CommandOutput $Result.Output
    throw $Message
}

function Invoke-WithEnvironment([hashtable]$Values, [scriptblock]$Operation) {
    $previous = @{}
    foreach ($name in $Values.Keys) {
        $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        [Environment]::SetEnvironmentVariable($name, [string]$Values[$name], 'Process')
    }
    try {
        return & $Operation
    }
    finally {
        foreach ($name in $Values.Keys) {
            [Environment]::SetEnvironmentVariable($name, $previous[$name], 'Process')
        }
    }
}

function New-CentralTarget([string]$Key) {
    switch ($Key) {
        'project' {
            $label = 'Project'; $root = $projectRoot; $name = 'r4os-project'
            $description = 'R4OS multi-repository project workspace.'; $allowInit = $false; $defaultCommit = 'Projektstand sichern'
        }
        'devkit' {
            $label = 'DevKit'; $root = Join-Path $projectRoot 'DevKit'; $name = 'r4os-devkit'
            $description = 'Local-only R4OS development files; remote repository retired.'; $allowInit = $false; $defaultCommit = ''
        }
        'docs' {
            $label = 'Docs'; $root = Join-Path $projectRoot 'Docs'; $name = 'r4os-docs'
            $description = 'R4OS project documentation and inventories.'; $allowInit = $true; $defaultCommit = 'Dokumentationsstand sichern'
        }
        'core' {
            $label = 'Core'; $root = Join-Path $projectRoot 'Repositories/Core'; $name = 'r4os-core'
            $description = 'R4OS kernel, platform contract and standalone SDK.'; $allowInit = $true; $defaultCommit = 'Core-Stand sichern'
        }
        'contract' {
            $label = 'Contract'; $root = Join-Path $projectRoot 'Repositories/Contract'; $name = 'r4os-contract'
            $description = 'Canonical API and ABI contract for R4OS.'; $allowInit = $false; $defaultCommit = ''
        }
        'sdk' {
            $label = 'SDK'; $root = Join-Path $projectRoot 'Repositories/SDK'; $name = 'r4os-sdk'
            $description = 'Host-neutral SDK and platform bindings for R4OS.'; $allowInit = $false; $defaultCommit = ''
        }
        'libraries' {
            $label = 'Libraries'; $root = Join-Path $projectRoot 'Repositories/Libraries'; $name = 'r4os-libraries'
            $description = 'Official independent runtime libraries for R4OS.'; $allowInit = $true; $defaultCommit = 'Library-Stand sichern'
        }
        'kernel' {
            $label = 'Kernel'; $root = Join-Path $projectRoot 'Repositories/Kernel'; $name = 'r4os-kernel'
            $description = 'R4OS kernel, boot integration and kernel-owned tests.'; $allowInit = $false; $defaultCommit = ''
        }
        'recovery' {
            $label = 'Recovery'; $root = Join-Path $projectRoot 'Repositories/Recovery'; $name = 'r4os-recovery'
            $description = 'Independent R4OS recovery environment with a lightweight kernel and a pinned console runtime.'; $allowInit = $true; $defaultCommit = 'Recovery-Stand sichern'
        }
        'distribution' {
            $label = 'Distribution'; $root = Join-Path $projectRoot 'Repositories/Distribution'; $name = 'r4os-distribution'
            $description = 'R4OS image assembly, release configuration and distribution-owned host tools.'; $allowInit = $true; $defaultCommit = 'Distribution-Stand sichern'
        }
        'organization' {
            $label = 'Organisationsprofil'; $root = Join-Path $projectRoot 'Repositories/Organization'; $name = '.github'
            $description = 'Public R4OS organization profile and community metadata.'; $allowInit = $true; $defaultCommit = 'Organisationsprofil aktualisieren'
        }
        default { throw ('Unbekanntes Repositoryziel: ' + $Key) }
    }

    return [pscustomobject]@{
        Key = $Key
        Label = $label
        Root = [IO.Path]::GetFullPath($root)
        Name = $name
        Remote = 'https://github.com/' + $organizationName + '/' + $name + '.git'
        Description = $description
        Private = $false
        AllowInit = $allowInit
        Flag = '-' + $Key
        Component = ''
        DefaultCommitMessage = $defaultCommit
    }
}

function New-ComponentTarget([string]$Kind, [string]$ComponentName) {
    if ([string]::IsNullOrWhiteSpace($ComponentName)) {
        throw ('Fuer -' + $Kind + ' ist ein Komponentenname erforderlich.')
    }
    if ($ComponentName -cnotmatch '^[A-Za-z0-9][A-Za-z0-9-]*$') {
        throw 'Der Komponentenname darf nur Buchstaben, Ziffern und Bindestriche enthalten.'
    }

    switch ($Kind) {
        'app' { $directory = 'Apps'; $label = 'Anwendung'; $description = 'Independent R4OS application' }
        'service' { $directory = 'Services'; $label = 'Dienst'; $description = 'Independent R4OS service' }
        'diagnostic' { $directory = 'Diagnostics'; $label = 'Diagnose'; $description = 'Independent R4OS diagnostic' }
        'driver' { $directory = 'Drivers'; $label = 'Treiber'; $description = 'Independent R4OS driver module' }
        'protocol' { $directory = 'Protocols'; $label = 'Protokoll'; $description = 'Independent R4OS protocol module' }
        'subsystem' { $directory = 'Subsystems'; $label = 'Subsystem'; $description = 'Independent R4OS subsystem host' }
        default { throw ('Unbekannte Komponentenrolle: ' + $Kind) }
    }

    $slug = $ComponentName.ToLowerInvariant()
    $repositoryName = 'r4os-' + $Kind + '-' + $slug
    return [pscustomobject]@{
        Key = $Kind + '-' + $slug
        Label = $label + ' ' + $ComponentName
        Root = [IO.Path]::GetFullPath((Join-Path $projectRoot ('Repositories/' + $directory + '/' + $ComponentName)))
        Name = $repositoryName
        Remote = 'https://github.com/' + $organizationName + '/' + $repositoryName + '.git'
        Description = $description + ' ' + $ComponentName + '.'
        Private = $false
        AllowInit = $true
        Flag = '-' + $Kind
        Component = $ComponentName
        DefaultCommitMessage = $ComponentName + '-Stand sichern'
    }
}

function Get-SelectedTarget {
    $targets = [Collections.Generic.List[object]]::new()
    foreach ($entry in @(
        [pscustomobject]@{ Selected = [bool]$Project; Key = 'project' },
        [pscustomobject]@{ Selected = [bool]$DevKit; Key = 'devkit' },
        [pscustomobject]@{ Selected = [bool]$Docs; Key = 'docs' },
        [pscustomobject]@{ Selected = [bool]$Core; Key = 'core' },
        [pscustomobject]@{ Selected = [bool]$Contract; Key = 'contract' },
        [pscustomobject]@{ Selected = [bool]$SDK; Key = 'sdk' },
        [pscustomobject]@{ Selected = [bool]$Libraries; Key = 'libraries' },
        [pscustomobject]@{ Selected = [bool]$Kernel; Key = 'kernel' },
        [pscustomobject]@{ Selected = [bool]$Recovery; Key = 'recovery' },
        [pscustomobject]@{ Selected = [bool]$Distribution; Key = 'distribution' },
        [pscustomobject]@{ Selected = [bool]$Organization; Key = 'organization' }
    )) {
        if ($entry.Selected) { $targets.Add((New-CentralTarget $entry.Key)) }
    }

    foreach ($entry in @(
        [pscustomobject]@{ Value = $App; Kind = 'app' },
        [pscustomobject]@{ Value = $Service; Kind = 'service' },
        [pscustomobject]@{ Value = $Diagnostic; Kind = 'diagnostic' },
        [pscustomobject]@{ Value = $Driver; Kind = 'driver' },
        [pscustomobject]@{ Value = $Protocol; Kind = 'protocol' },
        [pscustomobject]@{ Value = $Subsystem; Kind = 'subsystem' }
    )) {
        if (-not [string]::IsNullOrWhiteSpace([string]$entry.Value)) {
            $targets.Add((New-ComponentTarget $entry.Kind ([string]$entry.Value)))
        }
    }

    if ($targets.Count -ne 1) {
        throw 'Genau ein Repositoryziel ist erforderlich.'
    }
    return $targets[0]
}

function Get-WorkspaceTargets {
    $targets = [Collections.Generic.List[object]]::new()
    foreach ($key in @('core', 'libraries')) {
        $targets.Add((New-CentralTarget $key))
    }
    foreach ($role in @(
        [pscustomobject]@{ Directory = 'Apps'; Kind = 'app' },
        [pscustomobject]@{ Directory = 'Services'; Kind = 'service' },
        [pscustomobject]@{ Directory = 'Diagnostics'; Kind = 'diagnostic' },
        [pscustomobject]@{ Directory = 'Drivers'; Kind = 'driver' },
        [pscustomobject]@{ Directory = 'Protocols'; Kind = 'protocol' },
        [pscustomobject]@{ Directory = 'Subsystems'; Kind = 'subsystem' }
    )) {
        $roleRoot = Join-Path $projectRoot ('Repositories/' + $role.Directory)
        if (-not (Test-Path -LiteralPath $roleRoot -PathType Container)) { continue }
        foreach ($directory in @(Get-ChildItem -LiteralPath $roleRoot -Directory | Sort-Object Name)) {
            $manifest = Join-Path $directory.FullName 'module.R4MF'
            $gitDirectory = Join-Path $directory.FullName '.git'
            if (-not (Test-Path -LiteralPath $manifest -PathType Leaf) -and
                -not (Test-Path -LiteralPath $gitDirectory)) {
                continue
            }
            $targets.Add((New-ComponentTarget $role.Kind $directory.Name))
        }
    }
    foreach ($key in @('recovery', 'distribution', 'docs', 'organization', 'project')) {
        $targets.Add((New-CentralTarget $key))
    }
    return @($targets)
}

function Read-Credentials {
    if (-not (Test-Path -LiteralPath $credentialFile -PathType Leaf)) {
        throw ('GitHub-Zugangsdaten fehlen: ' + $credentialFile + '. Bitte zuerst Tools/Setup ausfuehren.')
    }
    try {
        $value = Get-Content -Raw -LiteralPath $credentialFile | ConvertFrom-Json
    }
    catch {
        throw ('GitHub-Zugangsdaten sind kein gueltiges JSON: ' + $credentialFile)
    }
    $user = [string]$value.user
    $token = [string]$value.token
    if ([string]::IsNullOrWhiteSpace($user) -or [string]::IsNullOrWhiteSpace($token)) {
        throw 'GitHub-Benutzername oder Token fehlt.'
    }
    if ($user -eq 'DEIN_GITHUB_BENUTZERNAME' -or $token -eq 'github_pat_DEIN_TOKEN') {
        throw ('Bitte Benutzername und Token in ' + $credentialFile + ' eintragen.')
    }
    return [pscustomobject]@{ User = $user; Token = $token }
}

function Ensure-LocalRepository([psobject]$Target) {
    if (Test-Path -LiteralPath (Join-Path $Target.Root '.git')) { return }
    if (-not $Target.AllowInit) {
        throw ($Target.Root + ' ist kein Git-Repository.')
    }
    if (-not (Test-Path -LiteralPath $Target.Root)) {
        [void](New-Item -ItemType Directory -Path $Target.Root)
    }
    elseif (-not (Test-Path -LiteralPath $Target.Root -PathType Container)) {
        throw ($Target.Root + ' ist kein Verzeichnis.')
    }

    $result = Invoke-GitCommand $Target.Root @('init', '-b', 'main')
    Assert-GitSuccess $result ($Target.Label + ' konnte nicht als Git-Repository initialisiert werden.')
    Write-Host ($Target.Label + ' wurde lokal als Git-Repository initialisiert.')
}

function Assert-MainBranch([psobject]$Target) {
    $result = Invoke-GitCommand $Target.Root @('branch', '--show-current')
    Assert-GitSuccess $result ($Target.Label + ': Branch konnte nicht gelesen werden.')
    $branch = ($result.Output -join '').Trim()
    if ($branch -cne 'main') {
        throw ($Target.Label + ' muss auf dem Branch main stehen.')
    }
}

function Ensure-Origin([psobject]$Target) {
    $result = Invoke-GitCommand $Target.Root @('remote', 'get-url', 'origin')
    if ($result.ExitCode -ne 0) {
        $add = Invoke-GitCommand $Target.Root @('remote', 'add', 'origin', $Target.Remote)
        Assert-GitSuccess $add ($Target.Label + ': origin konnte nicht angelegt werden.')
        return
    }
    $current = ($result.Output -join '').Trim()
    if (-not $current.Equals($Target.Remote, [StringComparison]::OrdinalIgnoreCase)) {
        throw ('origin zeigt auf ' + $current + ' statt auf ' + $Target.Remote + '.')
    }
}

function Ensure-GitIdentity([psobject]$Target, [psobject]$Credentials) {
    $name = Invoke-GitCommand $Target.Root @('config', '--get', 'user.name')
    if ($name.ExitCode -ne 0) {
        Assert-GitSuccess (Invoke-GitCommand $Target.Root @('config', 'user.name', $Credentials.User)) 'Git-Benutzername konnte nicht gesetzt werden.'
    }
    $email = Invoke-GitCommand $Target.Root @('config', '--get', 'user.email')
    if ($email.ExitCode -ne 0) {
        Assert-GitSuccess (Invoke-GitCommand $Target.Root @('config', 'user.email', ($Credentials.User + '@users.noreply.github.com'))) 'Git-E-Mail konnte nicht gesetzt werden.'
    }
}

function Set-CanonicalShellModes([psobject]$Target) {
    if ($Target.Key -cne 'project') { return }
    foreach ($relativePath in @(
        'Tools/Setup.sh',
        'Tools/Github.sh',
        'Tools/Clean.sh',
        'Tools/Build.sh'
    )) {
        $fullPath = Join-Path $Target.Root $relativePath
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) { continue }
        $result = Invoke-GitCommand $Target.Root @('add', '--chmod=+x', '--', $relativePath)
        Assert-GitSuccess $result ('Ausfuehrbarkeitsbit konnte nicht gesetzt werden: ' + $relativePath)
    }
}

function Ensure-GitHubRepository([psobject]$Target, [psobject]$Credentials) {
    $headers = @{
        Accept = 'application/vnd.github+json'
        Authorization = 'Bearer ' + $Credentials.Token
        'X-GitHub-Api-Version' = '2022-11-28'
    }
    $uri = 'https://api.github.com/repos/' + $organizationName + '/' + $Target.Name
    $response = Invoke-WebRequest -Uri $uri -Headers $headers -Method Get -SkipHttpErrorCheck
    if ($response.StatusCode -eq 200) { return }
    if ($response.StatusCode -ne 404) {
        throw ('GitHub-Repository konnte nicht geprueft werden: HTTP ' + $response.StatusCode)
    }

    Write-Host ('GitHub-Repository ' + $organizationName + '/' + $Target.Name + ' wird erstellt.')
    $body = @{
        name = $Target.Name
        description = $Target.Description
        private = [bool]$Target.Private
    } | ConvertTo-Json -Compress
    $createUri = 'https://api.github.com/orgs/' + $organizationName + '/repos'
    $created = Invoke-WebRequest -Uri $createUri -Headers $headers -Method Post -ContentType 'application/json' -Body $body -SkipHttpErrorCheck
    if ($created.StatusCode -notin @(201, 202)) {
        throw ('GitHub-Repository konnte nicht erstellt werden: HTTP ' + $created.StatusCode + ' ' + $created.Content)
    }
}

function Invoke-Pull([psobject]$Target) {
    Assert-NotRetired $Target
    Ensure-LocalRepository $Target
    Assert-MainBranch $Target
    Ensure-Origin $Target

    $environment = @{
        GIT_ASKPASS = ''
        SSH_ASKPASS = ''
        GIT_TERMINAL_PROMPT = '0'
        GCM_INTERACTIVE = 'Never'
    }
    $result = Invoke-WithEnvironment $environment {
        Invoke-GitCommand $Target.Root @('-c', 'credential.helper=', 'pull', '--ff-only', 'origin', 'main')
    }
    Assert-GitSuccess $result ($Target.Label + ' konnte nicht von GitHub gepullt werden.')
    Write-CommandOutput $result.Output
    Write-Host ('ERFOLG: ' + $Target.Root + ' wurde von ' + $organizationName + '/' + $Target.Name + ' aktualisiert.')
}

function Invoke-Push([psobject]$Target) {
    Assert-NotRetired $Target
    if ($Preview) {
        Write-Host ('VORSCHAU: Push ' + $Target.Root + ' -> ' + $Target.Remote)
        if (Test-Path -LiteralPath (Join-Path $Target.Root '.git')) {
            Assert-MainBranch $Target
            $status = Invoke-GitCommand $Target.Root @('status', '--short')
            Assert-GitSuccess $status ($Target.Label + ': Status konnte nicht gelesen werden.')
            Write-CommandOutput $status.Output
        }
        else {
            Write-Host 'Lokales Repository fehlt; Vorschau legt es nicht an.'
        }
        return
    }
    $credentials = Read-Credentials
    Ensure-LocalRepository $Target
    Assert-MainBranch $Target
    Ensure-GitHubRepository $Target $credentials
    Ensure-Origin $Target

    $add = Invoke-GitCommand $Target.Root @('add', '-A')
    Assert-GitSuccess $add ($Target.Label + ': Dateien konnten nicht gestaged werden.')
    Set-CanonicalShellModes $Target

    $diff = Invoke-GitCommand $Target.Root @('diff', '--cached', '--quiet')
    if ($diff.ExitCode -eq 1) {
        Ensure-GitIdentity $Target $credentials
        $message = if ($CommitMessage -ne '') { $CommitMessage } else { $Target.DefaultCommitMessage }
        $commit = Invoke-GitCommand $Target.Root @('commit', '-m', $message)
        Assert-GitSuccess $commit ($Target.Label + ': Commit konnte nicht erstellt werden.')
        Write-CommandOutput $commit.Output
    }
    elseif ($diff.ExitCode -eq 0) {
        Write-Host ('Keine neuen Dateien in ' + $Target.Label + ' zum Committen.')
    }
    else {
        Assert-GitSuccess $diff ($Target.Label + ': Staged-Aenderungen konnten nicht geprueft werden.')
    }

    $basicValue = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($credentials.User + ':' + $credentials.Token))
    $environment = @{
        GIT_ASKPASS = ''
        SSH_ASKPASS = ''
        GIT_TERMINAL_PROMPT = '0'
        GCM_INTERACTIVE = 'Never'
        GIT_CONFIG_COUNT = '1'
        GIT_CONFIG_KEY_0 = 'http.extraHeader'
        GIT_CONFIG_VALUE_0 = 'Authorization: Basic ' + $basicValue
    }
    $pushArguments = @('-c', 'credential.helper=', 'push', '-u')
    if ($Target.Key -ceq 'core') { $pushArguments += '--follow-tags' }
    $pushResult = Invoke-WithEnvironment $environment {
        Invoke-GitCommand $Target.Root ($pushArguments + @('origin', 'main'))
    }
    Assert-GitSuccess $pushResult ($Target.Label + ' konnte nicht nach GitHub gepusht werden.')
    Write-CommandOutput $pushResult.Output
    Write-Host ('ERFOLG: ' + $Target.Root + ' wurde nach ' + $organizationName + '/' + $Target.Name + ' gepusht.')
}

function Invoke-ChangedPush {
    if (-not (Test-Path -LiteralPath $changedScript -PathType Leaf)) {
        throw ('Sammel-Push-Skript fehlt: ' + $changedScript)
    }
    $arguments = [Collections.Generic.List[string]]::new()
    $arguments.Add('-NoLogo'); $arguments.Add('-NoProfile'); $arguments.Add('-File'); $arguments.Add($changedScript)
    if ($CommitMessage -ne '') { $arguments.Add('-CommitMessage'); $arguments.Add($CommitMessage) }
    if ($Preview) { $arguments.Add('-Preview') }
    & pwsh @($arguments.ToArray())
    if ($LASTEXITCODE -ne 0) { throw ('Sammel-Push fehlgeschlagen, Exitcode ' + $LASTEXITCODE + '.') }
}

function Assert-NotRetired([psobject]$Target) {
    if ($Target.Key -ceq 'devkit') {
        throw 'DevKit bleibt ausschliesslich lokal; Push, Pull und eine Neuanlage von r4os-devkit sind gesperrt. Eigenstaendige Komponenten behalten ihre separaten Repositoryziele.'
    }
    $path = Join-Path $PSScriptRoot 'RetiredRepositories.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return }
    $catalog = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
    if (@($catalog.repositories | Where-Object { $_.name -ceq $Target.Name }).Count -ne 0) {
        throw ('Repository wurde abgeloest und wird nicht neu angelegt: ' + $Target.Name)
    }
}

function Invoke-DevKitRemoteRetirement([psobject]$Target) {
    # This exception retires only the parent remote. The local .git and every
    # installed/nested repository remain intact; no recursive removal occurs.
    if ($Target.Key -cne 'devkit' -or $Target.Name -cne 'r4os-devkit' -or
        $Target.Root -cne [IO.Path]::GetFullPath((Join-Path $projectRoot 'DevKit'))) {
        throw 'Die lokale DevKit-Ausnahme gilt nur fuer R4OSDev/r4os-devkit.'
    }
    $catalog = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'RetiredRepositories.json') | ConvertFrom-Json
    $entries = @($catalog.repositories | Where-Object { $_.name -ceq $Target.Name })
    if ($entries.Count -ne 1) { throw 'Ein eindeutiger DevKit-Stilllegungseintrag fehlt.' }
    $entry = $entries[0]
    if ($entry.verified -isnot [bool] -or -not $entry.verified -or
        $entry.local_only -isnot [bool] -or -not $entry.local_only -or
        $entry.preserve_local -isnot [bool] -or -not $entry.preserve_local -or
        [string]$entry.source_commit -cnotmatch '^[0-9a-f]{40}$') {
        throw 'Die ausschliesslich entfernte DevKit-Stilllegung ist nicht belegt.'
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Target.Root '.git') -PathType Container)) { throw 'Lokale DevKit-Historie fehlt.' }
    if ((Get-Item -LiteralPath $Target.Root).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Kein DevKit-Remoteabbau ueber einen Verzeichnislink.' }
    Assert-MainBranch $Target
    $origin = Invoke-GitCommand $Target.Root @('remote', 'get-url', 'origin')
    Assert-GitSuccess $origin 'DevKit-Origin nicht lesbar.'
    if (($origin.Output -join '').Trim() -cne $Target.Remote) { throw 'DevKit-Origin stimmt nicht mit dem kanonischen oeffentlichen Ziel ueberein.' }
    $head = Invoke-GitCommand $Target.Root @('rev-parse', 'HEAD')
    Assert-GitSuccess $head 'DevKit-Commit nicht lesbar.'
    if (($head.Output -join '').Trim() -cne $entry.source_commit) { throw 'DevKit-Quellcommit weicht vom Stilllegungseintrag ab.' }
    if ($Preview) {
        Write-Host 'VORSCHAU: Nur R4OSDev/r4os-devkit auf GitHub loeschen; lokale Dateien, Git-Historie und Unterrepositories bleiben erhalten. Vorher werden alle oeffentlichen Git-Referenzen gesichert.'
        return
    }
    $credentials = Read-Credentials
    $headers = @{ Accept='application/vnd.github+json'; Authorization=('Bearer ' + $credentials.Token); 'X-GitHub-Api-Version'='2022-11-28' }
    $uri = 'https://api.github.com/repos/' + $organizationName + '/' + $Target.Name
    $remote = Invoke-WebRequest -Uri $uri -Headers $headers -Method Get -MaximumRedirection 0 -SkipHttpErrorCheck
    if ($remote.StatusCode -ne 200) { throw ('DevKit-Remote nicht bestaetigt: HTTP ' + $remote.StatusCode + '; keine Loeschung, lokalen Bestand erhalten.') }
    $identity = $remote.Content | ConvertFrom-Json
    if ($identity.private -or $identity.full_name -cne ($organizationName + '/' + $Target.Name)) { throw 'DevKit-Remote ist nicht das erwartete oeffentliche Repository.' }
    $remoteHead = Invoke-WebRequest -Uri ($uri + '/commits/main') -Headers $headers -Method Get -MaximumRedirection 0 -SkipHttpErrorCheck
    if ($remoteHead.StatusCode -ne 200 -or ($remoteHead.Content | ConvertFrom-Json).sha -cne $entry.source_commit) { throw 'GitHub-main stimmt nicht mit der erhaltenen lokalen DevKit-Historie ueberein.' }
    $remoteRefs = Invoke-GitCommand $Target.Root @('-c', 'credential.helper=', 'ls-remote', '--heads', '--tags', $Target.Remote)
    Assert-GitSuccess $remoteRefs 'Oeffentliche DevKit-Referenzen nicht lesbar.'
    $localRefs = Invoke-GitCommand $Target.Root @('show-ref')
    Assert-GitSuccess $localRefs 'Lokale DevKit-Referenzen nicht lesbar.'
    $savedTips = @($localRefs.Output | ForEach-Object { ($_ -split '\s+')[0] })
    foreach ($line in $remoteRefs.Output) {
        if ($line -match '\^\{\}$') { continue }
        if (($line -split '\s+')[0] -cnotin $savedTips) { throw 'Ein oeffentlicher DevKit-Branch-/Tagstand fehlt in der lokalen Sicherung.' }
    }
    $archive = Join-Path $projectRoot ('ExFiles/RetiredRepositories/' + $Target.Name + '-' + [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ'))
    [IO.Directory]::CreateDirectory($archive) | Out-Null
    $bundle = Join-Path $archive 'history.bundle'
    Assert-GitSuccess (Invoke-GitCommand $Target.Root @('bundle', 'create', $bundle, '--all')) 'DevKit-Git-Historie konnte nicht gesichert werden.'
    Assert-GitSuccess (Invoke-GitCommand $Target.Root @('bundle', 'verify', $bundle)) 'DevKit-Git-Sicherung ist ungueltig.'
    [IO.File]::WriteAllText((Join-Path $archive 'retirement.json'), ($entry | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $archive 'github-repository.json'), $remote.Content, [Text.UTF8Encoding]::new($false))
    $unchangedHead = Invoke-WebRequest -Uri ($uri + '/commits/main') -Headers $headers -Method Get -MaximumRedirection 0 -SkipHttpErrorCheck
    if ($unchangedHead.StatusCode -ne 200 -or ($unchangedHead.Content | ConvertFrom-Json).sha -cne $entry.source_commit) { throw 'DevKit-main wurde waehrend der Sicherung geaendert; Remote nicht loeschen.' }
    $deleted = Invoke-WebRequest -Uri $uri -Headers $headers -Method Delete -MaximumRedirection 0 -SkipHttpErrorCheck
    if ($deleted.StatusCode -ne 204) { throw ('GitHub-Loeschung des DevKit abgelehnt: HTTP ' + $deleted.StatusCode + '; lokaler Bestand bleibt erhalten.') }
    $absent = Invoke-WebRequest -Uri $uri -Headers $headers -Method Get -MaximumRedirection 0 -SkipHttpErrorCheck
    if ($absent.StatusCode -ne 404) { throw ('DevKit-Remote-Loeschung nicht bestaetigt: HTTP ' + $absent.StatusCode + '; Sicherung pruefen, nicht blind wiederholen.') }
    # Only this repository's default push URL is disabled. Nested .git configs
    # and remotes are independent and are never changed by this command.
    Assert-GitSuccess (Invoke-GitCommand $Target.Root @('config', '--local', 'remote.origin.pushurl', 'disabled://local-only/r4os-devkit')) 'Lokale DevKit-Pushsperre konnte nicht gesetzt werden.'
    $receipt = @{ repository=$identity.full_name; repository_id=$identity.id; source_commit=$entry.source_commit; remote_deleted_utc=[DateTime]::UtcNow.ToString('o'); local_preserved=$true; bundle_sha256=(Get-FileHash -LiteralPath $bundle).Hash.ToLowerInvariant() }
    [IO.File]::WriteAllText((Join-Path $archive 'receipt.json'), ($receipt | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
    Write-Host ('GitHub-Repository entfernt: ' + $identity.full_name + '; DevKit und Unterrepositories bleiben lokal erhalten. Sicherung: ' + $archive)
}

function Invoke-Retirement([psobject]$Target) {
    if ($Target.Key -ceq 'devkit') { Invoke-DevKitRemoteRetirement $Target; return }
    if ($Target.Key -cin @('kernel','contract','sdk')) {
        . (Join-Path $PSScriptRoot 'GithubCoreRetirement.ps1')
        Invoke-CoreRetirement $Target
        return
    }
    if ($Target.Flag -notin @('-app', '-diagnostic')) { throw '-Delete ist auf ein einzelnes App-/Diagnoserepository begrenzt.' }
    $catalogPath = Join-Path $PSScriptRoot 'RetiredRepositories.json'
    $catalog = Get-Content -Raw -LiteralPath $catalogPath | ConvertFrom-Json
    $matches = @($catalog.repositories | Where-Object { $_.name -ceq $Target.Name })
    if ($matches.Count -ne 1) { throw 'Ein eindeutiger abgeschlossener Migrationseintrag fehlt.' }
    $migration = $matches[0]
    if ($migration.verified -isnot [bool] -or -not $migration.verified -or $migration.replacement -cne 'r4os-diagnostic-spectra' -or
        [string]$migration.source_commit -notmatch '^[0-9a-f]{40}$' -or
        [string]$migration.replacement_commit -notmatch '^[0-9a-f]{40}$') { throw 'Migration ist nicht als geprueft belegt.' }
    if (-not (Test-Path -LiteralPath (Join-Path $Target.Root '.git') -PathType Container)) { throw 'Lokales Quellrepository fehlt.' }
    if ((Get-Item -LiteralPath $Target.Root).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Kein Loeschen ueber einen Repository-Link.' }
    Assert-MainBranch $Target
    $origin = Invoke-GitCommand $Target.Root @('remote', 'get-url', 'origin')
    Assert-GitSuccess $origin 'Origin nicht lesbar.'
    if (($origin.Output -join '').Trim() -cne $Target.Remote) { throw 'Origin stimmt nicht exakt mit dem kanonischen oeffentlichen Ziel ueberein.' }
    $head = Invoke-GitCommand $Target.Root @('rev-parse', 'HEAD')
    Assert-GitSuccess $head 'Commit nicht lesbar.'
    if (($head.Output -join '').Trim() -cne $migration.source_commit) { throw 'Quellcommit weicht vom Migrationsbeleg ab.' }
    $status = Invoke-GitCommand $Target.Root @('status', '--porcelain')
    Assert-GitSuccess $status 'Arbeitsstand nicht lesbar.'
    if ($status.Output.Count) { throw 'Repository hat ungesicherte Aenderungen.' }
    if ($Preview) {
        Write-Host ('Gepruefte Migration: ' + $Target.Name + ' -> ' + $migration.replacement + '; Archiv, Remote-Loeschung, lokale Loeschung.')
        return
    }
    $credentials = Read-Credentials
    $headers = @{ Accept='application/vnd.github+json'; Authorization=('Bearer ' + $credentials.Token); 'X-GitHub-Api-Version'='2022-11-28' }
    $uri = 'https://api.github.com/repos/' + $organizationName + '/' + $Target.Name
    $remote = Invoke-WebRequest -Uri $uri -Headers $headers -Method Get -SkipHttpErrorCheck
    if ($remote.StatusCode -ne 200) { throw ('Quellrepository nicht bestaetigt: HTTP ' + $remote.StatusCode) }
    $identity = $remote.Content | ConvertFrom-Json
    if ($identity.private -or $identity.full_name -cne ($organizationName + '/' + $Target.Name)) { throw 'Remote ist nicht das erwartete oeffentliche Repository.' }
    $remoteHead = Invoke-WebRequest -Uri ($uri + '/commits/main') -Headers $headers -Method Get -SkipHttpErrorCheck
    if ($remoteHead.StatusCode -ne 200 -or ($remoteHead.Content | ConvertFrom-Json).sha -cne $migration.source_commit) { throw 'GitHub-main hat sich seit der geprueften Uebernahme veraendert.' }
    $replacementUri = 'https://api.github.com/repos/' + $organizationName + '/' + $migration.replacement
    $replacement = Invoke-WebRequest -Uri $replacementUri -Headers $headers -Method Get -SkipHttpErrorCheck
    if ($replacement.StatusCode -ne 200 -or ($replacement.Content | ConvertFrom-Json).private) { throw 'Oeffentlicher Ersatz fehlt.' }
    $replacementCommit = Invoke-WebRequest -Uri ($replacementUri + '/commits/' + $migration.replacement_commit) -Headers $headers -Method Get -SkipHttpErrorCheck
    if ($replacementCommit.StatusCode -ne 200) { throw 'Gepruefter Ersatzcommit fehlt auf GitHub.' }
    # Every public branch/tag tip must be in the local bundle; never discard
    # a remote branch just because local main contains the migrated source.
    $remoteRefs = Invoke-GitCommand $Target.Root @('-c', 'credential.helper=', 'ls-remote', '--heads', '--tags', $Target.Remote)
    Assert-GitSuccess $remoteRefs 'Oeffentliche Git-Referenzen konnten nicht geprueft werden.'
    $localRefs = Invoke-GitCommand $Target.Root @('show-ref')
    Assert-GitSuccess $localRefs 'Lokale Git-Referenzen konnten nicht geprueft werden.'
    $savedTips = @($localRefs.Output | ForEach-Object { ($_ -split '\s+')[0] })
    foreach ($line in $remoteRefs.Output) {
        if ($line -match '\^\{\}$') { continue }
        if (($line -split '\s+')[0] -cnotin $savedTips) { throw 'Ein oeffentlicher Branch-/Tagstand fehlt im lokalen Git-Archiv.' }
    }
    $archive = Join-Path $projectRoot ('ExFiles/RetiredRepositories/' + $Target.Name + '-' + [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ'))
    [IO.Directory]::CreateDirectory($archive) | Out-Null
    $bundle = Join-Path $archive 'history.bundle'
    $saved = Invoke-GitCommand $Target.Root @('bundle', 'create', $bundle, '--all')
    Assert-GitSuccess $saved 'Git-Historie konnte nicht gesichert werden.'
    $verified = Invoke-GitCommand $Target.Root @('bundle', 'verify', $bundle)
    Assert-GitSuccess $verified 'Git-Archiv ist ungueltig.'
    [IO.File]::WriteAllText((Join-Path $archive 'migration.json'), ($migration | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    $deleted = Invoke-WebRequest -Uri $uri -Headers $headers -Method Delete -SkipHttpErrorCheck
    if ($deleted.StatusCode -ne 204) { throw ('GitHub-Loeschung abgelehnt: HTTP ' + $deleted.StatusCode + '; lokales Repository bleibt erhalten.') }
    $absent = Invoke-WebRequest -Uri $uri -Headers $headers -Method Get -SkipHttpErrorCheck
    if ($absent.StatusCode -ne 404) { throw ('Remote-Loeschung nicht bestaetigt: HTTP ' + $absent.StatusCode + '; lokales Repository bleibt erhalten.') }
    $receipt = @{ repository=$identity.full_name; source_commit=$migration.source_commit; replacement_commit=$migration.replacement_commit; remote_deleted_utc=[DateTime]::UtcNow.ToString('o'); bundle_sha256=(Get-FileHash -LiteralPath $bundle).Hash.ToLowerInvariant() }
    [IO.File]::WriteAllText((Join-Path $archive 'receipt.json'), ($receipt | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
    Remove-Item -LiteralPath $Target.Root -Recurse -Force
    Write-Host ('Entfernt: ' + $identity.full_name + '; lokale Git-Historie: ' + $archive)
}

function Show-Usage {
    Write-Host 'Verwendung:'
    Write-Host '  Github.bat|Github.sh -Push -Core -CoreSdkDirectory DIRECTORY [-HistoricalSdkTag vVERSION]'
    Write-Host '  Github.bat|Github.sh -Push -Changed ["Commit-Beschreibung"]'
    Write-Host '  Github.bat|Github.sh -Pull -Project|-Docs|-Core|-Libraries|-Recovery|-Distribution|-Organization'
    Write-Host '  Github.bat|Github.sh -Push -Project|-Docs|-Core|-Libraries|-Recovery|-Distribution|-Organization ["Commit-Beschreibung"]'
    Write-Host '  Github.bat|Github.sh -Pull -App|-Service|-Diagnostic|-Driver|-Protocol|-Subsystem NAME'
    Write-Host '  Github.bat|Github.sh -Push -App|-Service|-Diagnostic|-Driver|-Protocol|-Subsystem NAME ["Commit-Beschreibung"]'
    Write-Host '  Github.bat|Github.sh -Delete -App|-Diagnostic NAME [-Preview] (nur gepruefte Ablosungen im Katalog)'
    Write-Host '  Github.bat|Github.sh -Delete -Kernel|-Contract|-SDK [-Preview] (archivierte Core-Vorgaenger)'
    Write-Host '  Github.bat|Github.sh -Delete -DevKit [-Preview] (nur Remote; gesamter lokaler Bestand bleibt)'
}

function Set-InteractiveSelection {
    Write-Host 'GitHub-Aktion auswaehlen:'
    Write-Host '  [1] Push'
    Write-Host '  [2] Pull'
    $actionChoice = Read-Host 'Auswahl'
    if ($actionChoice -eq '1') { $script:Push = $true }
    elseif ($actionChoice -eq '2') { $script:Pull = $true }
    else { throw 'Ungueltige Auswahl.' }

    if ($script:Push) {
        Write-Host 'Push-Modus auswaehlen:'
        Write-Host '  [1] Alle geaenderten Repositories'
        Write-Host '  [2] Einzelnes Repository'
        $modeChoice = Read-Host 'Auswahl'
        if ($modeChoice -eq '1') { $script:Changed = $true; return }
        if ($modeChoice -ne '2') { throw 'Ungueltige Auswahl.' }
    }

    Write-Host 'Repository: Project, Docs, Core, Libraries, Recovery, Distribution, Organization, App, Service, Diagnostic, Driver, Protocol oder Subsystem. DevKit ist nur lokal.'
    $targetChoice = (Read-Host 'Ziel').Trim().ToLowerInvariant()
    switch ($targetChoice) {
        'project' { $script:Project = $true }
        'devkit' { $script:DevKit = $true }
        'docs' { $script:Docs = $true }
        'core' { $script:Core = $true }
        'contract' { $script:Contract = $true }
        'sdk' { $script:SDK = $true }
        'libraries' { $script:Libraries = $true }
        'kernel' { $script:Kernel = $true }
        'recovery' { $script:Recovery = $true }
        'distribution' { $script:Distribution = $true }
        'organization' { $script:Organization = $true }
        'app' { $script:App = Read-Host 'Komponentenname'; $PSBoundParameters['App'] = $script:App }
        'service' { $script:Service = Read-Host 'Komponentenname'; $PSBoundParameters['Service'] = $script:Service }
        'diagnostic' { $script:Diagnostic = Read-Host 'Komponentenname'; $PSBoundParameters['Diagnostic'] = $script:Diagnostic }
        'driver' { $script:Driver = Read-Host 'Komponentenname'; $PSBoundParameters['Driver'] = $script:Driver }
        'protocol' { $script:Protocol = Read-Host 'Komponentenname'; $PSBoundParameters['Protocol'] = $script:Protocol }
        'subsystem' { $script:Subsystem = Read-Host 'Komponentenname'; $PSBoundParameters['Subsystem'] = $script:Subsystem }
        default { throw 'Ungueltiges Repositoryziel.' }
    }
}

try {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        throw 'Git wurde nicht gefunden.'
    }

    $actionCount = @(@([bool]$Push, [bool]$Pull, [bool]$Query, [bool]$Delete) | Where-Object { $_ }).Count
    if ($actionCount -eq 0) {
        Set-InteractiveSelection
        $actionCount = @(@([bool]$Push, [bool]$Pull, [bool]$Query, [bool]$Delete) | Where-Object { $_ }).Count
    }
    if ($actionCount -ne 1) { throw 'Genau eine Aktion (-Push, -Pull, -Query oder -Delete) ist erforderlich.' }

    if ($CoreSdkDirectory -or $HistoricalSdkTag) {
        if (!$Push -or !$Core -or $Changed -or !$CoreSdkDirectory -or $Preview) { throw 'Use -Push -Core -CoreSdkDirectory DIRECTORY for an SDK publication.' }
        $selected = Get-SelectedTarget
        . (Join-Path $PSScriptRoot 'GithubCoreRelease.ps1')
        Publish-CoreSdkRelease $CoreSdkDirectory $HistoricalSdkTag
        exit 0
    }
    if ($Changed) {
        if (-not $Push -or $Query -or $Pull) { throw '-Changed ist nur mit -Push erlaubt.' }
        Invoke-ChangedPush
        exit 0
    }

    if ($Workspace) {
        if (-not $Query) { throw '-Workspace ist nur mit -Query erlaubt.' }
        foreach ($workspaceTarget in @(Get-WorkspaceTargets)) {
            Write-Output (@(
                $workspaceTarget.Key,
                $workspaceTarget.Label,
                $workspaceTarget.Root,
                $workspaceTarget.Name,
                $workspaceTarget.Remote,
                $(if ($workspaceTarget.AllowInit) { '1' } else { '0' }),
                $workspaceTarget.Flag,
                $workspaceTarget.Component
            ) -join '|')
        }
        exit 0
    }

    $target = Get-SelectedTarget
    if (($Push -or $Pull) -and $target.Key -in @('contract','sdk','kernel')) {
        throw 'Kernel, Contract und SDK werden gemeinsam mit -Core synchronisiert.'
    }
    if ($Query) {
        Write-Output (@($target.Key, $target.Label, $target.Root, $target.Name, $target.Remote, $(if ($target.AllowInit) { '1' } else { '0' })) -join '|')
        exit 0
    }
    if ($Delete) { Invoke-Retirement $target; exit 0 }
    if ($Pull -and $Preview) { throw '-Preview fuer Pull ist nicht implementiert; es wurde nichts aktualisiert.' }
    if ($Pull) { Invoke-Pull $target; exit 0 }
    Invoke-Push $target
    exit 0
}
catch {
    Write-Error ('GitHub-Aktion fehlgeschlagen: ' + $_.Exception.Message)
    Show-Usage
    exit 1
}
