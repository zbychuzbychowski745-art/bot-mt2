# ===== USTAWIENIA =====
$Method       = 1      # metoda wysylania klawiszy: 1, 2 lub 3 (jesli gra nie reaguje, zmien)
$CapeSlot     = 1      # slot 1-9 z peleryna mestwa na pasku szybkiego dostepu
$CapeInterval = 5.0    # co ile sekund uzyc peleryny
$Randomize    = $false # $true = losowe odstepy (test wykrywania)
$PickupEnabled  = $true # auto-podnoszenie przedmiotow
$PickupKey      = "Z"   # klawisz podnoszenia (w Metin2 domyslnie Z)
$PickupInterval = 0.4   # co ile sekund wciskac klawisz podnoszenia
$Background   = $true   # $true = wysylaj do okna gry nawet gdy jest w tle (komunikaty okna)
$SpoofFocus   = $false  # $true = udawaj grze, ze okno jest aktywne (jesli w tle nic nie robi)
$UseMouse     = $false # $true = klik PRAWYM w ekwipunku zamiast klawisza
$MouseX       = 800    # pozycja slotu (przy $Background: wzgledem okna gry, inaczej na ekranie)
$MouseY       = 600
$ProcessName  = "metin2client"  # nazwa procesu gry bez .exe - bot dziala TYLKO gdy to okno jest aktywne
                                # nie wiesz jaka? Kliknij w gre i wcisnij F7 - bot wypisze nazwe
$BaseDir      = if ($PSScriptRoot) { $PSScriptRoot } else { [AppDomain]::CurrentDomain.BaseDirectory }
$LogFile      = Join-Path $BaseDir "bot_log.txt"
# F8 = start/stop, F9 = wyjscie, F7 = pokaz nazwe procesu aktywnego okna
# ======================

# Opcjonalny plik config.json obok programu nadpisuje ustawienia z gory
$cfgPath = Join-Path $BaseDir "config.json"
if (Test-Path $cfgPath) {
    try {
        $cfg = Get-Content -Raw -Path $cfgPath | ConvertFrom-Json
        foreach ($n in $cfg.PSObject.Properties.Name) { Set-Variable -Name $n -Value $cfg.$n -Scope Script }
    } catch { Write-Host "Blad w config.json: $_" }
}

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class K {
    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Explicit)]
    public struct InputUnion {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
    }
    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT { public uint type; public InputUnion U; }
    [DllImport("user32.dll", SetLastError=true)] static extern uint SendInput(uint n, INPUT[] i, int size);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern uint MapVirtualKey(uint code, uint type);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);

    public static void Key(int method, ushort vk, bool up) {
        ushort scan = (ushort)MapVirtualKey(vk, 0);
        if (method == 1) {            // SendInput, tylko scancode
            INPUT[] i = new INPUT[1];
            i[0].type = 1; i[0].U.ki.wScan = scan;
            i[0].U.ki.dwFlags = 0x8 | (up ? 0x2u : 0u);
            SendInput(1, i, Marshal.SizeOf(typeof(INPUT)));
        } else if (method == 2) {     // keybd_event, VK + scan
            keybd_event((byte)vk, (byte)scan, up ? 0x2u : 0u, UIntPtr.Zero);
        } else {                      // SendInput, VK + scan
            INPUT[] i = new INPUT[1];
            i[0].type = 1; i[0].U.ki.wVk = vk; i[0].U.ki.wScan = scan;
            i[0].U.ki.dwFlags = up ? 0x2u : 0u;
            SendInput(1, i, Marshal.SizeOf(typeof(INPUT)));
        }
    }
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    public static void PostKey(IntPtr h, ushort vk, bool up) {
        uint scan = MapVirtualKey(vk, 0);
        uint l = 1u | (scan << 16);
        if (up) l |= (1u << 30) | (1u << 31);
        PostMessage(h, up ? 0x101u : 0x100u, (IntPtr)vk, (IntPtr)(int)l);
    }
    public static void PostRightClick(IntPtr h, int x, int y) {
        IntPtr pos = (IntPtr)((y << 16) | (x & 0xFFFF));
        PostMessage(h, 0x204u, (IntPtr)2, pos);   // WM_RBUTTONDOWN
        PostMessage(h, 0x205u, IntPtr.Zero, pos); // WM_RBUTTONUP
    }
    public static void FakeFocus(IntPtr h) {
        PostMessage(h, 0x86u, (IntPtr)1, IntPtr.Zero);  // WM_NCACTIVATE
        PostMessage(h, 0x06u, (IntPtr)1, IntPtr.Zero);  // WM_ACTIVATE
        PostMessage(h, 0x07u, IntPtr.Zero, IntPtr.Zero);// WM_SETFOCUS
    }
    public static void RightClick(int x, int y) {
        SetCursorPos(x, y);
        mouse_event(0x8, 0, 0, 0, UIntPtr.Zero);   // right down
        mouse_event(0x10, 0, 0, 0, UIntPtr.Zero);  // right up
    }
}
"@

$VK_SPACE = [uint16]0x20
$capeVk = [uint16](0x30 + $CapeSlot)
$pickupVk = [uint16][char]($PickupKey.ToUpper())   # litery A-Z: VK = kod ASCII
$nextPickup = [DateTime]::MinValue

function Log($msg) {
    $line = "{0} {1}" -f (Get-Date -Format "yyyy-MM-ddTHH:mm:ss.fff"), $msg
    Write-Host $line
    Add-Content -Path $LogFile -Value $line
}

function Get-ActiveProcessName {
    $h = [K]::GetForegroundWindow()
    if ($h -eq [IntPtr]::Zero) { return "" }
    $procId = [uint32]0
    [K]::GetWindowThreadProcessId($h, [ref]$procId) | Out-Null
    $p = Get-Process -Id $procId -ErrorAction SilentlyContinue
    if ($p) { return $p.ProcessName } else { return "" }
}

$script:hwnd = [IntPtr]::Zero
function Update-Hwnd {
    $p = Get-Process -Name $ProcessName -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
    if ($p) { $script:hwnd = $p.MainWindowHandle } else { $script:hwnd = [IntPtr]::Zero }
}

function Press($vk, $up) {
    if ($Background) { [K]::PostKey($script:hwnd, $vk, $up) } else { [K]::Key($Method, $vk, $up) }
}

function Game-Active {
    return ((Get-ActiveProcessName) -ieq $ProcessName)
}

Write-Host "Metoda: $Method | F8 = start/stop, F9 = wyjscie"
$running = $false
$holding = $false
$prevF8 = $false
$prevF7 = $false
$nextHwnd = [DateTime]::MinValue
$nextCape = [DateTime]::MinValue

try {
    while ($true) {
        if ([K]::GetAsyncKeyState(0x78) -band 0x8000) { break }   # F9
        $f8 = ([K]::GetAsyncKeyState(0x77) -band 0x8000) -ne 0     # F8
        if ($f8 -and -not $prevF8) {
            $running = -not $running
            Log ($(if ($running) { "BOT ON" } else { "BOT OFF" }))
        }
        $prevF8 = $f8
        $f7 = ([K]::GetAsyncKeyState(0x76) -band 0x8000) -ne 0     # F7
        if ($f7 -and -not $prevF7) { Log ("Aktywne okno: " + (Get-ActiveProcessName)) }
        $prevF7 = $f7

        if ($Background -and ((Get-Date) -ge $nextHwnd)) { Update-Hwnd; $nextHwnd = (Get-Date).AddSeconds(1) }
        if ($Background) { $active = $running -and ($script:hwnd -ne [IntPtr]::Zero) }
        else { $active = $running -and (Game-Active) }
        if ($active -and $Background -and $SpoofFocus) { [K]::FakeFocus($script:hwnd) }

        if ($active) {
            # spacja: powtarzane wciskanie (wiele gier ignoruje pojedyncze przytrzymanie)
            Press $VK_SPACE $false
            $holding = $true
            if ($PickupEnabled -and (Get-Date) -ge $nextPickup) {
                Press $pickupVk $false; Start-Sleep -Milliseconds 30; Press $pickupVk $true
                $nextPickup = (Get-Date).AddSeconds($PickupInterval)
            }
            if ((Get-Date) -ge $nextCape) {
                if ($UseMouse) {
                    if ($Background) { [K]::PostRightClick($script:hwnd, $MouseX, $MouseY) } else { [K]::RightClick($MouseX, $MouseY) }
                } else {
                    Press $capeVk $false; Start-Sleep -Milliseconds 60; Press $capeVk $true
                }
                Log "CAPE_USED"
                $delta = 0
                if ($Randomize) { $delta = (Get-Random -Minimum -800 -Maximum 800) / 1000.0 }
                $nextCape = (Get-Date).AddSeconds($CapeInterval + $delta)
            }
        } elseif ($holding) {
            Press $VK_SPACE $true; $holding = $false; Log "SPACE_UP"
        }
        Start-Sleep -Milliseconds 50
    }
}
finally {
    if ($holding) { Press $VK_SPACE $true }
}
