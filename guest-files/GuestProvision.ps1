#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Guest-side provisioner injected by Build-Vms.ps1.

.DESCRIPTION
    Runs once at the end of Windows Setup (SetupComplete) to finish online work
    that cannot be done offline: leftover Windows features, Client RSAT when no
    FoD source was available, Azure Arc onboarding (service-principal mode), and -
    for VMs with domainJoin.mode = "deferred" - sealing the join credential and
    registering the VmDeploy-DomainJoin task that joins after Setup is done.

.NOTES
    Target shell : Windows PowerShell 5.1 and PowerShell 7
    Log root     : C:\ProgramData\VmDeployLogs
#>

# ---------------------------[ Script Start Timestamp ]---------------------------
$scriptStartTime = Get-Date

# ---------------------------[ Script Name ]---------------------------
# $scriptName     = "GuestProvision"
$applicationName = "GuestProvision"
$logFileName = (Get-Date -Format "yyyyMMdd-HHmm") + ".log"

# ---------------------------[ Logging Setup ]---------------------------
$log           = $true
$logDebug      = $false
$logGet        = $true
$logRun        = $true
$enableLogFile = $true

# ---------------------------[ Progress Panel ]---------------------------
# The blue band a compiled cmdlet paints across the top of the console -
# Add-WindowsCapability, Convert-VHD, Optimize-VHD and the rest. It steals rows,
# scrolls the buffer under a menu that has parked its cursor, and looks nothing like
# anything else this script writes. Every operation that draws one is logged before
# and after it, so nothing is lost by turning it off.
#
# It is also a speed win: on Windows PowerShell 5.1 the host repaints that band far
# more often than the work warrants, and for a chunked read the console I/O dominates
# - which is why Invoke-WebRequest is not used for the image download either.
#
# Replacing it with this project's own bar was researched and dropped; the findings
# are in .claude\progress-panel-research.md rather than in code.
#
# GLOBAL, not script scope. Most cmdlets resolve a preference variable by walking the
# caller's scope and would see either, but the Storage module's cmdlets are CDXML -
# generated wrappers over CIM - and Format-Volume was still painting its band with the
# script-scoped form. The global is the scope every lookup ends at, so it is the one
# that reaches all of them. These scripts own their process and exit at the end, so
# there is nothing to restore it for.
$global:ProgressPreference = "SilentlyContinue"

$logFileDirectory = Join-Path -Path $env:ProgramData -ChildPath "VmDeployLogs"
$logFile          = Join-Path -Path $logFileDirectory -ChildPath $logFileName
$stateFilePath    = Join-Path -Path $env:ProgramData -ChildPath "VmDeployLogs\state.json"
$manifestPath     = Join-Path -Path $PSScriptRoot -ChildPath "manifest.json"
$arcSecretPath    = Join-Path -Path $PSScriptRoot -ChildPath "arc-deploy.json"
# What azcmagent is pointed at with --config, so the secret never becomes an argument.
# Removed in the same finally block as arc-deploy.json.
$arcConnectConfigPath = Join-Path -Path $PSScriptRoot -ChildPath "arc-connect.json"

if ($enableLogFile -and -not (Test-Path -Path $logFileDirectory)) {
    New-Item -ItemType Directory -Path $logFileDirectory -Force | Out-Null
}

# ---------------------------[ Logging Function ]---------------------------
function Write-Log {
    [CmdletBinding()]
    param (
        [string]$Message,
        [string]$Tag = "Info"
    )

    if (-not $log) { return }

    if (($Tag -eq "Debug") -and (-not $logDebug)) { return }
    if (($Tag -eq "Get")   -and (-not $logGet))   { return }
    if (($Tag -eq "Run")   -and (-not $logRun))   { return }

    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

    # Lower case, and five characters wide - 'error', 'debug' and 'start' are the longest
    # tags there are, so the message column starts in the same place on every line and the
    # eye reads down the text rather than down a ragged edge. 'ok' renders as 'o.k.' and
    # 'warn' is the word in full: the two that used to be 'Success' and 'Warning' were what
    # forced a seven-wide column, and neither said anything the short form does not.
    #
    # Both old spellings still map, on purpose, and the lookup is case-insensitive: a
    # -Tag "Success" or -Tag "Warning" call site keeps working rather than rendering red.
    $tagMap = @{
        "start"   = "start"
        "get"     = "get"
        "run"     = "run"
        "info"    = "info"
        "warn"    = "warn"
        "warning" = "warn"
        "ok"      = "o.k."
        "success" = "o.k."
        "error"   = "error"
        "debug"   = "debug"
        "end"     = "end"
    }

    $key = $Tag.Trim().ToLowerInvariant()
    # A tag outside the map renders as an error rather than being dropped, so a typo is
    # loud instead of invisible.
    $shown = $tagMap[$key]
    if ([string]::IsNullOrWhiteSpace($shown)) { $shown = "error" }
    $rawTag = $shown.PadRight(5)

    $color = switch ($shown) {
        "start" { "Cyan" }
        "get"   { "Blue" }
        "run"   { "Magenta" }
        "info"  { "Yellow" }
        # There is no orange in ConsoleColor. DarkYellow is ANSI 3, which every current
        # scheme renders orange-brown, against info's Yellow = ANSI 11, the pale bright
        # one - so warn reads as the louder of the two, not the dimmer. That colour used
        # to belong to debug, which is now DarkGray, where a diagnostic tag belongs.
        "warn"  { "DarkYellow" }
        "o.k."  { "Green" }
        "error" { "Red" }
        "debug" { "DarkGray" }
        "end"   { "Cyan" }
        default { "White" }
    }

    $logMessage = "$timestamp [ $rawTag ] $Message"

    if ($enableLogFile) {
        # -ErrorAction Stop is what makes the catch below a catch. Without it Add-Content
        # reports a locked file as a NON-TERMINATING error, which walks straight past
        # try/catch and prints the whole red block to the console - from nothing worse
        # than somebody tailing the log in another window.
        #
        # A lock on a log file is transient by nature, so it is retried rather than simply
        # swallowed: catching it alone would drop the line silently, which is a worse
        # failure than the noise it replaced. Three attempts, briefly spaced; after that
        # the line is lost and the run carries on, because logging must never block it.
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try {
                Add-Content -Path $logFile -Value $logMessage -Encoding UTF8 -ErrorAction Stop
                break
            }
            catch {
                if ($attempt -eq 3) { break }
                Start-Sleep -Milliseconds 120
            }
        }
    }

    Write-Host "$timestamp " -NoNewline
    Write-Host "[ " -NoNewline -ForegroundColor White
    Write-Host "$rawTag" -NoNewline -ForegroundColor $color
    Write-Host " ] " -NoNewline -ForegroundColor White
    Write-Host "$Message"
}

# ---------------------------[ Exit Function ]---------------------------
function Complete-Script {
    param([int]$ExitCode)

    $scriptEndTime = Get-Date
    $duration      = $scriptEndTime - $scriptStartTime

    Write-Log "Runtime $($duration.ToString('hh\:mm\:ss\.ff'))" -Tag "Info"
    Write-Log "Exit $ExitCode" -Tag "Info"
    Write-Log "==================== End ====================" -Tag "End"

    # One blank line before the prompt comes back, so the shell's own line does not sit
    # flush against the end banner.
    Write-Host ""

    exit $ExitCode
}

function Remove-GuestProvisionFootprint {
    # The payload has done its job once a run succeeds: the script, the manifest (the
    # lab's plan for this machine) and the folder they came in go, so nothing is left
    # under Setup\Scripts to run again if this VM is ever sysprepped and captured.
    # SetupComplete.cmd deletes itself - see the host's Set-GuestProvisionPayload.
    #
    # A deferred domain join still needs this folder: DomainJoin.ps1 and the sealed
    # credential live here until the join task runs, and DomainJoin.ps1 removes them,
    # itself and the then-empty folder. So with a join pending only this script and the
    # manifest go now.
    param([switch]$KeepJoinFiles)

    $folder = $PSScriptRoot
    # Never a recursive delete of anything but the folder this payload was written to.
    if ((Split-Path -Leaf $folder) -ne "GuestProvision") {
        Write-Log "Not removing '$folder' - not the GuestProvision folder" -Tag "Warn"
        return
    }

    if ($KeepJoinFiles) {
        foreach ($name in "GuestProvision.ps1", "manifest.json") {
            Remove-Item -LiteralPath (Join-Path -Path $folder -ChildPath $name) -Force -ErrorAction SilentlyContinue
        }
        Write-Log "Removed GuestProvision.ps1 and manifest.json - the join task removes the rest" -Tag "Run"
        return
    }

    Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $folder) {
        Write-Log "Could not remove '$folder' completely" -Tag "Warn"
    }
    else {
        Write-Log "Removed '$folder'" -Tag "Run"
    }
}

function Save-GuestProvisionState {
    param(
        [hashtable]$State
    )

    $stateDirectory = Split-Path -Path $stateFilePath -Parent
    if (-not (Test-Path -LiteralPath $stateDirectory)) {
        New-Item -ItemType Directory -Path $stateDirectory -Force | Out-Null
    }

    $json = $State | ConvertTo-Json -Depth 6
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($stateFilePath, $json, $utf8NoBom)
}

function Get-GuestProvisionManifest {
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        throw "Manifest not found at '$manifestPath'"
    }

    $raw = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8
    return ($raw | ConvertFrom-Json)
}

function Test-IsWindowsClientOs {
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        # ProductType: 1 = Workstation, 2 = Domain Controller, 3 = Server
        return ([int]$os.ProductType -eq 1)
    }
    catch {
        Write-Log "Could not detect OS product type: $($_.Exception.Message)" -Tag "Error"
        return $false
    }
}

function ConvertTo-MacKey {
    # Bare uppercase hex, so a Hyper-V MAC (001122334455) and a guest one (00-11-22-33-44-55)
    # compare equal.
    param([string]$MacAddress)

    return ((([string]$MacAddress) -replace '[^0-9A-Fa-f]', '')).ToUpperInvariant()
}

function Rename-GuestNetworkAdapters {
    <#
      Names the guest's network connections after their Hyper-V adapters.

      Hyper-V "device naming" only publishes the adapter name as an NDIS property - it never
      touches the connection name Windows shows, which stays 'Ethernet', 'Ethernet 2', ...
      So the rename happens here, keyed by MAC: the same identity the unattend keyed each
      interface's addressing to, which is why renaming can never move an IP.
    #>
    param([object[]]$Plan)

    $renamed = New-Object System.Collections.Generic.List[string]
    $wanted = @($Plan | Where-Object {
            $null -ne $_ -and
            -not [string]::IsNullOrWhiteSpace([string]$_.name) -and
            -not [string]::IsNullOrWhiteSpace([string]$_.macAddress)
        })
    if ($wanted.Count -eq 0) {
        return $renamed.ToArray()
    }

    $adapters = @()
    try {
        $adapters = @(Get-NetAdapter -ErrorAction Stop)
    }
    catch {
        Write-Log "Could not enumerate network adapters: $($_.Exception.Message)" -Tag "Error"
        return $renamed.ToArray()
    }

    $jobs = New-Object System.Collections.Generic.List[object]
    foreach ($entry in $wanted) {
        $target = [string]$entry.name
        $macKey = ConvertTo-MacKey -MacAddress ([string]$entry.macAddress)
        $match = $adapters | Where-Object { (ConvertTo-MacKey -MacAddress $_.MacAddress) -eq $macKey } | Select-Object -First 1
        if (-not $match) {
            Write-Log "No adapter carries MAC $macKey - '$target' was not applied" -Tag "Error"
            continue
        }
        if ($match.Name -eq $target) {
            Write-Log "Adapter '$target' is already named correctly" -Tag "Info"
            $renamed.Add($target) | Out-Null
            continue
        }
        $jobs.Add([pscustomobject]@{ Current = [string]$match.Name; Target = $target }) | Out-Null
    }
    if ($jobs.Count -eq 0) {
        return $renamed.ToArray()
    }

    # Two passes through a scratch name. Renaming straight to the target fails whenever the
    # target is still held by another adapter - which is exactly the normal case, since
    # Windows already called something 'Ethernet 2' and that is where vnic-02 has to land.
    $staged = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $jobs.Count; $i++) {
        $temp = "GuestProvision-pending-$i"
        try {
            Rename-NetAdapter -Name $jobs[$i].Current -NewName $temp -ErrorAction Stop
            $staged.Add([pscustomobject]@{ Temp = $temp; Target = $jobs[$i].Target }) | Out-Null
        }
        catch {
            Write-Log "Could not stage rename of adapter '$($jobs[$i].Current)': $($_.Exception.Message)" -Tag "Error"
        }
    }
    foreach ($item in $staged) {
        try {
            Rename-NetAdapter -Name $item.Temp -NewName $item.Target -ErrorAction Stop
            Write-Log "Renamed network adapter to '$($item.Target)'" -Tag "Run"
            $renamed.Add($item.Target) | Out-Null
        }
        catch {
            # Leaving it on the scratch name is loud on purpose: a half-renamed adapter is
            # easier to spot than one silently back on 'Ethernet 2'.
            Write-Log "Could not rename '$($item.Temp)' to '$($item.Target)': $($_.Exception.Message)" -Tag "Warn"
        }
    }

    foreach ($nic in @(Get-NetAdapter -ErrorAction SilentlyContinue)) {
        Write-Log "Adapter '$($nic.Name)' | $($nic.MacAddress) | $($nic.Status)" -Tag "Info"
    }
    return $renamed.ToArray()
}

function Get-DiskScsiLun {
    # SCSI LUN out of Get-Disk's Location string, or -1 when it is not expressed that way.
    param([object]$Disk)

    $location = [string]$Disk.Location
    if ($location -match 'LUN\s*(\d+)') {
        return [int]$Matches[1]
    }
    return -1
}

function Get-DataDiskForJob {
    <#
      Find the raw Hyper-V data disk a manifest entry describes.

      First choice is the SCSI location the host attached it at - Get-Disk surfaces it as
      the LUN in the Location string, and it is the only field that survives a disk
      renumbering. If the string cannot be parsed (older guests report a bare PCI path),
      fall back on size among the disks whose LUN could not be read.

      The candidate list is pre-filtered by the caller: RAW only, never boot or system,
      and never a LUN the manifest did not ask for - that last rule is what keeps shared
      VHD Set disks (SCSI 0:8 and up) out of reach.
    #>
    param(
        [object]$Job,
        [System.Collections.Generic.List[object]]$Candidates,
        [bool]$AllowSizeFallback = $true
    )

    $scsiLocation = -1
    if ($null -ne $Job.scsiLocation) { $scsiLocation = [int]$Job.scsiLocation }

    if ($scsiLocation -ge 0) {
        foreach ($candidate in $Candidates) {
            if ((Get-DiskScsiLun -Disk $candidate) -eq $scsiLocation) {
                return $candidate
            }
        }
    }

    if (-not $AllowSizeFallback) {
        return $null
    }

    $sizeGb = 0
    if ($null -ne $Job.sizeGB) { $sizeGb = [int]$Job.sizeGB }
    if ($sizeGb -gt 0) {
        $wantedBytes = [int64]$sizeGb * 1GB
        # VHDX size is exact, but leave room for the odd geometry rounding.
        $tolerance = 64MB
        foreach ($candidate in $Candidates) {
            # Only disks whose LUN is unreadable - a readable LUN that did not match above
            # belongs to some other job, so size must not be allowed to steal it.
            if ((Get-DiskScsiLun -Disk $candidate) -ge 0) { continue }
            if ([Math]::Abs([int64]$candidate.Size - $wantedBytes) -le $tolerance) {
                Write-Log "Disk for $($Job.letter): matched on size ($sizeGb GB), SCSI location unreadable" -Tag "Info"
                return $candidate
            }
        }
    }

    return $null
}

function Initialize-GuestDataDisks {
    <#
      Bring each configured data disk online, initialize it GPT, create one full-size
      partition, format it and mount it on its drive letter. Data disks only - the OS
      volume was formatted by New-Vhdx.ps1 when the gold image was built.

      Skips any disk that is not RAW: a disk that already carries a partition is either
      not ours or already done, and either way must not be overwritten.
    #>
    param(
        [object[]]$DiskJobs,
        [int]$SharedDiskCount = 0
    )

    $results = @()
    if ($null -eq $DiskJobs -or $DiskJobs.Count -eq 0) {
        Write-Log "No data disks to initialize" -Tag "Info"
        return $results
    }

    if (-not (Get-Command -Name "Get-Disk" -ErrorAction SilentlyContinue)) {
        Write-Log "Storage cmdlets unavailable - leaving $($DiskJobs.Count) data disk(s) raw" -Tag "Warn"
        return $results
    }

    # Every SCSI location the manifest actually asked for. Anything else attached to this
    # VM - above all a shared VHD Set at SCSI 0:8+ - must stay untouched: it belongs to a
    # guest cluster, another node may be using it, and formatting it would destroy it.
    $wantedLocations = @{}
    foreach ($job in $DiskJobs) {
        if ($null -ne $job.scsiLocation) { $wantedLocations[[int]$job.scsiLocation] = $true }
    }

    $candidates = New-Object System.Collections.Generic.List[object]
    $skippedShared = 0
    try {
        foreach ($disk in @(Get-Disk -ErrorAction Stop | Sort-Object Number)) {
            if ($disk.IsBoot -or $disk.IsSystem) { continue }
            if ([string]$disk.PartitionStyle -ne "RAW") { continue }
            $lun = Get-DiskScsiLun -Disk $disk
            if ($lun -ge 0 -and -not $wantedLocations.ContainsKey($lun)) {
                Write-Log "Disk $($disk.Number) at SCSI 0:$lun is not in the manifest - left alone" -Tag "Info"
                $skippedShared++
                continue
            }
            $candidates.Add($disk) | Out-Null
        }
    }
    catch {
        Write-Log "Could not enumerate disks: $($_.Exception.Message)" -Tag "Warn"
        return $results
    }
    Write-Log "$($candidates.Count) raw data disk(s) available for $($DiskJobs.Count) configured volume(s), $skippedShared left alone" -Tag "Get"

    foreach ($job in $DiskJobs) {
        $letter = ([string]$job.letter).Trim().TrimEnd(':')
        $fileSystem = ([string]$job.fileSystem).Trim()
        $volumeLabel = ([string]$job.label).Trim()
        if ([string]::IsNullOrWhiteSpace($letter) -or [string]::IsNullOrWhiteSpace($fileSystem) -or $fileSystem -eq "None") {
            continue
        }

        # Matching on size alone is only safe while nothing shared is attached. With a
        # VHD Set on the VM and no readable SCSI location, the wrong pick would format a
        # disk another cluster node owns - refuse instead and let a human sort it out.
        $allowSizeFallback = ($SharedDiskCount -le 0)
        $disk = Get-DataDiskForJob -Job $job -Candidates $candidates -AllowSizeFallback $allowSizeFallback
        if ($null -eq $disk) {
            if (-not $allowSizeFallback) {
                Write-Log "$letter`: has no SCSI match and this VM has $SharedDiskCount shared VHD Set disk(s) - not guessing, format it by hand" -Tag "Warn"
            }
            else {
                Write-Log "No raw disk left for $letter`: ($($job.sizeGB) GB, SCSI 0:$($job.scsiLocation)) - skipped" -Tag "Warn"
            }
            $results += [pscustomobject]@{ letter = $letter; fileSystem = $fileSystem; success = $false }
            continue
        }
        $candidates.Remove($disk) | Out-Null

        try {
            Write-Log "Disk $($disk.Number) -> $letter`: $fileSystem '$volumeLabel'" -Tag "Run"
            if ($disk.IsOffline) {
                Set-Disk -Number $disk.Number -IsOffline $false -ErrorAction Stop
            }
            if ($disk.IsReadOnly) {
                Set-Disk -Number $disk.Number -IsReadOnly $false -ErrorAction Stop
            }

            Initialize-Disk -Number $disk.Number -PartitionStyle GPT -ErrorAction Stop | Out-Null
            $partition = New-Partition -DiskNumber $disk.Number -UseMaximumSize -DriveLetter $letter -ErrorAction Stop

            $formatParams = @{
                Partition          = $partition
                FileSystem         = $fileSystem
                Confirm            = $false
                Force              = $true
                ErrorAction        = "Stop"
            }
            if (-not [string]::IsNullOrWhiteSpace($volumeLabel)) {
                $formatParams["NewFileSystemLabel"] = $volumeLabel
            }
            Format-Volume @formatParams | Out-Null

            Write-Log "$letter`: is $fileSystem '$volumeLabel' ($([Math]::Round($disk.Size / 1GB)) GB)" -Tag "Ok"
            $results += [pscustomobject]@{ letter = $letter; fileSystem = $fileSystem; success = $true }
        }
        catch {
            Write-Log "Could not provision $letter`: on disk $($disk.Number): $($_.Exception.Message)" -Tag "Warn"
            $results += [pscustomobject]@{ letter = $letter; fileSystem = $fileSystem; success = $false }
        }
    }

    return $results
}

function Install-PendingWindowsFeatures {
    param(
        [string[]]$FeatureNames,
        [bool]$IncludeManagementTools
    )

    if ($null -eq $FeatureNames -or $FeatureNames.Count -eq 0) {
        Write-Log "No pending Windows features to install online" -Tag "Info"
        return $false
    }

    if (Test-IsWindowsClientOs) {
        Write-Log "Skipping Install-WindowsFeature on client OS" -Tag "Info"
        return $false
    }

    $restartNeeded = $false
    try {
        Import-Module ServerManager -ErrorAction Stop
    }
    catch {
        Write-Log "ServerManager module unavailable: $($_.Exception.Message)" -Tag "Warn"
        return $false
    }

    foreach ($featureName in $FeatureNames) {
        Write-Log "Installing Windows feature '$featureName' (online)" -Tag "Run"
        try {
            $params = @{
                Name                = $featureName
                ErrorAction         = "Stop"
                WarningAction       = "SilentlyContinue"
            }
            if ($IncludeManagementTools) {
                $params["IncludeManagementTools"] = $true
            }

            $result = Install-WindowsFeature @params
            if ($result.Success) {
                Write-Log "Feature '$featureName' installed (RestartNeeded=$($result.RestartNeeded))" -Tag "Ok"
                if ($result.RestartNeeded) {
                    $restartNeeded = $true
                }
            }
            else {
                Write-Log "Feature '$featureName' failed: ExitCode=$($result.ExitCode)" -Tag "Error"
            }
        }
        catch {
            Write-Log "Feature '$featureName' threw: $($_.Exception.Message)" -Tag "Error"
        }
    }

    return $restartNeeded
}

function Install-PendingCapabilities {
    param(
        [string[]]$CapabilityNames,
        [string]$Label = "capability"
    )

    if ($null -eq $CapabilityNames -or $CapabilityNames.Count -eq 0) {
        Write-Log "No pending $Label to install online" -Tag "Info"
        return $false
    }

    $restartNeeded = $false
    foreach ($capabilityName in $CapabilityNames) {
        Write-Log "Installing $Label '$capabilityName' (online / Windows Update)" -Tag "Run"
        try {
            $existing = Get-WindowsCapability -Online -Name $capabilityName -ErrorAction Stop
            if ($existing.State -eq "Installed") {
                Write-Log "$Label '$capabilityName' already installed" -Tag "Get"
                continue
            }

            $result = Add-WindowsCapability -Online -Name $capabilityName -ErrorAction Stop
            if ($result.RestartNeeded) {
                $restartNeeded = $true
            }
            Write-Log "$Label '$capabilityName' installed" -Tag "Ok"
        }
        catch {
            Write-Log "$Label '$capabilityName' failed: $($_.Exception.Message)" -Tag "Error"
        }
    }

    return $restartNeeded
}

function Connect-GuestProvisionAzureArc {
    param(
        [object]$ArcConfig
    )

    if ($null -eq $ArcConfig -or -not [bool]$ArcConfig.enabled) {
        Write-Log "Azure Arc not enabled in manifest" -Tag "Info"
        return
    }

    $authMode = [string]$ArcConfig.authMode
    if ([string]::IsNullOrWhiteSpace($authMode)) {
        $authMode = "servicePrincipal"
    }

    if ($authMode -eq "hostContext") {
        Write-Log "Arc authMode is hostContext - the host onboards this machine" -Tag "Info"
        return
    }

    # Everything below reads the plaintext secret from arc-deploy.json - wrap it all
    # in one try/finally so the secret file is removed on every exit path (not
    # just a successful azcmagent connect). Early returns used to leave it behind
    # in cleartext under C:\Windows\Setup\Scripts\GuestProvision permanently.
    try {
        $subscriptionId = [string]$ArcConfig.subscriptionId
        $tenantId       = [string]$ArcConfig.tenantId
        $resourceGroup  = [string]$ArcConfig.resourceGroup
        $location       = [string]$ArcConfig.location
        $appId          = [string]$ArcConfig.servicePrincipalAppId

        if ([string]::IsNullOrWhiteSpace($subscriptionId) -or
            [string]::IsNullOrWhiteSpace($tenantId) -or
            [string]::IsNullOrWhiteSpace($resourceGroup) -or
            [string]::IsNullOrWhiteSpace($location)) {
            Write-Log "Arc landing zone incomplete in manifest - skipping connect" -Tag "Warn"
            return
        }

        $secret = $null
        if (Test-Path -LiteralPath $arcSecretPath) {
            try {
                $secretDoc = Get-Content -LiteralPath $arcSecretPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $secret = [string]$secretDoc.servicePrincipalSecret
                if ([string]::IsNullOrWhiteSpace($appId) -and -not [string]::IsNullOrWhiteSpace([string]$secretDoc.servicePrincipalAppId)) {
                    $appId = [string]$secretDoc.servicePrincipalAppId
                }
            }
            catch {
                Write-Log "Failed to read arc-deploy.json: $($_.Exception.Message)" -Tag "Warn"
            }
        }

        if ([string]::IsNullOrWhiteSpace($appId) -or [string]::IsNullOrWhiteSpace($secret)) {
            Write-Log "Service principal App ID or secret missing - cannot connect Arc from guest" -Tag "Error"
            return
        }

        $azcmagentPath = Join-Path -Path $env:ProgramFiles -ChildPath "AzureConnectedMachineAgent\azcmagent.exe"
        if (-not (Test-Path -LiteralPath $azcmagentPath)) {
            Write-Log "azcmagent.exe not found - downloading Connected Machine agent" -Tag "Run"
            try {
                $msiPath = Join-Path -Path $env:TEMP -ChildPath "AzureConnectedMachineAgent.msi"
                $uri = "https://aka.ms/AzureConnectedMachineAgent"
                # Prefer curl.exe: Windows PowerShell 5.1 Invoke-WebRequest is extremely slow
                # on large binaries because of progress-bar overhead. curl is in-box on Server 2025.
                if (Get-Command -Name curl.exe -ErrorAction SilentlyContinue) {
                    Write-Log "Downloading agent via curl.exe" -Tag "Run"
                    & curl.exe -fSL --retry 3 --retry-delay 2 --connect-timeout 30 -o $msiPath $uri
                    if ($LASTEXITCODE -ne 0) {
                        throw "curl.exe exited with code $LASTEXITCODE"
                    }
                }
                else {
                    Write-Log "curl.exe unavailable - using Invoke-WebRequest" -Tag "Warn"
                    # The save-and-restore this used to do is gone: the script sets
                    # $ProgressPreference once at the top now, so IWR is already quiet -
                    # and quiet is what makes it fast enough to be worth calling at all.
                    Invoke-WebRequest -Uri $uri -OutFile $msiPath -UseBasicParsing -ErrorAction Stop
                }
                if (-not (Test-Path -LiteralPath $msiPath) -or ((Get-Item -LiteralPath $msiPath).Length -lt 1MB)) {
                    throw "Downloaded MSI is missing or too small: '$msiPath'"
                }
                $msiArgs = "/i `"$msiPath`" /qn /norestart"
                $proc = Start-Process -FilePath "msiexec.exe" -ArgumentList $msiArgs -Wait -PassThru
                if ($proc.ExitCode -ne 0 -and $proc.ExitCode -ne 3010) {
                    throw "msiexec exited with code $($proc.ExitCode)"
                }
                Write-Log "Connected Machine agent installed" -Tag "Ok"
            }
            catch {
                Write-Log "Failed to install Connected Machine agent: $($_.Exception.Message)" -Tag "Error"
                return
            }
        }
        else {
            Write-Log "Using preinstalled azcmagent at '$azcmagentPath'" -Tag "Get"
        }

        if (-not (Test-Path -LiteralPath $azcmagentPath)) {
            Write-Log "azcmagent.exe still missing after install attempt" -Tag "Error"
            return
        }

        # The secret goes in a FILE, not on the command line. Microsoft says so in the
        # azcmagent reference - "to avoid exposing the secret in any console logs" - and
        # a command line is readable by any process that can see this one while the
        # connect runs, which on a machine still being provisioned is not a short
        # window. --config takes JSON whose keys are the flag names without the dashes.
        #
        # It is written next to arc-deploy.json and removed by the same finally block,
        # so the file that carries the secret and the file that replaces it have
        # exactly one cleanup path between them.
        $connectConfig = [ordered]@{
            "service-principal-id"     = $appId
            "service-principal-secret" = $secret
            "tenant-id"                = $tenantId
            "subscription-id"          = $subscriptionId
            "resource-group"           = $resourceGroup
            "location"                 = $location
        }
        try {
            # WriteAllText with an explicit BOM-less encoder, NOT Set-Content -Encoding
            # UTF8. On Windows PowerShell 5.1 that switch means "UTF-8 WITH a byte order
            # mark", and azcmagent is a Go program: encoding/json refuses a leading BOM
            # and the agent reports it as AZCM0019, "the path to the configuration file
            # is incorrect" - which sends you looking at the path, where nothing is
            # wrong. PowerShell 7 writes no BOM for the same switch, so this cannot be
            # reproduced anywhere but the guest.
            $json = $connectConfig | ConvertTo-Json -Compress
            [System.IO.File]::WriteAllText($arcConnectConfigPath, $json, (New-Object System.Text.UTF8Encoding($false)))
            # SYSTEM and Administrators only, with inheritance broken. icacls rather
            # than a constructed FileSecurity: a new FileSecurity object carries no
            # owner, which Set-Acl can refuse outright - and icacls is what this script
            # already uses to lock down the sealed domain-join credential, so there is
            # one idiom for "this file holds a secret" rather than two.
            & icacls.exe $arcConnectConfigPath /inheritance:r /grant:r "SYSTEM:F" "BUILTIN\Administrators:F" | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "icacls exited with $LASTEXITCODE" }
        }
        catch {
            Write-Log "Could not write the azcmagent config: $($_.Exception.Message)" -Tag "Error"
            return
        }

        # Proof the thing exists before blaming the agent for not finding it.
        if (-not (Test-Path -LiteralPath $arcConnectConfigPath)) {
            Write-Log "azcmagent config missing at '$arcConnectConfigPath'" -Tag "Error"
            return
        }
        $configBytes = (Get-Item -LiteralPath $arcConnectConfigPath).Length
        Write-Log "azcmagent config written ($configBytes bytes)" -Tag "Debug"

        $connectArgs = @("connect", "--config", $arcConnectConfigPath)

        # Exit 42 ("Failed to Create Resource") is most often RBAC role-assignment
        # or resource-provider-registration propagation delay - inherently racy
        # against a VM that boots and connects immediately. Retry with backoff
        # before giving up; arc-deploy.json is only deleted once (in the finally
        # below) after the last attempt, success or not.
        $maxAttempts = 3
        $backoffSeconds = @(60, 120)
        $connected = $false

        for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
            Write-Log "Connecting machine to Azure Arc (resource group '$resourceGroup', location '$location') - attempt $attempt/$maxAttempts" -Tag "Run"
            try {
                $output = & $azcmagentPath @connectArgs 2>&1
                $exitCode = $LASTEXITCODE
                if ($exitCode -eq 0) {
                    foreach ($line in @($output)) { Write-Log "azcmagent: $line" -Tag "Debug" }
                    Write-Log "Azure Arc connected (attempt $attempt/$maxAttempts)" -Tag "Ok"
                    $connected = $true
                    break
                }
                Write-Log "Azure Arc connect failed (exit $exitCode, attempt $attempt/$maxAttempts)" -Tag "Warn"
                # At Warn, not Debug. $logDebug is off by default, so a failed connect
                # used to record the exit code and throw away the only sentence that
                # said WHY - which is exactly the run you are reading the log for.
                foreach ($line in @($output)) {
                    if (-not [string]::IsNullOrWhiteSpace([string]$line)) { Write-Log "azcmagent: $line" -Tag "Warn" }
                }
            }
            catch {
                Write-Log "Azure Arc connect threw: $($_.Exception.Message) (attempt $attempt/$maxAttempts)" -Tag "Warn"
            }

            if ($attempt -lt $maxAttempts) {
                $delay = $backoffSeconds[$attempt - 1]
                Write-Log "Retrying Azure Arc connect in ${delay}s" -Tag "Warn"
                Start-Sleep -Seconds $delay
            }
        }

        if (-not $connected) {
            Write-Log "Azure Arc connect did not succeed after $maxAttempts attempt(s)" -Tag "Error"
        }

        # Azure benefits (Windows Server Management enabled by Azure Arc) and Hotpatch: the
        # Software Assurance attestation and the Hotpatch enrolment are one PUT on the
        # machine's licenseProfile, as the same principal while its secret is still in
        # memory. It needs licenseProfiles/write, which the Onboarding role does not carry -
        # the README has the custom role. Windows Server only (ProductType 1 is a client),
        # and never fatal.
        $os = Get-CimInstance -ClassName Win32_OperatingSystem
        $attest = [bool]$ArcConfig.softwareAssurance -and $os.ProductType -ne 1
        # Hotpatch through Arc is Windows Server 2025 Standard and Datacenter (Azure Edition
        # has it without Arc), and Azure wants VBS running - a gold baked "Hotpatch ready".
        $enrol = $false
        if ([bool]$ArcConfig.hotpatch -and $os.ProductType -ne 1 -and [int]$os.BuildNumber -ge 26100 -and $os.Caption -notmatch 'Azure Edition') {
            $vbs = 0
            try { $vbs = [int](Get-CimInstance -Namespace "root\Microsoft\Windows\DeviceGuard" -ClassName Win32_DeviceGuard -ErrorAction Stop).VirtualizationBasedSecurityStatus } catch { }
            if ($vbs -eq 2) { $enrol = $true }
            else {
                $state.arc.hotpatch = "skipped"
                Write-Log "Hotpatch: VBS is not running, so the VM is not enrolled - bake the gold with 'Hotpatch ready' (the VM needs Secure Boot), or run toolbox\Enable-HotpatchReady.ps1 and enable Hotpatch in Azure" -Tag "Warn"
            }
        }
        if ($connected -and ($attest -or $enrol)) {
            try {
                [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
                $token = (Invoke-RestMethod -Method Post -Uri "https://login.microsoftonline.com/$tenantId/oauth2/v2.0/token" -Body @{
                        grant_type    = "client_credentials"
                        client_id     = $appId
                        client_secret = $secret
                        scope         = "https://management.azure.com/.default"
                    } -ErrorAction Stop).access_token
                $uri = "https://management.azure.com/subscriptions/$subscriptionId/resourceGroups/$resourceGroup" +
                    "/providers/Microsoft.HybridCompute/machines/$env:COMPUTERNAME/licenseProfiles/default?api-version=2023-10-03-preview"
                # PUT replaces the profile, so both parts travel together. A PUT takes
                # "Enabled" - "Enable" is the PATCH spelling.
                $properties = @{}
                if ($attest) { $properties.softwareAssurance = @{ softwareAssuranceCustomer = $true } }
                if ($enrol) {
                    $properties.productProfile = @{
                        productType     = "WindowsServer"
                        productFeatures = @(@{ name = "Hotpatch"; subscriptionStatus = "Enabled" })
                    }
                }
                $body = @{ location = $location; properties = $properties } | ConvertTo-Json -Depth 6
                # Seconds after the connect Azure can answer 500 (HCRP500) - the machine
                # resource is there but not settled. A 5xx is retried; a 4xx is an answer.
                for ($try = 1; ; $try++) {
                    try {
                        $null = Invoke-RestMethod -Method Put -Uri $uri -Headers @{ Authorization = "Bearer $token" } `
                            -ContentType "application/json" -Body $body -ErrorAction Stop
                        break
                    }
                    catch {
                        $status = 0
                        try { $status = [int]$_.Exception.Response.StatusCode } catch { }
                        if ($status -lt 500 -or $try -ge 4) { throw }
                        Write-Log "Azure benefits / Hotpatch: licence profile answered $status - retrying in $(30 * $try)s (attempt $try/4)" -Tag "Warn"
                        Start-Sleep -Seconds (30 * $try)
                    }
                }
                if ($attest) { $state.arc.softwareAssurance = "attested"; Write-Log "Azure benefits: Software Assurance attested" -Tag "Ok" }
                if ($enrol) { $state.arc.hotpatch = "enrolled"; Write-Log "Hotpatch: enrolled in Azure Arc" -Tag "Ok" }
            }
            catch {
                # ErrorDetails carries Azure's own sentence - a 403 names the missing action.
                if ($attest) { $state.arc.softwareAssurance = "failed" }
                if ($enrol) { $state.arc.hotpatch = "failed" }
                Write-Log "Azure benefits / Hotpatch: the licence profile was refused: $($_.Exception.Message) $($_.ErrorDetails.Message)" -Tag "Error"
            }
        }
    }
    finally {
        if (Test-Path -LiteralPath $arcConnectConfigPath) {
            Remove-Item -LiteralPath $arcConnectConfigPath -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $arcSecretPath) {
            Remove-Item -LiteralPath $arcSecretPath -Force -ErrorAction SilentlyContinue
            Write-Log "Removed injected arc-deploy.json" -Tag "Info"
        }
    }
}

function Get-WingetPath {
    # SYSTEM has no winget on its PATH: the App Installer package folder under WindowsApps
    # holds winget.exe - the newest one (as in Intune-WinGet's Get-WingetPath).
    $root = Join-Path -Path $env:ProgramW6432 -ChildPath "WindowsApps"
    foreach ($arch in @("x64", "arm64")) {
        $dirs = @(Get-ChildItem -Path $root -Directory -Filter "Microsoft.DesktopAppInstaller_*_${arch}__8wekyb3d8bbwe" -ErrorAction SilentlyContinue)
        $pick = $dirs | Sort-Object -Property @{ Expression = { try { [version](($_.Name -split '_')[1]) } catch { [version]"0.0" } } } -Descending | Select-Object -First 1
        if ($pick) {
            $exe = Join-Path -Path $pick.FullName -ChildPath "winget.exe"
            if (Test-Path -LiteralPath $exe) { return $exe }
        }
    }
    return $null
}

function Add-WingetDependencyPath {
    # winget.exe needs the VC++ UWP runtime and WinUI next to it; for SYSTEM those packages
    # are not on the PATH, so their newest x64 folders go in front of it for this process.
    $root = Join-Path -Path $env:ProgramW6432 -ChildPath "WindowsApps"
    $env:PATH = (@($env:PATH -split ';') | Where-Object { $_ -and $_ -notlike "$root\*" }) -join ';'
    foreach ($pattern in @("Microsoft.VCLibs.140.00.UWPDesktop_*_x64__8wekyb3d8bbwe", "Microsoft.UI.Xaml.2.*_x64__8wekyb3d8bbwe")) {
        $pick = Get-ChildItem -Path $root -Directory -Filter $pattern -ErrorAction SilentlyContinue |
            Sort-Object -Property @{ Expression = { try { [version](($_.Name -split '_')[1]) } catch { [version]"0.0" } } } -Descending | Select-Object -First 1
        if ($pick) {
            $env:PATH = "$($pick.FullName);$env:PATH"
        }
    }
}

function Invoke-Winget {
    param(
        [string]$Winget,
        [string]$Arguments,
        [string]$OutFile,
        [int]$TimeoutSeconds = 900
    )
    Add-WingetDependencyPath
    $p = Start-Process -FilePath $Winget -ArgumentList $Arguments -NoNewWindow -PassThru -RedirectStandardOutput $OutFile -RedirectStandardError "$OutFile.err"
    # Without the handle taken right away, ExitCode stays empty once the process is gone.
    $null = $p.Handle
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
        try { $p.Kill() } catch { }
        return -1
    }
    $p.WaitForExit()
    return $p.ExitCode
}

function Test-WingetInstalled {
    # Intune-WinGet's detection: winget list -e --id exits 0 when the package is installed
    # (-1978335212 when not). Returns the installed version, or $null.
    param(
        [string]$Winget,
        [string]$Id
    )
    Add-WingetDependencyPath
    $previous = [Console]::OutputEncoding
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new()
    try {
        $out = & $Winget list -e --id $Id --accept-source-agreements --disable-interactivity 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        [Console]::OutputEncoding = $previous
    }
    if ($code -ne 0) { return $null }
    $version = ""
    # The token after the id is the version: winget pads its columns with as little as one
    # space, so the id is found as a word of its own, not by column gaps.
    foreach ($line in @($out | ForEach-Object { [string]$_ })) {
        $words = @(($line -split '\r')[-1].Trim() -split '\s+')
        for ($i = 0; $i -lt $words.Count - 1; $i++) {
            if ($words[$i] -ieq $Id) { $version = $words[$i + 1]; break }
        }
        if ($version) { break }
    }
    return $version
}

function Install-WingetApplications {
    # The VM card's Applications: machine-wide from the winget source, always the newest
    # version. Never fatal - a failed app is reported and the VM still comes up. Exit codes
    # as Intune-WinGet's Get-WingetExitCodeInfo sorts them.
    param(
        [object[]]$Apps
    )
    $results = @()
    if (-not $Apps -or $Apps.Count -eq 0) { return , $results }

    $winget = Get-WingetPath
    if (-not $winget) {
        Write-Log "WinGet is not on this VM - no application installed" -Tag "Warn"
        foreach ($a in $Apps) { $results += @{ id = [string]$a.id; success = $false; exitCode = $null; version = ""; message = "WinGet is not on this VM" } }
        return , $results
    }
    Add-WingetDependencyPath
    Write-Log "WinGet: $winget" -Tag "Get"

    $outDir = Join-Path -Path $logFileDirectory -ChildPath "winget"
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    $code = Invoke-Winget -Winget $winget -Arguments "source update --name winget --disable-interactivity" -OutFile (Join-Path $outDir "source-update.log") -TimeoutSeconds 300
    Write-Log "WinGet source updated (exit $code)" -Tag "Run"

    $success   = @(0, -1978335135, -1978334963, -1978334962, -1978334965)
    $retryScope = @(-1978335216, -1978335212, -1978335217)
    $retryBusy = @(-1978334974, -1978335226, -1978335138)

    foreach ($a in $Apps) {
        $id = [string]$a.id
        if (-not $id) { continue }
        $over = [string]$a.override
        $base = "install -e --id $id --source winget --silent --disable-interactivity --skip-dependencies --accept-package-agreements --accept-source-agreements --force"
        if ($over) { $base += ' --override "' + ($over -replace '"', '\"') + '"' }
        $file = Join-Path $outDir (($id -replace '[^A-Za-z0-9._-]', '_') + ".log")

        Write-Log "Installing $id" -Tag "Run"
        $code = Invoke-Winget -Winget $winget -Arguments "$base --scope machine" -OutFile $file
        if ($retryScope -contains $code) {
            Write-Log "$id has no machine-scope installer here (exit $code) - once more without a scope" -Tag "Warn"
            $code = Invoke-Winget -Winget $winget -Arguments $base -OutFile $file
        }
        $tries = 0
        while (($retryBusy -contains $code) -and $tries -lt 5) {
            $tries++
            Write-Log "$id waits for another installer (exit $code), try $tries of 5" -Tag "Warn"
            Start-Sleep -Seconds 60
            $code = Invoke-Winget -Winget $winget -Arguments "$base --scope machine" -OutFile $file
        }

        # The verdict is the detection, not the exit code: installed is what winget list finds.
        $version = Test-WingetInstalled -Winget $winget -Id $id
        $ok = $null -ne $version
        if ($ok) {
            Write-Log "$id installed $version (exit $code)" -Tag "Ok"
        }
        else {
            Write-Log "$id was not installed (exit $code) - see $file" -Tag "Error"
        }
        $message = ""
        if (-not $ok) { $message = if ($code -eq -1) { "timed out" } elseif ($success -contains $code) { "winget reported success, but does not list it" } else { "exit $code" } }
        $results += @{ id = $id; success = $ok; exitCode = $code; version = $version; message = $message }
    }
    return , $results
}

function Register-DeferredDomainJoin {
    param(
        [object]$JoinConfig
    )

    # domainJoin.mode = "deferred": the unattend did not join. The host dropped the join
    # credential next to this script as plaintext domain-join.json. Seal it with DPAPI in
    # LocalMachine scope (only SYSTEM / local admins on this very machine can open it),
    # wipe the plaintext, and register the task that joins once Setup has let go of the
    # machine. DomainJoin.ps1 wipes the sealed file, itself and the task on every outcome.
    if ($null -eq $JoinConfig -or -not [bool]$JoinConfig.enabled) {
        Write-Log "Domain join not in manifest" -Tag "Info"
        return $null
    }
    if ([string]$JoinConfig.mode -ne "deferred") {
        Write-Log "Domain join mode is '$([string]$JoinConfig.mode)' - the unattend already joined" -Tag "Info"
        return $null
    }

    $plainPath  = Join-Path -Path $PSScriptRoot -ChildPath "domain-join.json"
    $sealedPath = Join-Path -Path $PSScriptRoot -ChildPath "domain-join.bin"
    $scriptPath = Join-Path -Path $PSScriptRoot -ChildPath "DomainJoin.ps1"
    $taskName   = "VmDeploy-DomainJoin"
    $outcome    = @{ mode = "deferred"; taskRegistered = $false; domain = [string]$JoinConfig.domain; ouPath = [string]$JoinConfig.ouPath }

    try {
        if (-not (Test-Path -LiteralPath $plainPath)) {
            throw "Join credential '$plainPath' is missing"
        }
        if (-not (Test-Path -LiteralPath $scriptPath)) {
            throw "Join script '$scriptPath' is missing"
        }

        Add-Type -AssemblyName System.Security
        $plainBytes = [System.IO.File]::ReadAllBytes($plainPath)
        $sealed = [System.Security.Cryptography.ProtectedData]::Protect(
            $plainBytes, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
        [Array]::Clear($plainBytes, 0, $plainBytes.Length)
        [System.IO.File]::WriteAllBytes($sealedPath, $sealed)
        & icacls.exe $sealedPath /inheritance:r /grant:r "SYSTEM:F" "BUILTIN\Administrators:F" | Out-Null
        Write-Log "Sealed join credential with DPAPI (LocalMachine)" -Tag "Ok"

        $powershell = Join-Path -Path $env:SystemRoot -ChildPath "System32\WindowsPowerShell\v1.0\powershell.exe"
        $action = New-ScheduledTaskAction -Execute $powershell `
            -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$scriptPath`""
        $principal = New-ScheduledTaskPrincipal -UserId "NT AUTHORITY\SYSTEM" -LogonType ServiceAccount -RunLevel Highest
        # Two triggers: the one-shot fires on this very boot a few minutes after Setup has
        # finished (SetupComplete must never reboot), the startup trigger covers a machine
        # that rebooted first for pending features. The script is idempotent either way.
        $soon = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5)
        $boot = New-ScheduledTaskTrigger -AtStartup
        $boot.Delay = "PT1M"
        # No RestartCount: retries live inside DomainJoin.ps1 so its wipe always runs last.
        $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable `
            -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
            -ExecutionTimeLimit (New-TimeSpan -Minutes 45) -MultipleInstances IgnoreNew

        Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal `
            -Trigger @($soon, $boot) -Settings $settings -Force -ErrorAction Stop | Out-Null
        $outcome.taskRegistered = $true
        Write-Log "Registered task '$taskName' (SYSTEM, fires in 5 min or at next startup)" -Tag "Ok"
    }
    catch {
        Write-Log "Deferred domain join setup failed: $($_.Exception.Message)" -Tag "Error"
        # Nothing may stay behind that could open the credential later.
        if (Test-Path -LiteralPath $sealedPath) {
            Remove-Item -LiteralPath $sealedPath -Force -ErrorAction SilentlyContinue
        }
        throw
    }
    finally {
        if (Test-Path -LiteralPath $plainPath) {
            try {
                $length = (Get-Item -LiteralPath $plainPath).Length
                if ($length -gt 0) { [System.IO.File]::WriteAllBytes($plainPath, (New-Object byte[] $length)) }
            }
            catch { }
            Remove-Item -LiteralPath $plainPath -Force -ErrorAction SilentlyContinue
            Write-Log "Removed plaintext domain-join.json" -Tag "Info"
        }
    }

    return $outcome
}

# ---------------------------[ Script Start ]---------------------------
Write-Log "==================== Start ====================" -Tag "Start"
Write-Log "$env:COMPUTERNAME | $env:USERNAME | $applicationName" -Tag "Info"

$exitCode = 0
$restartNeeded = $false
$state = @{
    computerName       = $env:COMPUTERNAME
    startedUtc         = (Get-Date).ToUniversalTime().ToString("o")
    featuresOnline     = @()
    rsatOnline         = @()
    capabilitiesOnline = @()
    dataDisks          = @()
    networkAdapters    = @()
    arc                = @{ attempted = $false; authMode = $null }
    domainJoin         = $null
    wingetApps         = @()
    passwordNeverExpires = @()
    completedUtc       = $null
    restartNeeded      = $false
    success            = $false
}

try {
    $manifest = Get-GuestProvisionManifest
    Write-Log "Loaded manifest from '$manifestPath'" -Tag "Get"

    $pendingFeatures = @()
    if ($manifest.pendingWindowsFeatures) {
        $pendingFeatures = @($manifest.pendingWindowsFeatures | ForEach-Object { [string]$_ } | Where-Object { $_ -ne "" })
    }

    $pendingRsat = @()
    if ($manifest.pendingRsatCapabilities) {
        $pendingRsat = @($manifest.pendingRsatCapabilities | ForEach-Object { [string]$_ } | Where-Object { $_ -ne "" })
    }

    # Non-RSAT capabilities (currently Server Core App Compatibility FOD) that could
    # not be added offline because no Features on Demand source was available.
    $pendingCapabilities = @()
    if ($manifest.pendingCapabilities) {
        $pendingCapabilities = @($manifest.pendingCapabilities | ForEach-Object { [string]$_ } | Where-Object { $_ -ne "" })
    }

    $includeManagementTools = $true
    if ($null -ne $manifest.includeManagementTools) {
        $includeManagementTools = [bool]$manifest.includeManagementTools
    }

    $dataDiskJobs = @()
    if ($manifest.dataDisks) {
        $dataDiskJobs = @($manifest.dataDisks | Where-Object { $null -ne $_ })
    }

    # Shared VHD Set disks attached to this VM. Never formatted here - only counted, so
    # the matcher knows it must not fall back to guessing by size.
    $sharedDiskCount = 0
    if ($null -ne $manifest.sharedDiskCount) {
        $sharedDiskCount = [int]$manifest.sharedDiskCount
    }

    $nicPlan = @()
    if ($manifest.networkAdapters) {
        $nicPlan = @($manifest.networkAdapters | Where-Object { $null -ne $_ })
    }

    $state.featuresOnline     = $pendingFeatures
    $state.rsatOnline         = $pendingRsat
    $state.capabilitiesOnline = $pendingCapabilities

    # Adapter names before anything else: it is the cheapest step here and the one whose
    # result is read back the most, so a failure further down still leaves usable names.
    $state.networkAdapters = @(Rename-GuestNetworkAdapters -Plan $nicPlan)

    # Data volumes first: a role installed below may be pointed at one of these drives,
    # and formatting needs nothing else to be in place.
    $state.dataDisks = @(Initialize-GuestDataDisks -DiskJobs $dataDiskJobs -SharedDiskCount $sharedDiskCount)

    # Server Core App Compatibility FOD must land before Windows Features/Roles - it is a
    # Core-only capability, never present alongside RSAT (client-only), but roles installed
    # on Core can depend on it already being present.
    if (Install-PendingCapabilities -CapabilityNames $pendingCapabilities -Label "Windows capability") {
        $restartNeeded = $true
    }

    if (Install-PendingWindowsFeatures -FeatureNames $pendingFeatures -IncludeManagementTools:$includeManagementTools) {
        $restartNeeded = $true
    }

    if (Install-PendingCapabilities -CapabilityNames $pendingRsat -Label "RSAT capability") {
        $restartNeeded = $true
    }

    if ($manifest.azureArc) {
        $state.arc.attempted = [bool]$manifest.azureArc.enabled
        $state.arc.authMode  = [string]$manifest.azureArc.authMode
        Connect-GuestProvisionAzureArc -ArcConfig $manifest.azureArc
    }

    # Applications from WinGet before the join task is registered: the task restarts the
    # VM five minutes after it is in place, and an installer must not be cut off by it.
    if ($manifest.wingetApps) {
        try { $state.wingetApps = Install-WingetApplications -Apps @($manifest.wingetApps) }
        catch { Write-Log "WinGet applications: $($_.Exception.Message)" -Tag "Error" }
    }

    # Password never expires: the provisioned local admin and the built-in Administrator
    # (by RID - it may be renamed). The answer file cannot set this on either.
    if ([bool]$manifest.passwordNeverExpires) {
        try {
            $state.passwordNeverExpires = @(Get-LocalUser | Where-Object {
                    $_.Name -eq [string]$manifest.localUserName -or $_.SID.Value -like 'S-1-5-21-*-500'
                } | ForEach-Object {
                    Set-LocalUser -SID $_.SID -PasswordNeverExpires $true -ErrorAction Stop
                    $_.Name
                })
            Write-Log "Password never expires: $($state.passwordNeverExpires -join ', ')" -Tag "Info"
        }
        catch { Write-Log "Password never expires: $($_.Exception.Message)" -Tag "Error" }
    }

    # Last: everything above must be finished before the join task can fire, because the
    # boot after the join is the one where domain policy lands on this machine.
    if ($manifest.domainJoin) {
        $state.domainJoin = Register-DeferredDomainJoin -JoinConfig $manifest.domainJoin
    }

    $state.restartNeeded = $restartNeeded
    $state.success       = $true
    $state.completedUtc  = (Get-Date).ToUniversalTime().ToString("o")
    Save-GuestProvisionState -State $state
    Write-Log "Wrote state to '$stateFilePath'" -Tag "Ok"

    if ($restartNeeded) {
        Write-Log "Restart required to finish the feature installation" -Tag "Warn"
    }

    # Only after a success. A failed run keeps script and manifest, so it can be run
    # again by hand once the cause is fixed; the log and state.json say what failed.
    $joinPending = ($null -ne $state.domainJoin -and [bool]$state.domainJoin.taskRegistered)
    Remove-GuestProvisionFootprint -KeepJoinFiles:$joinPending
}
catch {
    $exitCode = 1
    $state.success = $false
    $state.completedUtc = (Get-Date).ToUniversalTime().ToString("o")
    try { Save-GuestProvisionState -State $state } catch { }
    Write-Log "Guest provision failed: $($_.Exception.Message)" -Tag "Error"
    Write-Log "Left '$PSScriptRoot' in place - run GuestProvision.ps1 again once the cause is fixed" -Tag "Info"
}

Complete-Script -ExitCode $exitCode
