# Kör med PowerShell 7 och Tizen Studio. Bygger utanför källmappen.
param(
    [Parameter(Mandatory)][string]$Profil,
    [string]$TizenStudio = 'C:\tizen-studio'
)
$ErrorActionPreference = 'Stop'
$tool = Join-Path $TizenStudio 'tools\ide\bin\tizen.bat'
# Tizen Studios make finns i msys2 och ligger inte alltid i PATH.
$env:PATH = (Join-Path $TizenStudio 'tools\msys2\usr\bin') + ';' + $env:PATH
if (!(Test-Path -LiteralPath $tool -PathType Leaf)) { throw 'Tizen Studio saknas' }
if ($Profil -notmatch '^[\w.-]+$') { throw 'Kontrollera namnet på signeringsprofilen' }
$root = (Resolve-Path -LiteralPath "$PSScriptRoot\..\..\..").Path
$folder = Join-Path $root ('build\klocka\' + (Get-Date -Format 'yyyyMMdd-HHmmssfff') + '\butlercharm')
New-Item -ItemType Directory -Path $folder | Out-Null
foreach ($dir in 'shared\res','data','res','lib') {
    New-Item -ItemType Directory -Path (Join-Path $folder $dir) | Out-Null
}
foreach ($source in 'src','inc','.exportMap','project_def.prop','tizen-manifest.xml') {
    Copy-Item -LiteralPath "$PSScriptRoot\$source" -Destination $folder -Recurse
}
Add-Type -AssemblyName System.Drawing
$icon = [System.Drawing.Image]::FromFile("$root\App\Assets.xcassets\AppIcon.appiconset\ikon.png")
try {
    $small = [System.Drawing.Bitmap]::new($icon,117,117)
    try { $small.Save("$folder\shared\res\butlercharm.png",[System.Drawing.Imaging.ImageFormat]::Png) }
    finally { $small.Dispose() }
} finally { $icon.Dispose() }

Push-Location -LiteralPath $folder
try {
    $build = & $tool build-native -a arm -c gcc -C Release -r iot-headed-5.5-device.core -- $folder 2>&1
    $code = $LASTEXITCODE
    $build | Where-Object { "$_" -match 'error:|warning:|undefined reference|cannot find|Error [0-9]' -and "$_" -notmatch 'eina_module|overriding recipe|ignoring old' } |
        ForEach-Object { "$_".Substring(0,[Math]::Min(300,"$_".Length)) }
    if ($code -ne 0 -or !(Test-Path -LiteralPath 'Release\butlercharm')) { throw 'Bygget misslyckades' }
    # Signeringsverktyget använder den redan konfigurerade profilen.
    $null = & $tool package -t tpk -S off -s $Profil -- "$folder\Release" 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'Kunde inte signera paketet i Tizen Studio' }
    $pkg = @(Get-ChildItem -LiteralPath "$folder\Release" -Filter 'se.butlern.charm-*-arm.tpk')
    if ($pkg.Count -ne 1) { throw 'Hittade inte ett unikt paket för Butlern' }
    Write-Output $pkg[0].FullName
} finally {
    Pop-Location
}
