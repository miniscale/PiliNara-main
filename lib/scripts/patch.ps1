param(
    [string]$platform = ""
)

$ErrorActionPreference = 'Stop'
$workspace = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path
if (-not $env:FLUTTER_ROOT -or -not (Test-Path -LiteralPath "$env:FLUTTER_ROOT/packages/flutter/pubspec.yaml")) {
    throw 'Set FLUTTER_ROOT to a clean, disposable Flutter SDK before applying patches.'
}

function Invoke-Patches([string]$directory, [string[]]$files) {
    foreach ($file in $files) {
        git -C $directory apply (Join-Path $workspace $file)
        if ($LASTEXITCODE -ne 0) { throw "git apply failed for $file in $directory (exit $LASTEXITCODE)" }
        Write-Host "$file applied"
    }
}

function Get-PackageRoot([string]$name) {
    $entries = @($config.packages | Where-Object { $_.name -ceq $name })
    if ($entries.Count -ne 1 -or -not $entries[0].rootUri) {
        throw "Expected one resolved $name rootUri in $configPath"
    }
    $uri = [uri]::new($configUri, [string]$entries[0].rootUri)
    if (-not $uri.IsFile) { throw "Unsupported rootUri for $name ($uri)" }
    $root = [IO.Path]::GetFullPath($uri.LocalPath)
    $relative = [IO.Path]::GetRelativePath($env:PUB_CACHE, $root)
    if ([IO.Path]::IsPathRooted($relative) -or $relative -match '^\.\.?([\\/]|$)') {
        throw "Refusing to patch $name outside this build's PUB_CACHE ($root)"
    }
    # A path dependency or link must never redirect writes into a shared cache.
    $directory = Get-Item -LiteralPath $root
    if (-not $directory.PSIsContainer) { throw "Missing package directory for $name ($root)" }
    while ($directory -and $directory.FullName -ne $env:PUB_CACHE) {
        if ($directory.LinkType) { throw "Refusing linked directory $directory for $name" }
        $directory = $directory.Parent
    }
    if (-not $directory) { throw "Unable to verify $name inside PUB_CACHE ($root)" }
    return $root
}

# set `gestureSettings`
$BottomSheetAndroidPatch = "lib/scripts/bottom_sheet_android.patch"

# https://github.com/bggRGjQaUbCoE/PiliPlus/issues/1906
$BottomSheetIOSFlutterPatch = "lib/scripts/bottom_sheet_ios_flutter.patch"
$BottomSheetIOSPiliPlusPatch = "lib/scripts/bottom_sheet_ios_piliplus.patch"

# https://github.com/bggRGjQaUbCoE/PiliPlus/issues/1662
# handle bottom scroll event
$ScrollViewPatch = "lib/scripts/scroll_view.patch"

# https://github.com/bggRGjQaUbCoE/PiliPlus/issues/2106
# use `TouchGestureRecognizer` on all platforms
$TextSelectionPatch = "lib/scripts/text_selection.patch"

# https://github.com/bggRGjQaUbCoE/PiliPlus/issues/1947
$NavigatorPatch = "lib/scripts/navigator.patch"

# fix predictive back direction after popping a nested route
# (route below mounts the transition with a null back event during another
#  route's gesture; direction tween is never recomputed on later gestures)
$PredictiveBackPatch = "lib/scripts/predictive_back_page_transitions_builder.patch"

# https://github.com/bggRGjQaUbCoE/PiliPlus/issues/2107
$ImageAnimPatch = "lib/scripts/image_anim.patch"

# remove `_scheduleRebuild`
$LayoutBuilderPatch = "lib/scripts/layout_builder.patch"

# https://github.com/bggRGjQaUbCoE/PiliPlus/issues/2308
$NavigationDrawerPatch = "lib/scripts/navigation_drawer.patch"

# apply text color to icon color
$PopupMenuPatch = "lib/scripts/popup_menu.patch"

# remove `Hero` effect
$FABPatch = "lib/scripts/fab.patch"

# https://github.com/flutter/flutter/issues/139890
# https://github.com/flutter/flutter/issues/174689
# separator support
# clamp handle offset
# widgetspan selection support
# clear selection when tapping outside
# free selection if there is only one text
# clamp dragging selection behavior on Android
# show selection menu if secondary tap position is in text region on desktop
$SelectableRegionPatch = "lib/scripts/selectable_region.patch"

# https://github.com/flutter/flutter/issues/132047
# https://github.com/flutter/flutter/issues/174689
$EditableTextPatch = "lib/scripts/editable_text.patch"

# set `selectAllOnFocus` to `false` by default
$TextFieldPatch = "lib/scripts/text_field.patch"

# notify `userScrollDirection` only if position is actually changing
$ScrollPositionPatch = "lib/scripts/scroll_position.patch"

# expose `_shouldIgnorePointer`
$ScrollablePatch = "lib/scripts/scrollable.patch"

# expose
$ScaffoldPatch = "lib/scripts/scaffold.patch"

# fix nested scrollable gesture
# custom `HorizontalDragGestureRecognizer` support
$ScrollableGesturePatch = "lib/scripts/scrollable_gesture.patch"

# expose
$DraggableScrollableSheetPatch = "lib/scripts/draggable_scrollable_sheet.patch"

# expose
$TextPatch = "lib/scripts/text.patch"

# expose
$TextPainterPatch = "lib/scripts/text_painter.patch"

$SliverPatch = "lib/scripts/sliver.patch"

$RefreshIndicatorPatch = "lib/scripts/refresh_indicator.patch"

$MediaQueryPatch = "lib/scripts/media_query.patch"

# TODO: remove
# https://github.com/flutter/flutter/issues/124078
# https://github.com/flutter/flutter/pull/183261
$NullSafetySelectableRegionPatch = "lib/scripts/null_safety_for_selectable_region.patch"

# TODO: remove
# https://github.com/flutter/flutter/issues/90223
$ModalBarrierPatch = "lib/scripts/modal_barrier.patch"

# TODO: remove
# https://github.com/flutter/flutter/issues/182466
$MouseCursorPatch = "lib/scripts/mouse_cursor.patch"

$GeetestIOSPatch = "lib/scripts/geetest_ios.patch"

$DoubleTapGesturePatch = "lib/scripts/double_tap_gesture.patch"

if ($platform -eq "ios") {
    Invoke-Patches $workspace @($BottomSheetIOSPiliPlusPatch, $GeetestIOSPatch)
}

$patches = @($ModalBarrierPatch, $TextSelectionPatch, $MouseCursorPatch,
            $ImageAnimPatch, $LayoutBuilderPatch, $NavigationDrawerPatch,
            $PopupMenuPatch, $FABPatch, $NullSafetySelectableRegionPatch,
            $SelectableRegionPatch, $EditableTextPatch, $TextFieldPatch,
            $ScrollPositionPatch, $ScrollablePatch, $ScrollableGesturePatch,
            $DraggableScrollableSheetPatch, $ScaffoldPatch, $TextPatch,
            $TextPainterPatch, $SliverPatch, $RefreshIndicatorPatch,
            $DoubleTapGesturePatch, $MediaQueryPatch)

switch ($platform) {
    "android" {
        $patches += $BottomSheetAndroidPatch
        $patches += $ScrollViewPatch
        $patches += $NavigatorPatch
        $patches += $PredictiveBackPatch
    }
    "ios" {
        $patches += $ScrollViewPatch
        $patches += $BottomSheetIOSFlutterPatch
        $patches += $NavigatorPatch
    }
}

Invoke-Patches $env:FLUTTER_ROOT $patches

$BottomSheetAndroidPatchMaterial = "lib/scripts/material/bottom_sheet_android.patch"

$BottomSheetIOSFlutterMaterialPatchMaterial = "lib/scripts/material/bottom_sheet_ios_flutter_material.patch"

$ModalBarrierPatchMaterial = "lib/scripts/material/modal_barrier_material.patch"

$NavigationDrawerPatchMaterial = "lib/scripts/material/navigation_drawer.patch"

$PopupMenuPatchMaterial = "lib/scripts/material/popup_menu.patch"

$FABPatchMaterial = "lib/scripts/material/fab.patch"

$TextFieldPatchMaterial = "lib/scripts/material/text_field.patch"

$ScaffoldPatchMaterial = "lib/scripts/material/scaffold.patch"

$RefreshIndicatorPatchMaterial = "lib/scripts/material/refresh_indicator.patch"

$TabsPatchMaterial = "lib/scripts/material/tabs.patch"

$patches_material = @($ModalBarrierPatchMaterial, $NavigationDrawerPatchMaterial, $PopupMenuPatchMaterial,
                    $FABPatchMaterial, $TextFieldPatchMaterial, $ScaffoldPatchMaterial, $RefreshIndicatorPatchMaterial,
                    $TabsPatchMaterial)

switch ($platform) {
    "android" {
        $patches_material += $BottomSheetAndroidPatchMaterial
    }
    "ios" {
        $patches_material += $BottomSheetIOSFlutterMaterialPatchMaterial
    }
}

# Resolve in a fresh cache. Never select, delete or patch a shared hosted package.
$temp = $env:RUNNER_TEMP ?? [IO.Path]::GetTempPath()
$env:PUB_CACHE = (New-Item -ItemType Directory -Path (Join-Path $temp "pili-pub-$([guid]::NewGuid())")).FullName
Push-Location -LiteralPath $workspace
try {
    flutter pub get
    if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed (exit $LASTEXITCODE)" }
} finally {
    Pop-Location
}

$configPath = Join-Path $workspace '.dart_tool/package_config.json'
$configUri = [uri]::new(([uri]::new($configPath)).AbsoluteUri)
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$previousCeiling = $env:GIT_CEILING_DIRECTORIES
try {
    # git apply silently skips package paths if it discovers a parent repository.
    $env:GIT_CEILING_DIRECTORIES = $env:PUB_CACHE
    Invoke-Patches (Get-PackageRoot 'material_ui') $patches_material
    if ($platform -eq 'ios') {
        Invoke-Patches (Get-PackageRoot 'cupertino_ui') 'lib/scripts/cupertino/bottom_sheet_ios_flutter.patch'
    }
} finally {
    $env:GIT_CEILING_DIRECTORIES = $previousCeiling
}

if ($env:GITHUB_ENV) {
    Add-Content -LiteralPath $env:GITHUB_ENV -Value "PUB_CACHE=$env:PUB_CACHE"
}
if ($env:GITHUB_PATH) {
    Add-Content -LiteralPath $env:GITHUB_PATH -Value (Join-Path $env:PUB_CACHE 'bin')
}
