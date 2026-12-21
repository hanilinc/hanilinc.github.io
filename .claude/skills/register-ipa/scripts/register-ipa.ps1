<#
.SYNOPSIS
  IPA를 해석해 apps/<폴더>에 등록하고 index.html을 갱신한다.
  -Ipa를 생략하면 저장소 루트의 *.ipa를 모두 처리한다. -Inspect는 아무것도 바꾸지 않는다.
#>
[CmdletBinding()]
param(
    [string[]]$Ipa,
    [string]$Name,
    [string]$Title,
    [string]$Icon,
    [switch]$Inspect,
    [switch]$Force,
    [string]$RepoRoot = (Join-Path $PSScriptRoot '..\..\..\..')
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$BaseUrl = 'https://hanilinc.github.io'
$RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path
$AppsDir = Join-Path $RepoRoot 'apps'
$IndexPath = Join-Path $RepoRoot 'index.html'
$Utf8 = New-Object Text.UTF8Encoding($false)
$Latin1 = [Text.Encoding]::GetEncoding(28591)

Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem, System.Drawing
if (-not ('IpaPlist' -as [type])) {
    Add-Type -TypeDefinition ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'IpaTools.cs'))) -ReferencedAssemblies System.Drawing, System.Xml
}

function Read-EntryBytes($Entry) {
    $memory = New-Object IO.MemoryStream
    $stream = $Entry.Open()
    try { $stream.CopyTo($memory) } finally { $stream.Dispose() }
    return , $memory.ToArray()
}

function ConvertTo-Escaped([string]$Text) { [Security.SecurityElement]::Escape($Text) }

function Read-Ipa([string]$Path) {
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $infoEntry = $zip.Entries | Where-Object { $_.FullName -match '^Payload/[^/]+\.app/Info\.plist$' } | Select-Object -First 1
        if (-not $infoEntry) { throw 'Payload/*.app/Info.plist가 없습니다. 올바른 IPA가 아닙니다.' }
        $root = $infoEntry.FullName -replace 'Info\.plist$', ''
        $info = [IpaPlist]::Parse((Read-EntryBytes $infoEntry))

        $version = $info['CFBundleShortVersionString']
        if (-not $version) { $version = $info['CFBundleVersion'] }
        foreach ($pair in @(@('CFBundleIdentifier', $info['CFBundleIdentifier']), @('버전', $version), @('MinimumOSVersion', $info['MinimumOSVersion']))) {
            if (-not $pair[1]) { throw "Info.plist에 $($pair[0]) 값이 없습니다." }
        }

        # 한국어 이름 > 표시 이름 > 번들 이름
        $title = $null
        $strings = $zip.GetEntry($root + 'ko.lproj/InfoPlist.strings')
        if ($strings) {
            try { $title = ([IpaPlist]::Parse((Read-EntryBytes $strings)))['CFBundleDisplayName'] } catch { }
        }
        if (-not $title) { $title = $info['CFBundleDisplayName'] }
        if (-not $title) { $title = $info['CFBundleName'] }

        # iPhone 아이콘 가운데 가장 큰 것
        $iconBytes = $null
        $iconNames = @()
        $icons = $info['CFBundleIcons']
        if ($icons -and $icons['CFBundlePrimaryIcon']) { $iconNames += $icons['CFBundlePrimaryIcon']['CFBundleIconFiles'] }
        $iconNames += $info['CFBundleIconFiles']
        $candidates = foreach ($iconName in ($iconNames | Where-Object { $_ })) {
            $pattern = '^' + [regex]::Escape($root + ($iconName -replace '\.png$', '')) + '(@\dx)?(~iphone)?\.png$'
            $zip.Entries | Where-Object { $_.FullName -match $pattern }
        }
        $iconEntry = $candidates | Sort-Object Length -Descending | Select-Object -First 1
        if ($iconEntry) { $iconBytes = [IpaPng]::Normalize((Read-EntryBytes $iconEntry)) }

        # 서명 방식과 만료일
        $signing = '알 수 없음'
        $expires = $null
        $installable = $false
        $provEntry = $zip.GetEntry($root + 'embedded.mobileprovision')
        if ($provEntry) {
            $text = $Latin1.GetString((Read-EntryBytes $provEntry))
            $start = $text.IndexOf('<?xml')
            $end = $text.IndexOf('</plist>')
            if ($start -ge 0 -and $end -gt $start) {
                $prov = [IpaPlist]::Parse($Latin1.GetBytes($text.Substring($start, $end + 8 - $start)))
                $expires = ([datetime]$prov['ExpirationDate']).ToLocalTime()
                if ($prov['ProvisionsAllDevices']) { $signing = 'In-House(엔터프라이즈)'; $installable = $true }
                elseif ($prov['ProvisionedDevices']) { $signing = "Ad Hoc/개발용(등록 기기 $($prov['ProvisionedDevices'].Count)대만 설치 가능)"; $installable = $true }
                else { $signing = 'App Store용' }
            }
        }

        [pscustomobject]@{
            BundleId = [string]$info['CFBundleIdentifier']; Title = [string]$title; Version = [string]$version
            MinimumOS = [string]$info['MinimumOSVersion']; IconBytes = $iconBytes
            Signing = $signing; Expires = $expires; Installable = $installable
        }
    }
    finally { $zip.Dispose() }
}

# 이미 등록된 앱은 폴더 이름이 아니라 매니페스트의 번들 ID로 찾는다.
function Find-RegisteredApp([string]$BundleId) {
    foreach ($file in Get-ChildItem -LiteralPath $AppsDir -Recurse -Filter *.plist) {
        $meta = [IpaPlist]::Parse([IO.File]::ReadAllBytes($file.FullName))
        $item = $meta['items'][0]
        if ($item['metadata']['bundle-identifier'] -ne $BundleId) { continue }
        $package = $item['assets'] | Where-Object { $_['kind'] -eq 'software-package' } | Select-Object -First 1
        return [pscustomobject]@{
            Folder = $file.Directory.Name; ManifestName = $file.Name
            IpaName = ($package['url'] -split '/')[-1]
            Title = $item['metadata']['title']; Version = $item['metadata']['bundle-version']
        }
    }
}

function Compare-AppVersion([string]$A, [string]$B) {
    $x = @($A -split '[^\d]+' | Where-Object { $_ }); $y = @($B -split '[^\d]+' | Where-Object { $_ })
    for ($i = 0; $i -lt [Math]::Max($x.Count, $y.Count); $i++) {
        $m = 0L; $n = 0L
        if ($i -lt $x.Count) { $m = [long]$x[$i] }
        if ($i -lt $y.Count) { $n = [long]$y[$i] }
        if ($m -ne $n) { return [Math]::Sign($m - $n) }
    }
    return 0
}

function Get-Manifest($App) {
    $text = @"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>items</key>
	<array>
		<dict>
			<key>assets</key>
			<array>
				<dict>
					<key>kind</key>
					<string>software-package</string>
					<key>url</key>
					<string>$BaseUrl/apps/$($App.Folder)/$($App.IpaName)</string>
				</dict>
			</array>
			<key>metadata</key>
			<dict>
				<key>bundle-identifier</key>
				<string>$(ConvertTo-Escaped $App.BundleId)</string>
				<key>bundle-version</key>
				<string>$(ConvertTo-Escaped $App.Version)</string>
				<key>kind</key>
				<string>software</string>
				<key>title</key>
				<string>$(ConvertTo-Escaped $App.Title)</string>
			</dict>
		</dict>
	</array>
</dict>
</plist>

"@
    return $text -replace "`r`n", "`n"
}

function Get-UpdatedIndex($App) {
    $html = [IO.File]::ReadAllText($IndexPath, $Utf8)
    $newline = if ($html.Contains("`r`n")) { "`r`n" } else { "`n" }
    $html = $html -replace "`r`n", "`n"
    $title = ConvertTo-Escaped $App.Title
    $base = "apps/$($App.Folder)"
    $block = @"
    <li>
      <img src="$base/icon.png" alt="" width="60" height="60">
      <div class="info"><h2>$title</h2><p>버전 $(ConvertTo-Escaped $App.Version) · iOS $(ConvertTo-Escaped $App.MinimumOS) 이상</p></div>
      <a class="btn" href="itms-services://?action=download-manifest&amp;url=$BaseUrl/$base/$($App.ManifestName)" aria-label="$title 설치">설치</a>
    </li>

"@ -replace "`r`n", "`n"

    $existing = [regex]::Match($html, '(?s)    <li>\s*<img src="' + [regex]::Escape($base) + '/icon\.png".*?</li>\n')
    if ($existing.Success) {
        $html = $html.Remove($existing.Index, $existing.Length).Insert($existing.Index, $block)
    }
    else {
        $at = $html.IndexOf("  </ul>`n")
        if ($at -lt 0) { throw 'index.html에서 앱 목록(</ul>)을 찾지 못했습니다.' }
        $html = $html.Insert($at, $block)
    }
    return $html -replace "`n", $newline
}

function Register-Ipa([string]$Path) {
    $file = Get-Item -LiteralPath $Path
    $app = Read-Ipa $file.FullName
    $old = Find-RegisteredApp $app.BundleId
    $problems = @()
    $warnings = @()

    if ($old) {
        if ($Name -and $Name -ne $old.Folder) { $problems += "이미 apps/$($old.Folder)에 등록된 앱이라 -Name을 바꿀 수 없습니다." }
        $folder = $old.Folder; $ipaName = $old.IpaName; $manifestName = $old.ManifestName
        $finalTitle = $old.Title
        if ((Compare-AppVersion $app.Version $old.Version) -lt 0 -and -not $Force) {
            $problems += "등록된 버전($($old.Version))보다 낮은 버전($($app.Version))입니다. 의도한 것이면 -Force를 쓰세요."
        }
    }
    else {
        $folder = if ($Name) { $Name } else { $file.BaseName.ToLowerInvariant() }
        $ipaName = "$folder.ipa"; $manifestName = "${folder}_manifest.plist"
        $finalTitle = $app.Title
        if ($folder -cnotmatch '^[a-z0-9][a-z0-9_-]*$') {
            $problems += "폴더 이름으로 쓸 수 없습니다: '$folder'. -Name으로 영문 소문자/숫자/_/- 이름을 지정하세요."
        }
        elseif (Test-Path -LiteralPath (Join-Path $AppsDir $folder)) {
            $problems += "apps/$folder 폴더를 다른 앱이 쓰고 있습니다. -Name으로 다른 이름을 지정하세요."
        }
    }
    if ($Title) { $finalTitle = $Title }
    if (-not $finalTitle) { $problems += '앱 이름을 찾지 못했습니다. -Title로 지정하세요.' }

    $iconBytes = $app.IconBytes
    if ($Icon) { $iconBytes = [IpaPng]::Normalize([IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Icon).Path)) }
    if (-not $iconBytes) {
        if ($old) { $warnings += 'IPA에서 아이콘을 찾지 못해 기존 아이콘을 유지합니다.' }
        else { $problems += 'IPA에서 아이콘을 찾지 못했습니다. -Icon으로 PNG를 지정하세요.' }
    }
    if ($file.Length -gt 100MB) { $problems += 'GitHub의 파일 크기 제한(100MB)을 넘어 푸시할 수 없습니다.' }
    if (-not $app.Installable) { $warnings += "서명이 '$($app.Signing)'이라 웹 링크로 설치되지 않을 수 있습니다." }
    if ($app.Expires) {
        if ($app.Expires -lt (Get-Date)) { $warnings += '프로비저닝 프로파일이 이미 만료되어 설치/실행할 수 없습니다.' }
        elseif ($app.Expires -lt (Get-Date).AddDays(30)) { $warnings += '프로비저닝 프로파일이 30일 안에 만료됩니다.' }
    }

    $entry = [pscustomobject]@{
        Folder = $folder; IpaName = $ipaName; ManifestName = $manifestName
        BundleId = $app.BundleId; Title = $finalTitle; Version = $app.Version; MinimumOS = $app.MinimumOS
    }

    Write-Output "== $($file.Name)"
    Write-Output "  작업       : $(if ($old) { "업데이트 ($($old.Version) -> $($app.Version))" } else { '신규 등록' })"
    Write-Output "  이름       : $finalTitle$(if ($app.Title -ne $finalTitle) { " (IPA의 이름: $($app.Title))" })"
    Write-Output "  번들 ID    : $($app.BundleId)"
    Write-Output "  버전       : $($app.Version) / iOS $($app.MinimumOS) 이상"
    Write-Output "  서명       : $($app.Signing)$(if ($app.Expires) { ", 만료 $($app.Expires.ToString('yyyy-MM-dd'))" })"
    Write-Output "  등록 경로  : apps/$folder/ ($ipaName, $manifestName, icon.png)"
    foreach ($w in $warnings) { Write-Output "  [경고] $w" }
    foreach ($p in $problems) { Write-Output "  [오류] $p" }
    if ($problems) { $script:Failed = $true; return }
    if ($Inspect) { return }

    # 실패할 수 있는 계산을 모두 마친 뒤에 쓴다. 원본 IPA 이동은 맨 마지막이다.
    $manifest = Get-Manifest $entry
    $html = Get-UpdatedIndex $entry
    $dir = Join-Path $AppsDir $folder
    $target = Join-Path $dir $ipaName
    [void](New-Item -ItemType Directory -Force -Path $dir)
    if ($iconBytes) { [IO.File]::WriteAllBytes((Join-Path $dir 'icon.png'), $iconBytes) }
    [IO.File]::WriteAllText((Join-Path $dir $manifestName), $manifest, $Utf8)
    [IO.File]::WriteAllText($IndexPath, $html, $Utf8)
    if ($file.FullName -ne $target) { Move-Item -LiteralPath $file.FullName -Destination $target -Force }
    Write-Output '  완료'
}

if ($Ipa) { $files = $Ipa }
else { $files = @(Get-ChildItem -LiteralPath $RepoRoot -Filter *.ipa -File | ForEach-Object FullName) }
if (-not $files) { throw "저장소 루트에 IPA 파일이 없습니다: $RepoRoot" }
if (@($files).Count -gt 1 -and ($Name -or $Title -or $Icon)) { throw '-Name/-Title/-Icon은 IPA를 하나만 지정할 때 쓸 수 있습니다.' }

$script:Failed = $false
foreach ($path in $files) {
    try { Register-Ipa $path }
    catch { $script:Failed = $true; Write-Output "== $path"; Write-Output "  [오류] $($_.Exception.Message)" }
}
if ($script:Failed) { exit 1 }
exit 0
