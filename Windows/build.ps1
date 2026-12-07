# Builds build\windows\AsciiReef.exe and puts the Swift runtime DLLs beside it.
# Needs Swift for Windows (https://www.swift.org/install/windows/) and the Visual Studio build tools.
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')
$core = 'Core', 'CellBuffer', 'Seabed', 'Fish', 'Crab', 'Jellyfish', 'Anemone', 'Habitat', 'Reef', 'Weed', 'Kelp', 'Clam', 'Aquarium', 'Forest', 'Scene' |
    ForEach-Object { "Sources/AsciiReef/$_.swift" }
$out = 'build/windows'
New-Item -ItemType Directory -Force $out | Out-Null
# the linker embeds the manifest with mt.exe, which lives in the Windows SDK but not on the PATH
if (-not (Get-Command mt.exe -ErrorAction SilentlyContinue)) {
    $mt = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\mt.exe" | Sort-Object FullName | Select-Object -Last 1
    if (-not $mt) { throw 'mt.exe not found: install the Windows SDK' }
    $env:PATH += ";$($mt.DirectoryName)"
}
# the checks of exclusive access cost a quarter of the frame, and the scene has one owner; no console window
swiftc -O -wmo -enforce-exclusivity=unchecked -swift-version 5 -module-name AsciiReef @core `
    Windows/SimdShim.swift Windows/CPURenderer.swift Windows/main.swift -o "$out/AsciiReef.exe" `
    -Xlinker /SUBSYSTEM:WINDOWS -Xlinker /ENTRY:mainCRTStartup `
    -Xlinker /MANIFEST:EMBED -Xlinker /MANIFESTINPUT:Windows/AsciiReef.manifest -luser32 -lgdi32 -lshell32 -ladvapi32 -lwinmm
if ($LASTEXITCODE) { exit $LASTEXITCODE }
$runtime = Split-Path (where.exe swiftCore.dll | Select-Object -First 1)
Copy-Item "$runtime\*.dll" $out
foreach ($dll in 'vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll') {
    $p = Join-Path $env:SystemRoot "System32\$dll"
    if (Test-Path $p) { Copy-Item $p $out }
}
Write-Host "built $out\AsciiReef.exe"
