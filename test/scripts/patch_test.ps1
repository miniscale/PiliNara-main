# Run with pwsh after resolving dependencies against a clean SDK. This test copies
# only patch inputs and replaces flutter pub get with an offline resolver fixture.
$ErrorActionPreference = 'Stop'
$project = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path
$sourceConfig = Join-Path $project '.dart_tool/package_config.json'
$packages = (Get-Content -LiteralPath $sourceConfig -Raw | ConvertFrom-Json).packages
function Get-SourcePackage([string]$name) {
    $entry = $packages | Where-Object name -CEQ $name
    if (-not $entry.rootUri) { throw "Resolve $name before running this test" }
    $base = [uri]::new(([uri]::new($sourceConfig)).AbsoluteUri)
    return [uri]::new($base, [string]$entry.rootUri).LocalPath
}

function Copy-PatchInputs($patchFiles, $source, $destination) {
    foreach ($patch in $patchFiles) {
        foreach ($line in [IO.File]::ReadLines($patch.FullName)) {
            if ($line -notmatch '^--- a/(.+)$') { continue }
            $file = $Matches[1]
            if ($file -match '^/|\.\.|:') { throw "Unexpected patch path $file" }
            $target = Join-Path $destination $file
            $null = [IO.Directory]::CreateDirectory((Split-Path $target))
            Copy-Item -LiteralPath (Join-Path $source $file) -Destination $target
        }
    }
}

function flutter {
    if ("$args" -ne 'pub get' -or (Get-Location).Path -ne $app) { throw 'Unexpected flutter invocation' }
    if ((Split-Path $env:PUB_CACHE) -ne $env:RUNNER_TEMP) { throw 'Expected a fresh isolated cache' }
    if ($scenario -eq 'pub-error') { $global:LASTEXITCODE = 17; return }
    $hosted = "$env:PUB_CACHE/hosted/custom host"
    $material = "$hosted/material_ui-1.0"
    $cupertino = "$hosted/cupertino_ui-1.0"
    Copy-PatchInputs (Get-ChildItem "$scripts/material/*.patch") $materialSource $material
    $null = New-Item -ItemType Directory -Path "$hosted/material_ui-99.0"
    $entries = @(@{ name = 'material_ui'; rootUri = ([uri]::new($material)).AbsoluteUri })
    if ($scenario -eq 'ios') {
        Copy-PatchInputs (Get-ChildItem "$scripts/cupertino/*.patch") $cupertinoSource $cupertino
        $relative = [IO.Path]::GetRelativePath("$app/.dart_tool", $cupertino).Replace('\', '/').Replace(' ', '%20')
        $entries += @{ name = 'cupertino_ui'; rootUri = $relative }
    }
    if ($scenario -eq 'external') { $entries[0].rootUri = ([uri]::new($shared)).AbsoluteUri }
    if ($scenario -eq 'missing') { $entries = @() }
    @{ packages = $entries } | ConvertTo-Json -Depth 4 | Set-Content "$app/.dart_tool/package_config.json"
    $global:LASTEXITCODE = 0
}

$sdkSource = [IO.Path]::GetFullPath((Join-Path (Get-SourcePackage flutter) '../..'))
$materialSource = Get-SourcePackage material_ui
$cupertinoSource = Get-SourcePackage cupertino_ui
$saved = @{}
foreach ($key in 'RUNNER_TEMP','FLUTTER_ROOT','PUB_CACHE','GITHUB_ENV','GITHUB_PATH','GITHUB_WORKSPACE') {
    $saved[$key] = [Environment]::GetEnvironmentVariable($key)
}
$temp = [IO.Directory]::CreateTempSubdirectory('pili-patch-').FullName
try {
    $shared = Join-Path $temp 'shared cache'
    $null = New-Item -ItemType Directory -Path $shared
    Set-Content "$shared/marker" 'unchanged'
    foreach ($scenario in 'android','iOS','Linux','macOS','windows','pub-error','external','missing','patch-error') {
        $app = Join-Path $temp $scenario
        $scripts = Join-Path $app 'lib/scripts'
        $env:GITHUB_WORKSPACE = $app
        $env:RUNNER_TEMP = Join-Path $app 'runner temp'
        $env:GITHUB_ENV = Join-Path $app 'github-env'
        $env:GITHUB_PATH = Join-Path $app 'github-path'
        $env:FLUTTER_ROOT = Join-Path $app 'sdk'
        $env:PUB_CACHE = $shared
        $null = New-Item -ItemType Directory -Path "$app/lib", "$app/.dart_tool", $env:RUNNER_TEMP, "$env:FLUTTER_ROOT/packages/flutter"
        git init --quiet $app
        git init --quiet $env:FLUTTER_ROOT
        Copy-Item -Recurse -LiteralPath "$project/lib/scripts" -Destination $scripts
        Copy-Item "$sdkSource/packages/flutter/pubspec.yaml" "$env:FLUTTER_ROOT/packages/flutter"
        $sdkPatches = Get-ChildItem "$scripts/*.patch" -Exclude 'bottom_sheet_ios_piliplus.patch','geetest_ios.patch','newlibmpv.patch'
        Copy-PatchInputs $sdkPatches $sdkSource $env:FLUTTER_ROOT
        if ($scenario -eq 'ios') {
            Copy-PatchInputs (Get-Item "$scripts/bottom_sheet_ios_piliplus.patch", "$scripts/geetest_ios.patch") $project $app
        }
        if ($scenario -eq 'patch-error') { Set-Content "$scripts/modal_barrier.patch" 'invalid patch' }
        $expected = @{
            'pub-error' = 'flutter pub get failed'
            'patch-error' = 'git apply failed for lib/scripts/modal_barrier.patch'
            external = 'outside this build'
            missing = 'Expected one resolved'
        }[$scenario]
        try {
            & "$scripts/patch.ps1" $scenario 6>$null 2>$null
            if ($expected) { throw "Unexpected success for $scenario" }
        } catch {
            if (-not $expected -or $_.Exception.Message -notmatch $expected) { throw }
            if ($scenario -eq 'patch-error' -and $env:PUB_CACHE -ne $shared) { throw 'Continued after patch failure' }
            Write-Host "PASS $scenario rejected"
            continue
        }
        $hosted = "$env:PUB_CACHE/hosted/custom host"
        if ((Get-Content $env:GITHUB_ENV) -ne "PUB_CACHE=$env:PUB_CACHE" -or
            (Get-Content $env:GITHUB_PATH) -ne (Join-Path $env:PUB_CACHE 'bin') -or
            (Get-ChildItem "$hosted/material_ui-99.0") -or
            -not (Select-String -Quiet 'this.horizontalDragGestureRecognizer' "$env:FLUTTER_ROOT/packages/flutter/lib/src/widgets/page_view.dart") -or
            -not (Select-String -Quiet 'typedef TabBarLayoutCallback' "$hosted/material_ui-1.0/lib/src/tabs.dart")) {
            throw "Incomplete patching for $scenario"
        }
        if ($scenario -eq 'ios' -and -not (Select-String -Quiet 'route.popGestureEnabled_' "$hosted/cupertino_ui-1.0/lib/src/route.dart")) {
            throw 'Missing Cupertino patch'
        }
        Write-Host "PASS $scenario"
    }
    if ((Get-Content "$shared/marker") -ne 'unchanged') { throw 'Shared cache modified' }
} finally {
    foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) }
    if ((Resolve-Path -LiteralPath $temp).Path -eq $temp -and (Split-Path $temp -Leaf) -like 'pili-patch-*') {
        Remove-Item -LiteralPath $temp -Recurse -Force
    }
}
