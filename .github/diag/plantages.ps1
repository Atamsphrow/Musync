# Provisoire : garde ce que Windows sait d'un programme qui plante.
param([switch]$Preparer)
if ($Preparer) {
  [void](New-Item -ItemType Directory -Force diag/dumps)
  $wer = 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting'
  Set-ItemProperty $wer Disabled 0 -ErrorAction SilentlyContinue
  [void](New-Item "$wer\LocalDumps" -Force)
  [void](New-ItemProperty "$wer\LocalDumps" DumpFolder -PropertyType ExpandString -Value "$pwd\diag\dumps" -Force)
  [void](New-ItemProperty "$wer\LocalDumps" DumpType -PropertyType DWord -Value 1 -Force)
  [void](New-ItemProperty "$wer\LocalDumps" DumpCount -PropertyType DWord -Value 20 -Force)
  Get-ItemProperty $wer | Out-String | Write-Host
  Get-CimInstance Win32_VideoController | Format-List Name, DriverVersion, AdapterRAM, VideoProcessor | Out-String | Write-Host
  Get-Item "$env:SystemRoot\System32\d3d10warp.dll", "$env:SystemRoot\System32\d3d12.dll", "$env:SystemRoot\System32\msvcp140.dll" | ForEach-Object { "$($_.Name) $($_.VersionInfo.FileVersion)" } | Write-Host
  return
}
Start-Sleep 5
Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = (Get-Date).AddMinutes(-40) } -ErrorAction SilentlyContinue |
  Where-Object ProviderName -Match 'Application Error|Windows Error Reporting' |
  Format-List TimeCreated, ProviderName, Message | Out-File -Encoding utf8 diag/evenements.txt
Get-Content diag/evenements.txt | Select-Object -First 120 | Write-Host
$cdb = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\cdb.exe" -ErrorAction SilentlyContinue
Write-Host "cdb : $cdb"
foreach ($dump in Get-ChildItem diag/dumps/*.dmp -ErrorAction SilentlyContinue) {
  Write-Host "$($dump.Name) $($dump.Length)"
  if ($cdb) {
    & $cdb -z $dump.FullName -y 'srv*C:\symboles*https://msdl.microsoft.com/download/symbols' -c '.lines; !analyze -v; kn 80; ~*kn 40; lm; q' *> "$($dump.FullName).txt"
  }
}
exit 0
