# Tests the move from the per-account install (1.4.5) to the install for all
# accounts, on a Windows CI machine with UAC on. The CI account is an
# administrator and Windows is set to elevate without a question, so this
# runs the real path: a normal (not elevated) app starts setup, setup gets
# administrator rights, and opens PopaYap again as the normal user.
param(
  [Parameter(Mandatory)][string]$OldSetup,
  [Parameter(Mandatory)][string]$Setup,
  # Setup holds files of an older app, which does not remove the old copy
  # itself. Then this script runs the clean-up. For quick tests.
  [string]$CleanupScript
)
$ErrorActionPreference = 'Stop'
$oldApp = Join-Path $env:LOCALAPPDATA 'Programs\PopaYap'
$newApp = Join-Path $env:ProgramFiles 'PopaYap'
$data = Join-Path $env:APPDATA 'PopaYap\PopaYap'
$work = Join-Path $env:RUNNER_TEMP 'install_test'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$uninst = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{8C1E2B47-3D5A-4F7B-9E61-2A0C5B9D4E13}_is1'
$desk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'PopaYap.lnk'
$startUser = Join-Path ([Environment]::GetFolderPath('Programs')) 'PopaYap.lnk'
$startAll = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'PopaYap.lnk'
New-Item -ItemType Directory $work -Force | Out-Null

function Check($ok, $what) { if (-not $ok) { throw "FAILED: $what" }; Write-Host "ok: $what" }
function WaitFor([scriptblock]$cond, [int]$seconds, $what) {
  $t = [Diagnostics.Stopwatch]::StartNew()
  while (-not (& $cond)) {
    if ($t.Elapsed.TotalSeconds -gt $seconds) { throw "FAILED: timeout: $what" }
    Start-Sleep -Milliseconds 500
  }
  Write-Host "ok: $what ($([int]$t.Elapsed.TotalSeconds) s)"
}
function AppIn($dir) { Get-Process popayap -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$dir\*" } }

# Runs PowerShell code as the normal user, without administrator rights.
function RunLimited([string]$code) {
  $f = Join-Path $work ("limited_" + [guid]::NewGuid().ToString('N') + '.ps1')
  $code | Out-File $f -Encoding utf8
  $a = New-ScheduledTaskAction -Execute powershell.exe -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$f`""
  $p = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$env:USERNAME" -LogonType Interactive -RunLevel Limited
  Register-ScheduledTask -TaskName popayap_test -Action $a -Principal $p -Force | Out-Null
  Start-ScheduledTask popayap_test
}

Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class Tok {
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool OpenProcessToken(IntPtr p, uint a, out IntPtr t);
  [DllImport("advapi32.dll", SetLastError=true)] static extern bool GetTokenInformation(IntPtr t, int c, out int v, int l, out int r);
  public static bool Elevated(IntPtr p) {
    IntPtr t; int v, r;
    if (!OpenProcessToken(p, 8, out t)) throw new System.ComponentModel.Win32Exception();
    if (!GetTokenInformation(t, 20, out v, 4, out r)) throw new System.ComponentModel.Win32Exception();
    return v != 0;
  }
}
'@

# Starts setup like the app does: CreateProcess, not elevated. It would fail
# with error 740 if setup.exe itself demanded an administrator.
function UpdateLimited($log, $extra) {
  Remove-Item $log -ErrorAction SilentlyContinue
  RunLimited @"
`$i = New-Object Diagnostics.ProcessStartInfo '$Setup', '/SILENT /SUPPRESSMSGBOXES /NORESTART /UPDATE=1 $extra /LOG="$log"'
`$i.UseShellExecute = `$false
try { [Diagnostics.Process]::Start(`$i) | Out-Null } catch { `$_ | Out-File '$work\start_error.txt' }
"@
}

try {
  Write-Host '--- 1.4.5 for one account'
  RunLimited "Start-Process '$OldSetup' -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/TASKS=desktopicon' -Wait; Start-Process '$oldApp\popayap.exe' -WorkingDirectory '$oldApp'"
  WaitFor { AppIn $oldApp } 60 '1.4.5 runs from the account folder'
  Check (-not [Tok]::Elevated((AppIn $oldApp | Select-Object -First 1).Handle)) '1.4.5 does not run as administrator'
  WaitFor { (Get-ItemProperty $runKey).PopaYap -like "*$oldApp*" } 60 '1.4.5 starts at sign-in'
  Check (Test-Path $desk) 'desktop shortcut of 1.4.5'
  Check (Test-Path $startUser) 'Start menu entry of 1.4.5'
  Start-Sleep -Seconds 3
  Get-ChildItem $data | ForEach-Object { Write-Host "  data: $($_.Name) $($_.Length)" }
  # The device identity must stay the same, or contacts have to pair again.
  $ids = Get-ChildItem $data -File | Where-Object { $_.Name -match 'ident|key|cert|\.pem' }
  Check ($ids.Count -gt 0) 'identity files exist'
  $before = $ids | ForEach-Object { "$($_.Name) $((Get-FileHash $_.FullName).Hash)" }

  Write-Host '--- update from 1.4.5 to the install for all accounts'
  $log = Join-Path $work 'setup1.log'
  UpdateLimited $log ''
  Start-Sleep -Seconds 1
  (AppIn $oldApp) | Stop-Process -Force -ErrorAction SilentlyContinue # 1.4.5 quits itself
  WaitFor { AppIn $newApp } 90 'PopaYap opens again from Program Files'
  Check (Select-String $log -Pattern 'Installation process succeeded' -Quiet) 'setup succeeded'
  Check (-not [Tok]::Elevated((AppIn $newApp | Select-Object -First 1).Handle)) 'PopaYap does not run as administrator'
  Check (Test-Path $startAll) 'Start menu entry for all accounts'
  Check (Test-Path "HKLM:\$uninst") 'listed in Apps for all accounts'
  $fw = netsh advfirewall firewall show rule name=PopaYap verbose | Out-String
  Check ($fw -match [regex]::Escape("$newApp\popayap.exe") -and $fw -match 'Allow') 'firewall rule'
  WaitFor { (Get-ItemProperty $runKey).PopaYap -like "*$newApp*" } 60 'start at sign-in uses the new copy'
  if ($CleanupScript) {
    RunLimited "& '$CleanupScript' -Old '$oldApp' -Exe '$newApp\popayap.exe'"
  }
  WaitFor { -not (Test-Path $oldApp) } 60 'old copy removed'
  Check (-not (Test-Path $startUser)) 'old Start menu entry removed'
  Check (-not (Test-Path "HKCU:\$uninst")) 'old entry in Apps removed'
  $target = (New-Object -ComObject WScript.Shell).CreateShortcut($desk).TargetPath
  Check ($target -eq "$newApp\popayap.exe") 'desktop shortcut opens the new copy'
  $after = $ids | ForEach-Object { "$($_.Name) $((Get-FileHash $_.FullName).Hash)" }
  Check (-not (Compare-Object $before $after)) 'same identity as before'

  Write-Host '--- next update, while another account runs PopaYap too'
  # A copy with its own data folder holds no mutex that setup can see, the
  # same as a copy in another signed-in account.
  RunLimited "`$env:POPAYAP_DATA_DIR = '$work\other'; `$env:POPAYAP_HTTP_PORT = '47811'; Start-Process '$newApp\popayap.exe' -WorkingDirectory '$newApp'"
  WaitFor { @(AppIn $newApp).Count -eq 2 } 30 'two copies run'
  $pids = (AppIn $newApp).Id
  $ready = Join-Path $work 'ready'
  $log = Join-Path $work 'setup2.log'
  UpdateLimited $log "/READY=`"$ready`""
  WaitFor { Test-Path $ready } 30 'setup tells the app that it may quit'
  WaitFor { (Test-Path $log) -and (Select-String $log -Pattern 'Opening .*popayap.exe' -Quiet) } 90 'second update ran'
  Check (Select-String $log -Pattern 'Installation process succeeded' -Quiet) 'second update succeeded'
  Check (-not (Get-Process -Id $pids -ErrorAction SilentlyContinue)) 'both copies were ended'
  WaitFor { AppIn $newApp } 30 'PopaYap opens again'

  Write-Host '--- uninstall'
  Start-Process (Join-Path $newApp 'unins000.exe') -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART' -Wait
  WaitFor { -not (Test-Path "$newApp\popayap.exe") } 60 'app removed'
  Check (-not (Get-ItemProperty $runKey -ErrorAction SilentlyContinue).PopaYap) 'start at sign-in removed'
  Check (-not (Test-Path $startAll)) 'Start menu entry removed'
  Check ((netsh advfirewall firewall show rule name=PopaYap | Out-String) -notmatch 'Allow') 'firewall rule removed'
  Check (Test-Path $data) 'chats and settings kept'
  Write-Host 'ALL OK'
} catch {
  Write-Host "$_"
  Get-ChildItem $work -Filter setup*.log | ForEach-Object { Write-Host "=== start of $($_.Name)"; Get-Content $_.FullName -TotalCount 30 | Write-Host }
  Get-Process popayap -ErrorAction SilentlyContinue | Format-Table Id, Path | Out-String | Write-Host
  Get-ChildItem $work, $env:TEMP -Include *.log, start_error.txt -Recurse -Depth 1 -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match 'setup|popayap|start_error' } |
    ForEach-Object { Write-Host "=== $($_.FullName)"; Get-Content $_.FullName -Tail 60 | Write-Host }
  exit 1
} finally {
  Unregister-ScheduledTask popayap_test -Confirm:$false -ErrorAction SilentlyContinue
  Get-Process popayap -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}
