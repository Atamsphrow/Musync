# Lance Musync sur la machine de GitHub avec un morceau dans « Musique »,
# le joue, et garde des captures d'écran dans smoke/.
$ErrorActionPreference = 'Stop'
# PowerShell lit « ’ » comme une apostrophe droite : les textes qui en ont
# sont entre guillemets doubles.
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
if ($LASTEXITCODE -ne 0) { throw "Morceau d’essai non créé" }
# Des paroles à côté : le moteur audio les prenait pour des sous-titres.
"[00:00.50]Première ligne`n[00:20.00]Deuxième ligne" |
  Set-Content "$music/été 100% #1.lrc" -Encoding utf8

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
  [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint f, System.UIntPtr e);
  // Comme un vrai clavier, code matériel compris : SendKeys ne le donne pas.
  public static void CtrlShiftL() {
    byte[] keys = { 0x11, 0x10, 0x4C }, scans = { 0x1D, 0x2A, 0x26 };
    for (int i = 0; i < 3; i++) { keybd_event(keys[i], scans[i], 0, System.UIntPtr.Zero); System.Threading.Thread.Sleep(60); }
    for (int i = 2; i >= 0; i--) { keybd_event(keys[i], scans[i], 2, System.UIntPtr.Zero); System.Threading.Thread.Sleep(60); }
  }
  [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(System.IntPtr window, out Rect rect);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr window);
  [DllImport("user32.dll")] public static extern bool PostMessage(System.IntPtr window, uint message, System.IntPtr w, System.IntPtr l);
}
'@
function Save-Screen($name) {
  $area = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $image = New-Object System.Drawing.Bitmap $area.Width, $area.Height
  $canvas = [System.Drawing.Graphics]::FromImage($image)
  $canvas.CopyFromScreen($area.Location, [System.Drawing.Point]::Empty, $area.Size)
  $image.Save("$smoke/$name.png")
}

$exe = 'build/windows/x64/runner/Release/musync.exe'
$app = Start-Process $exe -PassThru
Start-Sleep 20
$app.Refresh()
$window = $app.MainWindowHandle
if ($window -eq 0) { throw 'Fenêtre jamais affichée' }
Save-Screen 1-bibliotheque
$frame = New-Object Mouse+Rect
[void][Mouse]::GetWindowRect($window, [ref]$frame)
# « Synchronisées » dans le menu, puis la première ligne de la liste.
[Mouse]::Click($frame.Left + 42, $frame.Top + 93)
Start-Sleep 2
[Mouse]::Click($frame.Left + 390, $frame.Top + 187)
Start-Sleep 5
Save-Screen 2-lecture
Start-Sleep 5
Save-Screen 3-lecture
[System.Windows.Forms.SendKeys]::SendWait('{F11}')
Start-Sleep 5
Save-Screen 4-karaoke
[System.Windows.Forms.SendKeys]::SendWait('{ESC}')
Start-Sleep 1
[Mouse]::CtrlShiftL()
Start-Sleep 6
Save-Screen 5-paroles-flottantes
$prefs = "$env:APPDATA/com.atamsphrow/Musync/shared_preferences.json"
function Test-FloatingLyrics {
  (Test-Path $prefs) -and (Get-Content $prefs -Raw) -match 'desktop_floating_lyrics":true'
}
$shortcut = Test-FloatingLyrics
Write-Host "Ctrl+Maj+L ouvre les paroles flottantes : $shortcut"
if (-not $shortcut) {
  # Le bouton du panneau des paroles.
  [Mouse]::Click($frame.Right - 118, $frame.Top + 62)
  Start-Sleep 6
  Save-Screen 5-paroles-flottantes-bouton
  if (-not (Test-FloatingLyrics)) { throw 'Paroles flottantes jamais ouvertes' }
}

# La croix réduit Musync près de l'horloge ; ouvrir un morceau le ramène, sans
# en lancer un second.
$WM_CLOSE = 0x10
[void][Mouse]::PostMessage($window, $WM_CLOSE, 0, 0)
Start-Sleep 3
if ($app.HasExited) { throw 'La croix a quitté Musync au lieu de le réduire' }
if ([Mouse]::IsWindowVisible($window)) { throw "La croix n’a pas fermé la fenêtre" }
Save-Screen 6-pres-de-l-horloge
$second = Start-Process $exe -ArgumentList "`"$music/été 100% #1.wav`"" -PassThru
if (-not $second.WaitForExit(15000)) { throw 'Un second Musync est resté ouvert' }
Start-Sleep 4
if (-not [Mouse]::IsWindowVisible($window)) { throw "La fenêtre n’est pas revenue" }
Save-Screen 7-fichier-ouvert

$data = Get-ChildItem "$env:APPDATA/com.atamsphrow" -Recurse -File
$data | ForEach-Object { Write-Host $_.FullName }
$data | Where-Object Extension -eq '.json' | Copy-Item -Destination $smoke
if ($app.HasExited) { throw "Musync s'est fermé tout seul (code $($app.ExitCode))" }
Stop-Process -Id $app.Id

$library = Get-Content "$smoke/desktop_library.json" -Raw -Encoding utf8
if (-not (Test-Path "$smoke/playback_state.json")) { throw "Le morceau n’a pas été lancé" }
if ($library -notmatch 'été 100% #1\.wav') { throw 'Morceau non trouvé par le scan' }
if (Test-Path "$smoke/debug_log.json") {
  $log = Get-Content "$smoke/debug_log.json" -Raw -Encoding utf8
  Write-Host $log
  if ($log -match 'Erreur non capturée|"s":"Flutter"') { throw 'Erreur interne au journal' }
  if ($log -match "moteur audio n’a pas démarré") { throw 'Moteur audio en panne' }
}
