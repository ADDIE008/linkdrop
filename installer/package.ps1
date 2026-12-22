# Builds the release APK, the PC app, a zip of it, and (if Inno Setup is
# installed) the Windows installer. Everything lands in dist\.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$dist = Join-Path $root 'dist'
$release = Join-Path $root 'build\windows\x64\runner\Release'
New-Item -ItemType Directory -Force $dist | Out-Null
Set-Location $root

flutter build apk --release
if ($LASTEXITCODE) { throw 'The Android build failed.' }
Copy-Item build\app\outputs\flutter-apk\app-release.apk "$dist\LinkDrop-1.0.0.apk" -Force

flutter build windows --release
if ($LASTEXITCODE) { throw 'The Windows build failed. Is LinkDrop still open?' }
Compress-Archive "$release\*" "$dist\LinkDrop-1.0.0-windows.zip" -Force

$compiler = @(
    (Get-Command ISCC.exe -ErrorAction SilentlyContinue).Source,
    'D:\InnoSetup\ISCC.exe',
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if ($compiler) {
    & $compiler installer\linkdrop.iss
    if ($LASTEXITCODE) { throw 'The installer failed to build.' }
} else {
    Write-Warning 'Inno Setup is not installed, so no installer was made.'
}
Get-ChildItem $dist | Select-Object Name, @{n = 'MB'; e = { [math]::Round($_.Length / 1MB, 1) } }
