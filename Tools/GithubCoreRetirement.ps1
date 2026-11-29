# One-time retirement of the three public repositories imported into R4OS Core.
function Invoke-CoreRetirement([psobject]$Target) {
    $parts = @{ kernel='Kernel'; contract='Contract'; sdk='SDK' }
    $part = $parts[$Target.Key]
    $slug = 'r4os-'+$Target.Key
    $root = [IO.Path]::GetFullPath((Join-Path $projectRoot ('Repositories/'+$part)))
    if (!$part -or $Target.Name -cne $slug -or $root -cne $Target.Root -or $organizationName -cne 'R4OSDev') { throw 'Unknown Core retirement target.' }
    $archive = Join-Path $projectRoot 'ExFiles/RetiredRepositories/core-0.95'
    $core = Join-Path $projectRoot 'Repositories/Core'
    $full = Get-Content -Raw -LiteralPath (Join-Path $archive 'full-0.95.69.json') | ConvertFrom-Json -AsHashtable
    $excluded = @($parts.Keys | ForEach-Object {'R4OSDev/r4os-'+$_} | Sort-Object)
    if ($full.version -cne '0.95.69' -or $full.profile -cne 'full' -or $full.status -cne 'completed' -or
        $full.job -cnotmatch '^[a-f0-9]{32}$' -or !$full.fresh_build -or $full.modules -lt 1 -or
        $full.image_sha256 -cnotmatch '^[a-f0-9]{64}$' -or $full.package_sha256 -cnotmatch '^[a-f0-9]{64}$' -or
        (Compare-Object $excluded @($full.excluded_remote_sources | Sort-Object))) { throw 'Verified Full build record missing or incomplete.' }
    $metaRoot = Join-Path $archive ('github/'+$slug)
    $old = Get-Content -Raw -LiteralPath (Join-Path $metaRoot 'metadata.json') | ConvertFrom-Json
    if ($old.full_name -cne ('R4OSDev/'+$slug) -or $old.private) { throw 'Archived GitHub identity differs.' }
    $saved = Get-Content -Raw -LiteralPath (Join-Path $archive ('git/'+$slug+'-public.json')) | ConvertFrom-Json -AsHashtable
    $bundle = Join-Path $archive ('git/'+$slug+'-public.bundle')
    if ((Get-FileHash -LiteralPath $bundle -Algorithm SHA256).Hash -ine $saved.bundle_sha256) { throw 'Archived Git bundle differs.' }
    $uri = 'https://api.github.com/repos/'+$old.full_name
    $credentials = Read-Credentials
    $headers = @{Authorization='Bearer '+$credentials.Token;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'}
    function Read-Remote([string]$Path,[switch]$Public) {
        $argsForRequest=@{Uri=$Path;Method='Get';MaximumRedirection=0;SkipHttpErrorCheck=$true;TimeoutSec=60}
        if (!$Public) { $argsForRequest.Headers=$headers }
        Invoke-WebRequest @argsForRequest
    }
    $receipt = Join-Path $archive ($slug+'-retirement.json')
    $intent = Join-Path $archive ($slug+'-retirement-intent.json')
    function Save-RetirementRecord([string]$Path,$Data) {
        $temporary = $Path+'.'+[Guid]::NewGuid().ToString('N')
        [IO.File]::WriteAllText($temporary,($Data | ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
        [IO.File]::Move($temporary,$Path,$true)
    }
    $deleteStatus = $null
    $remote = Read-Remote $uri
    if ($remote.StatusCode -eq 404 -and (Test-Path -LiteralPath $intent)) {
        $approved = Get-Content -Raw -LiteralPath $intent | ConvertFrom-Json
        if ($approved.repository_id -ne $old.id -or $approved.full_job -cne $full.job -or $approved.bundle_sha256 -cne $saved.bundle_sha256) { throw 'Persisted retirement identity differs.' }
    } else {
        if ($remote.StatusCode -ne 200) { throw "Repository lookup returned HTTP $($remote.StatusCode)." }
        $current=$remote.Content | ConvertFrom-Json
        if ($current.id -ne $old.id -or $current.full_name -cne $old.full_name -or $current.private) { throw 'Current GitHub identity differs.' }
        if (!(Test-Path -LiteralPath (Join-Path $root '.git') -PathType Container) -or ((Get-Item -LiteralPath $root).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Expected a local source checkout at the canonical path.'
        }
        $localHead = Invoke-GitCommand $root @('rev-parse','HEAD')
        $localOrigin = Invoke-GitCommand $root @('remote','get-url','origin')
        $workingTree = Invoke-GitCommand $root @('status','--porcelain','--untracked-files=all')
        Assert-GitSuccess $localHead 'Cannot read the local source revision.'
        Assert-GitSuccess $localOrigin 'Cannot read the local source origin.'
        Assert-GitSuccess $workingTree 'Cannot inspect local changes.'
        if (($localOrigin.Output -join '') -cne $Target.Remote -or ($localHead.Output -join '') -cne $saved.refs['refs/heads/main'] -or $workingTree.Output.Count) {
            throw 'The canonical source checkout differs from the archived revision.'
        }
        $publishedRefs = Invoke-GitCommand $core @('ls-remote','--refs','https://github.com/R4OSDev/r4os-core.git',('refs/tags/history/'+$Target.Key+'/*'))
        Assert-GitSuccess $publishedRefs 'Cannot read the imported public Core refs.'
        $published = @{}
        foreach ($line in $publishedRefs.Output) {
            $object,$refname = $line -split '\s+',2
            $published[$refname] = $object
        }
        $refs = Invoke-GitCommand $core @('ls-remote','--refs',$Target.Remote)
        Assert-GitSuccess $refs 'Failed to read source refs.'
        if ($refs.Output.Count -ne $saved.refs.Count) { throw 'Public source refs changed.' }
        foreach ($line in $refs.Output) {
            $hash,$ref = $line -split '\s+',2
            if ($saved.refs[$ref] -cne $hash) { throw "Source ref changed: $ref" }
            $name='refs/tags/history/'+$Target.Key+'/'+$ref.Substring(5)
            $localTag = Invoke-GitCommand $core @('rev-parse','--verify',$name)
            Assert-GitSuccess $localTag 'The local history tag is missing.'
            if ($published[$name] -cne ($localTag.Output -join '')) { throw "Published Core history differs: $ref" }
            $tag = Invoke-GitCommand $core @('rev-parse',($name+'^{commit}'))
            Assert-GitSuccess $tag 'Imported Core ref missing.'
            $original = Invoke-GitCommand $core @('rev-parse',($hash+'^{commit}'))
            Assert-GitSuccess $original 'Original source revision missing.'
            if (($tag.Output -join '') -cne ($original.Output -join '')) { throw "Core history differs: $ref" }
        }
        foreach ($endpoint in @('issues?state=all','pulls?state=all','releases')) {
            $filename=$endpoint.Split('?')[0]+'.json'
            $former=@(Get-Content -Raw -LiteralPath (Join-Path $metaRoot $filename) | ConvertFrom-Json -NoEnumerate)[0]
            $url=$uri+'/'+$endpoint+$(if ($endpoint.Contains('?')){'&per_page=100'}else{'?per_page=100'})
            $response=Read-Remote $url
            if ($response.StatusCode -ne 200) { throw "Cannot verify $filename, HTTP $($response.StatusCode)." }
            $items=ConvertFrom-Json $response.Content -NoEnumerate
            if ($former.Count -ne $items.Count) { throw "Public $filename changed." }
            foreach ($item in $items) {
                $matched=@($former | Where-Object {$_.id -eq $item.id})
                if ($matched.Count -ne 1 -or $matched[0].updated_at -cne $item.updated_at) { throw "Public record changed in $filename." }
                if ($filename -ceq 'releases.json') {
                    if ($item.assets.Count -ne $matched[0].assets.Count) { throw "Release assets changed in $($item.tag_name)." }
                    $tag='history/sdk/tags/'+$item.tag_name
                    $copy=Read-Remote ('https://api.github.com/repos/R4OSDev/r4os-core/releases/tags/'+$tag)
                    if ($copy.StatusCode -ne 200) { throw "Archived Core release unavailable: $tag" }
                    $assets=($copy.Content | ConvertFrom-Json).assets
                    if ($assets.Count -ne $item.assets.Count) { throw "Core asset list differs: $tag" }
                    foreach ($asset in $item.assets) {
                        $file=Join-Path $metaRoot ($item.tag_name+'/'+$asset.name)
                        $digest='sha256:'+(Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
                        $equal=@($assets | Where-Object {$_.name -ceq $asset.name -and $_.size -eq $asset.size -and $_.digest -ceq $digest})
                        if ($equal.Count -ne 1 -or ($asset.digest -and $asset.digest -cne $digest)) { throw "Archived asset differs: $($asset.name)" }
                    }
                }
            }
        }
        $record=@{repository=$old.full_name;repository_id=$old.id;source_commit=$saved.refs['refs/heads/main'];full_job=$full.job;bundle_sha256=$saved.bundle_sha256}
        if ($Preview) { Write-Host ('Verified retirement preview for '+$old.full_name); return }
        Save-RetirementRecord $intent $record
        $deleted=Invoke-WebRequest -Uri $uri -Headers $headers -Method Delete -MaximumRedirection 0 -SkipHttpErrorCheck -TimeoutSec 60
        if ($deleted.StatusCode -ne 204) { throw "GitHub retirement returned HTTP $($deleted.StatusCode) for $($old.full_name)." }
        $deleteStatus = [int]$deleted.StatusCode
    }
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        $authenticatedStatus = [int](Read-Remote $uri).StatusCode
        $publicStatus = [int](Read-Remote $uri -Public).StatusCode
        if ($authenticatedStatus -eq 404 -and $publicStatus -eq 404) { break }
        if ($attempt -eq 4 -or $authenticatedStatus -notin @(200,404) -or $publicStatus -notin @(200,404)) {
            throw "GitHub absence could not be verified (authenticated $authenticatedStatus, public $publicStatus)."
        }
        Start-Sleep -Seconds 2
    }
    if (!$Preview -and !(Test-Path -LiteralPath $receipt)) {
        Save-RetirementRecord $receipt @{repository=$old.full_name;repository_id=$old.id;full_job=$full.job;status='deleted';delete_http=$deleteStatus;authenticated_http=$authenticatedStatus;public_http=$publicStatus;verified_utc=[DateTime]::UtcNow.ToString('o')}
    }
    Write-Host ('GitHub retirement verified for '+$old.full_name)
}
