# Makes two Windows accounts on a CI machine and runs the install tests in
# them. The CI account itself always has full rights, so it cannot test UAC.
param([Parameter(Mandatory)][string]$OldSetup, [Parameter(Mandatory)][string]$Setup, [string]$CleanupScript)
$ErrorActionPreference = 'Stop'
$work = 'C:\popayap_test'
New-Item -ItemType Directory $work -Force | Out-Null
icacls $work /grant '*S-1-5-32-545:(OI)(CI)F' | Out-Null
Copy-Item $OldSetup "$work\old.exe"
Copy-Item $Setup "$work\new.exe"
Copy-Item (Join-Path $PSScriptRoot 'test_windows_install.ps1') $work
$uac = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
# Administrators elevate without a question; standard accounts are refused,
# the same as selecting No.
Set-ItemProperty $uac ConsentPromptBehaviorAdmin 0
Set-ItemProperty $uac ConsentPromptBehaviorUser 0

function NewAccount($name) {
  $pw = 'Pp1!' + [guid]::NewGuid().ToString('N').Substring(0, 9)
  net user $name $pw /add | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "could not make account $name" }
  New-Object PSCredential($name, (ConvertTo-SecureString $pw -AsPlainText -Force))
}
function RunAs($cred, $script, $arguments, $seconds) {
  $out = "$work\$($cred.UserName).txt"
  $p = Start-Process powershell.exe -Credential $cred -LoadUserProfile -UseNewEnvironment -WorkingDirectory $work -PassThru `
    -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$script`" $arguments" -RedirectStandardOutput $out -RedirectStandardError "$out.err"
  $done = $p.WaitForExit($seconds * 1000)
  Get-Content $out, "$out.err" -ErrorAction SilentlyContinue | Write-Host
  if (-not $done) { Stop-Process -Id $p.Id -Force; throw 'test did not finish' }
}

Write-Host '=== standard account, permission refused'
@'
param($Work)
$i = New-Object Diagnostics.ProcessStartInfo "$Work\new.exe", "/SILENT /SUPPRESSMSGBOXES /UPDATE=1 /READY=`"$Work\kid_ready`""
$i.UseShellExecute = $false
$p = [Diagnostics.Process]::Start($i)
if (-not $p.WaitForExit(40000)) { 'setup still runs'; $p.Kill(); exit }
"setup ended, exit code $($p.ExitCode)"
'@ | Out-File "$work\refused.ps1"
RunAs (NewAccount 'kid') "$work\refused.ps1" "-Work $work" 60
if (-not (Select-String "$work\kid.txt" -Pattern '^setup ended' -Quiet)) { throw 'setup did not end after the refusal' }
if (Test-Path "$work\kid_ready") { throw 'setup told the app to quit without permission' }
if (Test-Path "$env:ProgramFiles\PopaYap") { throw 'installed without permission' }

Write-Host '=== account that can give permission'
$papa = NewAccount 'papa'
net localgroup Administrators papa /add | Out-Null
$extra = if ($CleanupScript) { Copy-Item $CleanupScript "$work\cleanup.ps1"; "-CleanupScript $work\cleanup.ps1" } else { '' }
RunAs $papa "$work\test_windows_install.ps1" "-OldSetup $work\old.exe -Setup $work\new.exe -Work $work $extra" 420
if (-not (Select-String "$work\papa.txt" -Pattern '^ALL OK' -Quiet)) { throw 'install test failed' }
