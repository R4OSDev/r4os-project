function Publish-CoreSdkRelease([string]$Directory, [string]$HistoricalTag) {
    $directoryInfo = Get-Item -LiteralPath $Directory
    $files = @(Get-ChildItem -LiteralPath $directoryInfo.FullName -File)
    $coreRoot = Join-Path $projectRoot 'Repositories/Core'
    $checks = Join-Path $directoryInfo.FullName 'SHA256SUMS.txt'
    $expected = @{}
    foreach ($line in [IO.File]::ReadAllLines($checks)) {
        if (!$line.Trim()) { continue }
        if ($line -cnotmatch '^([0-9a-fA-F]{64})[ \t]+\*?([A-Za-z0-9._-]+)$') { throw 'Invalid SDK checksum entry.' }
        $name = $Matches[2]
        if ($expected.ContainsKey($name)) { throw "Duplicate SDK asset: $name" }
        $expected[$name] = $Matches[1].ToLowerInvariant()
    }
    $expected['SHA256SUMS.txt']=(Get-FileHash -LiteralPath $checks -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($expected.Count -ne $files.Count) { throw 'The checksum list and the SDK asset directory differ.' }
    foreach ($file in $files) {
        if (!$expected.ContainsKey($file.Name) -or (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected[$file.Name]) { throw "SDK checksum mismatch: $($file.Name)" }
    }
    if ($HistoricalTag) {
        if ($HistoricalTag -cnotmatch '^v[0-9]+\.[0-9]+\.[0-9]+$') { throw 'Invalid historical SDK tag.' }
        $tag = 'history/sdk/tags/'+$HistoricalTag
        $commit = (& git -C $coreRoot rev-parse --verify ("refs/tags/"+$tag+'^{commit}')) -join ''
        if ($LASTEXITCODE -or $commit -cnotmatch '^[0-9a-f]{40}$') { throw "Missing imported SDK tag: $tag" }
        $title = 'R4OS SDK '+$HistoricalTag.Substring(1)+' (historical archive)'
        $body = 'Original release files preserved byte for byte from R4OSDev/r4os-sdk. Their manifests describe the original source and download locations.'
    } else {
        $record=Get-Content -Raw -LiteralPath (Join-Path $directoryInfo.FullName 'SDK-Release.json')|ConvertFrom-Json -AsHashtable
        if ($record.interface -cne 'r4os-sdk-package' -or $record.sdk_version -cnotmatch '^[0-9]+\.[0-9]+\.[0-9]+$' -or $record.sdk_source.repository -cne 'https://github.com/R4OSDev/r4os-core.git' -or $record.sdk_source.source_subdir -cne 'SDK') { throw 'Invalid Core SDK release manifest.' }
        $commit = $record.sdk_source.commit
        if ($commit -cnotmatch '^[0-9a-f]{40}$') { throw 'Invalid Core source commit.' }
        & git -C $coreRoot merge-base --is-ancestor $commit refs/remotes/origin/main
        if ($LASTEXITCODE) { throw 'Publish the SDK source commit before publishing its release.' }
        $tag = 'v'+$record.sdk_version
        $title = 'R4OS SDK '+$record.sdk_version
        $body = 'Standalone SDK for Windows and Linux. Download the release assets and verify them with SHA256SUMS.txt and SDK/Tools/Package.ps1. The component profiles and the Core source revision are recorded in SDK-Release.json.'
        foreach ($asset in $record.assets) {
            if (!$expected.ContainsKey($asset.path) -or $expected[$asset.path] -cne $asset.sha256 -or $asset.url -cne ('https://github.com/R4OSDev/r4os-core/releases/download/'+$tag+'/'+$asset.path)) { throw "Invalid public asset mapping: $($asset.path)" }
        }
    }
    $credentials = Read-Credentials
    $headers = @{Authorization='Bearer '+$credentials.Token;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
    $api = 'https://api.github.com/repos/R4OSDev/r4os-core/releases'
    function Request([string]$Method,[string]$Url,$Body) {
        $arguments = @{Uri=$Url;Method=$Method;Headers=$headers;TimeoutSec=120}
        if ($null -ne $Body) { $arguments.Body=$Body|ConvertTo-Json -Compress; $arguments.ContentType='application/json' }
        Invoke-RestMethod @arguments
    }
    $release = $null
    for ($page=1; !$release; $page++) {
        $rows = Request Get ($api+'?per_page=100&page='+$page) $null
        foreach ($row in $rows) { if ($row.tag_name -ceq $tag) { $release=$row; break } }
        if ($rows.Count -lt 100) { break }
    }
    if (!$release) {
        $release=Request Post $api @{tag_name=$tag;target_commitish=$commit;name=$title;body=$body;draft=$true;make_latest='false'}
    }
    $remote=@{}
    foreach ($asset in $release.assets) {
        if (!$expected.ContainsKey($asset.name) -or $asset.digest -cne ('sha256:'+$expected[$asset.name])) { throw "Existing release asset differs: $($asset.name)" }
        $remote[$asset.name]=$asset
    }
    foreach ($file in $files) {
        if ($remote.ContainsKey($file.Name)) { continue }
        if (!$release.draft) { throw "Published SDK release is incomplete: $tag" }
        $url='https://uploads.github.com/repos/R4OSDev/r4os-core/releases/'+$release.id+'/assets?name='+[Uri]::EscapeDataString($file.Name)
        $asset=Invoke-RestMethod -Uri $url -Method Post -Headers $headers -ContentType 'application/octet-stream' -InFile $file.FullName -TimeoutSec 900
        if ($asset.size -ne $file.Length -or $asset.digest -cne ('sha256:'+$expected[$file.Name])) { throw "Upload verification failed: $($file.Name)" }
    }
    if ($release.draft) {
        $latest=if ($HistoricalTag) { 'false' } else { 'true' }
        $release=Request Patch ($api+'/'+$release.id) @{draft=$false;make_latest=$latest}
    }
    $published=Invoke-RestMethod -Uri ($api+'/'+$release.id) -TimeoutSec 60
    if ($published.draft -or $published.tag_name -cne $tag -or $published.assets.Count -ne $files.Count) { throw 'Public SDK release inventory differs.' }
    foreach ($asset in $published.assets) {
        $file = Get-Item -LiteralPath (Join-Path $directoryInfo.FullName $asset.name)
        if ($asset.size -ne $file.Length -or $asset.digest -cne ('sha256:'+$expected[$asset.name])) { throw "Public SDK asset differs: $($asset.name)" }
    }
    Write-Host ($published.html_url+' ('+$files.Count+' verified assets)')
}
