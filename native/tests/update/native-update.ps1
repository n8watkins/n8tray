# The native shell's updater end to end on a Windows runner (CI's "Native
# update (Windows)" job): a test build of the shell (the test-updates feature,
# which trusts a throwaway key fixed at compile time) is installed with the
# native installer under a test name, then:
#
#   1. a bad signature: Install downloads the update and refuses it; the copy
#      keeps running and nothing is installed;
#   2. an update: Install downloads and verifies it, stops the host, starts
#      the setup with /P /UPDATE /R /ARGS and exits; the setup installs the
#      new version and starts it with the same arguments, which takes the
#      host lock at once (so the old copy had released it);
#   3. safe mode: with update checks off and N8TRAY_TEST_FAIL_STARTS=2, two
#      starts fail (exit code 101), the third installs the newer version
#      before it starts, and the new version the setup starts finds nothing
#      newer, runs normally and resets the start counter after 30 s;
#   4. an install over a running copy: the setup closes the copy hosting a
#      fake app through the Restart Manager (WM_QUERYENDSESSION and
#      WM_ENDSESSION with ENDSESSION_CLOSEAPP), and the copy stops at once,
#      as Exit does: the host stops (its lock released, the lease's heartbeat
#      ends), the fake app keeps running, the start is not counted as
#      failed, and the log ends with "exited (0)".
#
# Each setup carries a build of its own version, so the restarted copies
# report the version they were updated to.
#
# Runs on a CI runner only (CI=true): it installs and uninstalls a test
# product and starts and stops its exe. Never on a PC someone is using.
#
#   powershell -File native\tests\update\native-update.ps1 -Old <V setup> `
#     -Update <V+1 setup> -UpdateSig <its .sig> -BadSig <a .sig by another key> `
#     -UpdateVersion <V+1> -Rescue <V+2 setup> -RescueSig <its .sig> `
#     -RescueVersion <V+2> -Fake <n8tray-fake-module.exe> `
#     -Product "N8 Tray Update CI" -Out update-native
param(
  [Parameter(Mandatory)] [string]$Old,
  [Parameter(Mandatory)] [string]$OldVersion,
  [Parameter(Mandatory)] [string]$Update,
  [Parameter(Mandatory)] [string]$UpdateSig,
  [Parameter(Mandatory)] [string]$UpdateVersion,
  [Parameter(Mandatory)] [string]$BadSig,
  [Parameter(Mandatory)] [string]$Rescue,
  [Parameter(Mandatory)] [string]$RescueSig,
  [Parameter(Mandatory)] [string]$RescueVersion,
  [Parameter(Mandatory)] [string]$Fake,
  [Parameter(Mandatory)] [string]$Product,
  [string]$Out = "update-native",
  [string]$Work = (Join-Path $env:RUNNER_TEMP "native-update"),
  [int]$Port = 8765
)
$ErrorActionPreference = "Stop"
if ($env:CI -ne "true") { throw "This test installs and runs a test product: CI runners only (CI=true)." }
if ($Product -notmatch "CI") { throw "-Product must be a test name (with CI in it), never N8 Tray's own" }

New-Item -ItemType Directory -Force $Work, $Out | Out-Null
$out = (Resolve-Path $Out).Path
$feedDir = Join-Path $Work "feed"
New-Item -ItemType Directory -Force $feedDir | Out-Null
$installDir = Join-Path $env:LOCALAPPDATA $Product
$exe = Join-Path $installDir "n8tray.exe"
$uninstallKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$Product"
$feedUrl = "http://127.0.0.1:$Port/latest.json"
$fakePath = Join-Path $Work "fake-app\fakeapp.exe"
$results = [ordered]@{}
$server = $null
$setupProc = $null

function Note($text) { Write-Host $text; Add-Content (Join-Path $out "native-update.log") $text }
function Fail($text) { throw "FAILED: $text" }

function Wait-Until([scriptblock]$Condition, [int]$Seconds, [string]$What) {
  $end = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $end) {
    if (& $Condition) { return }
    Start-Sleep -Milliseconds 250
  }
  Fail "$What (waited $Seconds s)"
}

function Installed-Version {
  (Get-ItemProperty -Path $uninstallKey -ErrorAction SilentlyContinue).DisplayVersion
}

# The n8tray.exe processes running from the test install folder.
function Running-Copies {
  @(Get-CimInstance Win32_Process -Filter "Name = 'n8tray.exe'" |
    Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($installDir + "\", [StringComparison]::OrdinalIgnoreCase) })
}

function Fake-Processes {
  @(Get-CimInstance Win32_Process -Filter "Name = 'fakeapp.exe'" | Where-Object { $_.ExecutablePath -ieq $fakePath })
}

# The lease as the host wrote it (pid, heartbeat as text, hosted ids).
function Lease($home8) {
  $t = $null
  try { $t = [IO.File]::ReadAllText((Join-Path $home8 "run\host.json")) } catch { return $null }
  $p = [regex]::Match($t, '"pid"\s*:\s*(\d+)').Groups[1].Value
  $hb = [regex]::Match($t, '"heartbeat"\s*:\s*"([^"]+)"').Groups[1].Value
  $hosting = [regex]::Match($t, '"hosting"\s*:\s*\[([^\]]*)\]').Groups[1].Value
  if (-not $p -or -not $hb) { return $null }
  [pscustomobject]@{
    hostPid   = [int]$p
    heartbeat = $hb
    hosting   = @([regex]::Matches($hosting, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
  }
}

function Write-Utf8($path, $text) { [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false)) }

function Log-Text($home8) {
  $log = Get-ChildItem (Join-Path $home8 "logs") -Filter "n8tray*.log" -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if ($log) { Get-Content -Raw $log.FullName } else { "" }
}

function Copy-Logs($home8, $name) {
  $dest = Join-Path $out "logs-$name"
  New-Item -ItemType Directory -Force $dest | Out-Null
  Copy-Item (Join-Path $home8 "logs\*") $dest -ErrorAction SilentlyContinue
}

# The feed, as App release writes it (scripts/updater-feed.mjs), naming the
# setup on this server.
function Publish($version, $setup, $sig) {
  $name = Split-Path -Leaf $setup
  Copy-Item $setup (Join-Path $feedDir $name) -Force
  node scripts/updater-feed.mjs --version $version --out (Join-Path $feedDir "latest.json") `
    --platform windows-x86_64 --url "http://127.0.0.1:$Port/$name" --sig $sig --allow-http
  if ($LASTEXITCODE -ne 0) { Fail "updater-feed.mjs" }
}

# Starts the installed exe in its own home, with the test feed; returns the
# process.
function Start-Copy($home8, [string[]]$Arguments, [hashtable]$Extra = @{}) {
  New-Item -ItemType Directory -Force $home8 | Out-Null
  $env:N8TRAY_HOME = $home8
  $env:N8TRAY_UPDATE_FEED = $feedUrl
  foreach ($k in $Extra.Keys) { Set-Item "env:$k" $Extra[$k] }
  try {
    if ($Arguments.Count -gt 0) { Start-Process -FilePath $exe -ArgumentList $Arguments -PassThru }
    else { Start-Process -FilePath $exe -PassThru }
  } finally {
    foreach ($k in $Extra.Keys) { Remove-Item "env:$k" -ErrorAction SilentlyContinue }
  }
}

# Asks the copy of $home8 to exit, then waits until no copy runs.
function Stop-Copies($home8) {
  $env:N8TRAY_HOME = $home8
  $p = Start-Process -FilePath $exe -ArgumentList "--exit" -PassThru
  $p.WaitForExit(30000) | Out-Null
  Wait-Until { (Running-Copies).Count -eq 0 } 30 "every test copy exited"
}

try {
  # ---- the feed server and the installed old version ------------------------
  $server = Start-Process -FilePath python -ArgumentList "-m", "http.server", "$Port", "--bind", "127.0.0.1", "--directory", $feedDir -PassThru -WindowStyle Hidden
  Wait-Until { try { (Invoke-WebRequest "http://127.0.0.1:$Port/" -UseBasicParsing -TimeoutSec 2).StatusCode -eq 200 } catch { $false } } 30 "the feed server answers"

  $p = Start-Process -FilePath $Old -ArgumentList "/S" -PassThru -Wait
  if ($p.ExitCode -ne 0) { Fail "the old installer exited with $($p.ExitCode)" }
  if (-not (Test-Path $exe)) { Fail "the old installer put no exe at $exe" }
  if ((Installed-Version) -ne $OldVersion) { Fail "installed version is '$(Installed-Version)', not $OldVersion" }
  Note "Installed $Product $OldVersion at $exe"

  # ---- 1. a bad signature is refused ----------------------------------------
  Publish $UpdateVersion $Update $BadSig
  $homeA = Join-Path $Work "home-bad"
  $a = Start-Copy $homeA @("--install-update")
  Wait-Until { (Log-Text $homeA) -match "The update was not installed: (the signature does not match|the signature or key cannot be read)" } 120 "the bad signature is refused"
  Start-Sleep -Seconds 2
  if ($a.HasExited) { Fail "the copy exited after refusing the update (exit $($a.ExitCode))" }
  if ((Installed-Version) -ne $OldVersion) { Fail "a refused update changed the installed version to $(Installed-Version)" }
  if ((Log-Text $homeA) -match "Starting the setup") { Fail "a setup was started after a bad signature" }
  Stop-Copies $homeA
  Copy-Logs $homeA "bad-signature"
  $results.badSignature = "refused; still running; nothing installed"
  Note "1. Bad signature: refused, nothing installed"

  # ---- 2. an update, as a click installs it ---------------------------------
  Publish $UpdateVersion $Update $UpdateSig
  $homeB = Join-Path $Work "home-update"
  $b = Start-Copy $homeB @("--install-update", "--autostart")
  $oldPid = $b.Id
  Wait-Until { $b.HasExited } 180 "the old copy exits for the setup"
  if ($b.ExitCode -ne 0) { Fail "the old copy exited with $($b.ExitCode)" }
  Wait-Until { (Installed-Version) -eq $UpdateVersion } 120 "the setup installs $UpdateVersion"
  Wait-Until { @(Running-Copies | Where-Object { $_.ProcessId -ne $oldPid }).Count -eq 1 } 60 "the setup starts the new copy"
  $new = Running-Copies | Select-Object -First 1
  Note "Restarted: $($new.CommandLine)"
  if ($new.CommandLine -notmatch "--autostart") { Fail "the restarted copy lost its arguments: $($new.CommandLine)" }
  if ($new.CommandLine -match "--install-update") { Fail "the restarted copy got the test switch: $($new.CommandLine)" }
  Wait-Until { (Log-Text $homeB) -match "N8 Tray $([regex]::Escape($UpdateVersion)) started \(native shell" } 60 "the restarted copy, at $UpdateVersion, starts its host"
  $log = Log-Text $homeB
  $stop = $log.IndexOf("Stopping the host for the update")
  $setup = $log.IndexOf("Starting the setup")
  $exited = $log.IndexOf("exits for the update's setup")
  $restarted = $log.LastIndexOf("started (native shell")
  if ($stop -lt 0 -or $setup -lt 0 -or $exited -lt 0) { Fail "the log lacks the hand-off lines" }
  if (-not ($stop -lt $setup -and $setup -lt $exited -and $exited -lt $restarted)) { Fail "the hand-off ran out of order (stop $stop, setup $setup, exit $exited, restart $restarted)" }
  if ($log -notmatch "verified: timestamp:\d+ file:[^\r\n]* version:$([regex]::Escape($UpdateVersion))") { Fail "the log does not show the signed version" }
  if ($log -notmatch "Starting the setup: `"[^`"]+`" /P /UPDATE /R /ARGS --autostart\r?\n") { Fail "the setup was not started with /P /UPDATE /R /ARGS --autostart" }
  if ($log -match "cannot start|another .* is running") { Fail "the restarted copy found the host lock taken" }
  Stop-Copies $homeB
  Copy-Logs $homeB "update"
  $results.update = "installed $UpdateVersion; host stopped before the setup; restarted with --autostart and took the host lock"
  Note "2. Update: $OldVersion to $UpdateVersion, restarted with its arguments"

  # ---- 3. safe mode ---------------------------------------------------------
  Publish $RescueVersion $Rescue $RescueSig
  $homeC = Join-Path $Work "home-safe"
  New-Item -ItemType Directory -Force $homeC | Out-Null
  # Update checks off: safe mode installs anyway.
  Set-Content -Path (Join-Path $homeC "settings.json") -Value '{ "schemaVersion": 1, "updates": { "check": false } }' -Encoding UTF8
  $fail = @{ N8TRAY_TEST_FAIL_STARTS = "2" }
  foreach ($n in 1, 2) {
    $c = Start-Copy $homeC @() $fail
    if (-not $c.WaitForExit(60000)) { Fail "failing start $n did not end" }
    if ($c.ExitCode -ne 101) { Fail "failing start $n exited with $($c.ExitCode), not 101" }
    $count = (Get-Content (Join-Path $homeC "start-count")).Trim()
    if ($count -ne "$n") { Fail "after failing start $n the counter is $count" }
  }
  if ((Installed-Version) -ne $UpdateVersion) { Fail "a failing start changed the installed version" }
  $c = Start-Copy $homeC @() $fail
  $thirdPid = $c.Id
  Wait-Until { $c.HasExited } 180 "the third start installs and exits"
  if ($c.ExitCode -ne 0) { Fail "the third start exited with $($c.ExitCode)" }
  Wait-Until { (Installed-Version) -eq $RescueVersion } 120 "safe mode installs $RescueVersion"
  $log = Log-Text $homeC
  if ($log -notmatch "Safe mode: 2 starts in a row failed") { Fail "the third start did not run safe mode" }
  if ($log -notmatch "Safe mode: installing the update") { Fail "safe mode did not install" }
  if ((Get-Content (Join-Path $homeC "safe-mode-tried")).Trim() -ne $RescueVersion) { Fail "safe mode did not record $RescueVersion" }
  # The copy the setup starts is the new version: safe mode finds nothing
  # newer, it starts normally, and is healthy after 30 s.
  Wait-Until { @(Running-Copies | Where-Object { $_.ProcessId -ne $thirdPid }).Count -eq 1 } 60 "the setup starts the new copy"
  Wait-Until { (Log-Text $homeC) -match "N8 Tray $([regex]::Escape($RescueVersion)) started \(native shell" } 60 "the new copy runs $RescueVersion"
  if ((Log-Text $homeC) -notmatch "Safe mode: no newer version; starting normally") { Fail "the new copy's safe mode did not find itself up to date" }
  Wait-Until { (Log-Text $homeC) -match "Started cleanly; the start counter is reset" } 90 "the new copy runs 30 s"
  $count = (Get-Content (Join-Path $homeC "start-count")).Trim()
  if ($count -ne "0") { Fail "the counter is $count after a healthy start" }
  Stop-Copies $homeC
  Copy-Logs $homeC "safe-mode"
  $results.safeMode = "two starts failed with 101; the third installed $RescueVersion with checks off; the new copy ran $RescueVersion, found nothing newer and reset the counter"
  Note "3. Safe mode: installed $RescueVersion after two failed starts"

  # ---- 4. an install over a running copy ------------------------------------
  # Installing by hand while N8 Tray runs: the setup's Restart Manager asks
  # the copy to close (ENDSESSION_CLOSEAPP), and it must stop as Exit does,
  # at once; it once logged the end and kept its host running until the
  # Restart Manager gave up about 30 s later.
  $homeD = Join-Path $Work "home-close"
  $runD = Join-Path $homeD "run"
  $fakeDir = Split-Path -Parent $fakePath
  New-Item -ItemType Directory -Force (Join-Path $homeD "modules"), $runD, $fakeDir | Out-Null
  Copy-Item -LiteralPath $Fake $fakePath -Force
  $manifest = [ordered]@{
    contract = 2; id = "fake"; name = "Close test app"; version = "1.0.0"; group = "Test"; installDir = $fakeDir
    status = [ordered]@{ type = "file"; intervalSeconds = 1 }
    run = [ordered]@{ program = "fakeapp.exe"; args = @("--id", "fake", "--status", "file", "--interval-seconds", "1", "--run-dir", $runD, "--exit-after-seconds", "900"); stop = [ordered]@{ type = "terminate"; graceSeconds = 5 } }
    autoStartDefault = $true
  }
  Write-Utf8 (Join-Path $homeD "modules\fake.json") ($manifest | ConvertTo-Json -Depth 6)
  $d = Start-Copy $homeD @()
  $fakes = $null
  Wait-Until { $script:fakes = @(Fake-Processes); $script:fakes.Count -eq 1 } 60 "the copy starts the fake app"
  $fakePid = $fakes[0].ProcessId
  Wait-Until { $l = Lease $homeD; $l -and $l.hostPid -eq $d.Id -and ($l.hosting -contains "fake") } 30 "the copy's lease hosts the fake app"
  if ((Get-Content (Join-Path $homeD "start-count")).Trim() -ne "1") { Fail "the start was not counted" }

  # The setup of the version installed now, silent and without /R: it closes
  # the copy, installs and starts nothing.
  $setupStarted = Get-Date
  $setupProc = Start-Process -FilePath $Rescue -ArgumentList "/S" -PassThru
  Wait-Until { $d.HasExited } 15 "the copy exits when the setup closes it"
  $closedIn = [math]::Round(((Get-Date) - $setupStarted).TotalSeconds, 1)
  if (-not $setupProc.WaitForExit(120000)) { Fail "the setup did not finish" }
  if ($setupProc.ExitCode -ne 0) { Fail "the setup exited with $($setupProc.ExitCode)" }
  if ($d.ExitCode -ne 0) { Fail "the closed copy exited with $($d.ExitCode)" }
  if ((Installed-Version) -ne $RescueVersion) { Fail "the setup changed the installed version to $(Installed-Version)" }
  if (@(Running-Copies).Count -ne 0) { Fail "the silent setup started a copy" }

  $log = Log-Text $homeD
  $asked = $log.IndexOf("An installer asks to close the app (Restart Manager); N8 Tray stops as on Exit")
  $hostStopped = $log.LastIndexOf("N8 Tray host stopped; apps keep running")
  $exitedLine = $log.LastIndexOf("N8 Tray exited (0)")
  if ($asked -lt 0) { Fail "the log does not show the close request" }
  if (-not ($asked -lt $hostStopped -and $hostStopped -lt $exitedLine)) { Fail "the copy did not stop its host and exit cleanly (request $asked, host stopped $hostStopped, exited $exitedLine)" }
  if ($log -match "did not stop within") { Fail "the copy exited only after the time limit" }
  # The host's lock is free, and the lease's heartbeat ended with the copy.
  try { $lockFile = [IO.File]::Open((Join-Path $runD "host.lock"), "Open", "ReadWrite", "ReadWrite"); $lockFile.Lock(0, 1); $lockFile.Unlock(0, 1); $lockFile.Close() }
  catch { Fail "host.lock is still held: $($_.Exception.Message)" }
  $lease = Lease $homeD
  Start-Sleep -Seconds 6
  $later = Lease $homeD
  if ($later.heartbeat -ne $lease.heartbeat) { Fail "the lease was written after the copy exited ($($lease.heartbeat), then $($later.heartbeat))" }
  # An end on purpose: the start is not counted as failed.
  $count = (Get-Content (Join-Path $homeD "start-count")).Trim()
  if ($count -ne "0") { Fail "the start counter is $count after the close" }
  # The hosted app keeps running, as on Exit.
  $fakesAfter = @(Fake-Processes)
  if ($fakesAfter.Count -ne 1 -or $fakesAfter[0].ProcessId -ne $fakePid) { Fail "the fake app (pid $fakePid) did not keep running: $(@($fakesAfter | ForEach-Object { $_.ProcessId }) -join ', ')" }
  Copy-Logs $homeD "close-for-install"
  $results.closeForInstall = "the setup closed the copy in $closedIn s; host stopped, exited (0), lock free, lease stopped, counter 0; fake app pid $fakePid kept running"
  Note "4. Install over a running copy: closed in $closedIn s, cleanly; the fake app kept running"

  $results.passed = $true
} catch {
  $results.passed = $false
  $results.error = "$_"
  Note "$_"
  foreach ($h in "home-bad", "home-update", "home-safe", "home-close") { if (Test-Path (Join-Path $Work $h)) { Copy-Logs (Join-Path $Work $h) "$h-at-failure" } }
} finally {
  foreach ($p in Running-Copies) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
  foreach ($p in Fake-Processes) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
  if ($server) { Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue }
  # A setup still running (step 4 failing early) holds the uninstaller open.
  if ($setupProc -and -not $setupProc.WaitForExit(120000)) { Stop-Process -Id $setupProc.Id -Force -ErrorAction SilentlyContinue }
  foreach ($p in Running-Copies) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
  $uninstaller = Join-Path $installDir "uninstall.exe"
  try { if (Test-Path $uninstaller) { Start-Process -FilePath $uninstaller -ArgumentList "/S" -Wait | Out-Null } }
  catch { Note "The test product could not be uninstalled: $($_.Exception.Message)" }
  $results | ConvertTo-Json | Set-Content (Join-Path $out "report.json")
}
if (-not $results.passed) { exit 1 }
Note "All native update checks passed"
