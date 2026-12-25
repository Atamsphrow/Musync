# Installe Musync en silence, vérifie ce que Windows en voit, puis le retire.
param([Parameter(Mandatory)][string]$Setup)
$ErrorActionPreference = 'Stop'

function Invoke-Quietly($program) {
  $run = Start-Process $program -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -PassThru -Wait
  if ($run.ExitCode -ne 0) { throw "$program a échoué (code $($run.ExitCode))" }
}

$folder = "$env:LOCALAPPDATA/Programs/Musync"
$shortcut = "$env:APPDATA/Microsoft/Windows/Start Menu/Programs/Musync.lnk"
$command = 'HKCU:/Software/Classes/Musync.Audio/shell/open/command'
$openWith = 'HKCU:/Software/Classes/.mp3/OpenWithProgids'

Invoke-Quietly (Resolve-Path $Setup)
foreach ($path in "$folder/musync.exe", "$folder/onnxruntime.dll", "$folder/onnxruntime_providers_webgpu.dll", "$folder/dxcompiler.dll", "$folder/msvcp140_1.dll", "$folder/msvcp140_atomic_wait.dll", "$folder/data/flutter_assets", $shortcut, $command) {
  if (-not (Test-Path $path)) { throw "Absent après l'installation : $path" }
}
Write-Host (Get-ItemProperty $command).'(default)'
if ((Get-Item $openWith).Property -notcontains 'Musync.Audio') { throw '« Ouvrir avec » absent' }

# Ce que le karaoké télécharge et prépare.
$karaoke = "$env:LOCALAPPDATA/com.atamsphrow/Musync/karaoke"
[void](New-Item -ItemType Directory -Force "$karaoke/modeles")
'essai' | Set-Content "$karaoke/modeles/essai.onnx"

Invoke-Quietly "$folder/unins000.exe"
Start-Sleep 3
foreach ($path in "$folder/musync.exe", $shortcut, $command, $karaoke) {
  if (Test-Path $path) { throw "Resté après la désinstallation : $path" }
}
Write-Host 'Installation et désinstallation : OK'
