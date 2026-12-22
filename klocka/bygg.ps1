# Kör med PowerShell och Tizen Studio.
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
$folder = Join-Path $PSScriptRoot ('build\' + (Get-Date -Format 'yyyyMMdd-HHmmssfff') + '\stammaklocka')
New-Item -ItemType Directory -Path $folder | Out-Null
foreach ($dir in 'shared\res','data','res','lib') {
    New-Item -ItemType Directory -Path (Join-Path $folder $dir) | Out-Null
}
foreach ($source in 'src','inc','.exportMap','project_def.prop','tizen-manifest.xml') {
    Copy-Item -LiteralPath "$PSScriptRoot\$source" -Destination $folder -Recurse
}
$project = '<projectDescription><name>stammaklocka</name></projectDescription>'
[IO.File]::WriteAllText("$folder\.project", $project)
Copy-Item -LiteralPath "$PSScriptRoot\ikon.png" -Destination "$folder\shared\res\stammaklocka.png"

Push-Location -LiteralPath $folder
try {
    # Windows PowerShell tolkar även varningar på stderr som fel.
    $ErrorActionPreference = 'Continue'
    $build = & $tool build-native -a arm -c gcc -C Release -r iot-headed-5.5-device.core -- $folder 2>&1
    $code = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    $build | Where-Object { "$_" -match 'error:|warning:|undefined reference|cannot find|Error [0-9]' -and "$_" -notmatch 'eina_module|eina_inline_modinfo|overriding recipe|ignoring old' } |
        ForEach-Object { "$_".Substring(0,[Math]::Min(300,"$_".Length)) }
    if ($code -ne 0 -or !(Test-Path -LiteralPath 'Release\stammaklocka')) { throw 'Bygget misslyckades' }
    # Signeringsverktyget använder den redan konfigurerade profilen.
    $ErrorActionPreference = 'Continue'
    $sign = & $tool package -t tpk -S off -s $Profil -- "$folder\Release" 2>&1
    $code = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($code -ne 0) {
        $sign | Where-Object { "$_" -match 'error|fail|profile|denied|signing' -and "$_" -notmatch 'log4j|password' } |
            Select-Object -Last 4
        throw 'Kunde inte signera paketet i Tizen Studio'
    }
    $pkg = @(Get-ChildItem -LiteralPath "$folder\Release" -Filter 'se.stamma.klocka-*-arm.tpk')
    if ($pkg.Count -ne 1) { throw 'Hittade inte ett unikt paket för Stämma' }
    Write-Output $pkg[0].FullName
} finally {
    Pop-Location
}
