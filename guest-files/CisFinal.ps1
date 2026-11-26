<#
CisFinal.ps1 - the last CIS pass on a VM built from a CIS gold (HyperV-VM-Studio).

SetupComplete.cmd applies the benchmark again on every VM (hv-cis.ps1 fix -Phase vm), but one
value has to wait: Winlogon's AutoAdminLogon. OOBE signs its defaultuser0 in once after
SetupComplete and only then disables it; a 0 written before that leaves the account enabled
and in Administrators. So this runs as a SYSTEM task, waits for OOBE to be over, applies
everything (-Phase final), checks, writes the VM's report and removes its own task.

  CisFinal.ps1 -Benchmark ws2025sa -Level 2
#>
param(
    [Parameter(Mandatory = $true)][string]$Benchmark,
    [Parameter(Mandatory = $true)][int]$Level
)
$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$engine = Join-Path $here 'hv-cis.ps1'
$logDir = Join-Path $env:ProgramData 'VmDeployLogs'
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
$log = Join-Path $logDir 'Cis.log'

# Up to 20 minutes: OOBE over (OOBEInProgress 0) and defaultuser0 gone or disabled. A restart
# in between is fine - the task starts again with the machine.
for ($i = 0; $i -lt 120; $i++) {
    $oobe = (Get-ItemProperty -Path 'HKLM:\SYSTEM\Setup' -Name OOBEInProgress -ErrorAction SilentlyContinue).OOBEInProgress
    $leftover = Get-LocalUser -Name defaultuser0 -ErrorAction SilentlyContinue
    if ($oobe -ne 1 -and -not ($leftover -and $leftover.Enabled)) { break }
    Start-Sleep -Seconds 10
}

$common = @('-Benchmark', $Benchmark, '-Level', $Level, '-Phase', 'final', '-Exceptions', (Join-Path $here 'exceptions'))
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $engine fix @common *>> $log
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $engine check @common -Json (Join-Path $logDir 'cis-report.json') *>> $log
& schtasks.exe /Delete /TN 'VmDeploy-CisFinal' /F *>> $log
