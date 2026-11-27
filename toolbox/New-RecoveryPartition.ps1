<#
.SYNOPSIS
    Gives a running Windows machine the recovery partition it does not have.
.DESCRIPTION
    For a Windows whose C: fills the disk and whose recovery environment (WinRE) therefore
    lives on C: itself - every VM built from a gold that New-Vhdx.ps1 made before golds had
    a recovery partition.

    C: is never shrunk. You make the room first:

      1. On the host, grow the VM's system disk - Hyper-V Manager, Edit Disk, Expand - by
         2 GB (or more: the partition takes whatever is free behind C:).
      2. INSIDE the VM, elevated, run this script.

    It finds the free space behind C: and, in Microsoft's own order for moving WinRE
    (KB5028997):

      - switches WinRE off: reagentc /disable brings Winre.wim into C:\Windows\System32\Recovery
      - makes a recovery partition in the free space: NTFS, label Recovery, the recovery
        type, required and without a drive letter
      - moves Winre.wim onto it, records the new place (reagentc /setreimage), WinRE on again

    Nothing is touched before the checks have passed: a GPT disk, C: as its last partition,
    no recovery partition behind C: yet, and enough free space behind it. If a step after
    that fails, WinRE is switched on again where it was.

    It asks before it starts. -Confirm:$false answers for you, -WhatIf only shows the plan.
.PARAMETER MinimumMB
    The least free space behind C: to accept. 1024 by default. WinRE is some 700 MB and its
    updates want free space beside it - a partition they do not fit in fails them
    (KB5034441) - so grow the disk by 2 GB rather than by the minimum.
.EXAMPLE
    .\New-RecoveryPartition.ps1
.EXAMPLE
    .\New-RecoveryPartition.ps1 -Confirm:$false
#>
#Requires -RunAsAdministrator
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "High")]
param(
    [ValidateRange(800, 8192)]
    [int]$MinimumMB = 1024
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$recoveryType = "{de94bba4-06d1-4d40-a16a-bfd50179d6ac}"
$imageWim = Join-Path -Path $env:SystemRoot -ChildPath "System32\Recovery\Winre.wim"

function Write-Log {
    param([string]$Message, [string]$Tag = "Info")
    $colors = @{ Info = "Gray"; Run = "Cyan"; Ok = "Green"; Warn = "Yellow"; Error = "Red" }
    $shown = if ($Tag -eq "Ok") { "o.k." } else { $Tag.ToLowerInvariant() }
    Write-Host (" {0} [ {1,-5} ] {2}" -f (Get-Date -Format "HH:mm:ss"), $shown, $Message) -ForegroundColor $colors[$Tag]
}

function Get-WinReStatus {
    # reagentc /info, down to the one line that matters and where WinRE is.
    $info = & reagentc.exe /info 2>&1 | Out-String
    return [pscustomobject]@{
        Enabled  = ($info -match "(?im)^\s*Windows RE status:\s*Enabled")
        Location = $(if ($info -match "(?im)^\s*Windows RE location:\s*(\S.*)$") { $Matches[1].Trim() } else { "" })
    }
}

# ---- the checks: nothing below this block has changed anything yet ----
$system = Get-Partition -DriveLetter $env:SystemDrive.TrimEnd(":")
# A disk grown on the host a moment ago: Windows may not have looked at it again yet.
Update-Disk -Number $system.DiskNumber -ErrorAction SilentlyContinue
$disk = Get-Disk -Number $system.DiskNumber
if ($disk.PartitionStyle -ne "GPT") {
    Write-Log "Disk $($disk.Number) is $($disk.PartitionStyle) - this script lays out GPT disks only" -Tag "Error"
    exit 1
}

$partitions = @(Get-Partition -DiskNumber $disk.Number)
$behind = @($partitions | Where-Object { $_.Offset -gt $system.Offset })
$existing = @($behind | Where-Object { $_.GptType -eq $recoveryType })
$status = Get-WinReStatus
if ($existing.Count -gt 0) {
    Write-Log "$env:SystemDrive already has a recovery partition behind it ($([math]::Round($existing[0].Size / 1MB)) MB) - WinRE is $(if ($status.Enabled) { 'enabled' } else { 'DISABLED' })" -Tag "Ok"
    if (-not $status.Enabled) { Write-Log "Switch it on with: reagentc /enable" -Tag "Warn" }
    exit 0
}
if ($behind.Count -gt 0) {
    Write-Log "$env:SystemDrive is not the last partition on disk $($disk.Number) - there is no room behind it to make one in" -Tag "Error"
    exit 1
}

# What is free behind C: - the space the disk was grown by on the host. C: is not shrunk.
$freeBehind = [math]::Max([int64]0, $disk.Size - ($system.Offset + $system.Size) - 1MB)
$freeMB = [math]::Floor($freeBehind / 1MB)
if ($freeMB -lt $MinimumMB) {
    Write-Log "Only $freeMB MB are free behind $env:SystemDrive on disk $($disk.Number) - $MinimumMB MB at least are needed, 2048 MB are sensible" -Tag "Error"
    Write-Log "Grow the VM's system disk on the host first (Hyper-V Manager > Edit Disk > Expand, by 2 GB), then run this again. $env:SystemDrive is not shrunk" -Tag "Info"
    exit 1
}

Write-Log "Disk $($disk.Number): $env:SystemDrive is $([math]::Round($system.Size / 1GB, 1)) GB, no recovery partition, $freeMB MB free behind it" -Tag "Info"
Write-Log "WinRE is $(if ($status.Enabled) { 'enabled' } else { 'disabled' })$(if ($status.Location) { " at $($status.Location)" })" -Tag "Info"
Write-Log "Plan: make a recovery partition in those $freeMB MB and move WinRE onto it - $env:SystemDrive keeps its size" -Tag "Info"

if (-not $PSCmdlet.ShouldProcess("disk $($disk.Number) ($env:COMPUTERNAME)", "Create a $freeMB MB recovery partition in the free space behind $env:SystemDrive")) {
    exit 0
}

# ---- from here on the machine changes ----
$accessPath = Join-Path -Path $env:SystemRoot -ChildPath "Temp\hv-recovery"
$attached = $null
try {
    # 1. WinRE off. That brings Winre.wim into the image - except where reagentc leaves it
    #    staged where it was (Windows Server 2025, seen 2026-11-25): then it is fetched.
    Write-Log "Switching WinRE off to move it" -Tag "Run"
    & reagentc.exe /disable | Out-Null
    if (-not (Test-Path -LiteralPath $imageWim)) {
        $staged = Join-Path -Path $env:SystemDrive -ChildPath "Recovery\WindowsRE\Winre.wim"
        if (Test-Path -LiteralPath $staged) {
            Copy-Item -LiteralPath $staged -Destination $imageWim -Force
        }
    }
    if (-not (Test-Path -LiteralPath $imageWim)) {
        throw "No Winre.wim at '$imageWim' after reagentc /disable - there is no recovery environment to move, the disk is left as it was"
    }

    # 2. The partition, in all of what is free behind C:.
    Write-Log "Creating the recovery partition" -Tag "Run"
    $recovery = New-Partition -DiskNumber $disk.Number -UseMaximumSize -GptType $recoveryType
    $recovery | Format-Volume -FileSystem NTFS -NewFileSystemLabel "Recovery" -Confirm:$false | Out-Null
    # Required partition, no drive letter: the storage cmdlets set only the second half.
    $attributes = @("select disk $($disk.Number)", "select partition $($recovery.PartitionNumber)", "gpt attributes=0x8000000000000001") | diskpart.exe
    if ($LASTEXITCODE -ne 0) { throw "diskpart could not set the partition's attributes: $(($attributes | Out-String).Trim())" }

    # 3. WinRE onto it, and on.
    Write-Log "Moving WinRE onto it" -Tag "Run"
    New-Item -ItemType Directory -Path $accessPath -Force | Out-Null
    $recovery | Add-PartitionAccessPath -AccessPath $accessPath
    $attached = $recovery
    $target = Join-Path -Path $accessPath -ChildPath "Recovery\WindowsRE"
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    Move-Item -LiteralPath $imageWim -Destination (Join-Path -Path $target -ChildPath "Winre.wim") -Force
    & reagentc.exe /setreimage /path $target | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "reagentc /setreimage: exit $LASTEXITCODE" }
    $recovery | Remove-PartitionAccessPath -AccessPath $accessPath
    $attached = $null
    Remove-Item -LiteralPath $accessPath -Force -ErrorAction SilentlyContinue
    & reagentc.exe /enable | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "reagentc /enable: exit $LASTEXITCODE" }

    $status = Get-WinReStatus
    if (-not $status.Enabled) { throw "reagentc reports WinRE as not enabled after the move" }
    Write-Log "Recovery partition created ($([math]::Round($recovery.Size / 1MB)) MB) - WinRE enabled at $($status.Location)" -Tag "Ok"
}
catch {
    Write-Log $_.Exception.Message -Tag "Error"
    # Whatever stopped it, WinRE is not left switched off: back where reagentc finds it.
    if ($null -ne $attached) {
        $moved = Join-Path -Path $accessPath -ChildPath "Recovery\WindowsRE\Winre.wim"
        if ((Test-Path -LiteralPath $moved) -and -not (Test-Path -LiteralPath $imageWim)) {
            Copy-Item -LiteralPath $moved -Destination $imageWim -Force -ErrorAction SilentlyContinue
        }
        $attached | Remove-PartitionAccessPath -AccessPath $accessPath -ErrorAction SilentlyContinue
    }
    & reagentc.exe /enable | Out-Null
    $status = Get-WinReStatus
    Write-Log "WinRE is $(if ($status.Enabled) { "enabled again at $($status.Location)" } else { 'NOT enabled - check with reagentc /info' })" -Tag $(if ($status.Enabled) { "Warn" } else { "Error" })
    exit 1
}
