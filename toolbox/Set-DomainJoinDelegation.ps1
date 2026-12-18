#Requires -Version 5.1
#Requires -Modules ActiveDirectory

<#
.SYNOPSIS
    Lets an existing account join computers to the domain in the OUs you name.

.DESCRIPTION
    Grants the same rights the toolkit's "Domain join account" step grants, without the
    toolkit's config files. The account must exist already - nothing is created.

    The script asks three things:
      1. The account: sAMAccountName or UPN of a user, service account or group.
      2. Whether to delegate on the default computer container (CN=Computers, unless
         redircmp moved it) - where a join that names no OU lands.
      3. The OU(s): distinguished name, one per line, empty line to finish.
         Example: OU=Servers,OU=Tier 1,DC=corp,DC=example,DC=com
         A container such as CN=Computers,DC=corp,DC=example,DC=com works too.

    Granted on each OU, sub-OUs included:
      - Create and delete computer objects
      - On computer objects: reset password, validated write to servicePrincipalName and
        dNSHostName, read/write account restrictions, allowed to authenticate

    Permissions are only added. Nothing is removed, also not for this account, and an
    entry that is already there is left alone - safe to re-run.

    Run it as a Domain Admin, or as someone who may change permissions on those OUs.
    Use -WhatIf to see what would change.

.PARAMETER domainName
    FQDN of the domain. Defaults to the computer's domain.

.PARAMETER account
    sAMAccountName or UPN of the account or group, without being asked.

.PARAMETER targetOu
    Distinguished name(s) of the OU(s), without being asked.

.EXAMPLE
    .\Set-DomainJoinDelegation.ps1

.EXAMPLE
    .\Set-DomainJoinDelegation.ps1 -WhatIf

.EXAMPLE
    .\Set-DomainJoinDelegation.ps1 -account "svc.join.t1" -targetOu "OU=Servers,OU=Tier 1,DC=corp,DC=example,DC=com"

.NOTES
    Joining over a computer account that someone else created is refused by Windows since
    the October 2022 join hardening (KB5020276), whatever is delegated here. Delete the old
    computer account first, or list the join account in the domain controller policy
    "Domain controller: Allow computer account re-use during domain join".
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $false)]
    [string]$domainName,

    [Parameter(Mandatory = $false)]
    [string]$account,

    [Parameter(Mandatory = $false)]
    [string[]]$targetOu
)

# ---------------------------[ Script Start Timestamp ]---------------------------
$scriptStartTime = Get-Date

# ---------------------------[ Script Name ]---------------------------
$scriptName      = "Set-DomainJoinDelegation"
$applicationName = $scriptName
$logFileName     = "Set-DomainJoinDelegation.log"

# ---------------------------[ Logging Setup ]---------------------------
$log           = $true
$logDebug      = $false
$logGet        = $true
$logRun        = $true
$enableLogFile = $true

$scriptRootPath = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
# Prefer repo-root .\logs (scripts\ is one level down); fall back to script folder.
$repoRootCandidate = Split-Path -Path $scriptRootPath -Parent
$logFileDirectory = if ($repoRootCandidate -and (Test-Path -LiteralPath (Join-Path $repoRootCandidate "pwsh"))) {
    Join-Path -Path $repoRootCandidate -ChildPath "logs"
}
else {
    Join-Path -Path $scriptRootPath -ChildPath "logs"
}
$logFile = Join-Path -Path $logFileDirectory -ChildPath $logFileName

if ($enableLogFile -and -not (Test-Path -Path $logFileDirectory)) {
    New-Item -ItemType Directory -Path $logFileDirectory -Force -WhatIf:$false | Out-Null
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
    # Lower case, five wide, so the message column starts in the same place on every line.
    $tagMap = @{
        "start" = "start"; "get" = "get"; "run" = "run"; "info" = "info"
        "warn" = "warn"; "warning" = "warn"
        "ok" = "o.k."; "success" = "o.k."
        "error" = "error"; "debug" = "debug"; "end" = "end"
    }

    $shown = $tagMap[$Tag.Trim().ToLowerInvariant()]
    if ([string]::IsNullOrWhiteSpace($shown)) { $shown = "error" }
    $rawTag = $shown.PadRight(5)

    $color = switch ($shown) {
        "start" { "Cyan" }
        "get"   { "Blue" }
        "run"   { "Magenta" }
        "info"  { "Yellow" }
        "warn"  { "DarkYellow" }
        "o.k."  { "Green" }
        "error" { "Red" }
        "debug" { "DarkGray" }
        "end"   { "Cyan" }
        default { "White" }
    }

    $logMessage = "$timestamp [ $rawTag ] $Message"

    if ($enableLogFile) {
        try {
            # -WhatIf:$false - a dry run still gets its log file.
            Add-Content -Path $logFile -Value $logMessage -Encoding UTF8 -WhatIf:$false
        }
        catch {
            # Logging must never block script execution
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

    exit $ExitCode
}

# ---------------------------[ Counters ]---------------------------
$script:changeCount  = 0
$script:warningCount = 0
$script:errorCount   = 0

function Write-Warn {
    param([string]$Message)
    $script:warningCount++
    Write-Log $Message -Tag "Warn"
}

function Write-Fail {
    param([string]$Message)
    $script:errorCount++
    Write-Log $Message -Tag "Error"
}

# ---------------------------[ Account and OU lookup ]---------------------------
function Resolve-JoinAccount {
    <# sAMAccountName or UPN -> Name + SID, or $null. A gMSA is found with or without its "$". #>
    param(
        [string]$server,
        [string]$name
    )

    $clean = ([string]$name).Trim()
    if (-not $clean) { return $null }
    foreach ($candidate in @($clean, "$clean`$")) {
        $escaped = $candidate.Replace("'", "''")
        $found = @(Get-ADObject -Server $server -Filter "samAccountName -eq '$escaped' -or userPrincipalName -eq '$escaped'" -Properties objectSid, samAccountName)
        if ($found.Count -eq 1 -and $found[0].objectSid) {
            return [pscustomobject]@{
                Name = [string]$found[0].samAccountName
                Sid  = [string]$found[0].objectSid.Value
            }
        }
    }
    return $null
}

function Resolve-TargetOu {
    <# Distinguished name -> the OU or container as the directory spells it, or $null. #>
    param(
        [string]$server,
        [string]$dn
    )

    $clean = ([string]$dn).Trim().Trim('"')
    if (-not $clean) { return $null }
    try {
        $found = Get-ADObject -Server $server -Identity $clean -ErrorAction Stop
    }
    catch {
        return $null
    }
    if ($found.ObjectClass -notin @("organizationalUnit", "container")) { return $null }
    return [string]$found.DistinguishedName
}

# ---------------------------[ Permissions ]---------------------------
function Get-JoinRules {
    <# The six entries of the toolkit's domain join step, each with a name for the log. #>
    param([System.Security.Principal.SecurityIdentifier]$sid)

    $rights      = [System.DirectoryServices.ActiveDirectoryRights]
    $allow       = [System.Security.AccessControl.AccessControlType]::Allow
    $all         = [System.DirectoryServices.ActiveDirectorySecurityInheritance]::All
    $descendents = [System.DirectoryServices.ActiveDirectorySecurityInheritance]::Descendents
    $computer    = [Guid]"bf967a86-0de6-11d0-a285-00aa003049e2"

    $onComputers = @(
        @{ Label = "reset password";                 Rights = $rights::ExtendedRight;                          Guid = "00299570-246d-11d0-a768-00aa006e0529" }
        @{ Label = "write servicePrincipalName";     Rights = $rights::Self;                                   Guid = "f3a64788-5306-11d1-a9c5-0000f80367c1" }
        @{ Label = "write dNSHostName";              Rights = $rights::Self;                                   Guid = "72e39547-7b18-11d1-adef-00c04fd8d5cd" }
        @{ Label = "read/write account restrictions"; Rights = ($rights::ReadProperty -bor $rights::WriteProperty); Guid = "4c164200-20c0-11d0-a768-00aa006e0529" }
        @{ Label = "allowed to authenticate";        Rights = $rights::ExtendedRight;                          Guid = "68b1d179-0d15-4d4f-ab71-46152e79a7bc" }
    )

    [pscustomobject]@{
        Label = "create/delete computer objects"
        Rule  = New-Object System.DirectoryServices.ActiveDirectoryAccessRule(
            $sid, ($rights::CreateChild -bor $rights::DeleteChild), $allow, $computer, $all)
    }
    foreach ($entry in $onComputers) {
        [pscustomobject]@{
            Label = $entry.Label
            Rule  = New-Object System.DirectoryServices.ActiveDirectoryAccessRule(
                $sid, $entry.Rights, $allow, ([Guid]$entry.Guid), $descendents, $computer)
        }
    }
}

function Test-RulePresent {
    <# True when an existing entry already grants everything the wanted one does. #>
    param(
        [object[]]$existing,
        [object]$wanted
    )

    return @($existing | Where-Object {
            $_.IdentityReference.Value -eq $wanted.IdentityReference.Value -and
            $_.AccessControlType -eq $wanted.AccessControlType -and
            ($_.ActiveDirectoryRights -band $wanted.ActiveDirectoryRights) -eq $wanted.ActiveDirectoryRights -and
            $_.ObjectType -eq $wanted.ObjectType -and
            $_.InheritedObjectType -eq $wanted.InheritedObjectType -and
            $_.InheritanceType -eq $wanted.InheritanceType
        }).Count -gt 0
}

function Grant-JoinRights {
    param(
        [string]$server,
        [string]$ouDn,
        [object]$account
    )

    $sid = New-Object System.Security.Principal.SecurityIdentifier($account.Sid)
    # "/" separates path parts in an ADSI path.
    $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$server/$($ouDn.Replace('/', '\/'))")
    # Bind now: a failed bind otherwise shows up as "SecurityMasks cannot be found", not as its cause.
    $entry.psbase.RefreshCache()
    $entry.psbase.Options.SecurityMasks = [System.DirectoryServices.SecurityMasks]::Dacl
    $security = $entry.psbase.ObjectSecurity
    $existing = @($security.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))

    $missing = @(Get-JoinRules -sid $sid | Where-Object { -not (Test-RulePresent -existing $existing -wanted $_.Rule) })
    if ($missing.Count -eq 0) {
        Write-Log "'$($account.Name)' already has every join right on $ouDn" -Tag "Success"
        return
    }

    $labels = @($missing | ForEach-Object { $_.Label }) -join ", "
    if (-not $PSCmdlet.ShouldProcess($ouDn, "Grant '$($account.Name)': $labels")) {
        Write-Log "Would grant '$($account.Name)' on ${ouDn}: $labels" -Tag "Info"
        return
    }
    Write-Log "Granting '$($account.Name)' on ${ouDn}: $labels" -Tag "Run"
    foreach ($item in $missing) { $security.AddAccessRule($item.Rule) }
    $entry.CommitChanges()
    $script:changeCount += $missing.Count
    Write-Log "'$($account.Name)' may now join computers in $ouDn" -Tag "Success"
}

# ---------------------------[ Script Start ]---------------------------
Write-Log "==================== Start ====================" -Tag "Start"
Write-Log "$env:COMPUTERNAME | $env:USERNAME | $applicationName" -Tag "Info"

try {
    if ([string]::IsNullOrWhiteSpace($domainName)) {
        try {
            $domainName = [System.DirectoryServices.ActiveDirectory.Domain]::GetCurrentDomain().Name
        }
        catch {
            Write-Log "Could not resolve current AD domain. Pass -domainName explicitly. $($_.Exception.Message)" -Tag "Error"
            Complete-Script -ExitCode 1
        }
    }

    $domain = Get-ADDomain -Server $domainName -ErrorAction Stop
    # One DC for every read and write, so a check never races replication of its own change.
    $server = [string]$domain.PDCEmulator

    Write-Log "Domain=$($domain.DNSRoot)" -Tag "Info"
    Write-Log "Server=$server" -Tag "Info"
    if ($WhatIfPreference) { Write-Log "WhatIf - nothing will be changed" -Tag "Info" }

    # --- 1. Account ---
    $resolved = $null
    if ($account) {
        $resolved = Resolve-JoinAccount -server $server -name $account
        if (-not $resolved) {
            Write-Log "Account '$account' not found, or the name matches more than one object" -Tag "Error"
            Complete-Script -ExitCode 1
        }
    }
    else {
        Write-Host ""
        Write-Host "Which account may join computers to the domain?"
        Write-Host "  sAMAccountName or UPN of a user, service account or group."
        while (-not $resolved) {
            $answer = Read-Host "Account"
            $resolved = Resolve-JoinAccount -server $server -name $answer
            if (-not $resolved) { Write-Host "  Not found: $answer" -ForegroundColor Red }
        }
    }
    Write-Log "Account=$($resolved.Name) ($($resolved.Sid))" -Tag "Get"

    # --- 2. OUs ---
    $ous = @()
    if ($targetOu) {
        foreach ($dn in $targetOu) {
            $found = Resolve-TargetOu -server $server -dn $dn
            if (-not $found) {
                Write-Log "'$dn' is not an OU or container in $($domain.DNSRoot)" -Tag "Error"
                Complete-Script -ExitCode 1
            }
            $ous += $found
        }
    }
    else {
        # Where a join without a named OU lands: CN=Computers, or wherever redircmp pointed it.
        $standard = [string]$domain.ComputersContainer
        Write-Host ""
        Write-Host "Joins that name no OU land in $standard"
        if ((Read-Host "Delegate there? [y/N]") -match '^\s*[yj]') { $ous += $standard }

        Write-Host ""
        Write-Host "In which OU(s)? Distinguished name, one per line, empty line to finish."
        Write-Host "  Example: OU=Servers,OU=Tier 1,$($domain.DistinguishedName)"
        while ($true) {
            $answer = Read-Host "OU"
            if ([string]::IsNullOrWhiteSpace($answer)) {
                if ($ous.Count -gt 0) { break }
                Write-Host "  At least one OU is needed." -ForegroundColor Red
                continue
            }
            $found = Resolve-TargetOu -server $server -dn $answer
            if ($found) { $ous += $found }
            else { Write-Host "  Not an OU or container: $answer" -ForegroundColor Red }
        }
    }
    $ous = @($ous | Select-Object -Unique)
    foreach ($ou in $ous) { Write-Log "OU=$ou" -Tag "Get" }

    # --- 3. Grant ---
    foreach ($ou in $ous) {
        try {
            Grant-JoinRights -server $server -ouDn $ou -account $resolved
        }
        catch {
            Write-Fail "Join rights on ${ou}: $($_.Exception.Message)"
        }
    }

    $quota = (Get-ADObject -Server $server -Identity $domain.DistinguishedName -Properties "ms-DS-MachineAccountQuota")."ms-DS-MachineAccountQuota"
    if ($quota -gt 0) {
        Write-Warn "ms-DS-MachineAccountQuota is $quota - every domain user can still join $quota computer(s) without this delegation. Set-DnsHardening.ps1 sets it to 0."
    }

    Write-Log "Summary: changes=$($script:changeCount) warnings=$($script:warningCount) errors=$($script:errorCount)" -Tag $(if ($script:errorCount) { "Error" } else { "Success" })
    Complete-Script -ExitCode $(if ($script:errorCount) { 1 } else { 0 })
}
catch {
    Write-Log "Unhandled error: $($_.Exception.Message)" -Tag "Error"
    if ($_.ScriptStackTrace) {
        Write-Log $_.ScriptStackTrace -Tag "Debug"
    }
    Complete-Script -ExitCode 1
}
