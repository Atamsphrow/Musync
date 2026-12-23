# Lance Musync sur la machine de GitHub avec un morceau dans « Musique »,
# le joue, et garde des captures d'écran dans smoke/.
$ErrorActionPreference = 'Stop'
$smoke = New-Item -ItemType Directory -Force smoke
$music = New-Item -ItemType Directory -Force "$env:USERPROFILE/Music/Été"

@'
import math, struct, sys, wave
with wave.open(sys.argv[1], 'wb') as out:
    out.setnchannels(1); out.setsampwidth(2); out.setframerate(22050)
    out.writeframes(b''.join(
        struct.pack('<h', int(9000 * math.sin(i * 0.12)))
        for i in range(22050 * 40)))
'@ | Set-Content smoke_wave.py
python smoke_wave.py "$music/été 100% #1.wav"
if ($LASTEXITCODE -ne 0) { throw 'Morceau d’essai non créé' }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @'
using System.Runtime.InteropServices;
public static class Mouse {
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] static extern void mouse_event(uint f, uint x, uint y, uint d, System.UIntPtr e);
  public static void Click(int x, int y) {
    SetCursorPos(x, y); System.Threading.Thread.Sleep(300);
    mouse_event(2, 0, 0, 0, System.UIntPtr.Zero); System.Threading.Thread.Sleep(60);
    mouse_event(4, 0, 0, 0, System.UIntPtr.Zero);
  }
}
'@
function Save-Screen($name) {
  $area = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $image = New-Object System.Drawing.Bitmap $area.Width, $area.Height
  $canvas = [System.Drawing.Graphics]::FromImage($image)
  $canvas.CopyFromScreen($area.Location, [System.Drawing.Point]::Empty, $area.Size)
  $image.Save("$smoke/$name.png")
}

$app = Start-Process build/windows/x64/runner/Release/musync.exe -PassThru
Start-Sleep 20
Save-Screen 1-bibliotheque
# Première ligne de la liste, à droite du menu.
[Mouse]::Click(400, 197)
Start-Sleep 5
Save-Screen 2-lecture
Start-Sleep 5
Save-Screen 3-lecture
[System.Windows.Forms.SendKeys]::SendWait('{F11}')
Start-Sleep 5
Save-Screen 4-karaoke
[System.Windows.Forms.SendKeys]::SendWait('{ESC}')
Start-Sleep 1
[System.Windows.Forms.SendKeys]::SendWait('^+l')
Start-Sleep 6
Save-Screen 5-paroles-flottantes

$data = Get-ChildItem "$env:APPDATA/com.atamsphrow" -Recurse -File
$data | ForEach-Object { Write-Host $_.FullName }
$data | Where-Object Extension -eq '.json' | Copy-Item -Destination $smoke
if ($app.HasExited) { throw "Musync s'est fermé tout seul (code $($app.ExitCode))" }
Stop-Process -Id $app.Id

$library = Get-Content "$smoke/desktop_library.json" -Raw -Encoding utf8
if ($library -notmatch 'été 100% #1\.wav') { throw 'Morceau non trouvé par le scan' }
if (Test-Path "$smoke/debug_log.json") {
  $log = Get-Content "$smoke/debug_log.json" -Raw -Encoding utf8
  Write-Host $log
  if ($log -match 'moteur audio n’a pas démarré') { throw 'Moteur audio en panne' }
}
