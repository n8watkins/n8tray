# The native shell (n8tray-native) end to end on Windows, driven through UI
# Automation, the way a screen reader or a person reaches it: the release exe
# starts in a home of its own with two stand-in apps (the conformance kit's
# fake module), the window opens from the tray icon, every view is walked, an
# app is started and stopped from its row, a setting is toggled, the window
# closes when it loses the focus and the exe exits cleanly.
#
# Never touches the installed N8 Tray: everything lives under -Work, named to
# the exe by N8TRAY_HOME (which refuses the real folder).
#
#   powershell -File native\tests\e2e\native-e2e.ps1 -Tray <n8tray-native.exe> `
#     -Fake <n8tray-fake-module.exe> -Out e2e-shots -Activate -TrayClick
#
# -Activate   the window takes the focus when it opens, as for a user: needed
#             for the focus-loss check. Leave it off on a PC someone is
#             using (the exe then runs with N8TRAY_NO_ACTIVATE and nothing
#             here takes the focus, the tray click or the focus-loss check).
# -TrayClick  open the window by clicking the tray icon (it opens the
#             overflow flyout, which takes the focus): runners only.
#
# Writes to -Out: one picture and one accessibility-tree dump per view,
# e2e.log and report.json. Every wait is bounded. A failed step stops the run
# with a nonzero exit code after the report is written.
param(
  [Parameter(Mandatory)] [string]$Tray,
  [Parameter(Mandatory)] [string]$Fake,
  [string]$Icons = "",
  [string]$Out = "e2e-shots",
  [string]$Work = (Join-Path ([IO.Path]::GetTempPath()) "n8tray-native-e2e"),
  [switch]$Activate,
  [switch]$TrayClick,
  [int]$LimitSeconds = 600
)
$ErrorActionPreference = "Stop"
$tray = (Resolve-Path $Tray).Path
$fakeExe = (Resolve-Path $Fake).Path
if (-not $Icons) { $Icons = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) "..\..\..\spec\examples\icons" }
$icons = (Resolve-Path $Icons).Path
New-Item -ItemType Directory -Force $Work, $Out | Out-Null
$out = (Resolve-Path $Out).Path
$root = Join-Path $Work "run"
$home8 = Join-Path $root "home"
$started = Get-Date
$report = [ordered]@{ steps = [ordered]@{}; notes = @() }

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type @"
using System; using System.Runtime.InteropServices; using System.Text;
public static class W {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  public delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr p);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint f);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  // The wheel over a point of the window (client pixels), posted to the
  // window itself: nothing moves the real mouse or takes the focus.
  public static void Wheel(IntPtr h, int x, int y, int notches) {
    PostMessage(h, 0x0200, IntPtr.Zero, (IntPtr)((y << 16) | (x & 0xFFFF)));
    // WM_MOUSEWHEEL wants the screen position in lParam.
    RECT r; GetWindowRect(h, out r);
    int sx = r.L + x, sy = r.T + y;
    PostMessage(h, 0x020A, (IntPtr)(((-120 * notches) << 16)), (IntPtr)((sy << 16) | (sx & 0xFFFF)));
  }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int n);
  public static IntPtr Find(uint pid, string title) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, p) => { uint q; GetWindowThreadProcessId(h, out q); if (q == pid) { var s = new StringBuilder(256); GetWindowText(h, s, 256); if (s.ToString() == title) { found = h; return false; } } return true; }, IntPtr.Zero);
    return found;
  }
}
"@

function Log($text) { $line = "{0:HH:mm:ss} {1}" -f (Get-Date), $text; Write-Output $line; Add-Content (Join-Path $out "e2e.log") $line }
function Check-Time { if (((Get-Date) - $started).TotalSeconds -gt $LimitSeconds) { throw "over the time limit" } }
function Wait-Until($what, [scriptblock]$test, [int]$seconds = 20) {
  $end = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $end) { Check-Time; $v = & $test; if ($v) { return $v }; Start-Sleep -Milliseconds 200 }
  throw "timed out waiting for $what"
}
function Step($name, [scriptblock]$body) {
  Log "STEP $name"
  & $body
  $report.steps[$name] = "ok"
  Log "ok   $name"
}

# ---- the home: two stand-in apps ----------------------------------------
function Status { try { Get-Content -Raw (Join-Path $home8 "status.json") | ConvertFrom-Json } catch { $null } }
function App-Status($id) { $s = Status; if ($s) { $s.apps | Where-Object { $_.id -eq $id } } }

function Free-Port { $l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $l.Start(); $p = $l.LocalEndpoint.Port; $l.Stop(); $p }

function Install-StandIns {
  # Leftovers of an earlier run in this folder hold its files open.
  Get-Process | Where-Object { $_.Path -and ($_.Path -like "$Work*" -or $_.Path -eq $tray) } | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 500
  if (Test-Path $root) { Remove-Item -Recurse -Force $root }
  New-Item -ItemType Directory -Force (Join-Path $home8 "modules") | Out-Null
  # The second app starts unpinned, so the hub has a "more" line to All apps
  # (pinning is offered there only).
  [IO.File]::WriteAllText((Join-Path $home8 "settings.json"), '{ "schemaVersion": 1, "apps": { "faketwo": { "pinned": false } } }', (New-Object Text.UTF8Encoding $false))
  $apps = @(
    @{ id = "fakeone"; name = "Test app one"; group = "Test"; http = $true; icon = "voicedock.svg" },
    @{ id = "faketwo"; name = "Test app two"; group = "Test"; http = $false; icon = "n8hotkeys.svg" }
  )
  foreach ($a in $apps) {
    $dir = Join-Path $root "apps\$($a.id)"
    New-Item -ItemType Directory -Force $dir | Out-Null
    Copy-Item -Force $fakeExe (Join-Path $dir "app.exe")
    Copy-Item -Force (Join-Path $icons $a.icon) (Join-Path $dir "icon.svg")
    $args = @("--id", $a.id, "--interval-seconds", "1", "--exit-after-seconds", "$LimitSeconds")
    if ($a.http) {
      $port = Free-Port
      $status = @{ type = "http"; url = "http://127.0.0.1:$port/n8/v2/status"; intervalSeconds = 1; timeoutMs = 1000 }
      $args = @("--status", "http", "--port", "$port") + $args
      $stop = @{ type = "http"; graceSeconds = 5 }
    } else {
      $status = @{ type = "file"; intervalSeconds = 1 }
      $args = @("--status", "file") + $args
      $stop = @{ type = "terminate"; graceSeconds = 5 }
    }
    $m = [ordered]@{ contract = 2; id = $a.id; name = $a.name; version = "1.0.0"; group = $a.group; icon = "icon.svg"; installDir = $dir; status = $status; run = @{ program = "app.exe"; args = $args; stop = $stop }; autoStartDefault = $false }
    [IO.File]::WriteAllText((Join-Path $home8 "modules\$($a.id).json"), ($m | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding $false))
  }
}

# ---- UI Automation ---------------------------------------------------------
$UIA = [Windows.Automation.AutomationElement]
$Desc = [Windows.Automation.TreeScope]::Descendants
function Name-Cond($name) { New-Object Windows.Automation.PropertyCondition($UIA::NameProperty, $name) }
function Win-El($hwnd) { $UIA::FromHandle($hwnd) }

# The elements of the window whose name matches the regex, buttons first.
function Find-Els($win, [string]$pattern) {
  $all = $win.FindAll($Desc, [Windows.Automation.Condition]::TrueCondition)
  foreach ($e in $all) { $n = $e.Current.Name; if ($n -and $n -match $pattern) { $e } }
}
function Find-Button($win, [string]$pattern) {
  Find-Els $win $pattern | Where-Object { $_.Current.ControlType -eq [Windows.Automation.ControlType]::Button } | Select-Object -First 1
}
function Wait-Button($win, [string]$pattern, [int]$seconds = 15) {
  Wait-Until "a button named /$pattern/" { try { Find-Button $win $pattern } catch { $null } } $seconds
}
# Scrolls the view down by wheel notches until a button named /pattern/ is in
# its tree (the tree holds what is in view only).
function Scroll-To-Button($win, [string]$pattern) {
  for ($i = 0; $i -lt 12; $i++) {
    $b = Find-Button $win $pattern
    if ($b) { return $b }
    [W]::Wheel((Window-Handle), 190, 200, 3)
    Start-Sleep -Milliseconds 300
  }
  throw "no button named /$pattern/ after scrolling"
}
function Press($e) {
  $p = $null; $label = try { $e.Current.Name } catch { "?" }
  if ($e.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern, [ref]$p)) {
    # A press that changes the view rebuilds the element it was sent to, and
    # UI Automation may then report an error for a press that worked: every
    # caller checks the effect itself.
    try { $p.Invoke() } catch { Log "note: pressing '$label' reported: $($_.Exception.Message)" }
    return
  }
  if ($e.TryGetCurrentPattern([Windows.Automation.TogglePattern]::Pattern, [ref]$p)) { $p.Toggle(); return }
  throw "'$($e.Current.Name)' cannot be pressed"
}
function Dump-Tree($win, $name) {
  $lines = foreach ($e in $win.FindAll($Desc, [Windows.Automation.Condition]::TrueCondition)) {
    $pats = ($e.GetSupportedPatterns() | ForEach-Object { $_.ProgrammaticName.Replace("PatternIdentifiers.Pattern", "") }) -join ","
    "{0} | '{1}' | {2} | {3}" -f $e.Current.ControlType.ProgrammaticName.Replace("ControlType.", ""), $e.Current.Name, $pats, $e.Current.BoundingRectangle
  }
  Set-Content (Join-Path $out "tree-$name.txt") $lines -Encoding utf8
}

# ---- the window ------------------------------------------------------------
function Bounds($h) { $r = New-Object W+RECT; [void][W]::DwmGetWindowAttribute($h, 9, [ref]$r, 16); $r }
function Blank($bmp) {
  $seen = @{}
  # A window with any text has many colors (anti-aliasing); one that was not
  # drawn yet has one or two.
  for ($y = 0; $y -lt $bmp.Height; $y += 3) { for ($x = 0; $x -lt $bmp.Width; $x += 3) { $seen[$bmp.GetPixel($x, $y).ToArgb()] = 1 } }
  $seen.Count -lt 6
}
function Shot($h, $name) {
  # What is on the screen where the window is (it is topmost), the first
  # frame after a change may not be drawn yet: look again, and at the
  # window's size again, which follows its content.
  for ($try = 0; $try -lt 10; $try++) {
    $r = Bounds $h; $w = $r.R - $r.L; $hh = $r.B - $r.T
    $bmp = New-Object Drawing.Bitmap $w, $hh
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($r.L, $r.T, 0, 0, (New-Object Drawing.Size $w, $hh)); $g.Dispose()
    if ((-not (Blank $bmp)) -or $try -eq 9) { break }
    $bmp.Dispose(); Start-Sleep -Milliseconds 300
  }
  $blank = Blank $bmp
  $bmp.Save((Join-Path $out "$name.png"), [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  if ($blank) { throw "the picture of '$name' is blank (window $($r.L),$($r.T) $($w)x$($hh), visible $([W]::IsWindowVisible($h)))" }
}
function Window-Handle { [W]::Find([uint32]$script:trayProc.Id, "N8 Tray") }
function Window-Visible { $h = Window-Handle; $h -ne [IntPtr]::Zero -and [W]::IsWindowVisible($h) }
function Wait-Window { Wait-Until "the window" { if (Window-Visible) { Window-Handle } } 20 }

# Opens the window as a user does: a click on the tray icon (in the overflow
# flyout when Windows put it there). Falls back to --show without -TrayClick.
function Tray-Icon-Click {
  $trayWnd = $UIA::RootElement.FindFirst([Windows.Automation.TreeScope]::Children, (New-Object Windows.Automation.PropertyCondition($UIA::ClassNameProperty, "Shell_TrayWnd")))
  if (-not $trayWnd) { return $false }
  $icon = Find-Button $trayWnd "^N8 Tray"
  if (-not $icon) {
    $chevron = Find-Button $trayWnd "^Show Hidden Icons"
    if (-not $chevron) { return $false }
    Press $chevron
    Start-Sleep -Milliseconds 700
    foreach ($cls in "TopLevelWindowForOverflowXamlIsland", "NotifyIconOverflowWindow") {
      $fly = $UIA::RootElement.FindFirst([Windows.Automation.TreeScope]::Children, (New-Object Windows.Automation.PropertyCondition($UIA::ClassNameProperty, $cls)))
      if ($fly) { $icon = Find-Button $fly "^N8 Tray"; if ($icon) { break } }
    }
  }
  if (-not $icon) { return $false }
  Press $icon
  $true
}
function Open-Window {
  if ($TrayClick) {
    if (-not (Tray-Icon-Click)) {
      $trayWnd = $UIA::RootElement.FindFirst([Windows.Automation.TreeScope]::Children, (New-Object Windows.Automation.PropertyCondition($UIA::ClassNameProperty, "Shell_TrayWnd")))
      if ($trayWnd) { Dump-Tree $trayWnd "taskbar" }
      throw "the tray icon was not found in the taskbar or its overflow"
    }
  } else {
    Start-Process $tray -ArgumentList "--show" -Wait
  }
  Wait-Window
}
function Close-Window {
  $h = Window-Handle
  if ($h -ne [IntPtr]::Zero -and [W]::IsWindowVisible($h)) { Press (Wait-Button (Win-El $h) "^Hide N8 Tray") }
  Wait-Until "the window to hide" { -not (Window-Visible) } 10 | Out-Null
}

# A view's title bar names it: Back and the title, or the logo and the
# product name for the hub (the group with that name, or a button).
function Expect-View($win, $title, $name) {
  Wait-Until "the $name view ('$title')" { try { Find-Els $win "^$([regex]::Escape($title))$" } catch { $null } } 10 | Out-Null
  Dump-Tree $win $name
  Shot (Window-Handle) $name
}

# ---- the views' titles: the only place they are written ------------------
$Titles = @{
  hub = "N8 Tray"; panel = "Test app one"; settings = "Settings"
  about = "About N8 Tray"; details = "Status details"; history = "Resource history"; allApps = "All apps"
}

# ---- the run ---------------------------------------------------------------
$trayProc = $null
$watchdog = Start-Process powershell -WindowStyle Hidden -PassThru -ArgumentList "-NoProfile", "-Command", "Start-Sleep $($LimitSeconds + 60); Get-Process | Where-Object { `$_.Path -like '$($Work)*' -or `$_.Path -eq '$tray' } | Stop-Process -Force"
try {
  Log "START (limit $LimitSeconds s, activate=$([bool]$Activate), trayClick=$([bool]$TrayClick))"
  $realFolder = Join-Path $env:LOCALAPPDATA "N8Tray"
  $realBefore = if (Test-Path $realFolder) { (Get-ChildItem $realFolder -Recurse -File -ErrorAction SilentlyContinue | Measure-Object LastWriteTime -Maximum).Maximum } else { $null }
  Install-StandIns

  Step "starts in a test home" {
    $env:N8TRAY_HOME = $home8
    if ($Activate) { Remove-Item env:N8TRAY_NO_ACTIVATE -ErrorAction SilentlyContinue } else { $env:N8TRAY_NO_ACTIVATE = "1" }
    $script:trayProc = Start-Process $tray -PassThru
    Wait-Until "both apps in the status file" { $s = Status; $s -and $s.apps.Count -ge 2 } 40 | Out-Null
    foreach ($id in "fakeone", "faketwo") { if ((App-Status $id).running) { throw "$id runs before it was started" } }
    if ($trayProc.HasExited) { throw "the exe exited" }
  }

  Step "the window opens from the tray icon" {
    $h = Open-Window
    $win = Win-El $h
    Wait-Button $win "^Test app one, " | Out-Null
    Wait-Button $win "more" | Out-Null
    Expect-View $win $Titles.hub "hub"
    $report.hub = @{ title = "N8 Tray"; viaTrayIcon = [bool]$TrayClick }
  }

  Step "an app starts and stops from its row" {
    $win = Win-El (Window-Handle)
    Press (Wait-Button $win "^Start Test app one$")
    Wait-Until "fakeone to run" { (App-Status "fakeone").running } 30 | Out-Null
    Wait-Button $win "^Stop Test app one$" | Out-Null
    Wait-Until "fakeone to report ready" { (App-Status "fakeone").state -eq "ready" } 30 | Out-Null
    Wait-Until "the summary to count it" { Find-Els $win "^1 of \d running" } 15 | Out-Null
    Shot (Window-Handle) "hub-running"
    Press (Find-Button $win "^Stop Test app one$")
    # A stop may ask for a second press to confirm.
    $stopped = $false
    for ($i = 0; $i -lt 20 -and -not $stopped; $i++) {
      Start-Sleep -Milliseconds 250
      $stopped = -not (App-Status "fakeone").running
    }
    if (-not $stopped) { $b = Find-Button $win "^Stop Test app one$"; if ($b) { Press $b } }
    Wait-Until "fakeone to stop" { -not (App-Status "fakeone").running } 30 | Out-Null
    Wait-Button $win "^Start Test app one$" | Out-Null
    $report.startStop = "fakeone started and stopped from its row, status.json agreed"
  }

  Step "an app's panel opens and goes back" {
    $win = Win-El (Window-Handle)
    Press (Wait-Button $win "^Test app one, ")
    Expect-View $win $Titles.panel "panel"
    Press (Wait-Button $win "^Back$")
    Wait-Button $win "^Test app one, " | Out-Null
  }

  Step "Settings opens, a setting toggles and it goes back" {
    $win = Win-El (Window-Handle)
    Press (Wait-Button $win "^Settings$")
    Expect-View $win $Titles.settings "settings"
    $toggle = Find-Els $win "^Notifications$" | Where-Object { $_.GetSupportedPatterns() -contains [Windows.Automation.TogglePattern]::Pattern } | Select-Object -First 1
    if (-not $toggle) { throw "no Notifications switch in Settings" }
    $before = $toggle.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState
    Press $toggle
    Wait-Until "the switch to change" { (Find-Els $win "^Notifications$" | Where-Object { $_.GetSupportedPatterns() -contains [Windows.Automation.TogglePattern]::Pattern } | Select-Object -First 1).GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne $before } 10 | Out-Null
    $saved = Wait-Until "settings.json to be written" { $f = Get-ChildItem $home8 -Recurse -Filter "settings.json" | Select-Object -First 1; if ($f) { $f.FullName } } 10
    $report.settings = "Notifications switched from $before; $saved written"
    Shot (Window-Handle) "settings-toggled"
    Press $toggle
    # About, from the line at the bottom of Settings.
    Press (Scroll-To-Button $win "^N8 Tray( \d|$)")
    Expect-View $win $Titles.about "about"
    Press (Wait-Button $win "^Back$")
    Expect-View $win $Titles.settings "settings-again"
    Press (Wait-Button $win "^Back$")
    Wait-Button $win "^Test app one, " | Out-Null
  }

  Step "Details and History open and go back" {
    $win = Win-El (Window-Handle)
    Press (Wait-Button $win "running")
    Expect-View $win $Titles.details "details"
    Press (Wait-Button $win "^Back$")
    Press (Wait-Button $win "^History$")
    Expect-View $win $Titles.history "history"
    Press (Wait-Button $win "^7 days$")
    Shot (Window-Handle) "history-week"
    Press (Wait-Button $win "^Back$")
    Wait-Button $win "^Test app one, " | Out-Null
  }

  Step "All apps opens from the more line and goes back" {
    $win = Win-El (Window-Handle)
    Press (Wait-Button $win "more")
    Expect-View $win $Titles.allApps "all-apps"
    Press (Wait-Button $win "^Pin Test app two$")
    Wait-Button $win "^Unpin Test app two$" | Out-Null
    Wait-Until "the pin to be saved" { (Get-Content -Raw (Join-Path $home8 "settings.json") | ConvertFrom-Json).apps.faketwo.pinned } 10 | Out-Null
    Shot (Window-Handle) "all-apps-pinned"
    Press (Wait-Button $win "^Back$")
    Wait-Button $win "^Test app two, " | Out-Null
  }

  if ($Activate) {
    Step "the window closes when it loses the focus" {
      Close-Window
      Open-Window | Out-Null
      Wait-Until "the window to have the focus" { [W]::GetForegroundWindow() -eq (Window-Handle) } 10 | Out-Null
      # Another window takes the focus, as a click elsewhere does.
      $other = Start-Process notepad.exe -PassThru
      try {
        Wait-Until "the window to hide on losing the focus" { -not (Window-Visible) } 10 | Out-Null
      } finally { Stop-Process -Id $other.Id -Force -ErrorAction SilentlyContinue }
    }
  } else {
    $report.notes += "the focus-loss check needs -Activate (the window takes the focus): not run"
  }

  Step "it exits cleanly" {
    if (-not (Window-Visible)) { Open-Window | Out-Null }
    Start-Process $tray -ArgumentList "--exit" -Wait
    Wait-Until "the exe to exit" { $trayProc.Refresh(); $trayProc.HasExited } 20 | Out-Null
    Wait-Until "no process left from the test home" { -not (Get-Process | Where-Object { $_.Path -and $_.Path -like "$root*" }) } 20 | Out-Null
    $report.exit = "exit code $($trayProc.ExitCode), nothing left running"
    $script:trayProc = $null
  }

  $realAfter = if (Test-Path $realFolder) { (Get-ChildItem $realFolder -Recurse -File -ErrorAction SilentlyContinue | Measure-Object LastWriteTime -Maximum).Maximum } else { $null }
  # On a PC with N8 Tray installed its own copy writes there: only a folder
  # this run created is a failure.
  if ($null -eq $realBefore -and $null -ne $realAfter) { throw "the exe wrote to $realFolder, the installed N8 Tray's folder" }
  Log "END"
} catch {
  Log "STOPPED: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"
  $report.error = "$($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
  try { $h = Window-Handle; if ($h -ne [IntPtr]::Zero) { Dump-Tree (Win-El $h) "failure"; Shot $h "failure" } } catch { }
} finally {
  if ($trayProc -and -not $trayProc.HasExited) {
    Start-Process $tray -ArgumentList "--exit" -Wait -ErrorAction SilentlyContinue
    try { Wait-Process -Id $trayProc.Id -Timeout 10 } catch { Stop-Process -Id $trayProc.Id -Force -ErrorAction SilentlyContinue }
  }
  Get-Process | Where-Object { $_.Path -and $_.Path -like "$Work*" } | Stop-Process -Force -ErrorAction SilentlyContinue
  Stop-Process -Id $watchdog.Id -Force -ErrorAction SilentlyContinue
  if (Test-Path (Join-Path $home8 "logs")) { Copy-Item -Recurse -Force (Join-Path $home8 "logs") (Join-Path $out "logs") }
  $report | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $out "report.json")
}
# A run that stopped early fails the step, after the report is written, so
# the pictures can never go missing with CI still green.
if ($report.error) { exit 1 }
