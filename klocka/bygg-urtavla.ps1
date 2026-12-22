# Separat urtavla som användaren kan välja bland klockans egna tavlor.
param([Parameter(Mandatory)][string]$Profil, [string]$TizenStudio='C:\tizen-studio')
$ErrorActionPreference='Stop'
if ($Profil -notmatch '^[\w.-]+$') { throw 'Kontrollera namnet på signeringsprofilen' }
$root=(Resolve-Path -LiteralPath "$PSScriptRoot\..\..\..").Path
$stage=Join-Path $root ('build\klocka\tavla-' + (Get-Date -Format 'yyyyMMdd-HHmmssfff') + '\Stararna')
New-Item -ItemType Directory -Path $stage | Out-Null
foreach ($file in 'index.html','config.xml','clock.js') {
    Copy-Item -LiteralPath "$PSScriptRoot\urtavla\$file" -Destination $stage
}
Add-Type -AssemblyName System.Drawing
$img=[System.Drawing.Image]::FromFile("$root\App\Assets.xcassets\AppIcon.appiconset\ikon.png")
try {
    $small=[System.Drawing.Bitmap]::new($img,117,117)
    try { $small.Save("$stage\icon.png",[System.Drawing.Imaging.ImageFormat]::Png) }
    finally { $small.Dispose() }
} finally { $img.Dispose() }
Push-Location -LiteralPath $stage
try {
    $null=& "$TizenStudio\tools\ide\bin\tizen.bat" package -t wgt -s $Profil -- $stage 2>&1
    if ($LASTEXITCODE) {throw 'Kunde inte signera urtavlan'}
    $file=@(Get-ChildItem -LiteralPath $stage -Filter '*.wgt')
    if ($file.Count -ne 1) {throw 'Urtavlans paket saknas'}
    $file[0].FullName
} finally {Pop-Location}
