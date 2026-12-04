<#
.SYNOPSIS
    Turns on Virtualization-based Security in a running Windows Server 2025, so that
    Hotpatch can be enabled for it.
.DESCRIPTION
    For a VM that was built without the studio's "Hotpatch ready" tick. Run it INSIDE the
    machine, elevated. It writes the same two values GuestProvision.ps1 writes at first
    boot for a ticked VM:

      HKLM\SYSTEM\CurrentControlSet\Control\DeviceGuard
        EnableVirtualizationBasedSecurity = 1
        RequirePlatformSecurityFeatures   = 1   (Secure Boot)

    VBS runs from the next restart. Run the script again after it to see the result: it
    reports a VBS that is already running and changes nothing.

    Secure Boot has to be on - in a Hyper-V VM that means Generation 2 with Secure Boot
    enabled in the VM's settings. The script stops before writing anything when it is not.

    This is the prerequisite only. Hotpatch itself is switched on for the machine in Azure
    Arc (Standard and Datacenter), and wants a baseline cumulative update installed.
.PARAMETER Restart
    Restart the machine once the values are written.
.EXAMPLE
    .\Enable-HotpatchReady.ps1
.EXAMPLE
    .\Enable-HotpatchReady.ps1 -Restart
#>
#Requires -RunAsAdministrator
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [switch]$Restart
)

$ErrorActionPreference = "Stop"

function Write-Log {
    param([string]$Message, [string]$Tag = "Info")
    $colors = @{ Info = "Gray"; Run = "Cyan"; Ok = "Green"; Warn = "Yellow"; Error = "Red" }
    $shown = if ($Tag -eq "Ok") { "o.k." } else { $Tag.ToLowerInvariant() }
    Write-Host (" {0} [ {1,-5} ] {2}" -f (Get-Date -Format "HH:mm:ss"), $shown, $Message) -ForegroundColor $colors[$Tag]
}

function Get-VbsStatus {
    # 0 off, 1 configured but not running, 2 running. $null when Windows cannot say.
    try {
        return [int](Get-CimInstance -Namespace "root\Microsoft\Windows\DeviceGuard" -ClassName Win32_DeviceGuard -ErrorAction Stop).VirtualizationBasedSecurityStatus
    }
    catch { return $null }
}

# ---- the checks: nothing below this block has changed anything yet ----
$os = Get-CimInstance -ClassName Win32_OperatingSystem
if ($os.ProductType -eq 1 -or [int]$os.BuildNumber -lt 26100) {
    # Not refused: VBS is harmless elsewhere, it just does not buy Hotpatch there.
    Write-Log "'$($os.Caption)' (build $($os.BuildNumber)) is not Windows Server 2025 - Hotpatch through Azure Arc is for that" -Tag "Warn"
}

if ((Get-VbsStatus) -eq 2) {
    Write-Log "VBS is already running on $env:COMPUTERNAME - nothing to do. Enable Hotpatch for it in Azure Arc" -Tag "Ok"
    exit 0
}

$secureBoot = $false
try { $secureBoot = [bool](Confirm-SecureBootUEFI -ErrorAction Stop) } catch { }   # throws on BIOS / Generation 1
if (-not $secureBoot) {
    Write-Log "Secure Boot is off or this is not a UEFI machine - VBS for Hotpatch needs it. Shut the VM down, enable Secure Boot in its settings (Generation 2 only), run this again" -Tag "Error"
    exit 1
}

# ---- the change ----
$deviceGuard = "HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard"
if (-not $PSCmdlet.ShouldProcess($env:COMPUTERNAME, "Turn on Virtualization-based Security")) { exit 0 }

Write-Log "Turning on VBS" -Tag "Run"
New-Item -Path $deviceGuard -Force | Out-Null
Set-ItemProperty -Path $deviceGuard -Name EnableVirtualizationBasedSecurity -Value 1 -Type DWord
Set-ItemProperty -Path $deviceGuard -Name RequirePlatformSecurityFeatures -Value 1 -Type DWord
Write-Log "VBS is configured - it runs after the next restart" -Tag "Ok"

if ($Restart) {
    Write-Log "Restarting $env:COMPUTERNAME" -Tag "Run"
    Restart-Computer -Force
}
else {
    Write-Log "Restart the machine, then run this again to check. After that: enable Hotpatch for it in Azure Arc" -Tag "Info"
}
