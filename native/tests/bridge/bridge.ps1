# The update bridge on a Windows runner (CI's "Bridge (Windows)" job;
# docs/NATIVE-SWITCH.md, "The update bridge"): a real Traybay 0.6.0, built
# from its tag, updates to the native shell through its own Tauri updater, and
# the native shell goes back to the Tauri app the same way. Every setup is
# signed with one throwaway key that every build here trusts, and the feed is
# served from this runner over plain HTTP.
#
#   0. 0.6.0 is installed (/S) and started once in its real folders, so it
#      writes its sign-in entry as a user's copy does; then it runs in a test
#      home (TRAYBAY_HOME) with a fake app it starts and hosts.
#   1. Old to new: Install in 0.6.0's window (WebDriver) takes the native
#      setup (Native1) through the Tauri updater.
#   2. Safe mode: the native shell (a test build) fails its first two starts;
#      the third installs the next native setup (Native2) with checks off.
#   3. New to old: the native shell installs the Tauri app built from this
#      commit (Tauri3) with --install-update, the rollback release.
#   4. Old to new again: that Tauri app's window installs Native4, as after a
#      rollback the next native release would.
#   5. By hand: the 0.6.0 installer is run over the native install as a user
#      runs it (no flags), every page it shows is recorded and answered with
#      its default, then the same checks.
#
# After each step: one traybay.exe runs from %LOCALAPPDATA%\Traybay and it is
# the expected shell and version; Installed apps has exactly one Traybay entry
# with that version, and the install (both registry keys, the shortcuts with
# their AppUserModelID, the folder's files) equals 0.6.0's own; the fake app
# kept its pid and is hosted again; the lease's longest gap during the step is
# under 15 s and it is fresh again; the sign-in entry is byte-identical; and
# every settings key is kept with its value.
#
# With -RealHome (CI's "Bridge, real home (Windows)" job, lane switch, D47)
# nothing runs in a test home: 0.6.0 and the native shell use the user's real
# folders (%LOCALAPPDATA%\Traybay), as on a user's PC, and only the feed is the
# runner's (TRAYBAY_UPDATE_FEED). It runs step 1 alone, then checks what only
# the real home does:
#
#   R1. Start at sign-in: the native shell writes the sign-in entry exactly as
#       0.6.0 did (turned off and on again through its own window).
#   R2. The Tauri window's WebView data (%LOCALAPPDATA%\dev.n8builds.traybay)
#       is gone and the native log says what it deleted.
#   R3. A notification goes out as the installer's AppUserModelID, the one on
#       the Start menu shortcut (dev.n8builds.traybay), never the test one.
#   R4. The PowerShell tray's mutex (D13) makes the host watch only, and its
#       end makes it take over again.
#   R5. An app the native host starts sees the real runtime folder: no
#       TRAYBAY_RUN_DIR from the host, so the fake app writes its status into
#       %LOCALAPPDATA%\Traybay\run and is hosted.
#   R6. A copy of the 0.6.0 Tauri app that still runs is asked to exit when
#       the native shell starts, which then hosts, with the sign-in entry
#       byte-identical to 0.6.0's again (the old copy may point it at itself).
#
# The native exe is told from the Tauri one by its version details
# (InternalName traybay-native), which a release build has too.
#
# Installs the real product name: CI runners only (CI=true and
# GITHUB_ACTIONS). Never on a PC someone is using.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File native\tests\bridge\bridge.ps1 `
#     -OldSetup <0.6.0 setup> -OldVersion 0.6.0 `
#     -Native1 <setup> -Native1Version 0.7.0 -Native2 <setup> -Native2Version 0.7.1 `
#     -Tauri3 <setup> -Tauri3Version 0.7.2 -Native4 <setup> -Native4Version 0.7.3 `
#     -Fake <traybay-fake-module.exe> -NativeDriver <msedgedriver.exe> -Out bridge
#   powershell ... bridge.ps1 -RealHome -OldSetup <0.6.0 setup> -OldVersion 0.6.0 `
#     -Native1 <setup> -Native1Version 0.7.0 -Fake <...> -NativeDriver <...> -Out bridge-real
#   (each setup's signature is the file next to it, <setup>.sig)
param(
  [Parameter(Mandatory)] [string]$OldSetup,
  [Parameter(Mandatory)] [string]$OldVersion,
  [Parameter(Mandatory)] [string]$Native1,
  [Parameter(Mandatory)] [string]$Native1Version,
  [string]$Native2,
  [string]$Native2Version,
  [string]$Tauri3,
  [string]$Tauri3Version,
  [string]$Native4,
  [string]$Native4Version,
  [Parameter(Mandatory)] [string]$Fake,
  [Parameter(Mandatory)] [string]$NativeDriver,
  [switch]$RealHome,
  [string]$Out = "bridge",
  [string]$Work = (Join-Path $env:RUNNER_TEMP "bridge-run"),
  [int]$Port = 8766
)
$ErrorActionPreference = "Stop"
if ($env:CI -ne "true" -or -not $env:GITHUB_ACTIONS -or $env:RUNNER_ENVIRONMENT -ne "github-hosted") { throw "This test installs Traybay under its real name: GitHub-hosted runners only (CI=true, GITHUB_ACTIONS, RUNNER_ENVIRONMENT=github-hosted)." }
if (-not $RealHome) {
  foreach ($p in "Native2", "Native2Version", "Tauri3", "Tauri3Version", "Native4", "Native4Version") {
    if (-not (Get-Variable -Name $p -ValueOnly)) { throw "-$p is needed without -RealHome" }
  }
}
# The test variables of an earlier run or of the runner's image would make
# the real-home run a test-home one.
foreach ($name in "TRAYBAY_HOME", "TRAYBAY_RUN_DIR", "TRAYBAY_MODULES_DIR", "TRAYBAY_UPDATE_FEED") {
  if ([Environment]::GetEnvironmentVariable($name, "User") -or [Environment]::GetEnvironmentVariable($name, "Machine")) { throw "$name is set for the user or the machine: this test needs a fresh runner." }
  Remove-Item "env:$name" -ErrorAction SilentlyContinue
}

$product = "Traybay"
$publisher = "n8builds.dev"
$aumid = "dev.n8builds.traybay"
$installDir = Join-Path $env:LOCALAPPDATA $product
$exe = Join-Path $installDir "traybay.exe"
$uninstRoot = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall"
$uninstallKey = "$uninstRoot\$product"
$runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$startLink = Join-Path ([Environment]::GetFolderPath("Programs")) "$product.lnk"
$webViewData = Join-Path $env:LOCALAPPDATA "dev.n8builds.traybay"
# The user's real Traybay folder. (Not "$realHome": PowerShell's names ignore
# case, and that one is the -RealHome switch.)
$userHome8 = Join-Path $env:LOCALAPPDATA "Traybay"
foreach ($there in $uninstallKey, $installDir, $userHome8, $webViewData) {
  if (Test-Path $there) { throw "$there is already here: this test needs a fresh runner." }
}
if (@(Get-Item $runKey -ErrorAction SilentlyContinue | ForEach-Object { $_.GetValueNames() }) -contains $product) { throw "The sign-in entry '$product' is already here: this test needs a fresh runner." }

New-Item -ItemType Directory -Force $Work, $Out | Out-Null
$Work = (Resolve-Path $Work).Path
$out = (Resolve-Path $Out).Path
# The folder every copy uses: a test home, or with -RealHome the user's own.
$home8 = if ($RealHome) { $userHome8 } else { Join-Path $Work "home" }
$runDir = Join-Path $home8 "run"
$feedDir = Join-Path $Work "feed"
$feedUrl = "http://127.0.0.1:$Port/latest.json"
$fakeDir = if ($RealHome) { Join-Path $Work "apps\fake" } else { Join-Path $home8 "apps\fake" }
$fakePath = Join-Path $fakeDir "fakeapp.exe"
# Written straight into -Out, so it is in the artifact however the run ends.
$leaseLog = Join-Path $out "lease.log"
$leaseStop = Join-Path $Work "lease.stop"
$repo = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..")).Path
$wdBase = "http://127.0.0.1:4444"
$debugPort = 9333
$results = [ordered]@{ passed = $false; steps = [ordered]@{}; notes = @() }
$server = $null
$monitor = $null
$script:ownsInstall = $false
$script:setUserEnv = $false
$script:driverProcs = @()
$script:session = $null
$script:driverRuns = 0
$script:tauriProc = $null
$script:tauriCopy = $null

Add-Type -AssemblyName System.Drawing, System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;

public static class BridgeWin {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr p);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);

  /// The visible top-level windows of a process, topmost first.
  public static IntPtr[] Visible(uint pid) {
    var found = new List<IntPtr>();
    EnumWindows((h, p) => { uint q; GetWindowThreadProcessId(h, out q); if (q == pid && IsWindowVisible(h)) found.Add(h); return true; }, IntPtr.Zero);
    return found.ToArray();
  }

  public static string Title(IntPtr h) { var s = new StringBuilder(4096); GetWindowText(h, s, 4096); return s.ToString(); }

  // The controls of a classic Win32 dialog (an NSIS setup), read and pressed
  // through the window messages they answer: UI Automation reports every
  // control of an NSIS page as a plain pane.
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc f, IntPtr p);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int index);
  [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);

  /// Every visible child control, in tab order (the order Windows keeps).
  public static IntPtr[] Controls(IntPtr parent) {
    var found = new List<IntPtr>();
    EnumChildWindows(parent, (h, p) => { if (IsWindowVisible(h)) found.Add(h); return true; }, IntPtr.Zero);
    return found.ToArray();
  }
  public static string Class(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
  /// For a "Button": push, check box or radio button.
  public static string ButtonKind(IntPtr h) {
    switch (GetWindowLong(h, -16) & 0xF) {
      case 2: case 3: case 5: case 6: return "check";
      case 4: case 9: return "radio";
      case 7: return "group";
      default: return "push";
    }
  }
  public static bool Checked(IntPtr h) { return SendMessage(h, 0x00F0 /* BM_GETCHECK */, IntPtr.Zero, IntPtr.Zero) == (IntPtr)1; }
  [DllImport("user32.dll")] static extern int GetDlgCtrlID(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetParent(IntPtr h);
  /// What a click on the button tells its dialog: WM_COMMAND with BN_CLICKED.
  /// (BM_CLICK may do nothing while the dialog is not the active window,
  /// which on a runner it rarely is.) Posted, so a page that runs something
  /// long when it is left never blocks the caller.
  public static void Click(IntPtr h) {
    int id = GetDlgCtrlID(h);
    PostMessage(GetParent(h), 0x0111 /* WM_COMMAND */, (IntPtr)(id & 0xFFFF) /* BN_CLICKED << 16 is 0 */, h);
  }
}

public static class LinkAumid {
  [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
  class ShellLink { }

  [StructLayout(LayoutKind.Sequential)]
  struct PropertyKey { public Guid fmtid; public uint pid; }

  [StructLayout(LayoutKind.Sequential)]
  struct PropVariant { public ushort vt; public ushort r1; public ushort r2; public ushort r3; public IntPtr p; public IntPtr p2; }

  [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
  interface IPropertyStore {
    int GetCount(out uint count);
    int GetAt(uint i, out PropertyKey key);
    int GetValue(ref PropertyKey key, out PropVariant value);
    int SetValue(ref PropertyKey key, ref PropVariant value);
    int Commit();
  }

  [DllImport("ole32.dll")]
  static extern int PropVariantClear(ref PropVariant pv);

  /// The shortcut's System.AppUserModel.ID, or "" when it has none.
  public static string Read(string path) {
    object link = new ShellLink();
    ((IPersistFile)link).Load(path, 0);
    var store = (IPropertyStore)link;
    var key = new PropertyKey { fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"), pid = 5 };
    PropVariant v;
    store.GetValue(ref key, out v);
    string s = (v.vt == 31 || v.vt == 8) && v.p != IntPtr.Zero ? Marshal.PtrToStringUni(v.p) : "";
    PropVariantClear(ref v);
    Marshal.ReleaseComObject(link);
    return s;
  }
}
"@

# ---- small helpers -----------------------------------------------------------

function Note($text) {
  $line = "{0:HH:mm:ss} {1}" -f (Get-Date), $text
  Write-Host $line
  Add-Content (Join-Path $out "bridge.log") $line
}
function Fail($text) { throw "FAILED: $text" }
function Wait-Until([scriptblock]$Condition, [int]$Seconds, [string]$What) {
  $end = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $end) {
    $v = & $Condition
    if ($v) { return $v }
    Start-Sleep -Milliseconds 250
  }
  Fail "$What (waited $Seconds s)"
}
function Read-Json($path) {
  for ($i = 0; $i -lt 8; $i++) {
    try { return (Get-Content -Raw -LiteralPath $path -ErrorAction Stop | ConvertFrom-Json) } catch { Start-Sleep -Milliseconds 150 }
  }
  $null
}
function To-Json($o) { $o | ConvertTo-Json -Depth 8 }
function Write-Utf8($path, $text) { [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false)) }

function Status { Read-Json (Join-Path $home8 "status.json") }
function App-Running($id) { $s = Status; if ($s) { @($s.apps | Where-Object { $_.id -eq $id -and $_.running }).Count -eq 1 } else { $false } }

# The lease as the host wrote it. The heartbeat is read from the text, so
# nothing turns it into a local time on the way.
function Lease {
  $t = $null
  try { $t = [IO.File]::ReadAllText((Join-Path $runDir "host.json")) } catch { return $null }
  $p = [regex]::Match($t, '"pid"\s*:\s*(\d+)').Groups[1].Value
  $hb = [regex]::Match($t, '"heartbeat"\s*:\s*"([^"]+)"').Groups[1].Value
  $hosting = [regex]::Match($t, '"hosting"\s*:\s*\[([^\]]*)\]').Groups[1].Value
  if (-not $p -or -not $hb) { return $null }
  [pscustomobject]@{
    hostPid   = [int]$p
    heartbeat = [DateTimeOffset]::Parse($hb, [Globalization.CultureInfo]::InvariantCulture)
    hosting   = @([regex]::Matches($hosting, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
  }
}

# The traybay.exe processes running from the install folder.
function Tray-Copies {
  @(Get-CimInstance Win32_Process -Filter "Name = 'traybay.exe'" |
    Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($installDir + "\", [StringComparison]::OrdinalIgnoreCase) })
}
function Fake-Processes {
  @(Get-CimInstance Win32_Process -Filter "Name = 'fakeapp.exe'" | Where-Object { $_.ExecutablePath -ieq $fakePath })
}
# The native shell's exe names itself traybay-native in its version details
# (native/build.rs), a release build as much as a test build; the Tauri app's
# exe never does.
function Is-Native-Exe($path) {
  if (-not (Test-Path -LiteralPath $path)) { return $false }
  (Get-Item -LiteralPath $path).VersionInfo.InternalName -eq "traybay-native"
}
function Installed-Is-Native { Is-Native-Exe $exe }
function Installed-Version { (Get-ItemProperty -Path $uninstallKey -ErrorAction SilentlyContinue).DisplayVersion }

# Every Installed-apps entry that names Traybay, for this user and the machine.
function Installed-Entries {
  $roots = @(
    "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall",
    "HKCU:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall",
    "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall",
    "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"
  )
  @(foreach ($r in $roots) {
    Get-ChildItem $r -ErrorAction SilentlyContinue | ForEach-Object {
      $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
      if ($_.PSChildName -like "*N8*Tray*" -or ($p -and "$($p.DisplayName)" -like "*N8*Tray*")) { "$($_.Name) = '$($p.DisplayName)' $($p.DisplayVersion)" }
    }
  })
}

# The sign-in entry, kind and value as stored (environment names unexpanded).
# With it, the user's on/off for it in Task Manager's Startup apps
# (StartupApproved\Run), as hex, or "none" when Windows has not written one.
function Run-Value {
  # A fresh Windows may have no Run key at all until something writes one.
  $k = Get-Item $runKey -ErrorAction SilentlyContinue
  if (-not $k -or $k.GetValueNames() -notcontains $product) { return $null }
  $approved = "none"
  $a = Get-Item "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run" -ErrorAction SilentlyContinue
  if ($a -and ($a.GetValueNames() -contains $product)) { $approved = (@($a.GetValue($product)) | ForEach-Object { $_.ToString("x2") }) -join "" }
  "$($k.GetValueKind($product))|$($k.GetValue($product, $null, 'DoNotExpandEnvironmentNames'))|approved $approved"
}

# What an install leaves behind, as native/installer/verify-installer.ps1
# records it: the version and the size normalised, everything else literal.
function Read-Shortcut([string]$path, [string]$instDir) {
  if (-not (Test-Path -LiteralPath $path)) { return "absent" }
  $sh = New-Object -ComObject WScript.Shell
  $l = $sh.CreateShortcut($path)
  $norm = { param($t) if ($t) { $t.Replace($instDir, "<INSTDIR>") } else { "" } }
  [ordered]@{
    target  = & $norm $l.TargetPath
    args    = $l.Arguments
    workdir = & $norm $l.WorkingDirectory
    icon    = & $norm $l.IconLocation
    window  = $l.WindowStyle
    aumid   = [LinkAumid]::Read($path)
  }
}
function Read-Key([string]$path, [string]$instDir) {
  if (-not (Test-Path -LiteralPath $path)) { return "absent" }
  $k = Get-Item -LiteralPath $path
  $o = [ordered]@{}
  foreach ($n in ($k.GetValueNames() | Sort-Object)) {
    # Tauri's setup records the language it ran in whenever it is not silent
    # (its passive update included; 0.6.0's /S install has none): Tauri's
    # own bookkeeping, which no install reads. Recorded, not compared.
    if ($n -eq "Installer Language") { $script:installerLanguage = "$($k.GetValue($n))"; continue }
    $kind = $k.GetValueKind($n)
    $v = $k.GetValue($n)
    $label = if ($n -eq "") { "(default)" } else { $n }
    if ($n -in @("DisplayVersion", "EstimatedSize")) { $v = "<varies>" }
    elseif ($v -is [string]) { $v = $v.Replace($instDir, "<INSTDIR>") }
    $o["$label [$kind]"] = $v
  }
  $o
}
function Install-Snapshot([switch]$NoDesktop) {
  $manu = "HKCU:\Software\$publisher\$product"
  $files = if (Test-Path -LiteralPath $installDir) {
    @(Get-ChildItem -LiteralPath $installDir -Recurse -Force | ForEach-Object { $_.FullName.Substring($installDir.Length).TrimStart('\').ToLowerInvariant() } | Sort-Object)
  } else { @("(no folder)") }
  $s = [ordered]@{
    files         = $files
    installedApps = Read-Key $uninstallKey $installDir
    publisherKey  = Read-Key $manu $installDir
    startMenuLink = Read-Shortcut $startLink $installDir
  }
  if (-not $NoDesktop) { $s.desktopLink = Read-Shortcut (Join-Path ([Environment]::GetFolderPath("DesktopDirectory")) "$product.lnk") $installDir }
  To-Json $s
}

# Settings as path -> JSON text of each value, objects walked, arrays whole.
function Leaves($node, [string]$path, [hashtable]$acc) {
  if ($node -is [System.Management.Automation.PSCustomObject]) {
    $props = @($node.PSObject.Properties)
    if ($props.Count -eq 0) { $acc[$path] = "{}" }
    foreach ($p in $props) { Leaves $p.Value "$path/$($p.Name)" $acc }
  } elseif ($node -is [int] -or $node -is [long] -or $node -is [double] -or $node -is [decimal]) {
    # A number by its value: 3 and 3.0 are one setting (serde writes a float
    # as 3.0, JavaScript's JSON as 3).
    $acc[$path] = ([double]$node).ToString("R", [Globalization.CultureInfo]::InvariantCulture)
  } else {
    $acc[$path] = ConvertTo-Json -InputObject $node -Compress -Depth 20
  }
}
function Settings-Leaves {
  $s = Read-Json (Join-Path $home8 "settings.json")
  if (-not $s) { Fail "the test home's settings.json cannot be read" }
  $acc = @{}
  Leaves $s "" $acc
  $acc
}
# The baseline's keys that are missing now or have another value.
function Settings-Lost([hashtable]$baseline) {
  $now = Settings-Leaves
  @(foreach ($k in ($baseline.Keys | Sort-Object)) {
    if (-not $now.ContainsKey($k)) { "$k missing (was $($baseline[$k]))" }
    elseif ($now[$k] -cne $baseline[$k]) { "$k is $($now[$k]), was $($baseline[$k])" }
  })
}
# The keys every later step must find again with their values. The probe
# key no build knows must be among them, or the check proves less than it says.
function Set-SettingsBaseline {
  $script:settingsBaseline = Settings-Leaves
  foreach ($k in "/bridgeProbe/kept", "/bridgeProbe/list", "/notifications") {
    if (-not $script:settingsBaseline.ContainsKey($k)) { Fail "the settings baseline lacks $($k): $(@($script:settingsBaseline.Keys | Sort-Object) -join ', ')" }
  }
}
function Set-Setting($path, $value) {
  node (Join-Path $PSScriptRoot "set-json.mjs") (Join-Path $home8 "settings.json") $path $value
  if ($LASTEXITCODE -ne 0) { Fail "set-json.mjs $path" }
}

function Log-Text {
  $logs = Join-Path $home8 "logs"
  if (-not (Test-Path $logs)) { return "" }
  (Get-ChildItem $logs -File | Sort-Object LastWriteTime | ForEach-Object { Get-Content -Raw $_.FullName }) -join "`n"
}
function Native-Starts { ([regex]::Matches((Log-Text), "started \(native shell")).Count }
function Copy-Logs($name) {
  $dest = Join-Path $out "logs-$name"
  New-Item -ItemType Directory -Force $dest | Out-Null
  Copy-Item (Join-Path $home8 "logs\*") $dest -ErrorAction SilentlyContinue
}

# The feed, as App release writes it (scripts/updater-feed.mjs), naming one
# setup on this runner; its signature is the file next to it.
function Publish($version, $setup) {
  $name = "setup-$version.exe"
  Copy-Item -LiteralPath $setup (Join-Path $feedDir $name) -Force
  node (Join-Path $repo "scripts\updater-feed.mjs") --version $version --out (Join-Path $feedDir "latest.json") `
    --platform windows-x86_64 --url "http://127.0.0.1:$Port/$name" --sig "$setup.sig" --allow-http
  if ($LASTEXITCODE -ne 0) { Fail "updater-feed.mjs for $version" }
  Note "Feed: $version ($(Split-Path -Leaf $setup))"
}

# Asks the running copy (either shell) to exit, then waits until none runs.
function Stop-Tray {
  if (Test-Path $exe) {
    $p = Start-Process -FilePath $exe -ArgumentList "--exit" -PassThru
    $p.WaitForExit(30000) | Out-Null
  }
  Wait-Until { @(Tray-Copies).Count -eq 0 } 45 "every copy of Traybay exited" | Out-Null
}

# ---- the lease, watched all along ---------------------------------------------
# Each change of host.json is one line: when it was seen, the host's pid, its
# heartbeat and the apps it hosts.
function Start-LeaseMonitor {
  Start-Job -ArgumentList (Join-Path $runDir "host.json"), $leaseLog, $leaseStop -ScriptBlock {
    param($path, $log, $stop)
    $last = ""
    while (-not (Test-Path $stop)) {
      try {
        $t = [IO.File]::ReadAllText($path)
        $p = [regex]::Match($t, '"pid"\s*:\s*(\d+)').Groups[1].Value
        $hb = [regex]::Match($t, '"heartbeat"\s*:\s*"([^"]+)"').Groups[1].Value
        $hosting = [regex]::Match($t, '"hosting"\s*:\s*\[([^\]]*)\]').Groups[1].Value -replace '\s', ''
        $key = "$p|$hb|$hosting"
        if ($p -and $hb -and $key -ne $last) {
          Add-Content $log ("{0}|{1}" -f [DateTimeOffset]::UtcNow.ToString("o"), $key)
          $last = $key
        }
      } catch {}
      Start-Sleep -Milliseconds 200
    }
  }
}

# The longest time between two heartbeats during a step: over 15 s, an app
# that follows the lease shows its own icon (spec 8.2). With a host running
# when the step began, from its last heartbeat before $since on; with
# $FirstPid (a copy started at $since), from that copy's first heartbeat,
# or from $since itself when it wrote none (an upper bound).
function Lease-Gap([DateTimeOffset]$since, [int]$FirstPid = 0) {
  $entries = @()
  if (Test-Path $leaseLog) {
    $entries = @(Get-Content $leaseLog | ForEach-Object {
      $f = $_.Split("|")
      [pscustomobject]@{ seen = [DateTimeOffset]::Parse($f[0], [Globalization.CultureInfo]::InvariantCulture); hostPid = $f[1]; heartbeat = [DateTimeOffset]::Parse($f[2], [Globalization.CultureInfo]::InvariantCulture) }
    })
  }
  $after = @($entries | Where-Object { $_.seen -ge $since })
  $beats = @()
  if ($FirstPid) {
    if ($after.Count -gt 0 -and "$($after[0].hostPid)" -eq "$FirstPid") { $beats += $after[0].heartbeat; $after = @($after | Select-Object -Skip 1) }
    else { $beats += $since }
  } else {
    $before = @($entries | Where-Object { $_.seen -lt $since } | Select-Object -Last 1)
    if ($before.Count -eq 1) { $beats += $before[0].heartbeat } else { $beats += $since }
  }
  $beats += @($after | ForEach-Object { $_.heartbeat })
  $longest = 0.0; $at = ""
  for ($i = 1; $i -lt $beats.Count; $i++) {
    $d = ($beats[$i] - $beats[$i - 1]).TotalSeconds
    if ($d -gt $longest) { $longest = $d; $at = "$($beats[$i - 1].ToString('HH:mm:ss.fff')) to $($beats[$i].ToString('HH:mm:ss.fff'))" }
  }
  [pscustomobject]@{ seconds = [math]::Round($longest, 2); between = $at; hosts = @($after | ForEach-Object { $_.hostPid } | Select-Object -Unique) }
}

# ---- WebDriver, for the Tauri app's window -----------------------------------
function WD($method, $path, $body) {
  $params = @{ Method = $method; Uri = "$wdBase$path"; ContentType = "application/json"; TimeoutSec = 120 }
  if ($null -ne $body) { $params.Body = ($body | ConvertTo-Json -Depth 10 -Compress) }
  (Invoke-RestMethod @params).value
}
# The Tauri app is started here, as a user starts it, with its WebView's
# debugging port open, and msedgedriver attaches to that port. (Launched by
# msedgedriver, as tauri-driver does, the app and everything it starts (the
# setup, the native shell the setup starts, the apps its host starts) would
# sit in the driver's job and die with it.)
function Start-Window {
  $script:driverRuns++
  $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--remote-debugging-port=$debugPort"
  try { Start-Process -FilePath $exe -ArgumentList "--show" | Out-Null } finally { Remove-Item env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS -ErrorAction SilentlyContinue }
  Wait-Until { try { Invoke-RestMethod "http://127.0.0.1:$debugPort/json/version" -TimeoutSec 2 | Out-Null; $true } catch { $false } } 60 "the Tauri app's WebView answers on its debugging port" | Out-Null
  $logBase = Join-Path $out "msedgedriver-$($script:driverRuns)"
  $script:driverProcs += Start-Process -FilePath $NativeDriver -ArgumentList "--port=4444" -NoNewWindow -PassThru `
    -RedirectStandardOutput "$logBase.out.txt" -RedirectStandardError "$logBase.err.txt"
  Wait-Until { try { Invoke-RestMethod "$wdBase/status" -TimeoutSec 2 | Out-Null; $true } catch { $false } } 30 "msedgedriver answers" | Out-Null
  $caps = @{ capabilities = @{ alwaysMatch = @{ browserName = "webview2"; "ms:edgeOptions" = @{ debuggerAddress = "127.0.0.1:$debugPort" } } } }
  $script:session = (WD POST "/session" $caps).sessionId
}
# Leaves the app running: the session is dropped with the driver, never
# closed through it.
function Stop-Window {
  $script:session = $null
  # Only the drivers this run started.
  foreach ($d in $script:driverProcs) { if (-not $d.HasExited) { Stop-Process -Id $d.Id -Force -ErrorAction SilentlyContinue } }
  $script:driverProcs = @()
}
function JS($code) { WD POST "/session/$($script:session)/execute/sync" @{ script = $code; args = @() } }
function Window-Shot($name) {
  try {
    $png = WD GET "/session/$($script:session)/screenshot" $null
    [IO.File]::WriteAllBytes((Join-Path $out "$name.png"), [Convert]::FromBase64String($png))
  } catch { Note "note: no picture of the window for $name ($($_.Exception.Message))" }
}

# Opens the installed Tauri app's window and waits for its update banner
# naming $version.
function Open-Window($version, $stage) {
  Start-Window
  Wait-Until { @(Tray-Copies).Count -eq 1 } 60 "the Tauri app runs" | Out-Null
  # The first check runs a minute after start.
  $banner = "return [...document.querySelectorAll('.banner.update button')].some((b) => b.textContent.trim() === 'Install');"
  Wait-Until { try { JS $banner } catch { $false } } 180 "the update banner offers Install" | Out-Null
  $text = JS "return document.querySelector('.banner.update')?.textContent ?? '';"
  Note "Banner: $text"
  if ($text -notmatch [regex]::Escape($version)) { Fail "the banner does not name $version" }
  Window-Shot "$stage-update-available"
}
# Presses Install in the banner, as a user does. Returns when it was pressed.
function Press-Install {
  $pressed = [DateTimeOffset]::UtcNow
  JS "[...document.querySelectorAll('.banner.update button')].find((b) => b.textContent.trim() === 'Install').click(); return true;" | Out-Null
  $pressed
}

# ---- a setting changed through the running shell ------------------------------
# Before each update the shell that runs turns "Notifications" over, as a user
# does in Settings, and waits until it is in settings.json: the next shell
# must then keep what this one wrote (Check-Step compares every key).
function Notifications-Now {
  $s = Read-Json (Join-Path $home8 "settings.json")
  # A file without the key reads as on (the default).
  if ($s -and $null -ne $s.notifications) { [bool]$s.notifications } else { $true }
}
function Wait-Notifications($want, $who) {
  Wait-Until { $s = Read-Json (Join-Path $home8 "settings.json"); $s -and ($s.notifications -is [bool]) -and ($s.notifications -eq $want) } 20 "$who writes notifications = $want to settings.json" | Out-Null
  Note "Settings: $who turned Notifications $(if ($want) { 'on' } else { 'off' })"
}
# The Tauri app: its window's own command for a Settings switch, which is
# what the switch calls (app/ui/src/api.ts, setSetting).
function Toggle-Through-Window {
  $before = Settings-Leaves
  $want = -not (Notifications-Now)
  JS "window.__TAURI_INTERNALS__.invoke('set_setting', { key: 'notifications', on: $(if ($want) { 'true' } else { 'false' }), app: null }); return true;" | Out-Null
  Wait-Notifications $want "the Tauri app"
  Assert-Only-Notifications-Changed $before "the Tauri app"
}
# A shell's own save must keep every key that was there (the earlier shells'
# included) and change only the one switched: otherwise the next baseline
# would hide what it dropped.
function Assert-Only-Notifications-Changed([hashtable]$before, $who) { Assert-Only-Changed $before $who "/notifications" }
function Assert-Only-Changed([hashtable]$before, $who, $leaf) {
  $lost = @(Settings-Lost $before | Where-Object { -not $_.StartsWith("$leaf ") })
  if ($lost.Count -gt 0) { Fail "$who's save of $leaf lost or changed other settings: $($lost -join '; ')" }
}
# Start at sign-in as settings.json says (a file without it reads as off).
function SignIn-Now {
  $s = Read-Json (Join-Path $home8 "settings.json")
  ($s -and $s.startup -and ($s.startup.launchAtSignIn -is [bool]) -and $s.startup.launchAtSignIn)
}
# The native shell: its window, opened as a second start does (--show), then
# Settings and the Notifications switch through UI Automation (Slint's own
# provider; native/tests/e2e/native-e2e.ps1 drives the same controls).
function Toggle-Through-Native { Toggle-Native-Switch "Notifications" }
# The same for "Start at sign-in" (the hub's footer switch or Settings' one,
# whichever the window shows first: both send the same setting).
function Toggle-SignIn-Through-Native { Toggle-Native-Switch "Start at sign-in" }
function Toggle-Native-Switch($label) {
  $tray = @(Tray-Copies)[0]
  if (-not (Installed-Is-Native)) { Fail "Toggle-Native-Switch with the Tauri app installed" }
  $before = Settings-Leaves
  $signIn = $label -eq "Start at sign-in"
  $now = { if ($signIn) { SignIn-Now } else { Notifications-Now } }
  $leaf = if ($signIn) { "/startup/launchAtSignIn" } else { "/notifications" }
  $want = -not (& $now)
  $UIA = [Windows.Automation.AutomationElement]
  # The window's buttons by name, read again each time (a view change
  # rebuilds them; the window may have hidden on a focus change).
  $find = {
    param($pattern)
    $h = @([BridgeWin]::Visible([uint32]$tray.ProcessId) | Where-Object { [BridgeWin]::Title($_) -eq "Traybay" }) | Select-Object -First 1
    if (-not $h) { return }
    foreach ($e in $UIA::FromHandle($h).FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.Condition]::TrueCondition)) {
      try { if ($e.Current.Name -match $pattern -and $e.Current.ControlType -eq [Windows.Automation.ControlType]::Button) { return $e } } catch {}
    }
  }
  $press = {
    param($e)
    $p = $null
    if ($e.TryGetCurrentPattern([Windows.Automation.TogglePattern]::Pattern, [ref]$p)) { $p.Toggle(); return }
    if ($e.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern, [ref]$p)) { try { $p.Invoke() } catch {}; return }
  }
  # Up to three tries of: show the window, go to Settings from wherever it
  # is (Back until the hub's Settings button shows), press the switch.
  $pattern = "^$([regex]::Escape($label))$"
  $onOff = if ($want) { 'on' } else { 'off' }
  for ($try = 1; $try -le 3; $try++) {
    # A press of an earlier try that landed late.
    if ($try -gt 1 -and (& $now) -eq $want) { Note "Settings: the native shell turned $label $onOff (late)"; Assert-Only-Changed $before "the native shell" $leaf; return }
    Start-Process -FilePath $exe -ArgumentList "--show" | Out-Null
    try {
      $switch = Wait-Until {
        $n = & $find $pattern
        if ($n) { return $n }
        $s = & $find '^Settings$'
        if ($s) { & $press $s } else { $b = & $find '^Back$'; if ($b) { & $press $b } }
        Start-Sleep -Milliseconds 400
      } 20 "the $label switch in the native window"
      & $press $switch
      Wait-Until { (& $now) -eq $want } 20 "the native shell writes $leaf = $want to settings.json" | Out-Null
      Note "Settings: the native shell turned $label $onOff"
      Assert-Only-Changed $before "the native shell" $leaf
      return
    } catch {
      Note "note: try $try of turning $label $onOff in the native window: $($_.Exception.Message)"
      Screen-Shot "native-settings-try-$try"
      if ($try -eq 3) { throw }
    }
  }
}

# ---- the checks after every step ---------------------------------------------
function Check-Step($stage, [hashtable]$x) {
  $r = [ordered]@{}
  $copies = Wait-Until { $c = @(Tray-Copies); if ($c.Count -eq 1) { , $c } } 60 "exactly one traybay.exe runs from $installDir"
  $tray = @($copies)[0]
  $r.tray = "pid $($tray.ProcessId): $($tray.CommandLine)"
  $isNative = Installed-Is-Native
  if (($x.Shell -eq "native") -ne $isNative) { Fail "$stage expected the $($x.Shell) shell in $installDir, found the $(if ($isNative) { 'native' } else { 'Tauri' }) one" }
  $r.shell = $x.Shell
  if ($x.Args) {
    if ($tray.CommandLine -notmatch [regex]::Escape($x.Args)) { Fail "$stage the restarted copy lost its arguments ($($x.Args)): $($tray.CommandLine)" }
    if ($tray.CommandLine -match "--install-update") { Fail "$stage the restarted copy got the test switch: $($tray.CommandLine)" }
  }
  Wait-Until { (Status).version -eq $x.StatusVersion } 90 "$stage the host reports $($x.StatusVersion) in the test home" | Out-Null
  $r.hostVersion = $x.StatusVersion

  $entries = @(Installed-Entries)
  if ($entries.Count -ne 1) { Fail "$stage Installed apps has $($entries.Count) Traybay entries: $($entries -join '; ')" }
  if ((Installed-Version) -ne $x.RegistryVersion) { Fail "$stage the Installed-apps entry says $(Installed-Version), not $($x.RegistryVersion)" }
  $r.installedApps = $entries[0]
  $script:installerLanguage = $null
  $snap = Install-Snapshot
  Set-Content (Join-Path $out "install-$stage.json") $snap
  if ($script:installerLanguage) { $r.installerLanguage = "the publisher key holds Tauri's 'Installer Language' = $($script:installerLanguage) (not compared)" }
  if ($snap -cne $script:baselineInstall) {
    Compare-Object ($script:baselineInstall -split "`r?`n") ($snap -split "`r?`n") | ForEach-Object { Note ("  {0} {1}" -f $_.SideIndicator, $_.InputObject) }
    # A user who runs a setup by hand answers its finish page, which offers
    # the desktop shortcut: that one is theirs to choose.
    if (-not $x.DesktopMayChange -or (Install-Snapshot -NoDesktop) -cne $script:baselineInstallNoDesktop) {
      Fail "$stage the install differs from 0.6.0's (<= 0.6.0, => now; install-$stage.json)"
    }
    $results.notes += "$stage the desktop shortcut differs from the /S install's (the finish page's choice); everything else is the same"
  }
  $linkId = [LinkAumid]::Read($startLink)
  if ($linkId -ne $aumid) { Fail "$stage the Start menu shortcut's AppUserModelID is '$linkId', not $aumid" }
  $r.shortcut = "Start menu shortcut kept, AppUserModelID $linkId"

  $fakes = @(Fake-Processes)
  if ($fakes.Count -ne 1 -or $fakes[0].ProcessId -ne $script:fakePid) { Fail "$stage the fake app's process is not pid $($script:fakePid) any more: $(@($fakes | ForEach-Object { $_.ProcessId }) -join ', ')" }
  Wait-Until { App-Running "fake" } 60 "$stage the host sees the fake app running" | Out-Null
  $lease = Wait-Until { $l = Lease; if ($l -and $l.hostPid -eq $tray.ProcessId -and ([DateTimeOffset]::UtcNow - $l.heartbeat).TotalSeconds -lt 15 -and ($l.hosting -contains "fake")) { $l } } 60 "$stage the lease is fresh again, from pid $($tray.ProcessId), hosting the fake app"
  $r.fakeApp = "pid $($script:fakePid) kept running; hosted again ($($lease.hosting -join ', '))"
  # Still one copy, the same one, once the host settled.
  $again = @(Tray-Copies)
  if ($again.Count -ne 1 -or $again[0].ProcessId -ne $tray.ProcessId) { Fail "$stage after the lease check $($again.Count) copies run: $(@($again | ForEach-Object { $_.ProcessId }) -join ', ')" }
  if ($x.Since) {
    $gap = if ($x.FirstPid) { Lease-Gap $x.Since -FirstPid $x.FirstPid } else { Lease-Gap $x.Since }
    $r.leaseGap = "$($gap.seconds) s ($($gap.between)); hosts $($gap.hosts -join ' then ')"
    if ($x.AssertGap -and $gap.seconds -ge 15) { Fail "$stage the lease went $($gap.seconds) s without a heartbeat ($($gap.between))" }
  }

  $run = Run-Value
  if ($run -ceq $script:runBaseline) { $r.signIn = "byte-identical: $run" }
  elseif ($x.RunMayChange) { $r.signIn = "CHANGED (recorded, not asserted): now '$run', was '$($script:runBaseline)'"; $results.notes += "$stage sign-in entry: now '$run', was '$($script:runBaseline)'" }
  else { Fail "$stage the sign-in entry changed: now '$run', was '$($script:runBaseline)'" }

  $lost = @(Settings-Lost $script:settingsBaseline)
  if ($lost.Count -gt 0) { Fail "$stage settings were lost or changed: $($lost -join '; ')" }
  $r.settings = "all $($script:settingsBaseline.Count) keys kept with their values"

  $r.webViewData = if (Test-Path $webViewData) { "present ($webViewData)" } else { "absent" }
  if ($RealHome) {
    $r.realHome = "in use: this run's home"
  } else {
    # A copy in a test home never touches the real one (nor deletes the
    # WebView data, which only the real home's first start does).
    $realNow = Get-RealHome
    if ($realNow -cne $script:realHomeBaseline) {
      Compare-Object ($script:realHomeBaseline -split "`n") ($realNow -split "`n") | ForEach-Object { Note ("  {0} {1}" -f $_.SideIndicator, $_.InputObject) }
      Fail "$stage the real home %LOCALAPPDATA%\Traybay changed (logs aside): a copy ran outside the test home"
    }
    $r.realHome = "untouched"
  }
  Copy-Logs $stage
  $results.steps[$stage] = $r
  Note "ok   $stage"
  foreach ($k in $r.Keys) { Note "     $($k): $($r[$k])" }
}

# The whole screen, for a step that waits on something it cannot see.
function Screen-Shot($name) {
  try {
    $b = [Windows.Forms.SystemInformation]::VirtualScreen
    $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size)
    $g.Dispose(); $bmp.Save((Join-Path $out "$name.png"), [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  } catch { Note "note: no picture of the screen for $name ($($_.Exception.Message))" }
}

# The real home's files and times: no copy in this test may use it after the
# first start of step 0.
function Get-RealHome {
  if (-not (Test-Path $userHome8)) { return "(none)" }
  (@(Get-ChildItem $userHome8 -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch '\\logs\\' } | Sort-Object FullName | ForEach-Object { "$($_.FullName)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" })) -join "`n"
}

# ---- the installer, run by hand ------------------------------------------------
# Runs a setup with no flags, as a user double-clicks it, and answers every
# page with its default: each page's text, radio buttons and check boxes are
# recorded with a picture, then the first enabled button of OK, Yes, Next,
# Install, Finish, Close is pressed. Returns the pages.
# Each visible window of the setup as its controls: texts, choices with their
# state, and the enabled push buttons (name and handle).
function Read-Dialog($h) {
  $texts = @(); $choices = @(); $buttons = @()
  foreach ($c in [BridgeWin]::Controls($h)) {
    $class = [BridgeWin]::Class($c)
    $name = ([BridgeWin]::Title($c) -replace '&', '').Trim()
    if (-not $name) { continue }
    if ($class -eq "Button") {
      switch ([BridgeWin]::ButtonKind($c)) {
        "push" { if ([BridgeWin]::IsWindowEnabled($c)) { $buttons += [pscustomobject]@{ name = $name; h = $c } } }
        "radio" { $choices += "( $(if ([BridgeWin]::Checked($c)) { 'x' } else { ' ' }) ) $name" }
        "check" { $choices += "[ $(if ([BridgeWin]::Checked($c)) { 'x' } else { ' ' }) ] $name" }
        default { $texts += $name }
      }
    } else { $texts += $name }
  }
  [pscustomobject]@{ texts = $texts; choices = $choices; buttons = $buttons }
}

function Run-By-Hand($setup, $stage) {
  # "Uninstall": a setup that removes the version installed first runs its
  # uninstaller with that one's own pages, which the user answers too.
  $order = @("OK", "Yes", "Uninstall", "Next >", "Install", "Finish", "Close")
  $setupStarted = Get-Date
  $p = Start-Process -FilePath $setup -PassThru
  $pages = @()
  $end = (Get-Date).AddSeconds(300)
  $presses = 0
  $lastPage = ""
  $lastPress = Get-Date
  $nextLook = (Get-Date).AddSeconds(15)
  while (-not $p.HasExited) {
    if ((Get-Date) -gt $end) {
      Screen-Shot "$stage-timeout"
      Fail "$stage the installer did not finish in 300 s; pages so far: $(To-Json $pages)"
    }
    # The setup's windows and those of every process it started (the
    # uninstaller it runs first, a message box of either). Only processes
    # started after the setup: a parent id can be an old, reused one.
    $pids = @([uint32]$p.Id)
    for ($i = 0; $i -lt $pids.Count; $i++) {
      $pids += @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $($pids[$i])" |
        Where-Object { $_.CreationDate -ge $setupStarted -and $_.Name -notmatch '^(conhost|traybay|msedgewebview2)\.exe$' } |
        ForEach-Object { [uint32]$_.ProcessId })
    }
    $handles = @($pids | ForEach-Object { [BridgeWin]::Visible($_) })
    # What is on screen, now and then, so a page this loop cannot answer is
    # in the log: the setup's windows and their buttons, and every other
    # window with a title.
    if ((Get-Date) -gt $nextLook) {
      $nextLook = (Get-Date).AddSeconds(15)
      Note "Looking at the setup (pids $($pids -join ', ')): $($handles.Count) visible window(s)"
      foreach ($h in $handles) {
        try {
          $d = Read-Dialog $h
          Note "  '$([BridgeWin]::Title($h))': buttons [$(@($d.buttons | ForEach-Object { $_.name }) -join ', ')]; choices [$($d.choices -join ', ')]; $($d.texts.Count) text(s)"
        } catch { Note "  (window $h could not be read: $($_.Exception.Message))" }
      }
      Get-Process | Where-Object { $_.MainWindowTitle } | ForEach-Object { Note ("  other window: {0} [{1}] '{2}'" -f $_.ProcessName, $_.Id, $_.MainWindowTitle) }
    }
    $acted = $false
    foreach ($h in $handles) {
      try {
        $d = Read-Dialog $h
        $texts = $d.texts; $choices = $d.choices; $buttons = $d.buttons
        $press = $null
        foreach ($want in $order) { $press = $buttons | Where-Object { $_.name -eq $want } | Select-Object -First 1; if ($press) { break } }
        if (-not $press) { continue }
        $title = [BridgeWin]::Title($h)
        $page = "$title|$($texts -join '|')|$($choices -join '|')"
        # The page just answered, not yet replaced: wait, and press again only
        # when it stays for 15 s (a press that did not arrive).
        if ($page -eq $lastPage -and ((Get-Date) - $lastPress).TotalSeconds -lt 15) { Start-Sleep -Milliseconds 500; $acted = $true; break }
        $lastPress = Get-Date
        $presses++
        if ($presses -gt 25) { Fail "$stage more than 25 pages: the installer loops" }
        $shot = "$stage-page-$presses"
        try {
          $r = New-Object BridgeWin+RECT
          [void][BridgeWin]::GetWindowRect($h, [ref]$r)
          $bmp = New-Object Drawing.Bitmap ($r.R - $r.L), ($r.B - $r.T)
          $g = [Drawing.Graphics]::FromImage($bmp)
          $g.CopyFromScreen($r.L, $r.T, 0, 0, (New-Object Drawing.Size ($r.R - $r.L), ($r.B - $r.T)))
          $g.Dispose(); $bmp.Save((Join-Path $out "$shot.png"), [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
        } catch { Note "note: no picture of $shot ($($_.Exception.Message))" }
        $rec = [ordered]@{ window = $title; text = $texts; choices = $choices; buttons = @($buttons | ForEach-Object { $_.name }); pressed = $press.name; picture = "$shot.png"; at = Get-Date }
        $pages += $rec
        Note "Page $($presses): '$title' pressing '$($press.name)'"
        foreach ($t in $texts) { Note "     text: $t" }
        foreach ($c in $choices) { Note "     $c" }
        $lastPage = $page
        [BridgeWin]::Click($press.h)
        $acted = $true
        Start-Sleep -Milliseconds 700
        break
      } catch { continue }
    }
    Start-Sleep -Milliseconds 300
  }
  Note "The installer exited with $($p.ExitCode) after $presses page(s)"
  [pscustomobject]@{ exitCode = $p.ExitCode; pages = $pages }
}

# ---- the real-home run (-RealHome) ------------------------------------------------
# 0.6.0 and the native shell in the user's real folders; see the top of the file.
function Run-RealHome {
  # ---- 0. 0.6.0, installed as a user has it ------------------------------------
  $script:ownsInstall = $true
  $p = Start-Process -FilePath $OldSetup -ArgumentList "/S" -PassThru
  if (-not $p.WaitForExit(180000)) { Fail "the 0.6.0 setup did not finish in 180 s" }
  if ($p.ExitCode -ne 0) { Fail "the 0.6.0 setup exited with $($p.ExitCode)" }
  if ((Installed-Version) -ne $OldVersion) { Fail "after the 0.6.0 setup the entry says '$(Installed-Version)'" }
  if (Installed-Is-Native) { Fail "the 0.6.0 setup installed the native exe" }
  $script:baselineInstall = Install-Snapshot
  $script:baselineInstallNoDesktop = Install-Snapshot -NoDesktop
  Set-Content (Join-Path $out "install-0-baseline.json") $script:baselineInstall
  if ([LinkAumid]::Read($startLink) -ne $aumid) { Fail "0.6.0's Start menu shortcut has AppUserModelID '$([LinkAumid]::Read($startLink))'" }
  # The Tauri exe, kept before the update replaces it: R6 runs it again.
  $tauriDir = Join-Path $Work "tauri-$OldVersion"
  New-Item -ItemType Directory -Force $tauriDir | Out-Null
  $script:tauriCopy = Join-Path $tauriDir "traybay.exe"
  Copy-Item -LiteralPath $exe $script:tauriCopy
  Note "Installed $product $OldVersion (Tauri) at $exe; home $home8"

  # Only the feed is the runner's; this process's children inherit it, and a
  # copy an installer starts through the shell gets it from the user's
  # environment (set and announced to Explorer; removed at the end).
  $env:TRAYBAY_UPDATE_FEED = $feedUrl
  $script:setUserEnv = $true
  [Environment]::SetEnvironmentVariable("TRAYBAY_UPDATE_FEED", $feedUrl, "User")

  # The real home: settings with keys of every kind (one no build knows),
  # Notifications off (0.6.0's window turns them on), and a memory limit set
  # by hand on the fake app far below what it uses, so a host raises a
  # problem and notifies (R3). The fake app runs from outside the home and is
  # given no runtime folder: it finds the one its host gives it (R5).
  New-Item -ItemType Directory -Force (Join-Path $home8 "modules") | Out-Null
  Write-Utf8 (Join-Path $home8 "settings.json") '{ "schemaVersion": 1, "notifications": false, "startup": { "launchAtSignIn": true }, "history": { "keepDays": 9 }, "apps": { "fake": { "pinned": true, "budget": { "maxMb": 16 } } }, "bridgeProbe": { "kept": "by every build", "list": [1, 2, 3] } }'
  Copy-Item -LiteralPath $Fake $fakePath -Force
  $manifest = [ordered]@{
    contract = 2; id = "fake"; name = "Bridge test app"; version = "1.0.0"; group = "Test"; installDir = $fakeDir
    status = [ordered]@{ type = "file"; intervalSeconds = 1 }
    run = [ordered]@{ program = "fakeapp.exe"; args = @("--id", "fake", "--status", "file", "--interval-seconds", "1", "--eat-mb", "64", "--exit-after-seconds", "7200"); stop = [ordered]@{ type = "terminate"; graceSeconds = 5 } }
    autoStartDefault = $true
  }
  Write-Utf8 (Join-Path $home8 "modules\fake.json") ($manifest | ConvertTo-Json -Depth 6)
  $script:monitor = Start-LeaseMonitor

  # ---- 1. old to new, in the real home --------------------------------------------
  Publish $Native1Version $Native1
  $startsBefore = Native-Starts
  Open-Window $Native1Version "1-real-old-to-new"
  # 0.6.0 wrote the sign-in entry at its start, as on a user's PC.
  Wait-Until { Run-Value } 60 "0.6.0 writes its sign-in entry" | Out-Null
  $script:runBaseline = Run-Value
  if ($script:runBaseline -notmatch [regex]::Escape("`"$exe`" --autostart")) { Fail "0.6.0's sign-in entry is unexpected: $($script:runBaseline)" }
  Note "Sign-in entry: $($script:runBaseline)"
  $fakes = Wait-Until { $f = @(Fake-Processes); if ($f.Count -eq 1) { , $f } } 60 "0.6.0 starts the fake app"
  $script:fakePid = @($fakes)[0].ProcessId
  Wait-Until { $l = Lease; $l -and ($l.hosting -contains "fake") } 30 "0.6.0's lease hosts the fake app" | Out-Null
  Wait-Until { App-Running "fake" } 30 "0.6.0 sees the fake app running" | Out-Null
  if (-not (Test-Path $webViewData)) { Fail "0.6.0's window left no WebView data in $($webViewData): R2 would prove nothing" }
  Toggle-Through-Window
  Set-SettingsBaseline
  $pressed = Press-Install
  Note "1. Install pressed in 0.6.0 (real home); fake app pid $($script:fakePid); $($script:settingsBaseline.Count) settings keys"
  Wait-Until { (Installed-Version) -eq $Native1Version } 240 "the native setup installs $Native1Version" | Out-Null
  Wait-Until { (Native-Starts) -gt $startsBefore } 120 "the native shell starts" | Out-Null
  Stop-Window
  Check-Step "1-real-old-to-new" @{ Shell = "native"; RegistryVersion = $Native1Version; StatusVersion = $Native1Version; Args = "--show"; Since = $pressed; AssertGap = $true }
  if ((Log-Text) -notmatch "started \(native shell, \S+ renderer, home $([regex]::Escape($home8))\)") { Fail "the native shell did not start in the real home $home8" }

  # ---- R1. Start at sign-in, written by the native shell ---------------------------
  Toggle-SignIn-Through-Native
  Wait-Until { -not (Run-Value) } 20 "the native shell removes the sign-in entry" | Out-Null
  Toggle-SignIn-Through-Native
  Wait-Until { Run-Value } 20 "the native shell writes the sign-in entry" | Out-Null
  $written = Run-Value
  if ($written -cne $script:runBaseline) { Fail "R1 the native shell wrote '$written', 0.6.0 wrote '$($script:runBaseline)'" }
  $log = Log-Text
  foreach ($line in "Start at sign-in: entry removed", "Start at sign-in: entry written") {
    if ($log -notmatch [regex]::Escape($line)) { Fail "R1 the native log lacks '$line'" }
  }
  $results.steps["R1-sign-in"] = "turned off and on through the native window; the entry it wrote is byte-identical to 0.6.0's: $written"
  Note "ok   R1 sign-in entry: $written"

  # ---- R2. The Tauri window's WebView data -------------------------------------------
  Wait-Until { -not (Test-Path $webViewData) } 330 "the native shell deletes $webViewData" | Out-Null
  $deleted = [regex]::Match((Log-Text), "Deleted the Tauri window's WebView data $([regex]::Escape($webViewData)) \([^)]*\)")
  if (-not $deleted.Success) { Fail "R2 $webViewData is gone but the native log does not say it deleted it" }
  $results.steps["R2-webview-data"] = $deleted.Value
  Note "ok   R2 $($deleted.Value)"

  # ---- R3. Notifications as the installer's AppUserModelID -----------------------------
  $sender = "Notification (shown \(sender |not shown \(.* for |handed over \(sender )$([regex]::Escape($aumid))[);]"
  $toast = Wait-Until { $m = [regex]::Match((Log-Text), "(?m)^.*$sender.*$"); if ($m.Success) { $m } } 120 "the native shell notifies the fake app's problem as $aumid"
  if ((Log-Text) -match [regex]::Escape("$aumid.test")) { Fail "R3 the native shell used the test sender $aumid.test in the real home" }
  $results.steps["R3-notification"] = $toast.Value.Trim()
  Note "ok   R3 $($toast.Value.Trim())"

  # ---- R4. The PowerShell tray's mutex (D13) -------------------------------------------
  $legacy = New-Object Threading.Mutex($false, "Local\Traybay_SingleInstance")
  try {
    Wait-Until { (Log-Text) -match "The PowerShell Traybay runs: this host only watches" } 30 "the native host sees the PowerShell tray's mutex" | Out-Null
  } finally {
    $legacy.Dispose()
  }
  Wait-Until { (Log-Text) -match "The PowerShell Traybay is gone: this host takes over" } 30 "the native host takes over when the mutex goes" | Out-Null
  $results.steps["R4-legacy-check"] = "watched only while Local\Traybay_SingleInstance existed, took over when it went"
  Note "ok   R4 the PowerShell tray check runs in the real home"

  # ---- R5. The runtime folder an app the native host starts sees ------------------------
  $before = $script:fakePid
  $killed = [DateTime]::UtcNow
  Stop-Process -Id $before -Force
  $again = Wait-Until { $f = @(Fake-Processes | Where-Object { $_.ProcessId -ne $before }); if ($f.Count -eq 1) { $f[0] } } 90 "the native host starts the fake app again"
  $script:fakePid = $again.ProcessId
  if ($again.CommandLine -match "--run-dir") { Fail "R5 the fake app was given a runtime folder: $($again.CommandLine)" }
  $statusFile = Join-Path $runDir "fake.status.json"
  Wait-Until { (Test-Path $statusFile) -and (Get-Item $statusFile).LastWriteTimeUtc -gt $killed.AddSeconds(1) } 30 "the new fake app writes its status into $runDir" | Out-Null
  Wait-Until { App-Running "fake" } 60 "the native host sees the new fake app running" | Out-Null
  Wait-Until { $l = Lease; $l -and ($l.hosting -contains "fake") } 30 "the lease hosts the new fake app" | Out-Null
  $results.steps["R5-run-dir"] = "pid $($script:fakePid), started by the native host with no runtime folder, writes $statusFile and is hosted"
  Note "ok   R5 the fake app found $runDir"

  # ---- R6. A 0.6.0 copy still running is asked to exit --------------------------------------
  Stop-Tray
  $script:tauriProc = Start-Process -FilePath $script:tauriCopy -PassThru
  Wait-Until { $l = Lease; $l -and $l.hostPid -eq $script:tauriProc.Id -and ([DateTimeOffset]::UtcNow - $l.heartbeat).TotalSeconds -lt 15 } 90 "the old Tauri copy hosts" | Out-Null
  # It may point the sign-in entry at itself (another traybay.exe is stale to
  # it): recorded; the check below asserts the native shell's entry either way.
  $pointed = "left as it was"
  try { $pointed = Wait-Until { $v = Run-Value; if ($v -and $v -match [regex]::Escape($script:tauriCopy)) { "pointed at itself: $v" } } 20 "the old Tauri copy writes its own sign-in entry" } catch { Note "note: $($_.Exception.Message)" }
  $nativeStarts = Native-Starts
  $started = [DateTimeOffset]::UtcNow
  $n = Start-Process -FilePath $exe -PassThru
  Wait-Until { $script:tauriProc.HasExited } 30 "the old Tauri copy exits when the native shell asks" | Out-Null
  Wait-Until { (Log-Text) -match "Asked the running Traybay \(the Tauri app\) to exit; it did" } 30 "the native log says it asked the Tauri copy to exit" | Out-Null
  Wait-Until { (Native-Starts) -gt $nativeStarts } 60 "the native shell starts after the Tauri copy left" | Out-Null
  Check-Step "R6-tauri-copy-asked-to-exit" @{ Shell = "native"; RegistryVersion = $Native1Version; StatusVersion = $Native1Version; Since = $started; FirstPid = $n.Id }
  $results.steps["R6-tauri-copy-asked-to-exit"].oldCopy = "pid $($script:tauriProc.Id) exited with $($script:tauriProc.ExitCode) when asked; the sign-in entry it found: $pointed; the native shell's is byte-identical to 0.6.0's"
}

# ---- the run ----------------------------------------------------------------------
try {
  $already = @(Installed-Entries)
  if ($already.Count -gt 0) { Fail "Installed apps already names Traybay: $($already -join '; '); this test needs a fresh runner" }
  $setups = if ($RealHome) { @($Native1) } else { @($Native1, $Native2, $Tauri3, $Native4) }
  foreach ($f in @($OldSetup, $Fake, $NativeDriver) + $setups) { if (-not (Test-Path -LiteralPath $f)) { Fail "missing: $f" } }
  foreach ($f in $setups) { if (-not (Test-Path -LiteralPath "$f.sig")) { Fail "missing signature: $f.sig" } }
  # The real home is made by the run itself, after 0.6.0 is installed.
  New-Item -ItemType Directory -Force $feedDir, $fakeDir | Out-Null
  if (-not $RealHome) { New-Item -ItemType Directory -Force (Join-Path $home8 "modules"), $runDir | Out-Null }
  $server = Start-Process -FilePath python -ArgumentList "-m", "http.server", "$Port", "--bind", "127.0.0.1", "--directory", $feedDir -PassThru -WindowStyle Hidden
  Wait-Until { try { (Invoke-WebRequest "http://127.0.0.1:$Port/" -UseBasicParsing -TimeoutSec 2).StatusCode -eq 200 } catch { $false } } 30 "the feed server answers" | Out-Null

  # The real-home run is a script of its own (Run-RealHome, above); the
  # test-home steps below are this run's otherwise. `return` leaves the
  # script after `finally` has cleaned up and written the report.
  if ($RealHome) {
    Run-RealHome
    $results.passed = $true
    Note "Every real-home bridge check passed"
    return
  }

  # ---- 0. 0.6.0, as a user has it ----------------------------------------------
  Remove-Item env:TRAYBAY_HOME, env:TRAYBAY_UPDATE_FEED -ErrorAction SilentlyContinue
  $script:ownsInstall = $true
  $p = Start-Process -FilePath $OldSetup -ArgumentList "/S" -PassThru
  if (-not $p.WaitForExit(180000)) { Fail "the 0.6.0 setup did not finish in 180 s" }
  if ($p.ExitCode -ne 0) { Fail "the 0.6.0 setup exited with $($p.ExitCode)" }
  if ((Installed-Version) -ne $OldVersion) { Fail "after the 0.6.0 setup the entry says '$(Installed-Version)'" }
  if (Installed-Is-Native) { Fail "the 0.6.0 setup installed the native exe" }
  $script:baselineInstall = Install-Snapshot
  $script:baselineInstallNoDesktop = Install-Snapshot -NoDesktop
  Set-Content (Join-Path $out "install-0-baseline.json") $script:baselineInstall
  # A baseline with a part missing would let a later install miss it too.
  $base = $script:baselineInstall | ConvertFrom-Json
  foreach ($part in "installedApps", "publisherKey", "startMenuLink", "desktopLink") {
    if ("$($base.$part)" -eq "absent" -or $null -eq $base.$part) { Fail "0.6.0's install has no $($part): the baseline would prove nothing about it" }
  }
  if (@($base.files).Count -eq 0 -or @($base.files) -contains "(no folder)") { Fail "0.6.0's install folder is empty or missing" }
  if ([LinkAumid]::Read($startLink) -ne $aumid) { Fail "0.6.0's Start menu shortcut has AppUserModelID '$([LinkAumid]::Read($startLink))'" }
  Note "Installed $product $OldVersion (Tauri) at $exe"

  # Started once in its real folders with "Start at sign-in" on, it writes
  # the sign-in entry exactly as on a user's PC. Every later copy runs in the
  # test home, where none of them may touch it (an isolated home never does).
  New-Item -ItemType Directory -Force $userHome8 | Out-Null
  Write-Utf8 (Join-Path $userHome8 "settings.json") '{ "schemaVersion": 1, "startup": { "launchAtSignIn": true } }'
  Start-Process -FilePath $exe | Out-Null
  Wait-Until { Run-Value } 90 "0.6.0 writes its sign-in entry" | Out-Null
  Start-Sleep -Seconds 3
  Stop-Tray
  $script:runBaseline = Run-Value
  if ($script:runBaseline -notmatch [regex]::Escape("`"$exe`" --autostart")) { Fail "0.6.0's sign-in entry is unexpected: $($script:runBaseline)" }
  Note "Sign-in entry: $($script:runBaseline)"
  $script:realHomeBaseline = Get-RealHome

  # From here on every copy runs in the test home and reads the test feed,
  # whoever starts it: this process's children inherit the variables, and a
  # copy an installer starts through the shell gets them from the user's
  # environment (set and announced to Explorer; removed at the end).
  $env:TRAYBAY_HOME = $home8
  $env:TRAYBAY_UPDATE_FEED = $feedUrl
  $script:setUserEnv = $true
  [Environment]::SetEnvironmentVariable("TRAYBAY_HOME", $home8, "User")
  [Environment]::SetEnvironmentVariable("TRAYBAY_UPDATE_FEED", $feedUrl, "User")

  # The test home: settings with keys of every kind (one no build knows) and
  # one app, the conformance kit's fake module, that the host starts.
  Write-Utf8 (Join-Path $home8 "settings.json") '{ "schemaVersion": 1, "startup": { "launchAtSignIn": true }, "history": { "keepDays": 9 }, "apps": { "fake": { "pinned": true } }, "bridgeProbe": { "kept": "by every build", "list": [1, 2, 3] } }'
  Copy-Item -LiteralPath $Fake $fakePath -Force
  $manifest = [ordered]@{
    contract = 2; id = "fake"; name = "Bridge test app"; version = "1.0.0"; group = "Test"; installDir = $fakeDir
    status = [ordered]@{ type = "file"; intervalSeconds = 1 }
    run = [ordered]@{ program = "fakeapp.exe"; args = @("--id", "fake", "--status", "file", "--interval-seconds", "1", "--run-dir", $runDir, "--exit-after-seconds", "7200"); stop = [ordered]@{ type = "terminate"; graceSeconds = 5 } }
    autoStartDefault = $true
  }
  Write-Utf8 (Join-Path $home8 "modules\fake.json") ($manifest | ConvertTo-Json -Depth 6)
  $monitor = Start-LeaseMonitor

  # ---- 1. old to new: 0.6.0's own updater installs the native shell ----------
  Publish $Native1Version $Native1
  $startsBefore = Native-Starts
  Open-Window $Native1Version "1-old-to-new"
  # Before the press the fake app runs, hosted by 0.6.0.
  $fakes = Wait-Until { $f = @(Fake-Processes); if ($f.Count -eq 1) { , $f } } 60 "0.6.0 starts the fake app"
  $script:fakePid = @($fakes)[0].ProcessId
  Wait-Until { $l = Lease; $l -and ($l.hosting -contains "fake") } 30 "0.6.0's lease hosts the fake app" | Out-Null
  Wait-Until { App-Running "fake" } 30 "0.6.0 sees the fake app running" | Out-Null
  Toggle-Through-Window
  Set-SettingsBaseline
  $pressed = Press-Install
  Note "1. Install pressed in 0.6.0; fake app pid $($script:fakePid); $($script:settingsBaseline.Count) settings keys"
  Wait-Until { (Installed-Version) -eq $Native1Version } 240 "the native setup installs $Native1Version" | Out-Null
  Wait-Until { (Native-Starts) -gt $startsBefore } 120 "the native shell starts in the test home" | Out-Null
  Stop-Window
  Check-Step "1-old-to-new" @{ Shell = "native"; RegistryVersion = $Native1Version; StatusVersion = $Native1Version; Args = "--show"; Since = $pressed; AssertGap = $true }

  # ---- 2. safe mode: two failed starts, then the next native setup -----------
  Toggle-Through-Native
  Stop-Tray
  Set-Setting "updates.check" "false"
  Set-SettingsBaseline
  Publish $Native2Version $Native2
  $env:TRAYBAY_TEST_FAIL_STARTS = "2"
  try {
    foreach ($n in 1, 2) {
      $c = Start-Process -FilePath $exe -PassThru
      if (-not $c.WaitForExit(60000)) { Fail "failing start $n did not end" }
      if ($c.ExitCode -ne 101) { Fail "failing start $n exited with $($c.ExitCode), not 101" }
      $count = (Get-Content (Join-Path $home8 "start-count")).Trim()
      if ($count -ne "$n") { Fail "after failing start $n the start counter is $count" }
    }
    if ((Installed-Version) -ne $Native1Version) { Fail "a failing start changed the installed version" }
    $third = Start-Process -FilePath $exe -PassThru
    $thirdPid = $third.Id
    Wait-Until { $third.HasExited } 180 "the third start installs and exits" | Out-Null
    if ($third.ExitCode -ne 0) { Fail "the third start exited with $($third.ExitCode)" }
    Wait-Until { (Installed-Version) -eq $Native2Version } 120 "safe mode installs $Native2Version" | Out-Null
    if ((Log-Text) -notmatch "Safe mode: 2 starts in a row failed") { Fail "the third start did not run safe mode" }
    if ((Log-Text) -notmatch "Safe mode: installing the update") { Fail "safe mode did not install" }
    Wait-Until { @(Tray-Copies | Where-Object { $_.ProcessId -ne $thirdPid }).Count -eq 1 } 60 "the setup starts the native shell again" | Out-Null
    # The copy the setup starts is the new version: safe mode finds nothing newer.
    Wait-Until { (Log-Text) -match "Traybay $([regex]::Escape($Native2Version)) started \(native shell" } 60 "the new copy runs $Native2Version" | Out-Null
    if ((Log-Text) -notmatch "Safe mode: no newer version; starting normally") { Fail "the new copy's safe mode did not find itself up to date" }
    Wait-Until { (Log-Text) -match "Started cleanly; the start counter is reset" } 90 "the new copy runs 30 s" | Out-Null
  } finally {
    Remove-Item env:TRAYBAY_TEST_FAIL_STARTS -ErrorAction SilentlyContinue
  }
  # The host was stopped on purpose before the failing starts: no lease gap to hold here.
  Check-Step "2-safe-mode" @{ Shell = "native"; RegistryVersion = $Native2Version; StatusVersion = $Native2Version }
  $results.steps["2-safe-mode"].safeMode = "two starts failed with 101; the third installed $Native2Version with update checks off; the new copy did not install again and reset the counter"

  # ---- 3. new to old: the native shell installs the Tauri rollback ------------
  Toggle-Through-Native
  Set-SettingsBaseline
  Stop-Tray
  Publish $Tauri3Version $Tauri3
  $started = [DateTimeOffset]::UtcNow
  $n = Start-Process -FilePath $exe -ArgumentList "--install-update", "--autostart" -PassThru
  Wait-Until { $n.HasExited } 180 "the native shell exits for the Tauri setup" | Out-Null
  if ($n.ExitCode -ne 0) { Fail "the native shell exited with $($n.ExitCode) for the update" }
  Wait-Until { (Installed-Version) -eq $Tauri3Version } 240 "the Tauri setup installs $Tauri3Version" | Out-Null
  $log = Log-Text
  if ($log -notmatch "Starting the setup: `"[^`"]+`" /P /UPDATE /R /ARGS --autostart") { Fail "the native shell did not start the Tauri setup with /P /UPDATE /R /ARGS --autostart" }
  Check-Step "3-new-to-old" @{ Shell = "tauri"; RegistryVersion = $Tauri3Version; StatusVersion = $Tauri3Version; Args = "--autostart"; Since = $started; FirstPid = $n.Id; AssertGap = $true }

  # ---- 4. old to new again: the rollback's own updater takes the native shell -
  Stop-Tray
  Set-Setting "updates.check" "true"
  Publish $Native4Version $Native4
  $startsBefore = Native-Starts
  Open-Window $Native4Version "4-rollback-to-new"
  Toggle-Through-Window
  Set-SettingsBaseline
  $pressed = Press-Install
  Wait-Until { (Installed-Version) -eq $Native4Version } 240 "the native setup installs $Native4Version" | Out-Null
  Wait-Until { (Native-Starts) -gt $startsBefore } 120 "the native shell starts in the test home" | Out-Null
  Stop-Window
  Check-Step "4-rollback-to-new" @{ Shell = "native"; RegistryVersion = $Native4Version; StatusVersion = $Native4Version; Args = "--show"; Since = $pressed; AssertGap = $true }

  # ---- 5. by hand: the 0.6.0 installer over the native install -----------------
  # The native shell keeps running, as on a user's PC. What the installer
  # shows is recorded page by page; the native shell must leave promptly
  # when the uninstaller asks, and the lease gap is held to 15 s as in an
  # update. An uninstall-first run takes the sign-in entry along (0.6.0
  # writes it again at its next start in the real folders, which a test home
  # cannot show): recorded, not asserted.
  Toggle-Through-Native
  Set-SettingsBaseline
  $started = [DateTimeOffset]::UtcNow
  $byHand = Run-By-Hand $OldSetup "5-by-hand"
  $results.byHandPages = $byHand.pages
  if ($byHand.exitCode -ne 0) { Fail "the 0.6.0 installer run by hand exited with $($byHand.exitCode)" }
  # Finish with "Run Traybay" checked starts it.
  Wait-Until { @(Tray-Copies).Count -eq 1 -and -not (Installed-Is-Native) } 60 "the installer starts 0.6.0 from its Finish page" | Out-Null
  # The uninstaller's close request: the native shell stops as on Exit and
  # its process is gone within about 5 s, so the uninstall page is short.
  $log = Log-Text
  # The last request: the by-hand run's own.
  $asked = @([regex]::Matches($log, '(?m)^(\S+)\s+INFO\s+(An installer asks to close the app|The Windows session ends)[^\r\n]*stops as on Exit')) | Select-Object -Last 1
  if (-not $asked) { $asked = [regex]::Match("", "x") }
  if (-not $asked.Success) { Fail "5-by-hand the native log has no close request from the uninstaller" }
  $exited = [regex]::Match($log.Substring($asked.Index), '(?m)^(\S+)\s+INFO\s+Traybay exited \(')
  if (-not $exited.Success) { Fail "5-by-hand the native shell logged no exit after the close request" }
  if ($log.Substring($asked.Index) -match 'did not stop within') { Fail "5-by-hand the native shell did not stop by itself after the close request" }
  $t1 = [DateTimeOffset]::Parse($asked.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
  $t2 = [DateTimeOffset]::Parse($exited.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
  $exitSeconds = [math]::Round(($t2 - $t1).TotalSeconds, 2)
  if ($exitSeconds -gt 5) { Fail "5-by-hand the native shell took $exitSeconds s to exit after the close request (over 5 s)" }
  $u0 = @($byHand.pages | Where-Object { $_.pressed -eq "Uninstall" }) | Select-Object -First 1
  $u1 = @($byHand.pages | Where-Object { $_.pressed -eq "Close" -and $_.window -match "Uninstall" }) | Select-Object -First 1
  if (-not $u0 -or -not $u1) { Fail "5-by-hand the uninstaller's pages were not both seen (Uninstall, then Close)" }
  $uninstallSeconds = [math]::Round(($u1.at - $u0.at).TotalSeconds, 2)
  if ($uninstallSeconds -ge 15) { Fail "5-by-hand the uninstall took $uninstallSeconds s (15 s or more)" }
  Note "5. The native shell exited $exitSeconds s after the close request; the uninstall took $uninstallSeconds s"
  Check-Step "5-by-hand" @{ Shell = "tauri"; RegistryVersion = $OldVersion; StatusVersion = $OldVersion; Since = $started; AssertGap = $true; RunMayChange = $true; DesktopMayChange = $true }
  $results.steps["5-by-hand"].closeRequest = "native exited $exitSeconds s after the uninstaller's close request; uninstall page to completion $uninstallSeconds s"

  $results.passed = $true
} catch {
  $results.passed = $false
  $results.error = "$_"
  Note "$_"
  Note ($_.ScriptStackTrace)
  Copy-Logs "at-failure"
  try { Note "Installed apps: $((Installed-Entries) -join '; ')"; Note "Tray copies: $(@(Tray-Copies | ForEach-Object { "$($_.ProcessId) $($_.CommandLine)" }) -join '; ')"; Note "Status version: $((Status).version)" } catch {}
} finally {
  Stop-Window
  if ($monitor) { New-Item -ItemType File -Force $leaseStop | Out-Null; Wait-Job $monitor -Timeout 10 | Out-Null; Remove-Job $monitor -Force -ErrorAction SilentlyContinue }
  if ($script:ownsInstall) { foreach ($c in Tray-Copies) { Stop-Process -Id $c.ProcessId -Force -ErrorAction SilentlyContinue } }
  if ($script:tauriProc -and -not $script:tauriProc.HasExited) { Stop-Process -Id $script:tauriProc.Id -Force -ErrorAction SilentlyContinue }
  foreach ($c in Fake-Processes) { Stop-Process -Id $c.ProcessId -Force -ErrorAction SilentlyContinue }
  if ($server) { Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue }
  $uninstaller = Join-Path $installDir "uninstall.exe"
  # Only the install this run made: a refusal at the start leaves what was there.
  if ($script:ownsInstall -and (Test-Path $uninstaller)) {
    $u = Start-Process -FilePath $uninstaller -ArgumentList "/S" -PassThru
    if (-not $u.WaitForExit(120000)) { Note "the final uninstall did not end in 120 s"; Stop-Process -Id $u.Id -Force -ErrorAction SilentlyContinue }
  }
  if ($script:setUserEnv) {
    [Environment]::SetEnvironmentVariable("TRAYBAY_HOME", $null, "User")
    [Environment]::SetEnvironmentVariable("TRAYBAY_UPDATE_FEED", $null, "User")
  }
  Remove-Item env:TRAYBAY_HOME, env:TRAYBAY_UPDATE_FEED, env:TRAYBAY_TEST_FAIL_STARTS -ErrorAction SilentlyContinue
  $results | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $out "report.json")
}
if (-not $results.passed) { exit 1 }
Note "Every bridge check passed"
