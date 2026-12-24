# Build and install Ame-FileManager on Windows (Win32 window, Recycle Bin, ConPTY terminal panel;
# no Wayland, X11 or D-Bus code in the build).
#   .\install-windows.ps1          → %LOCALAPPDATA%\Programs\Ame-FileManager + Start menu entry
# Needs: odin (recent dev build) with the MSVC build tools, and FreeType from vcpkg:
#   vcpkg install freetype:x64-windows     (or set FREETYPE_DIR to a folder with lib\ and bin\)
# Icons: install the Symbols Nerd Font (NerdFontsSymbolsOnly.zip from the nerd-fonts releases).
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

if (-not (Get-Command odin -ErrorAction SilentlyContinue)) {
    throw "odin not found. Get a recent build (dev-2026-08 or newer) from https://github.com/odin-lang/Odin/releases and put it on PATH."
}
$ft = $env:FREETYPE_DIR
if (-not $ft -and $env:VCPKG_ROOT) { $ft = Join-Path $env:VCPKG_ROOT "installed\x64-windows" }
if (-not $ft -or -not (Test-Path (Join-Path $ft "lib\freetype.lib"))) {
    throw "FreeType not found: vcpkg install freetype:x64-windows (with VCPKG_ROOT set), or set FREETYPE_DIR."
}

New-Item -ItemType Directory -Force zig-out\bin | Out-Null
odin build src/gui -out:zig-out\bin\ame-filemanager.exe -o:speed -source-code-locations:none `
    -dynamic-map-calls -subsystem:windows "-extra-linker-flags:/LIBPATH:$ft\lib"
if ($LASTEXITCODE -ne 0) { throw "Build failed (Odin too old, or the MSVC tools not on PATH?)" }

$dest = Join-Path $env:LOCALAPPDATA "Programs\Ame-FileManager"
New-Item -ItemType Directory -Force $dest | Out-Null
Copy-Item zig-out\bin\ame-filemanager.exe $dest -Force
# FreeType's DLL and the ones it was built with (zlib, libpng, bzip2, brotli), whichever exist
foreach ($dll in "freetype.dll", "zlib1.dll", "libpng16.dll", "bz2.dll", "brotlidec.dll", "brotlicommon.dll") {
    $p = Join-Path $ft "bin\$dll"
    if (Test-Path $p) { Copy-Item $p $dest -Force }
}

$lnk = Join-Path ([Environment]::GetFolderPath("Programs")) "Ame-FileManager.lnk"
$sc = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$sc.TargetPath = Join-Path $dest "ame-filemanager.exe"
$sc.WorkingDirectory = $env:USERPROFILE
$sc.Save()
Write-Host "Installed: $dest\ame-filemanager.exe (Start menu: Ame-FileManager)"
