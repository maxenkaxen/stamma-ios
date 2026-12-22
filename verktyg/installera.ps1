# Hämtar senaste gröna bygget av Duet och lägger in det på telefonen genom Sideloadly, över wifi.
#   pwsh -File verktyg\installera.ps1          hämta och installera
#   pwsh -File verktyg\installera.ps1 -Prov    allt utom att trycka Start
# Skriver aldrig in lösenord eller koder och svarar aldrig på Sideloadlys frågor: då stannar det och säger till.
#   pwsh -File verktyg\installera.ps1 -Circle hämta från CircleCI i stället för GitHub
param([switch]$Prov, [switch]$Circle, [int]$Minuter = 6)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.IO.Compression.FileSystem
$repo = Split-Path $PSScriptRoot
$exe = "$env:LOCALAPPDATA\Sideloadly\sideloadly.exe"
$db = "$env:LOCALAPPDATA\Sideloadly\installations.db"
function Stop-Med([string]$varfor) { Write-Output "STOPP: $varfor"; exit 1 }
function Get-Installation {
  $kod = "import sqlite3,sys,json`nc=sqlite3.connect('file:'+sys.argv[1].replace(chr(92),'/')+'?mode=ro',uri=True)`nr=c.execute(`"select last_updated,last_error,drop_plugins from installations where deleted_at is null and final_bundle_id like 'se.stamma.app%' order by last_updated desc`").fetchone()`nprint(json.dumps(r))"
  $kod | python - $db | ConvertFrom-Json
}

# 1. Appen: grenen "app" skrivs när appen har kompilerat och har alltid en enda fil. Testerna går samtidigt, se grenen bygglogg.
$mapp = Join-Path $repo 'hamtat'
if ($Circle) {
  $api = 'https://circleci.com/api/v1.1/project/gh/maxenkaxen/stamma-ios'
  $json = @{ Accept = 'application/json' }
  $url = foreach ($nr in (Invoke-RestMethod "$api`?limit=10&filter=completed" -Headers $json).build_num) {
    $filer = Invoke-RestMethod "$api/$nr/artifacts" -Headers $json
    $filer | Where-Object path -eq 'ut/Stamma.ipa' | ForEach-Object url
  }
  if (-not $url) { Stop-Med 'CircleCI har ingen färdig app' }
  if (Test-Path $mapp) { Remove-Item $mapp -Recurse -Force }
  New-Item -ItemType Directory $mapp | Out-Null
  Invoke-WebRequest @($url)[0] -OutFile "$mapp\Stamma.ipa"
} else {
  $env:GIT_TERMINAL_PROMPT = '0'
  git -C $repo fetch -q origin '+refs/heads/app:refs/remotes/origin/app'
  if ($LASTEXITCODE) { Stop-Med 'kunde inte hämta appen från GitHub' }
  git -C $repo archive --format=zip -o "$repo\hamtat.zip" origin/app
  if ($LASTEXITCODE) { Stop-Med 'kunde inte packa upp appen' }
  if (Test-Path $mapp) { Remove-Item $mapp -Recurse -Force }
  Expand-Archive "$repo\hamtat.zip" $mapp; Remove-Item "$repo\hamtat.zip"
}
$ipa = (Get-Item "$mapp\Stamma.ipa").FullName
$info = python -c "import zipfile,plistlib,sys; p=plistlib.loads(zipfile.ZipFile(sys.argv[1]).read('Payload/Stamma.app/Info.plist')); print(p['CFBundleIdentifier'],p['CFBundleVersion'])" $ipa
$id, $version = $info -split ' '
if ($id -ne 'se.stamma.app') { Stop-Med "fel app i filen: $id" }
Write-Output "hämtad: v$version"
# Egen ikon som bara finns på datorn. Saknas den används appens vanliga.
$byt = Join-Path (Split-Path $repo) 'stamma\ikon\byt.py'
if (Test-Path $byt) { python $byt $ipa; if ($LASTEXITCODE) { Stop-Med 'kunde inte byta ikonen' } }

# 2. Sideloadly
if (Get-Process sideloadly -ErrorAction SilentlyContinue) { Stop-Med 'Sideloadly är redan öppet. Stäng fönstret först.' }
$fore = Get-Installation
# Startas av Utforskaren, som när Max dubbelklickar. Som barn till ett skal ärver det Nortons
# SSLKEYLOGFILE från skalet, och då faller Apples inloggning på "UnknownIssuer".
$hwnd = 0
$skrivbord = (New-Object -ComObject Shell.Application).Windows().FindWindowSW(0, $null, 8, [ref]$hwnd, 1)
$skrivbord.Document.Application.ShellExecute($exe, "`"$ipa`"", '', 'open', 1)
for ($i = 0; $i -lt 20 -and -not $p; $i++) { Start-Sleep 1; $p = Get-Process sideloadly -ErrorAction SilentlyContinue | Select-Object -First 1 }
if (-not $p) { Stop-Med 'Sideloadly startade inte' }
$A = [Windows.Automation.AutomationElement]
function Get-Delar {
  $p.Refresh()
  if ($p.HasExited) { Stop-Med 'Sideloadly stängdes' }
  if ($p.MainWindowHandle -eq 0) { return @() }
  @($A::FromHandle($p.MainWindowHandle).FindAll('Descendants', [Windows.Automation.Condition]::TrueCondition))
}
function Get-Rutor {
  # Frågerutor är egna fönster i samma program, eller fönster inuti huvudfönstret.
  $c = New-Object Windows.Automation.PropertyCondition($A::ProcessIdProperty, $p.Id)
  $alla = @($A::RootElement.FindAll('Children', $c) | Where-Object { $_.Current.NativeWindowHandle -ne [int]$p.MainWindowHandle -and $_.Current.Name -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::Window })
  $alla += @(Get-Delar | Where-Object { $_.Current.ControlType -eq [Windows.Automation.ControlType]::Window })
  $alla | ForEach-Object { $_.Current.Name + ': ' + (($_.FindAll('Descendants', [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name } | Where-Object { $_ }) -join ' / ') }
}
function Get-Val($del) { try { $del.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value } catch { '' } }

$start = $null; $telefon = ''
for ($i = 0; $i -lt 40 -and -not ($start -and $telefon); $i++) {
  Start-Sleep 1
  $delar = Get-Delar
  $telefon = $delar | Where-Object { $_.Current.Name -eq 'iDevice:' } | ForEach-Object { Get-Val $_ } | Where-Object { $_ -match '@(Wi-Fi|USB)' } | Select-Object -First 1
  $start = $delar | Where-Object { $_.Current.Name -eq 'Start' -and $_.Current.IsEnabled } | Select-Object -First 1
}
if (-not $telefon) { $null = $p.CloseMainWindow(); Stop-Med 'telefonen syns inte. Är den på hemnätet med skärmen tänd?' }
if (-not $start) { $null = $p.CloseMainWindow(); Stop-Med 'Sideloadly tog inte emot filen' }
$konto = $delar | Where-Object { $_.Current.Name -eq 'Apple ID:' } | ForEach-Object { Get-Val $_ } | Where-Object { $_ -match '@' } | Select-Object -First 1
if (-not $konto) { Stop-Med 'inget Apple-konto är valt i Sideloadly' }
# Rutan strax före Start är automatisk förnyelse. Den ska vara på, annars går appen ut efter en vecka.
$auto = $delar[[array]::IndexOf($delar, $start) - 1]
if ($auto.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne 'On') { Stop-Med 'automatisk förnyelse är av i Sideloadly' }
Write-Output "telefonen: $($telefon -replace '^.*@', '')"
if ($Prov) { $null = $p.CloseMainWindow(); Write-Output 'prov klart, inget installerat'; exit 0 }

# 3. Start, och följ med tills det är klart
$start.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
$slut = (Get-Date).AddMinutes($Minuter); $sist = ''
while ((Get-Date) -lt $slut) {
  Start-Sleep 1
  $rutor = @(Get-Rutor)
  if ($rutor) { Stop-Med "Sideloadly frågar något, svara själv: $($rutor -join ' || ')" }
  $text = (Get-Delar | Where-Object { $_.Current.ControlType -eq [Windows.Automation.ControlType]::Text -and $_.Current.Name -and $_.Current.Name -notmatch '^(iDevice|Apple ID):|Stamma\.ipa|@Sideloadly|^\d+%?$' } | ForEach-Object { $_.Current.Name }) -join ' '
  if ($text -and $text -ne $sist) { Write-Output "  $text"; $sist = $text }
  $nu = Get-Installation
  if ($nu -and (-not $fore -or $nu[0] -ne $fore[0])) {
    if ($nu[1]) { Stop-Med "Sideloadly: $($nu[1])" }
    if ($nu[2]) { Stop-Med 'tillägget för Dynamic Island togs bort' }
    Start-Sleep 3; $null = $p.CloseMainWindow()
    Write-Output "KLART: v$version ligger på telefonen ($($nu[0].Substring(0, 19)))"; exit 0
  }
}
Stop-Med "inte klart efter $Minuter minuter: $sist"
