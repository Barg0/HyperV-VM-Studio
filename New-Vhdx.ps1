<#
.SYNOPSIS
    Builds Azure Local or Hyper-V ready Windows VHDX images (Server and Client).

.DESCRIPTION
    Applies a Windows image from a mounted ISO to a Gen 2 (UEFI) VHDX, generalizes
    it with sysprep via a temporary Hyper-V VM, then bakes locale, keyboard, GeoID,
    and time zone into the offline image, plus Remote Desktop and ICMP (ping)
    firewall rules (each independently toggleable via -EnableRdp/-EnablePing,
    default on), and a machine-wide policy suppressing - on Server editions only -
    Server Manager auto-launch at logon (-SuppressServerManagerAtLogon, default
    off) and - on Windows Server 2025 only - Virtualization-based Security, the
    prerequisite for Hotpatch (-HotpatchReady, default off), or
    - on client editions only - the Getting Started / Windows Welcome
    Experience screen (-SuppressWelcomeExperience, default off) and the first
    sign-in animation (-SuppressFirstSignInAnimation, default off), Windows
    Spotlight (-DisableSpotlight, default off) and web suggestions in the search
    box (-DisableSearchBoxSuggestions, default off). Client images
    keep Windows from turning BitLocker on by itself after OOBE
    (-PreventDeviceEncryption, default ON): a qualifying VM encrypts itself once OOBE
    finishes and arms for real at domain join, which pre-empts the policy that is
    supposed to make that call. Client images also take a VM power plan
    (-SetVmPowerPlan, default ON): High performance, display and sleep set to never,
    hibernation off - a lab VM has no battery to save and no screen to blank, and the
    hiberfil.sys it never uses costs the same gigabytes on every differencing disk.
    Client and Server images can also take a Microsoft Edge machine policy baseline
    (-ConfigureEdge, default off): Google as the default and only search engine, no
    first-run experience, no mini menu, a new tab page stripped of Microsoft content,
    background images and default top sites, and diagnostic data held to required only.

    A Windows 11 Pro index can also be built as an Enterprise multi-session gold
    (-MultiSessionImageIndexes) - its own build next to any plain golds, so one run
    can produce both a Pro and a multi-session gold from the same index. The edition
    change is applied offline with DISM /Set-Edition AFTER the
    image has been generalized, not before. A base edition such as Pro has nothing
    staged and syspreps cleanly; the edition packs are staged on that base edition,
    so the change is offered there and not on an image already raised to a higher
    edition. The staged work then completes during specialize on the deployed VM's
    first boot, where a restart costs nothing. Applying the edition first is what
    left the image owing Windows a restart that sysprep refuses to work around.
    DISM lists the edition as ServerRdsh or EnterpriseMultiSession depending on
    where you read it; both names mean the same SKU. The image is asked whether it
    can become one straight after apply, so a build that cannot stops before the
    temporary VM costs twenty minutes, and the gold's sidecar names it for what it
    ends up as (imageId w11-enterprise-ms) with the source index recorded beside it.

    A Windows Server 2025 Datacenter index can be built as a Datacenter: Azure
    Edition gold the same way (-AzureEditionImageIndexes): its own build next to
    any plain golds, edition changed offline after generalize. DISM lists that
    target as ServerTurbine (Desktop) / ServerTurbineCor (Core) - the SKU's
    internal name - and only Server 2025 media carries it, so the rows are
    offered for 2025 Datacenter indexes and nowhere else. The gold leaves as imageId
    ws2025-datacenter-az-<core|desktop> with the SKU's own AVMA key baked. Azure Edition is licensed for Azure and Azure Local, where
    Azure verification activates it and hotpatch is on by default; on plain
    Hyper-V the VM deactivates itself once it notices where it runs.

    The locale catalog (-Locale/-KeyboardLayout) comes from data\locales.json
    when present - the generated all-locales catalog, whose top-level "default" names the preselected
    locale - and falls back to the hand-verified 14-locale in-script catalog when
    the file is missing or invalid. -UiLanguage is always Auto - there is
    no language-pack source to satisfy anything else. A Hyper-V gold carries no
    boot-time scripts at all; an Azure Local gold carries the first-boot locale
    payload described below, which deletes itself once it has run.

    AzureLocal target: plain sysprep /generalize /oobe /shutdown, RDP and policies
    via offline registry after generalize, and Azure Local owns Panther\unattend.xml
    during provisioning. Locale, keyboard and time zone are NOT baked on this target:
    Azure Local provisions each VM from its own answer file (delivered on two DVDs at
    create time), whose International-Core settings run in specialize / oobeSystem and
    overwrite anything DISM wrote offline, and az stack-hci-vm create has no locale or
    time zone parameter. They are applied instead at the deployed VM's first boot by
    Windows\Setup\Scripts\SetupComplete.cmd, which runs as LOCAL SYSTEM after every
    configuration pass. See Write-AzureLocalLocalePayload.

    HyperV target: sysprep /generalize /oobe /mode:vm /shutdown (same-hypervisor
    VM generalize for faster first boot). Same offline bake. No deploy unattend
    is baked into the gold image - Build-Vms.ps1 injects Panther\unattend.xml
    per VM at provision time.

    The temporary VM a gold is baked in - bake-<hv|azl>-<buildId> (named like its working disk), the sysprep VM for Windows and
    the cloud-init bake VM for Linux - is created under '<Hyper-V default VM path>\bake'
    (e.g. D:\vms\bake) rather than the host default root, so it never sits beside
    real VMs. Both the VM and that folder are removed again when the run finishes,
    including on failure. Only the gold VHDX in -OutputDirectory (default .\golds)
    survives, and it is attached in place, never moved there.

    Gold naming: a gold is built as bake-<hv|azl>-<random build id>.vhdx and,
    once finished, renamed to <hv|azl>-<first 8 hex of its SHA-256>.vhdx with a
    '<name>.vhdx.json' sidecar beside it (schema 2): id, sha256, osFamily, imageId,
    displayName, build (Windows 10.0.26100.4061 / the distribution's version), language,
    locale, keyboard, time zone, vhdType, diskSizeGB, source media, createdUtc. The
    sidecar is how Build-Vms.ps1 finds and tells golds apart; a rebake gets a new hash
    and sits beside the older gold instead of overwriting it.

.NOTES
    Target shell : Windows PowerShell 5.1 and PowerShell 7
    Requires     : Administrator, Hyper-V role, DISM module
#>

[CmdletBinding()]
param (
    [Parameter(HelpMessage = "Drive letter of an already mounted Windows ISO, for example 'E:'. Optional when using the interactive menu or -IsoPath.")]
    [string]$IsoDrive,

    [Parameter(HelpMessage = "Path to a Windows ISO file. The script mounts it automatically. Optional when using the interactive menu.")]
    [string]$IsoPath,

    [Parameter(HelpMessage = "Folder that receives the generated VHDX files. Optional when using the interactive menu.")]
    [string]$OutputDirectory,

    [Parameter(HelpMessage = "Deployment target: HyperV (default) or AzureLocal.")]
    [ValidateSet("AzureLocal", "HyperV")]
    [string]$Target = "HyperV",

    [Parameter(HelpMessage = "install.wim / install.esd image indexes to build. Preferred over -Build.")]
    [ValidateRange(1, 99)]
    [int[]]$ImageIndexes,

    [Parameter(HelpMessage = "Legacy Server selection: Both, Core, or Gui. Used when -ImageIndexes is empty.")]
    [ValidateSet("Both", "Core", "Gui")]
    [string]$Build = "Both",

    [Parameter(HelpMessage = "Legacy install.wim index for Datacenter Core.")]
    [ValidateRange(1, 99)]
    [int]$CoreImageIndex,

    [Parameter(HelpMessage = "Legacy install.wim index for Datacenter Desktop Experience.")]
    [ValidateRange(1, 99)]
    [int]$GuiImageIndex,

    [Parameter(HelpMessage = "UI language. Always Auto (keeps the language of the source image) - there is no language-pack source to satisfy anything else.")]
    [ValidateSet("Auto")]
    [string]$UiLanguage = "Auto",

    [Parameter(HelpMessage = "Regional format (UserLocale / SystemLocale). Validated at runtime against the loaded locale catalog - locales.json next to this script when present, the in-script catalog otherwise. Empty takes the catalog's default.")]
    [string]$Locale = "",

    [Parameter(HelpMessage = "Keyboard input layout, as a locale tag from the same catalog as -Locale. Empty takes the catalog's default.")]
    [string]$KeyboardLayout = "",

    [Parameter(HelpMessage = "Time zone (DISM / tzutil ID) baked into the image.")]
    [ValidateNotNullOrEmpty()]
    [string]$TimeZone = "W. Europe Standard Time",

    [Parameter(HelpMessage = "Size in gigabytes. Of C: itself by default (see -VhdSizeIsVolume); a Linux gold's disk.")]
    [ValidateRange(20, 2048)]
    [int]$VhdSizeGB = 64,

    [Parameter(HelpMessage = "What -VhdSizeGB applies to on a Windows gold. On (default): C: only - the disk is larger by the EFI, Microsoft reserved and recovery partitions, so 64 means a C: that Explorer shows as 64 GB on a 66.3 GB disk. Off: the whole disk, and C: gets what the other partitions leave.")]
    [bool]$VhdSizeIsVolume = $true,

    [Parameter(HelpMessage = "VHDX type: Fixed (default) or Dynamic.")]
    [ValidateSet("Fixed", "Dynamic")]
    [string]$VhdType = "Fixed",

    [Parameter(HelpMessage = "Skip the sysprep generalize step. The resulting image is NOT release-ready.")]
    [switch]$SkipSysprep,

    [Parameter(HelpMessage = "Bake in Remote Desktop (enabled + firewall rules) offline. Default on.")]
    [bool]$EnableRdp = $true,

    [Parameter(HelpMessage = "Bake in inbound ICMP echo (ping) firewall rules offline. Default on.")]
    [bool]$EnablePing = $true,

    [Parameter(HelpMessage = "On Server editions, bake a machine-wide policy suppressing Server Manager auto-launch at logon. No effect on client images. Default off.")]
    [bool]$SuppressServerManagerAtLogon = $false,

    [Parameter(HelpMessage = "On Windows Server 2025, bake Virtualization-based Security on (Secure Boot required), the prerequisite for Hotpatch: VBS runs from the first boot of every VM made from the gold. No effect on other images. Default off.")]
    [bool]$HotpatchReady = $false,

    [Parameter(HelpMessage = "On client editions, bake the user policy suppressing the Getting Started / Windows Welcome Experience screen at logon into the Default user's profile. Enterprise and Education only - Pro ignores it. No effect on Server images. Default off.")]
    [bool]$SuppressWelcomeExperience = $false,

    [Parameter(HelpMessage = "On client editions, bake a machine-wide policy disabling the first sign-in animation ('Hi / We're getting things ready') so the first logon lands straight on the desktop. No effect on Server images. Default off.")]
    [bool]$SuppressFirstSignInAnimation = $false,

    [Parameter(HelpMessage = "On client editions, bake the user policy DisableWindowsSpotlightFeatures into the Default user's profile: no Spotlight lock screen images, tips, consumer suggestions or welcome experience. Enterprise and Education only - Pro ignores it. No effect on Server images. Default off.")]
    [bool]$DisableSpotlight = $false,

    [Parameter(HelpMessage = "On client editions, bake the policy DisableSearchBoxSuggestions: Start menu search shows local results only - no web results or suggestions. No effect on Server images. Default off.")]
    [bool]$DisableSearchBoxSuggestions = $false,

    [Parameter(HelpMessage = "Bake the BlockUserInputMethodsForSignIn policy (STIG WN12-CC-000048): pin the sign-in screen to the baked keyboard and stop per-user input methods (fr-FR etc.) from appearing there. Applies to client and server. Default off.")]
    [bool]$BlockSignInInputMethods = $false,

    [Parameter(HelpMessage = "Bake DisabledComponents 0x20 under Tcpip6\Parameters: Windows prefers IPv4 over IPv6 in its prefix policies, and IPv6 stays on - Microsoft's recommendation instead of turning IPv6 off. Applies to client and server. Default off.")]
    [bool]$PreferIPv4 = $false,

    [Parameter(HelpMessage = "Harden the gold per its CIS Stand-alone Benchmark: 0 off, 1 Level 1, 2 Level 1 and 2. Windows Server 2022, Windows Server 2025 and Windows 11 Pro / Enterprise / Education, HyperV target; other images are baked without. Applied in the sysprep VM before generalize and again on every VM Build-Vms.ps1 makes from the gold. For machines that are not domain members. Default 0.")]
    [ValidateSet(0, 1, 2)]
    [int]$CisLevel = 0,

    [Parameter(HelpMessage = "On client editions, bake PreventDeviceEncryption so Windows does not turn BitLocker on by itself after OOBE. No effect on Server images. Default on: encryption is expected to be armed by policy after deployment, not by the image on its own.")]
    [bool]$PreventDeviceEncryption = $true,

    [Parameter(HelpMessage = "Bake the Microsoft Edge machine policy baseline (Google as default search engine, no first-run experience, no mini menu, a cleared new tab page, required-only diagnostic data). Applies to client and server. Default off.")]
    [bool]$ConfigureEdge = $false,

    [Parameter(HelpMessage = "On client editions, bake the High performance power scheme with display and sleep set to never and hibernation off. No effect on Server images. Default on: the gold runs as a VM, where blanking a console and sleeping a machine nobody is sitting at only gets in the way.")]
    [bool]$SetVmPowerPlan = $true,

    [Parameter(HelpMessage = "Image indexes to build as Windows 11 Enterprise multi-session golds - upgraded offline, after generalize. Each index here is its own build on top of whatever -ImageIndexes lists: the same index in both produces a Pro gold and a multi-session gold. Pass the index of a Windows 11 Pro image; the build aborts early if the image cannot become multi-session.")]
    [ValidateRange(1, 99)]
    [int[]]$MultiSessionImageIndexes,

    [Parameter(HelpMessage = "Image indexes to build as Windows Server 2025 Datacenter: Azure Edition golds - upgraded offline, after generalize, same mechanism as -MultiSessionImageIndexes. Pass the index of a Windows Server 2025 Datacenter image; only Server 2025 media lists the Azure Edition target (DISM calls it ServerTurbine / ServerTurbineCor), and the build aborts early if the image cannot become it.")]
    [ValidateRange(1, 99)]
    [int[]]$AzureEditionImageIndexes
)

# ---------------------------[ Script Start Timestamp ]---------------------------
$scriptStartTime = Get-Date

# ---------------------------[ Script Name ]---------------------------
$scriptName  = "New-Vhdx"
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

$logFileDirectory = Join-Path -Path $PSScriptRoot -ChildPath "logs\new-vhdx"
$logFile          = Join-Path -Path $logFileDirectory -ChildPath $logFileName

# ---------------------------[ Virtual Edition Upgrades ]---------------------------
# The virtual editions a gold can be upgraded to after generalize. Keyed by the
# EditionUpgrade value a build spec carries ("" means a plain build). TargetPattern
# matches DISM /Get-TargetEditions output - every SKU here goes by more than one
# name depending on where you read it, so match the family and hand /Set-Edition
# the exact string DISM printed. ManifestValue is what the sidecar records;
# SourceHint explains which index to pick when a build aborts early.
$script:VirtualEditionCatalog = @{
    MultiSession = @{
        TargetPattern = "(ServerRdsh|EnterpriseMultiSession)"
        DisplayName   = "Windows 11 Enterprise multi-session"
        ManifestValue = "EnterpriseMultiSession"
        SourceHint    = "Use a Windows 11 Pro index: the edition packs are staged on the base edition, and an image already changed to a higher edition has none left to offer."
    }
    AzureEdition = @{
        # Greedy suffix on purpose: the Core SKU is ServerTurbineCor, and a pattern
        # that stops at ServerTurbine would hand /Set-Edition a Desktop SKU for a
        # Core image. Match the whole token DISM printed.
        TargetPattern = "(ServerTurbine[A-Za-z]*|ServerAzure[A-Za-z]*)"
        DisplayName   = "Windows Server 2025 Datacenter: Azure Edition"
        ManifestValue = "DatacenterAzureEdition"
        SourceHint    = "Use a Windows Server 2025 Datacenter index: only Server 2025 media lists the Azure Edition target, and Standard Core does not list it directly."
    }
}

# What DISM said this image can become, asked once during the apply phase and read
# again after generalize. It is per-image state: the build loop does one image at a
# time, and the apply phase overwrites this before anything downstream reads it.
$script:EditionUpgradeTarget = ""

if ($enableLogFile -and -not (Test-Path -Path $logFileDirectory)) {
    New-Item -ItemType Directory -Path $logFileDirectory -Force | Out-Null
}

# ---------------------------[ Studio Palette ]---------------------------
#
# Kaido Dark, the studio's default theme, as the console's palette.
#
# Every hex below is lifted verbatim from FAMILIES[kaido].dark in
# html\hyperv-vm-studio.html - which is already this project's default theme
# (data-theme="kaido_dark", THEME_DEFAULT = "kaido") - with one stated exception,
# `yellow`, documented where it is defined. A run and the studio that designed it are
# the same colours rather than two guesses at them.
#
# Truecolor where the console does virtual terminal processing, the nearest of the
# sixteen named ConsoleColors where it does not. Everything that reaches the screen
# goes through Write-Studio, which is what makes the theme one table instead of a
# hundred scattered -ForegroundColor arguments.
#
# The logo is deliberately NOT part of this: Get-ServerLogoLines keeps its own
# base64 ANSI art and the colours baked into it.

$script:studioPalette = @{
    bg       = "#16171e"; elevated  = "#1d1f28"; subtle = "#1a1c24"; hover = "#262a38"
    fg       = "#d7dbec"; muted     = "#8b93ad"
    border   = "#2b2f3d"; borderStrong = "#3d4356"; divider = "#23262f"
    accent   = "#7aa2f7"; accentHover = "#93b3fa"; accentSoft = "#22304f"; accentFg = "#11141c"
    success  = "#9ece6a"; danger    = "#f7768e"; warn = "#e0af68"
    bandHost = "#7dcfff"; bandIdent = "#bb9af7"; bandWork = "#9ece6a"; bandDeploy = "#ff9e64"
    # THE ONE VALUE IN THIS TABLE THAT IS NOT THE STUDIO'S.
    #
    # Kaido has exactly two warm colours - warn #e0af68, a gold, and deploy #ff9e64, an
    # orange - and a log needs three warm steps, because `info` is the commonest tag
    # there is and it has to sit below `warn` without either reading as the other.
    #
    # Pick it by HUE, not by eye. 30 degrees is orange, 45 gold, 60 pure yellow; this is
    # 56, far enough from warn's 35 to separate at a glance and short of acid lemon.
    yellow   = "#e6de78"
}

# One per key, for a console that cannot do truecolor. Chosen for the JOB the hex does,
# not the nearest RGB: muted and borderStrong both land on DarkGray because both are
# "quieter than the text", and that is what has to survive.
$script:studioFallback = @{
    bg       = "Black";    elevated  = "Black";  subtle = "Black";     hover = "Black"
    fg       = "Gray";     muted     = "DarkGray"
    border   = "DarkGray"; borderStrong = "DarkGray"; divider = "DarkGray"
    accent   = "Cyan";     accentHover = "White"; accentSoft = "DarkBlue"; accentFg = "Black"
    success  = "Green";    danger    = "Red";     warn = "DarkYellow"
    bandHost = "Cyan";     bandIdent = "Magenta"; bandWork = "Green";   bandDeploy = "Yellow"
    yellow   = "Yellow"
}

function ConvertFrom-HexColor {
    param([string]$Hex)

    $h = $Hex.TrimStart("#")
    return @(
        [Convert]::ToInt32($h.Substring(0, 2), 16),
        [Convert]::ToInt32($h.Substring(2, 2), 16),
        [Convert]::ToInt32($h.Substring(4, 2), 16)
    )
}

function Write-Studio {
    # The one write in this script, apart from the logo's own fallback. Takes a palette
    # KEY, never a colour: a call site that names a colour is a call site the theme
    # cannot reach.
    param(
        [AllowEmptyString()][string]$Text = "",
        [string]$Key = "fg",
        [switch]$NoNewline
    )

    $hex = [string]$script:studioPalette[$Key]
    if ([string]::IsNullOrWhiteSpace($hex)) { $hex = [string]$script:studioPalette["fg"] }

    # Cheap after the first call - Enable-MenuVtProcessing caches on $script:menuVtEnabled
    # - and it has to be here rather than only in the menu header, because log lines print
    # long before any header does.
    Enable-MenuVtProcessing
    if (Test-MenuAnsiSupported) {
        $rgb = ConvertFrom-HexColor -Hex $hex
        $escape = [char]27
        Write-Host ("{0}[38;2;{1};{2};{3}m{4}{0}[0m" -f $escape, $rgb[0], $rgb[1], $rgb[2], $Text) -NoNewline:$NoNewline
        return
    }

    $named = [string]$script:studioFallback[$Key]
    if ([string]::IsNullOrWhiteSpace($named)) { $named = "Gray" }
    Write-Host $Text -NoNewline:$NoNewline -ForegroundColor $named
}

# ---------------------------[ Logging Function ]---------------------------
function Format-LogPathsForConsole {
    <#
        Shortens every full path in a log line, for the CONSOLE only.

        A build writes the same handful of long paths over and over, and at eighty
        columns a line that is nine tenths path says nothing the eye can use. What
        matters is which file, and where it sits relative to the toolkit.

        A path under the script's own folder becomes the part below it - so
        D:\Tools\HyperV-Scripts\golds\hv-3f9a2c1e.vhdx reads as
        golds\hv-3f9a2c1e.vhdx. Anything else keeps its root and its last two
        segments with an ellipsis between - D:\...\Images\gold.vhdx - which is enough
        to recognise a path without spelling it out.

        The LOG FILE keeps the full text. It is the record somebody reads afterwards,
        possibly on another machine, and a shortened path there is a path that cannot
        be checked.
    #>
    param([string]$Message)

    if ([string]::IsNullOrWhiteSpace($Message)) { return $Message }

    $root = $PSScriptRoot
    $shorten = {
        param([string]$Path)

        $trimmed = $Path.TrimEnd("\")
        if (-not [string]::IsNullOrWhiteSpace($root)) {
            $rootTrimmed = $root.TrimEnd("\")
            if ($trimmed.Length -gt $rootTrimmed.Length -and
                $trimmed.Substring(0, $rootTrimmed.Length + 1).Equals($rootTrimmed + "\", [System.StringComparison]::OrdinalIgnoreCase)) {
                return $trimmed.Substring($rootTrimmed.Length + 1)
            }
        }

        # A UNC path has to keep its two leading slashes: \\nas01\golds is a server and
        # a share, and nas01\golds is a folder somewhere quite different.
        $lead = ""
        if ($trimmed.StartsWith("\\")) { $lead = "\\" }

        $segments = @($trimmed -split "\\" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        # A root plus two segments is already short enough to leave alone.
        if ($segments.Count -le 3) { return $Path }
        return ("{0}{1}\...\{2}\{3}" -f $lead, $segments[0], $segments[$segments.Count - 2], $segments[$segments.Count - 1])
    }

    # Drive-letter paths and UNC paths, stopping at whitespace or a closing quote -
    # every path this script logs is wrapped in one or the other.
    $pattern = "(?<path>(?:[A-Za-z]:\\|\\\\)[^\s'`"]*)"
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator] {
        param($match)
        return (& $shorten $match.Groups["path"].Value)
    }
    return [System.Text.RegularExpressions.Regex]::Replace($Message, $pattern, $evaluator)
}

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

    # Palette keys, not ConsoleColor names - see Write-Studio above. The pairing this
    # has to preserve is info BELOW warn: info is the commonest tag in any run, warn is
    # the one that wants to be noticed, and the two sit next to each other on screen.
    # Kaido's own two warm colours are one step apart and read as orange-on-orange, so
    # the palette carries a third - `yellow`, the only value in it that is not the
    # studio's. info takes it and warn keeps Kaido's gold.
    $color = switch ($shown) {
        "start" { "accent" }
        "get"   { "bandHost" }
        "run"   { "bandIdent" }
        "info"  { "yellow" }
        "warn"  { "warn" }
        "o.k."  { "success" }
        "error" { "danger" }
        "debug" { "muted" }
        "end"   { "accent" }
        default { "fg" }
    }

    $logMessage = "$timestamp [ $rawTag ] $Message"

    if ($enableLogFile) {
        # Appended through a FileStream that shares read AND write, so a reader tailing the
        # log never blocks it. Something else can still hold the file for a moment: on
        # 2026-10-03 two New-Vhdx lines vanished in the second after a VHDX was dismounted,
        # past three 120 ms retries of the Add-Content this replaced. So a line is never
        # dropped any more - what cannot be written now waits in $script:LogPending and
        # goes in, in order, ahead of the next line that can. Logging still never blocks
        # the run: a few short retries, then on.
        if ($null -eq $script:LogPending) { $script:LogPending = New-Object System.Collections.Generic.List[string] }
        $script:LogPending.Add($logMessage)
        for ($attempt = 1; $attempt -le 5; $attempt++) {
            try {
                $stream = [System.IO.File]::Open($logFile, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write,
                    ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
                try {
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes((($script:LogPending -join "`r`n") + "`r`n"))
                    $stream.Write($bytes, 0, $bytes.Length)
                }
                finally {
                    $stream.Dispose()
                }
                $script:LogPending.Clear()
                break
            }
            catch {
                if ($attempt -lt 5) { Start-Sleep -Milliseconds 100 }
            }
        }
    }

    # The console line is written for the screen these scripts actually run on: a
    # Hyper-V host's own console at 1024x768, which is eighty columns. One line per
    # event, never two.
    #
    # A wrapped line costs two rows and puts the next line's tag out of column, and a
    # run of a few hundred events on that screen becomes unreadable - the eye can no
    # longer run down the tag column, which is the only reason the column exists.
    #
    # So the date goes: every line of one run carries the same one, the clock is what
    # changes, and the log FILE keeps the date in full. What is left is cut to the
    # width rather than being allowed to wrap - the file has the untruncated text, and
    # the paths have already been shortened above.
    $clock = $timestamp.Substring(11)
    $shownMessage = Format-LogPathsForConsole -Message $Message

    # warn and error are NEVER cut. Everything else on this line is something the run
    # is doing and can be read again in the file; those two are the run telling you
    # what went wrong, and a reason with its tail missing is not a reason. They wrap
    # instead - two rows for the lines that earn them.
    if ($shown -ne "warn" -and $shown -ne "error") {
        # The leading space counts too - it is a real column.
    $furniture = 1 + $clock.Length + 1 + 2 + $rawTag.Length + 3
        $available = (Get-ConsoleWidth) - 1 - $furniture
        if ($available -lt 12) { $available = 12 }
        if ($shownMessage.Length -gt $available) {
            $shownMessage = $shownMessage.Substring(0, $available - 3) + "..."
        }
    }

    # The clock and the brackets are furniture, not content: they take `muted` so the
    # tag and the message are what the eye lands on.
    # One space in front, so the timestamp does not sit flush against the window
    # border. Console only: the log FILE has no border to clear and its lines stay
    # unindented, which keeps them greppable from column one.
    Write-Studio -Text " $clock " -Key "muted" -NoNewline
    Write-Studio -Text "[ " -Key "muted" -NoNewline
    Write-Studio -Text "$rawTag" -Key $color -NoNewline
    Write-Studio -Text " ] " -Key "muted" -NoNewline
    Write-Studio -Text $shownMessage -Key "fg"
}

# ---------------------------[ Exit Function ]---------------------------
# Path of an ISO this script mounted (dismounted on exit).
$script:mountedIsoPath = $null

function Complete-Script {
    param([int]$ExitCode)

    if (-not [string]::IsNullOrWhiteSpace($script:mountedIsoPath)) {
        try {
            Write-Log "Dismounting ISO '$($script:mountedIsoPath)'" -Tag "Run"
            Dismount-DiskImage -ImagePath $script:mountedIsoPath -ErrorAction Stop | Out-Null
            $script:mountedIsoPath = $null
        }
        catch {
            Write-Log "ISO dismount failed: $($_.Exception.Message)" -Tag "Debug"
        }
    }

    $scriptEndTime = Get-Date
    $duration      = $scriptEndTime - $scriptStartTime

    Write-Log "Runtime $(Format-Duration -Seconds $duration.TotalSeconds)" -Tag "Info"
    Write-Log "Exit $ExitCode" -Tag "Debug"
    Write-Log "==================== End ====================" -Tag "End"

    # One blank line before the prompt comes back, so the shell's own line does not sit
    # flush against the end banner.
    Write-Host ""

    exit $ExitCode
}

# ---------------------------[ Locale Helpers ]---------------------------
function Get-AvmaKey {
    # AVMA client keys published by Microsoft, per guest version and edition:
    # https://learn.microsoft.com/en-us/windows-server/get-started/automatic-vm-activation
    # Generic keys - they activate against a licensed Datacenter host (a 2025 host
    # activates every version here) or an Azure Local instance with a Windows Server
    # subscription, and baking one also keeps OOBE from stopping at the product key
    # screen. The key must match the guest's own version: /Set-ProductKey refuses
    # one from the wrong version's pkeyconfig, so an unknown pairing returns ""
    # and the gold leaves keyless rather than failing the build.
    param(
        [string]$Year,
        [string]$Edition
    )

    $keys = @{
        "2025-Datacenter"   = "YQB4H-NKHHJ-Q6K4R-4VMY6-VCH67"
        "2025-AzureEdition" = "6NMQ9-T38WF-6MFGM-QYGYM-88J4F"
        "2025-Standard"     = "WWVGQ-PNHV9-B89P4-8GGM9-9HPQ4"
        "2022-Datacenter"   = "W3GNR-8DDXR-2TFRP-H8P33-DV9BG"
        "2022-Standard"     = "YDFWN-MJ9JR-3DYRK-FXXRW-78VHK"
        "2019-Datacenter"   = "H3RNG-8C32Q-Q8FRX-6TDXV-WMBMW"
        "2019-Standard"     = "TNK62-RXVTB-4P47B-2D623-4GF74"
        "2016-Datacenter"   = "TMJ3Y-NTRTM-FJYXT-T22BY-CWG3J"
        "2016-Standard"     = "C3RCX-M6NRP-6CXC9-TW2F2-4RHYD"
    }
    $key = $keys["$Year-$Edition"]
    if ($null -eq $key) { return "" }
    return $key
}

# Full locale catalog: de-DE (default) / en-US, then the rest alphabetically.
# InputLocale/LangId/GeoID verified against Microsoft's own published tables:
# https://learn.microsoft.com/en-us/windows/win32/intl/table-of-geographical-locations
# https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-8.1-and-8/hh825684(v=win.10)
$script:LocaleCatalog = [ordered]@{
    "de-DE" = @{
        LangId = "0407"; Keyboard = "00000407"; Lcid = "00000407"
        GeoNation = "94"; GeoName = "DE"; Currency = ([string][char]0x20AC)
        sCountry = "Germany"; sLanguage = "DEU"; iCountry = "49"
        sShortDate = "dd.MM.yyyy"; sLongDate = "dddd, d. MMMM yyyy"
        sShortTime = "HH:mm"; sTimeFormat = "HH:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "8"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = ","; sThousand = "."; sList = ";"
        sMonDecimalSep = ","; sMonThousandSep = "."
    }
    "en-US" = @{
        LangId = "0409"; Keyboard = "00000409"; Lcid = "00000409"
        GeoNation = "244"; GeoName = "US"; Currency = "$"
        sCountry = "United States"; sLanguage = "ENU"; iCountry = "1"
        sShortDate = "M/d/yyyy"; sLongDate = "dddd, MMMM d, yyyy"
        sShortTime = "h:mm tt"; sTimeFormat = "h:mm:ss tt"
        iMeasure = "1"; iFirstDayOfWeek = "6"; iFirstWeekOfYear = "0"
        iNegCurr = "0"; iTime = "0"; iDate = "0"; s1159 = "AM"; s2359 = "PM"
        sDecimal = "."; sThousand = ","; sList = ","
        sMonDecimalSep = "."; sMonThousandSep = ","
    }
    "cs-CZ" = @{
        LangId = "0405"; Keyboard = "00000405"; Lcid = "00000405"
        GeoNation = "75"; GeoName = "CZ"; Currency = ("K" + [string][char]0x010D)
        sCountry = "Czech Republic"; sLanguage = "CSY"; iCountry = "420"
        sShortDate = "d.M.yyyy"; sLongDate = "dddd, d. MMMM yyyy"
        sShortTime = "H:mm"; sTimeFormat = "H:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "8"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = ","; sThousand = " "; sList = ";"
        sMonDecimalSep = ","; sMonThousandSep = " "
    }
    "da-DK" = @{
        LangId = "0406"; Keyboard = "00000406"; Lcid = "00000406"
        GeoNation = "61"; GeoName = "DK"; Currency = "kr"
        sCountry = "Denmark"; sLanguage = "DAN"; iCountry = "45"
        sShortDate = "dd-MM-yyyy"; sLongDate = "dddd, d. MMMM yyyy"
        sShortTime = "HH:mm"; sTimeFormat = "HH:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "8"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = ","; sThousand = "."; sList = ";"
        sMonDecimalSep = ","; sMonThousandSep = "."
    }
    "en-GB" = @{
        LangId = "0809"; Keyboard = "00000809"; Lcid = "00000809"
        GeoNation = "242"; GeoName = "GB"; Currency = ([string][char]0x00A3)
        sCountry = "United Kingdom"; sLanguage = "ENG"; iCountry = "44"
        sShortDate = "dd/MM/yyyy"; sLongDate = "dddd, d MMMM yyyy"
        sShortTime = "HH:mm"; sTimeFormat = "HH:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "1"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = "."; sThousand = ","; sList = ","
        sMonDecimalSep = "."; sMonThousandSep = ","
    }
    "es-ES" = @{
        LangId = "0c0a"; Keyboard = "0000040a"; Lcid = "00000c0a"
        GeoNation = "217"; GeoName = "ES"; Currency = ([string][char]0x20AC)
        sCountry = "Spain"; sLanguage = "ESN"; iCountry = "34"
        sShortDate = "d/M/yyyy"; sLongDate = "dddd, d' de 'MMMM' de 'yyyy"
        sShortTime = "H:mm"; sTimeFormat = "H:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "8"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = ","; sThousand = "."; sList = ";"
        sMonDecimalSep = ","; sMonThousandSep = "."
    }
    "fi-FI" = @{
        LangId = "040b"; Keyboard = "0000040b"; Lcid = "0000040b"
        GeoNation = "77"; GeoName = "FI"; Currency = ([string][char]0x20AC)
        sCountry = "Finland"; sLanguage = "FIN"; iCountry = "358"
        sShortDate = "d.M.yyyy"; sLongDate = "dddd d. MMMM yyyy"
        sShortTime = "H:mm"; sTimeFormat = "H:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "8"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = ","; sThousand = " "; sList = ";"
        sMonDecimalSep = ","; sMonThousandSep = " "
    }
    "fr-FR" = @{
        LangId = "040c"; Keyboard = "0000040c"; Lcid = "0000040c"
        GeoNation = "84"; GeoName = "FR"; Currency = ([string][char]0x20AC)
        sCountry = "France"; sLanguage = "FRA"; iCountry = "33"
        sShortDate = "dd/MM/yyyy"; sLongDate = "dddd d MMMM yyyy"
        sShortTime = "HH:mm"; sTimeFormat = "HH:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "8"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = ","; sThousand = " "; sList = ";"
        sMonDecimalSep = ","; sMonThousandSep = " "
    }
    "it-IT" = @{
        LangId = "0410"; Keyboard = "00000410"; Lcid = "00000410"
        GeoNation = "118"; GeoName = "IT"; Currency = ([string][char]0x20AC)
        sCountry = "Italy"; sLanguage = "ITA"; iCountry = "39"
        sShortDate = "dd/MM/yyyy"; sLongDate = "dddd d MMMM yyyy"
        sShortTime = "HH:mm"; sTimeFormat = "HH:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "8"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = ","; sThousand = "."; sList = ";"
        sMonDecimalSep = ","; sMonThousandSep = "."
    }
    "nb-NO" = @{
        LangId = "0414"; Keyboard = "00000414"; Lcid = "00000414"
        GeoNation = "177"; GeoName = "NO"; Currency = "kr"
        sCountry = "Norway"; sLanguage = "NOR"; iCountry = "47"
        sShortDate = "dd.MM.yyyy"; sLongDate = "dddd d. MMMM yyyy"
        sShortTime = "HH:mm"; sTimeFormat = "HH:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "8"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = ","; sThousand = " "; sList = ";"
        sMonDecimalSep = ","; sMonThousandSep = " "
    }
    "nl-NL" = @{
        LangId = "0413"; Keyboard = "00000413"; Lcid = "00000413"
        GeoNation = "176"; GeoName = "NL"; Currency = ([string][char]0x20AC)
        sCountry = "Netherlands"; sLanguage = "NLD"; iCountry = "31"
        sShortDate = "d-M-yyyy"; sLongDate = "dddd d MMMM yyyy"
        sShortTime = "HH:mm"; sTimeFormat = "HH:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "8"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = ","; sThousand = "."; sList = ";"
        sMonDecimalSep = ","; sMonThousandSep = "."
    }
    "pl-PL" = @{
        LangId = "0415"; Keyboard = "00000415"; Lcid = "00000415"
        GeoNation = "191"; GeoName = "PL"; Currency = ("z" + [string][char]0x0142)
        sCountry = "Poland"; sLanguage = "PLK"; iCountry = "48"
        sShortDate = "dd.MM.yyyy"; sLongDate = "dddd, d MMMM yyyy"
        sShortTime = "HH:mm"; sTimeFormat = "HH:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "8"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = ","; sThousand = " "; sList = ";"
        sMonDecimalSep = ","; sMonThousandSep = " "
    }
    "pt-PT" = @{
        LangId = "0816"; Keyboard = "00000816"; Lcid = "00000816"
        GeoNation = "193"; GeoName = "PT"; Currency = ([string][char]0x20AC)
        sCountry = "Portugal"; sLanguage = "PTG"; iCountry = "351"
        sShortDate = "dd/MM/yyyy"; sLongDate = "dddd, d de MMMM de yyyy"
        sShortTime = "HH:mm"; sTimeFormat = "HH:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "8"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = ","; sThousand = " "; sList = ";"
        sMonDecimalSep = ","; sMonThousandSep = " "
    }
    "sv-SE" = @{
        LangId = "041d"; Keyboard = "0000041d"; Lcid = "0000041d"
        GeoNation = "221"; GeoName = "SE"; Currency = "kr"
        sCountry = "Sweden"; sLanguage = "SVE"; iCountry = "46"
        sShortDate = "yyyy-MM-dd"; sLongDate = "dddd d MMMM yyyy"
        sShortTime = "HH:mm"; sTimeFormat = "HH:mm:ss"
        iMeasure = "0"; iFirstDayOfWeek = "0"; iFirstWeekOfYear = "2"
        iNegCurr = "8"; iTime = "1"; iDate = "1"; s1159 = ""; s2359 = ""
        sDecimal = ","; sThousand = " "; sList = ";"
        sMonDecimalSep = ","; sMonThousandSep = " "
    }
}

# What the picker preselects and unknown locales fall back to. locales.json can
# override it; the in-script catalog's own default is de-DE either way.
$script:DefaultLocale = "de-DE"

function Import-LocaleCatalogFile {
    # data\locales.json: the generated all-locales catalog
    # (toolbox\New-LocaleCatalog.ps1), with the default locale named at its top.
    # Absent, unreadable or structurally wrong, the hand-verified in-script
    # catalog above stays in charge - it is the fallback, not a peer, and a bad
    # file must never take the build down with it.
    $path = Join-Path -Path $PSScriptRoot -ChildPath "data\locales.json"
    if (-not (Test-Path -LiteralPath $path)) {
        Write-Log "No locales.json - using the built-in catalog" -Tag "Info"
        return
    }

    $data = $null
    try {
        $data = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    }
    catch {
        Write-Log "locales.json is not valid JSON ($($_.Exception.Message)) - using the in-script locale catalog" -Tag "Warn"
        return
    }

    if ([string]::IsNullOrWhiteSpace([string]$data.default) -or $null -eq $data.locales) {
        Write-Log "locales.json is missing 'default' or 'locales' - using the in-script locale catalog" -Tag "Warn"
        return
    }

    # Every field the offline registry bake and the picker read. An entry missing
    # one is dropped alone; the file only loses to the fallback when nothing valid
    # is left or its own default is among the casualties.
    $requiredFields = @(
        "LangId", "Keyboard", "Lcid", "GeoNation", "GeoName", "Currency",
        "sCountry", "sLanguage", "sShortDate", "sLongDate", "sShortTime",
        "sTimeFormat", "iMeasure", "iFirstDayOfWeek", "iFirstWeekOfYear",
        "iNegCurr", "iTime", "iDate", "sDecimal", "sThousand", "sList",
        "sMonDecimalSep", "sMonThousandSep"
    )

    $catalog = [ordered]@{}
    $dropped = 0
    foreach ($property in ($data.locales.PSObject.Properties | Sort-Object Name)) {
        $entry = $property.Value
        $missing = @($requiredFields | Where-Object { $null -eq $entry.PSObject.Properties[$_] })
        if ($missing.Count -gt 0) {
            $dropped++
            Write-Log "Dropped locale '$($property.Name)': no $($missing -join ', ')" -Tag "Debug"
            continue
        }
        $values = @{}
        foreach ($field in $entry.PSObject.Properties) {
            $values[$field.Name] = [string]$field.Value
        }
        $catalog[$property.Name] = $values
    }

    if ($catalog.Count -eq 0) {
        Write-Log "locales.json carries no usable entries - using the in-script locale catalog" -Tag "Warn"
        return
    }
    if (-not $catalog.Contains([string]$data.default)) {
        Write-Log "locales.json default '$($data.default)' is not among its own entries - using the in-script locale catalog" -Tag "Warn"
        return
    }

    $script:LocaleCatalog = $catalog
    $script:DefaultLocale = [string]$data.default
    $droppedText = if ($dropped -gt 0) { ", $dropped dropped" } else { "" }
    Write-Log "locales.json: $($catalog.Count) locales$droppedText, default $($script:DefaultLocale)" -Tag "Info"
}

function Get-LocaleCatalogEntry {
    param([string]$Locale)

    if ($script:LocaleCatalog.Contains($Locale)) {
        return $script:LocaleCatalog[$Locale]
    }
    Write-Log "Unknown locale '$Locale' - using $($script:DefaultLocale)" -Tag "Info"
    return $script:LocaleCatalog[$script:DefaultLocale]
}

function Get-LocaleDisplayName {
    # "German (Germany)" when the catalog carries the language name (generated
    # locales.json does), the bare country otherwise (the in-script fallback
    # predates the field). The tag alone never says the language - de-DE next to
    # dsb-DE both read "Germany" without this.
    param([string]$Locale)

    $entry = Get-LocaleCatalogEntry -Locale $Locale
    if (-not [string]::IsNullOrWhiteSpace([string]$entry.languageName)) {
        return [string]$entry.languageName
    }
    return [string]$entry.sCountry
}

function Get-InputLocaleId {
    param([string]$KeyboardLayout)

    $entry = Get-LocaleCatalogEntry -Locale $KeyboardLayout
    return "$($entry.LangId):$($entry.Keyboard)"
}

function Get-CurrencySymbol {
    param([string]$Locale)

    return (Get-LocaleCatalogEntry -Locale $Locale).Currency
}

function Resolve-UiLanguage {
    param(
        [string]$UiLanguage,
        [string]$ImageLanguage
    )

    if ($UiLanguage -eq "Auto") {
        if ([string]::IsNullOrWhiteSpace($ImageLanguage)) {
            return "en-US"
        }
        return $ImageLanguage
    }

    return $UiLanguage
}

function Test-IsServerDatacenterImage {
    param([string]$ImageName)

    if ([string]::IsNullOrWhiteSpace($ImageName)) {
        return $false
    }

    $name = $ImageName.ToLowerInvariant()
    return (($name -match "server") -and ($name -match "datacenter"))
}

function Test-IsServerCoreImage {
    # Server Core, i.e. a Server image that is not Desktop Experience. WIM names never say
    # "Core" - the GUI ones say "Desktop Experience" and Core is what is left, which is the
    # same test Get-ImageNameSlug slugs with.
    param([string]$ImageName)

    if ([string]::IsNullOrWhiteSpace($ImageName)) {
        return $false
    }

    $name = $ImageName.ToLowerInvariant()
    if ($name -notmatch "server") {
        return $false
    }
    return ($name -notmatch "desktop")
}

function Test-IsServer2025Image {
    param([string]$ImageName)

    return ([string]$ImageName -match "Server 2025")
}

function Test-IsClientImage {
    param([string]$ImageName)

    if ([string]::IsNullOrWhiteSpace($ImageName)) {
        return $false
    }

    $name = $ImageName.ToLowerInvariant()
    if ($name -match "server") {
        return $false
    }
    return (($name -match "windows 1") -or ($name -match "windows 11") -or ($name -match "enterprise") -or ($name -match "professional") -or ($name -match "pro") -or ($name -match "home"))
}

function Get-ImageNameSlug {
    # Turns a WIM image name into the imageId that identifies it everywhere else:
    # the studio's image catalog, config.json, and Build-Vms.ps1's match rules all
    # use these exact strings. The gold filename carries the same token, so resolving
    # a gold is a string comparison rather than a guess about what its name contains.
    # Examples: w11-enterprise, ws2025-datacenter-core, ws2025-standard-desktop
    param(
        [string]$ImageName,
        [int]$ImageIndex
    )

    if ([string]::IsNullOrWhiteSpace($ImageName)) {
        return ("image-{0}" -f $ImageIndex)
    }

    $name = $ImageName.ToLowerInvariant()

    # The Azure Local media still names its image "Azure Stack HCI". Build it under the
    # product's current name so the gold does not carry a retired one, abbreviated the
    # way every other id is - "azl" is to Azure Local what "ws" is to Windows Server.
    if ($name -match "azure\s+stack\s+hci" -or $name -match "azure\s+local") {
        return "azl"
    }

    if ($name -match "windows\s+server\s+(\d{4})") {
        $slug = "ws$($Matches[1])"

        if ($name -match "datacenter") {
            $slug = "$slug-datacenter"
        }
        elseif ($name -match "standard") {
            $slug = "$slug-standard"
        }

        # WIM names omit "Core"; Desktop Experience is the GUI marker.
        if ($name -match "desktop") {
            $slug = "$slug-desktop"
        }
        else {
            $slug = "$slug-core"
        }

        return $slug
    }

    if ($name -match "windows\s+(1[01])") {
        $version = $Matches[1]
        $edition = "unknown"

        # "Windows 11 Enterprise multi-session" is a separate SKU that also says
        # "Enterprise", so it has to be recognised before the plain edition tests -
        # otherwise both images slug the same and the second bake overwrites the first.
        if ($name -match "multi[\s-]*session") {
            return "w$version-enterprise-ms"
        }

        if ($name -match "enterprise\s*n\b") {
            $edition = "enterprise-n"
        }
        elseif ($name -match "\benterprise\b") {
            $edition = "enterprise"
        }
        elseif ($name -match "education\s*n\b") {
            $edition = "education-n"
        }
        elseif ($name -match "\beducation\b") {
            $edition = "education"
        }
        elseif ($name -match "professional\s*n\b" -or $name -match "\bpro\s*n\b") {
            $edition = "pro-n"
        }
        elseif ($name -match "\bprofessional\b" -or $name -match "\bpro\b") {
            $edition = "pro"
        }
        elseif ($name -match "\bhome\s*n\b") {
            $edition = "home-n"
        }
        elseif ($name -match "\bhome\b") {
            $edition = "home"
        }

        return "w$version-$edition"
    }

    $safeName = $name
    $safeName = $safeName -replace "[^a-z0-9]+", "-"
    $safeName = $safeName.Trim("-")
    if ([string]::IsNullOrWhiteSpace($safeName)) {
        $safeName = "image-$ImageIndex"
    }
    if ($safeName.Length -gt 60) {
        $safeName = $safeName.Substring(0, 60).Trim("-")
    }
    return $safeName
}

function Get-LanguageSlug {
    # "en-US" -> "enus". Flattened on purpose: every other separator in the filename is a
    # hyphen, so a language that kept its own would be indistinguishable from the tokens
    # around it. Unknown stays "unk" rather than collapsing the field - a name with a
    # missing segment is one Build-Vms.ps1 cannot parse.
    param([string]$ImageLanguage)

    $tag = ([string]$ImageLanguage) -replace "[^A-Za-z0-9]", ""
    if ([string]::IsNullOrWhiteSpace($tag)) {
        return "unk"
    }
    return $tag.ToLowerInvariant()
}

function Get-GoldImageId {
    # The studio's imageId for what the gold IS when a VM boots it, not for the index
    # it was applied from. A Pro image that leaves here as multi-session is
    # w11-enterprise-ms to everything downstream, a Standard image that leaves as Azure
    # Edition is ws2025-datacenter-az-*; the sidecar keeps the source index honest.
    param(
        [string]$ImageName,
        [int]$ImageIndex,
        [string]$EditionUpgrade = ""
    )

    $slug = Get-ImageNameSlug -ImageName $ImageName -ImageIndex $ImageIndex
    if ($EditionUpgrade -eq "MultiSession") {
        $slug = $slug -replace "^(w\d+)-.*$", '$1-enterprise-ms'
    }
    elseif ($EditionUpgrade -eq "AzureEdition") {
        # Keeps the -core / -desktop tail: /Set-Edition changes the SKU, not the
        # install type, so a Desktop Experience source stays Desktop Experience.
        $slug = $slug -replace "^(ws\d+)-(standard|datacenter)", '$1-datacenter-az'
    }
    return $slug.ToLowerInvariant()
}

function Get-GoldTargetPrefix {
    # hv- for a gold Build-Vms.ps1 provisions, azl- for one that goes to Azure Local.
    # The one thing about a gold its file name still says out loud: the two are not
    # interchangeable, and Explorer is where somebody copies one to the wrong place.
    param([string]$Target)

    if ($Target -eq "AzureLocal") { return "azl" }
    return "hv"
}

function New-GoldBuildId {
    # Eight random hex digits naming one build from start to finish: the working disk
    # (bake-hv-7c41e09a.vhdx), the temporary bake VM (bake-hv-7c41e09a) and
    # the bake log. The sidecar keeps it as buildId, so a gold leads back to its log.
    return [Guid]::NewGuid().ToString("N").Substring(0, 8)
}

function Get-GoldTargetDirectory {
    # Where a gold for this target lands: Hyper-V golds in the output folder itself,
    # where Build-Vms.ps1 looks for them, Azure Local golds in its azl\ subfolder. The
    # two are never interchangeable, so they never share a folder. Created on demand.
    param(
        [string]$OutputDirectory,
        [string]$Target
    )

    $dir = $OutputDirectory
    if ($Target -eq "AzureLocal") { $dir = Join-Path -Path $OutputDirectory -ChildPath "azl" }
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    return $dir
}

function Get-AzureImageName {
    # A ready --name for az stack-hci-vm image create, because the hash that names the
    # file means nothing in the portal: imageId, build without the "10.0." every Windows
    # build shares, language - ws2025-datacenter-core-26100-33438-en-us. Azure resource
    # names take letters, digits, '-', '_' and '.', at most 80 characters.
    param(
        [string]$ImageId,
        [string]$Build,
        [string]$Language
    )

    $parts = @($ImageId, ($Build -replace "^10\.0\.", ""), $Language) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    $name = (($parts -join "-").ToLowerInvariant() -replace "[^a-z0-9-]+", "-").Trim("-")
    if ($name.Length -gt 80) { $name = $name.Substring(0, 80).Trim("-") }
    return $name
}

function Get-GoldWorkingName {
    # The name a gold is built under before it has a hash to be named for:
    # bake-hv-7c41e09a.vhdx. The bake- prefix keeps it out of every hv-*.vhdx glob and
    # sorts it apart from the golds, so a disk a failed run leaves behind is never
    # mistaken for one; the id is the one the bake VM (bake-hv-7c41e09a) and the bake log
    # carry. Build-Vms.ps1 reads sidecars, and a working disk never has one. What is
    # being built is in the log line beside it.
    param(
        [string]$Target,
        [string]$BuildId
    )

    return ("bake-{0}-{1}.vhdx" -f (Get-GoldTargetPrefix -Target $Target), $BuildId).ToLowerInvariant()
}

function Get-GoldBuildIdFromPath {
    # bake-hv-7c41e09a.vhdx -> 7c41e09a, the sidecar's buildId.
    param([string]$Path)

    $name = [System.IO.Path]::GetFileNameWithoutExtension($Path)
    return ($name -replace "^bake-(hv|azl)-", "")
}

function Get-GoldFileHash {
    # SHA-256 of the finished gold. SHA256Cng rather than Get-FileHash: on Windows
    # PowerShell 5.1 Get-FileHash ends up in SHA256Managed, which runs a 127 GB fixed
    # disk at a fraction of what the drive can deliver. CNG uses the CPU's SHA
    # instructions and keeps up with the read. 4 MB reads, sequential-scan hint.
    param([Parameter(Mandatory = $true)][string]$Path)

    $sha = $null
    $stream = $null
    try {
        try { $sha = New-Object System.Security.Cryptography.SHA256Cng }
        catch { $sha = [System.Security.Cryptography.SHA256]::Create() }
        $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read, 4MB,
            [System.IO.FileOptions]::SequentialScan)
        $hash = $sha.ComputeHash($stream)
        return (($hash | ForEach-Object { $_.ToString("x2") }) -join "")
    }
    finally {
        if ($stream) { $stream.Dispose() }
        if ($sha) { $sha.Dispose() }
    }
}

function Complete-GoldImage {
    <#
        Turns a finished working disk into a gold: hash it, rename it to
        <hv|azl>-<first 8 hex of its SHA-256>.vhdx, and write the sidecar beside it.

        The sidecar is what identifies a gold now - imageId, language, build, disk -
        so every gold gets one, Azure Local included: a hash says nothing about what is
        inside. Written last, so a run that dies between the rename and the sidecar
        leaves a disk Build-Vms.ps1 does not pick up rather than one it misreads.

        Every rebake hashes differently, so it sits beside the gold it replaces instead
        of overwriting it. Build-Vms.ps1 picks between them.

        Returns the gold's path, or "" on failure.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$WorkingPath,
        [Parameter(Mandatory = $true)][string]$Target,
        [Parameter(Mandatory = $true)][System.Collections.Specialized.OrderedDictionary]$Manifest,
        [int]$Generation = 2
    )

    $buildId = Get-GoldBuildIdFromPath -Path $WorkingPath

    try {
        Write-Log "Hashing (SHA-256)" -Tag "Run"
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        $sha256 = Get-GoldFileHash -Path $WorkingPath
        $clock.Stop()
        Write-Log "SHA-256 $sha256 ($(Format-Duration -Seconds $clock.Elapsed.TotalSeconds))" -Tag "ok"

        $id = $sha256.Substring(0, 8)
        $fileName = "{0}-{1}.vhdx" -f (Get-GoldTargetPrefix -Target $Target), $id
        $goldPath = Join-Path -Path (Split-Path -Parent $WorkingPath) -ChildPath $fileName
        if (Test-Path -LiteralPath $goldPath) {
            # Eight hex digits collide about once in four billion pairs; two bakes with
            # identical bytes collide always, and sysprep makes that impossible. Either
            # way the gold already there is the one VMs may be parented on.
            throw "'$goldPath' already exists - not overwriting a gold VMs may be built on"
        }

        $vhd = Get-VHD -Path $WorkingPath -ErrorAction Stop
        Rename-Item -LiteralPath $WorkingPath -NewName $fileName -ErrorAction Stop

        # Identity first, then what the caller knows about the image, then the disk.
        $sidecar = [ordered]@{
            schema  = 2
            id      = $id
            sha256  = $sha256
            buildId = $buildId
        }
        foreach ($key in $Manifest.Keys) { $sidecar[$key] = $Manifest[$key] }
        # Which host and which copy of this script baked it. D:\deploy has no git, so the
        # script's own hash is the only way to tell two script versions apart later.
        if ([string]::IsNullOrWhiteSpace([string]$script:ScriptSha256) -and $PSCommandPath) {
            try { $script:ScriptSha256 = Get-GoldFileHash -Path $PSCommandPath } catch { $script:ScriptSha256 = "" }
        }
        $sidecar["bakeHost"] = $env:COMPUTERNAME
        $sidecar["scriptSha256"] = [string]$script:ScriptSha256
        $sidecar["target"] = $Target
        $sidecar["generation"] = $Generation
        $sidecar["vhdType"] = [string]$vhd.VhdType
        $sidecar["diskSizeGB"] = [int][math]::Round($vhd.Size / 1GB)
        $sidecar["fileBytes"] = [int64]$vhd.FileSize
        $sidecar["createdUtc"] = [DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ")

        if ($Target -eq "AzureLocal") { $sidecar = ConvertTo-AzureLocalSidecar -Sidecar $sidecar }

        $sidecarPath = "$goldPath.json"
        $json = $sidecar | ConvertTo-Json
        [System.IO.File]::WriteAllText($sidecarPath, $json + "`n", (New-Object System.Text.UTF8Encoding($false)))
        Write-Log "Gold '$goldPath' + sidecar" -Tag "ok"
        return $goldPath
    }
    catch {
        Write-Log "Could not finish the gold from '$WorkingPath': $($_.Exception.Message)" -Tag "Error"
        return ""
    }
}

function ConvertTo-AzureLocalSidecar {
    <#
        An Azure Local gold's sidecar, trimmed to what matters there. Build-Vms.ps1 never
        provisions from it, so everything only the per-VM builder reads goes - inputLocale,
        the Secure Boot template, package family, most bake options - and what stays is
        what tells two golds apart and what az stack-hci-vm image create and the VM
        create that follows want to know: OS type, generation, Secure Boot, TPM, whether
        it is generalized, plus azureImageName as a ready --name.
    #>
    param([System.Collections.Specialized.OrderedDictionary]$Sidecar)

    $keep = @(
        "schema", "id", "sha256", "buildId", "label",
        "osFamily", "imageId", "displayName", "azureImageName", "build", "editionId", "evaluation",
        "sourceEdition", "editionUpgrade",
        "language", "locale", "keyboardLayout", "timeZone", "localeMode",
        "generalized", "activation", "secureBoot", "requiresTpm", "rdp",
        "distro", "kernel", "updatesApplied",
        "sourceMedia", "sourceMediaSha256", "bakeHost", "scriptSha256",
        "target", "generation", "vhdType", "diskSizeGB", "fileBytes", "createdUtc")

    # Derived before the trim: the full sidecar has them in other shapes.
    $Sidecar["azureImageName"] = Get-AzureImageName -ImageId ([string]$Sidecar["imageId"]) `
        -Build ([string]$Sidecar["build"]) -Language ([string]$Sidecar["language"])
    if (-not $Sidecar.Contains("secureBoot")) { $Sidecar["secureBoot"] = ($Sidecar["osFamily"] -eq "windows") }
    if ($Sidecar.Contains("bakeOptions") -and $null -ne $Sidecar["bakeOptions"]) {
        $Sidecar["rdp"] = [bool]$Sidecar["bakeOptions"]["rdp"]
    }

    $trimmed = [ordered]@{}
    foreach ($key in $keep) {
        if ($Sidecar.Contains($key)) { $trimmed[$key] = $Sidecar[$key] }
    }
    return $trimmed
}

function New-WindowsGoldManifest {
    # What a Windows gold's sidecar says about the image; Complete-GoldImage adds the
    # identity and the disk. locale/keyboardLayout/inputLocale are what Build-Vms.ps1
    # resolves locale "default" from; build is what it sorts golds of one image by.
    param(
        [string]$ImageId,
        [string]$ImageName,
        [int]$ImageIndex,
        [string]$Build,
        [string]$SourceMedia,
        [string]$Locale,
        [string]$KeyboardLayout,
        [string]$TimeZone,
        [string]$ImageLanguage,
        [string]$EditionUpgrade = "",
        [string]$EditionId,
        [string]$SourceMediaSha256,
        [bool]$Generalized = $true,
        [string]$Activation = "none",
        [System.Collections.IDictionary]$BakeOptions
    )

    $isClient = Test-IsClientImage -ImageName $ImageName
    $manifest = [ordered]@{
        label          = ""
        osFamily       = "windows"
        imageId        = $ImageId
        displayName    = $(if ($EditionUpgrade) { [string]$script:VirtualEditionCatalog[$EditionUpgrade].DisplayName } else { $ImageName })
        build          = $Build
        language       = $ImageLanguage
        locale         = $Locale
        keyboardLayout = $KeyboardLayout
        inputLocale    = (Get-InputLocaleId -KeyboardLayout $KeyboardLayout)
        timeZone       = $TimeZone
        localeMode     = "offline"
        imageName      = $ImageName
        imageIndex     = $ImageIndex
        editionId      = $EditionId
        # DISM names an evaluation SKU ...Eval: 180 days, no AVMA, no KMS.
        evaluation     = ($EditionId -match "Eval$")
        # False only for a -SkipSysprep build, which is not release-ready: every VM from
        # it shares the gold's SID and computer identity.
        generalized    = $Generalized
        activation     = $Activation
        # What Build-Vms.ps1 sets on the VM. Windows 11 will not install without a TPM
        # and every Windows gold boots with the Microsoft Windows Secure Boot template.
        requiresTpm    = $isClient
        secureBootTemplate = "MicrosoftWindows"
        bakeOptions    = $BakeOptions
        sourceMedia    = $SourceMedia
        sourceMediaSha256 = $SourceMediaSha256
    }

    if (-not [string]::IsNullOrWhiteSpace($EditionUpgrade)) {
        # imageName and imageIndex describe the index that was applied; imageId and
        # displayName describe what it became. Both are true and neither implies the
        # other, so the sidecar says so out loud.
        $manifest["sourceEdition"] = $ImageName
        $manifest["editionUpgrade"] = $script:VirtualEditionCatalog[$EditionUpgrade].ManifestValue
        # The SKU it was changed to, as DISM named it (ServerRdsh, ServerTurbineCor).
        if (-not [string]::IsNullOrWhiteSpace($script:EditionUpgradeTarget)) {
            $manifest["sourceEditionId"] = $EditionId
            $manifest["editionId"] = $script:EditionUpgradeTarget
            $manifest["evaluation"] = ($script:EditionUpgradeTarget -match "Eval$")
        }
    }
    return $manifest
}

# ---------------------------[ Unattend Content ]---------------------------
# ---------------------------[ CIS ]---------------------------
# The Windows half of the CIS hardening: guest-files\cis\win is the engine (hv-cis.ps1) and
# one rule table per benchmark. This script puts the bundle into the image and has the
# sysprep VM apply and check it in audit mode, before generalize - everything but the
# built-in accounts' new names survives generalize. Build-Vms.ps1 does the per-VM part.
# Which gold image ids a benchmark covers, by prefix. Windows 11 Home is not covered.
$script:CisWindowsBenchmarks = @(
    [PSCustomObject]@{ Id = "w11sa";    Prefixes = @("w11-enterprise", "w11-education", "w11-pro") }
    [PSCustomObject]@{ Id = "ws2025sa"; Prefixes = @("ws2025-") }
    [PSCustomObject]@{ Id = "ws2022sa"; Prefixes = @("ws2022-") }
)
# Where the bundle lives in the guest. It stays in the gold: each VM runs it again.
$script:CisGuestDirectory = "Windows\hv-cis"
# The CIS part of the gold being baked right now, $null for a gold baked without.
$script:CisBake = $null
$script:CisSite = $null
# The same for a Linux gold, set by its bake: benchmark, level, report, GRUB password.
$script:LastBakeCis = $null
$script:LastBakeGeneralizeScript = ""

function Get-CisSite {
    <#
        The values a benchmark leaves to the site: the logon message, the names the built-in
        Administrator and Guest get, the Linux banner and time servers. data\cis-site.json,
        with these defaults for whatever it does not say. Throws on a value the engines
        could not take.
    #>
    if ($null -ne $script:CisSite) { return $script:CisSite }

    $site = [PSCustomObject]@{
        LegalNoticeCaption = "Authorized use only"
        LegalNoticeText    = "Authorized use only. Activity on this system is monitored and recorded."
        AdminName          = "overseer"
        GuestName          = "dweller"
        Banner             = "Authorized use only. Activity on this system is monitored and recorded."
        Ntp                = ""
    }
    $path = Join-Path -Path $PSScriptRoot -ChildPath "data\cis-site.json"
    if (Test-Path -LiteralPath $path) {
        $data = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($pair in @(
                @("LegalNoticeCaption", $data.windows.legalNoticeCaption), @("LegalNoticeText", $data.windows.legalNoticeText),
                @("AdminName", $data.windows.adminName), @("GuestName", $data.windows.guestName),
                @("Banner", $data.linux.banner), @("Ntp", $data.linux.ntp))) {
            if ($null -ne $pair[1]) { $site.($pair[0]) = ([string]$pair[1]).Trim() }
        }
    }

    foreach ($text in @(@("legalNoticeCaption", $site.LegalNoticeCaption, 80), @("legalNoticeText", $site.LegalNoticeText, 2000), @("banner", $site.Banner, 2000))) {
        if ([string]::IsNullOrWhiteSpace($text[1])) { throw "cis-site.json: $($text[0]) is empty - CIS asks for one" }
        if ($text[1] -match "[\r\n\t]" -or $text[1].Length -gt $text[2]) { throw "cis-site.json: $($text[0]) must be one line of at most $($text[2]) characters" }
    }
    foreach ($name in @(@("adminName", $site.AdminName, "Administrator"), @("guestName", $site.GuestName, "Guest"))) {
        if ($name[1] -notmatch '^[^"/\\\[\]:;|=,+*?<>@\x00-\x1f]{1,20}$' -or $name[1].EndsWith(".")) {
            throw "cis-site.json: $($name[0]) must be 1 to 20 characters, none of `" / \ [ ] : ; | = , + * ? < > @, not ending in a dot"
        }
        if ($name[1] -eq $name[2]) { throw "cis-site.json: $($name[0]) may not stay '$($name[2])' - CIS asks to rename it" }
    }
    if ($site.AdminName -eq $site.GuestName) { throw "cis-site.json: adminName and guestName need two different names" }

    $script:CisSite = $site
    return $site
}

function New-CisWindowsBake {
    # What a gold with this image id is hardened with, or $null when no benchmark covers it.
    param(
        [string]$ImageId,
        [int]$Level,
        [bool]$EnableRdp
    )

    $benchmark = $script:CisWindowsBenchmarks |
        Where-Object { $prefixes = $_.Prefixes; @($prefixes | Where-Object { $ImageId.StartsWith($_) }).Count -gt 0 } |
        Select-Object -First 1
    if ($Level -lt 1 -or $null -eq $benchmark) { return $null }

    # The deviations this bake declares on top of the benchmark's own exceptions.default.
    # Windows 11 Level 2 denies Remote Desktop by policy and disables its three services;
    # a gold that is asked for RDP keeps it, and says so in its report. The Server
    # benchmarks have no such rule.
    $exceptions = @()
    if ($benchmark.Id -eq "w11sa" -and $Level -ge 2 -and $EnableRdp) {
        foreach ($id in @("18.10.57.3.2.1", "5.20", "5.21", "5.22")) {
            $exceptions += [PSCustomObject]@{
                Id     = $id
                Reason = "Remote Desktop chosen at bake: RDP stays on with Network Level Authentication, and the Remote Desktop services keep their Windows default."
            }
        }
    }

    return [PSCustomObject]@{
        BenchmarkId = $benchmark.Id
        Level       = $Level
        Exceptions  = $exceptions
        Site        = (Get-CisSite)
        # The check's report (the JSON text), filled in once the sysprep VM is done.
        Report      = ""
    }
}

function Copy-CisBundleToImage {
    # The engine, this benchmark's rules, the bake's exceptions and the site's values into
    # the image, plus the one command the audit-mode answer file runs.
    param([string]$OsRoot)

    $bake = $script:CisBake
    $source = Join-Path -Path $PSScriptRoot -ChildPath "guest-files\cis\win"
    foreach ($needed in @((Join-Path -Path $source -ChildPath "hv-cis.ps1"), (Join-Path -Path $source -ChildPath "$($bake.BenchmarkId)\rules.tsv"),
            (Join-Path -Path $PSScriptRoot -ChildPath "guest-files\CisFinal.ps1"))) {
        if (-not (Test-Path -LiteralPath $needed)) { throw "CIS bundle file not found: '$needed'" }
    }

    $target = Join-Path -Path $OsRoot -ChildPath $script:CisGuestDirectory
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path -Path $source -ChildPath "hv-cis.ps1") -Destination $target -Force
    Copy-Item -LiteralPath (Join-Path -Path $source -ChildPath $bake.BenchmarkId) -Destination $target -Recurse -Force
    Copy-Item -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath "guest-files\CisFinal.ps1") -Destination $target -Force

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $exceptionLines = @($bake.Exceptions | ForEach-Object { "{0}`t{1}" -f $_.Id, ($_.Reason -replace "[\t\r\n]", " ") })
    [System.IO.File]::WriteAllText((Join-Path -Path $target -ChildPath "exceptions"), (($exceptionLines + "") -join "`r`n"), $utf8NoBom)

    # With a byte order mark: Windows PowerShell 5.1 in the guest then reads it as UTF-8.
    $siteLines = @(
        "LegalNoticeCaption`t$($bake.Site.LegalNoticeCaption)", "LegalNoticeText`t$($bake.Site.LegalNoticeText)",
        "AdminName`t$($bake.Site.AdminName)", "GuestName`t$($bake.Site.GuestName)", "")
    [System.IO.File]::WriteAllText((Join-Path -Path $target -ChildPath "site"), ($siteLines -join "`r`n"), (New-Object System.Text.UTF8Encoding($true)))

    # What Build-Vms.ps1 reads off the VM's disk to know this is a CIS image.
    $goldInfo = [ordered]@{ benchmarkId = $bake.BenchmarkId; level = $bake.Level; adminName = $bake.Site.AdminName; guestName = $bake.Site.GuestName }
    [System.IO.File]::WriteAllText((Join-Path -Path $target -ChildPath "gold.json"), ($goldInfo | ConvertTo-Json), $utf8NoBom)

    # A file, not the command itself: an answer file's RunSynchronousCommand path is
    # limited to 259 characters. Removed again when the report is read.
    $guestDir = "C:\$($script:CisGuestDirectory)"
    $engine = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File $guestDir\hv-cis.ps1"
    $arguments = "-Benchmark $($bake.BenchmarkId) -Level $($bake.Level) -Exceptions $guestDir\exceptions"
    $bakeCmd = @(
        "@echo off",
        "$engine fix $arguments > $guestDir\bake.log 2>&1",
        "$engine check $arguments -Json $guestDir\report.json >> $guestDir\bake.log 2>&1",
        "exit /b 0", "")
    [System.IO.File]::WriteAllText((Join-Path -Path $target -ChildPath "bake.cmd"), ($bakeCmd -join "`r`n"), [System.Text.Encoding]::ASCII)

    Write-Log "CIS bundle in the image: $($bake.BenchmarkId), Level $($bake.Level)$(if ($bake.Exceptions.Count) { ", $(Format-Count -Count $bake.Exceptions.Count -Noun 'exception') of this bake" })" -Tag "Run"
}

function Read-CisBakeResult {
    <#
        After the sysprep VM: the check's report off the disk into $script:CisBake.Report,
        its result into the log. False when there is no report - a gold that was asked to
        be hardened and cannot show that it was is not a gold.
    #>
    param([string]$VhdPath)

    $mounted = $false
    try {
        $mountRoot = Get-MountedOsRoot -VhdPath $VhdPath
        $mounted = $true
        $guestDir = Join-Path -Path $mountRoot -ChildPath $script:CisGuestDirectory
        $reportPath = Join-Path -Path $guestDir -ChildPath "report.json"
        $bakeLog = Join-Path -Path $guestDir -ChildPath "bake.log"

        if (Test-Path -LiteralPath $bakeLog) {
            foreach ($line in @(Get-Content -LiteralPath $bakeLog -ErrorAction SilentlyContinue)) {
                if ($line -match "\[ (error|warn) +\]") { Write-Log "CIS: $(($line -replace '^\s*[\d:]+\s*\[[^\]]+\]\s*', ''))" -Tag "Debug" }
            }
        }
        if (-not (Test-Path -LiteralPath $reportPath)) {
            $tail = @(Get-Content -LiteralPath $bakeLog -Tail 5 -ErrorAction SilentlyContinue) -join " | "
            Write-Log "CIS: the sysprep VM left no report$(if ($tail) { " - its log ends: $tail" } else { ' and no log - the hardening never ran' })" -Tag "Error"
            return $false
        }

        $script:CisBake.Report = Get-Content -LiteralPath $reportPath -Raw -Encoding UTF8
        $report = $script:CisBake.Report | ConvertFrom-Json
        $counts = $report.counts
        $summary = "CIS Level {0} ({1}): {2} pass, {3} fail, {4} review, {5} exception, {6} error" -f $script:CisBake.Level, $script:CisBake.BenchmarkId,
            $counts.pass, $counts.fail, $counts.review, $counts.exception, $counts.error
        $failed = @($report.results | Where-Object { $_.status -eq "fail" -or $_.status -eq "error" })
        if ($failed.Count -gt 0) {
            Write-Log $summary -Tag "Warn"
            Write-Log "CIS not met: $(@($failed | ForEach-Object { $_.id }) -join ', ')" -Tag "Warn"
        }
        else {
            Write-Log $summary -Tag "Ok"
        }

        # The bake's own leftovers; the report stays with the gold's sidecar, not in the image.
        Remove-Item -LiteralPath (Join-Path -Path $guestDir -ChildPath "bake.cmd"), $bakeLog, $reportPath -Force -ErrorAction SilentlyContinue
        return $true
    }
    catch {
        Write-Log "CIS: could not read the report from '$VhdPath': $($_.Exception.Message)" -Tag "Error"
        return $false
    }
    finally {
        if ($mounted) { Dismount-VHD -Path $VhdPath -ErrorAction SilentlyContinue }
    }
}

function Test-CisLinuxBenchmark {
    # A Linux image has a benchmark when the bundle has a folder named for it.
    param([string]$ImageId)
    return (Test-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath "guest-files\cis\$ImageId\bench.conf"))
}

function New-CisLinuxSeedFolder {
    <#
        What a CIS bake carries on its seed disk beside cloud-init's own files: hv-cis\
        (the engine, the rule files of this benchmark's families, its map, the level, the
        exceptions and the site's values), the bake helper and the generalize script.
        Everything with LF line endings, whatever the checkout did to them - bash reads
        a CR as part of the command.
    #>
    param(
        [Parameter(Mandatory = $true)][object]$Entry,
        [Parameter(Mandatory = $true)][int]$Level,
        [Parameter(Mandatory = $true)][string]$Directory,
        [Parameter(Mandatory = $true)][string]$GeneralizeScript
    )

    $source = Join-Path -Path $PSScriptRoot -ChildPath "guest-files\cis"
    $helper = Join-Path -Path $PSScriptRoot -ChildPath "guest-files\CisLinuxBake.sh"
    $benchConf = Join-Path -Path $source -ChildPath "$($Entry.ImageId)\bench.conf"
    foreach ($needed in @($benchConf, $helper, (Join-Path -Path $source -ChildPath "hv-cis"))) {
        if (-not (Test-Path -LiteralPath $needed)) { throw "CIS bundle file not found: '$needed'" }
    }

    # bench.conf names the rule families (FAMILY="deb el") and, where several
    # distributions share one benchmark text, the folder of the shared map (MAP="el9").
    $conf = Get-Content -LiteralPath $benchConf -Raw
    $families = @()
    if ($conf -match '(?m)^FAMILY="([^"]+)"') { $families = @($Matches[1] -split '\s+' | Where-Object { $_ }) }
    $folders = @([string]$Entry.ImageId) + $families
    if ($conf -match '(?m)^MAP="([^"]+)"') { $folders += $Matches[1] }
    if ($families.Count -eq 0) { throw "'$benchConf' names no FAMILY" }

    if (Test-Path -LiteralPath $Directory) { Remove-Item -LiteralPath $Directory -Recurse -Force }
    $bundle = Join-Path -Path $Directory -ChildPath "hv-cis"
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $writeLf = {
        param([string]$From, [string]$To)
        New-Item -ItemType Directory -Path (Split-Path -Parent $To) -Force | Out-Null
        [System.IO.File]::WriteAllText($To, ([System.IO.File]::ReadAllText($From) -replace "`r`n", "`n"), $utf8NoBom)
    }

    $files = @(Get-ChildItem -LiteralPath $source -File | Where-Object { $_.Name -ne "README.md" })
    foreach ($folder in @("bake", "units") + $folders) {
        $files += @(Get-ChildItem -LiteralPath (Join-Path -Path $source -ChildPath $folder) -File -Recurse)
    }
    foreach ($file in $files) {
        & $writeLf $file.FullName (Join-Path -Path $bundle -ChildPath $file.FullName.Substring($source.Length).TrimStart('\', '/'))
    }

    $site = Get-CisSite
    [System.IO.File]::WriteAllText((Join-Path -Path $bundle -ChildPath "level"), "$Level`n", $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path -Path $bundle -ChildPath "exceptions"), "", $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path -Path $bundle -ChildPath "site"), "Banner`t$($site.Banner)`nNtp`t$(@($site.Ntp -split '\s+' | Where-Object { $_ }) -join ' ')`n", $utf8NoBom)
    & $writeLf $helper (Join-Path -Path $Directory -ChildPath "hv-cis-bake.sh")
    [System.IO.File]::WriteAllText((Join-Path -Path $Directory -ChildPath "hv-cis-generalize.sh"), ($GeneralizeScript -replace "`r`n", "`n"), $utf8NoBom)

    Write-Log "CIS bundle on the seed disk: $($Entry.ImageId), Level $Level, $(Format-Count -Count $files.Count -Noun 'file')" -Tag "Run"
    return $Directory
}

function Read-CisLinuxSeedResult {
    <#
        After the second boot: what the guest put on the seed disk - the check's report
        and, where the benchmark sets one, the GRUB password of this gold. Into
        $script:LastBakeCis. False when there is no report.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$SeedPath,
        [Parameter(Mandatory = $true)][object]$Entry,
        [Parameter(Mandatory = $true)][int]$Level
    )

    $mounted = $false
    try {
        $disk = Mount-VHD -Path $SeedPath -Passthru -ErrorAction Stop
        $mounted = $true
        $partition = Get-Partition -DiskNumber $disk.Number | Where-Object { $_.DriveLetter } | Select-Object -First 1
        if (-not $partition) { throw "the seed volume got no drive letter" }
        $root = "$($partition.DriveLetter):\"
        $reportPath = Join-Path -Path $root -ChildPath "cis-report.json"
        if (-not (Test-Path -LiteralPath $reportPath)) {
            Write-Log "CIS: the bake left no report on the seed disk" -Tag "Error"
            return $false
        }
        $reportText = Get-Content -LiteralPath $reportPath -Raw -Encoding UTF8
        $grubPath = Join-Path -Path $root -ChildPath "cis-grub-password"
        $grub = ""
        if (Test-Path -LiteralPath $grubPath) { $grub = ([string](Get-Content -LiteralPath $grubPath -Raw)).Trim() }

        $report = $reportText | ConvertFrom-Json
        $counts = $report.counts
        $summary = "CIS Level {0} ({1}): {2} pass, {3} fail, {4} n/a, {5} review, {6} exception, {7} error" -f $Level, $Entry.ImageId,
            $counts.pass, $counts.fail, $counts.na, $counts.review, $counts.exception, $counts.error
        $failed = @($report.results | Where-Object { $_.status -eq "fail" -or $_.status -eq "error" })
        if ($failed.Count -gt 0) {
            Write-Log $summary -Tag "Warn"
            Write-Log "CIS not met: $(@($failed | ForEach-Object { $_.id }) -join ', ')" -Tag "Warn"
        }
        else {
            Write-Log $summary -Tag "Ok"
        }

        $script:LastBakeCis = [PSCustomObject]@{ BenchmarkId = [string]$Entry.ImageId; Level = $Level; Report = $reportText; GrubPassword = $grub }
        return $true
    }
    catch {
        Write-Log "CIS: could not read the seed disk '$SeedPath': $($_.Exception.Message)" -Tag "Error"
        return $false
    }
    finally {
        if ($mounted) { Dismount-VHD -Path $SeedPath -ErrorAction SilentlyContinue }
    }
}

function Get-TempBootUnattendContent {
    # Minimal audit-mode answer file for the temporary sysprep VM only.
    # Generalize WITHOUT /unattend so the gold image does not cache a Deploy
    # answer file / UnattendFile registry pointer. Build-Vms.ps1 injects the
    # real per-VM unattend into Panther at provision time.
    param(
        [string]$Target,
        [string]$DeployUnattendPath = "C:\Windows\Deploy\unattend.xml"
    )

    # $DeployUnattendPath kept for call-site compatibility; neither target
    # passes /unattend to sysprep (avoids first-boot answer-file conflicts).
    $null = $DeployUnattendPath

    # HyperV: /mode:vm - faster first boot when VHD stays on Hyper-V with a
    # matching Gen2 profile. Azure Local: plain generalize (image may land on
    # different node/SKU profiles).
    $sysprepPath = if ($Target -eq "HyperV") {
        "%WINDIR%\System32\Sysprep\Sysprep.exe /generalize /oobe /mode:vm /shutdown"
    }
    else {
        "%WINDIR%\System32\Sysprep\Sysprep.exe /generalize /oobe /shutdown"
    }

    # CIS: applied and checked here, in audit mode, with the gold still unsealed.
    $cisCommandXml = ""
    $sysprepOrder = 2
    if ($null -ne $script:CisBake) {
        $sysprepOrder = 3
        $cisCommandXml = @"

        <RunSynchronousCommand wcm:action="add">
          <Order>2</Order>
          <Path>cmd /c C:\$($script:CisGuestDirectory)\bake.cmd</Path>
          <Description>CIS: apply and check before generalize</Description>
        </RunSynchronousCommand>
"@
    }

    $content = @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-Deployment"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral" versionScope="nonSxS">
      <Reseal>
        <Mode>Audit</Mode>
      </Reseal>
    </component>
  </settings>
  <settings pass="auditUser">
    <component name="Microsoft-Windows-Deployment"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral" versionScope="nonSxS">
      <RunSynchronous>
        <RunSynchronousCommand wcm:action="add">
          <Order>1</Order>
          <Path>cmd /c if exist %WINDIR%\Panther rmdir /S /Q %WINDIR%\Panther</Path>
          <Description>Remove Panther before generalize</Description>
        </RunSynchronousCommand>$cisCommandXml
        <RunSynchronousCommand wcm:action="add">
          <Order>$sysprepOrder</Order>
          <Path>$sysprepPath</Path>
          <Description>Generalize and shut down</Description>
        </RunSynchronousCommand>
      </RunSynchronous>
    </component>
  </settings>
</unattend>
"@

    return $content
}

function Get-HyperVDeployUnattendContent {
    # Declarative deploy answer file for traditional Hyper-V first boot.
    # No Administrator password is baked (option A).
    param(
        [string]$Locale,
        [string]$KeyboardLayout,
        [string]$UiLanguage,
        [string]$TimeZone,
        [string]$ProductKey
    )

    $inputLocale = Get-InputLocaleId -KeyboardLayout $KeyboardLayout
    $productKeyXml = ""
    if (-not [string]::IsNullOrWhiteSpace($ProductKey)) {
        $productKeyXml = @"

      <ProductKey>$ProductKey</ProductKey>
"@
    }

    $content = @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="specialize">
    <component name="Microsoft-Windows-International-Core"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral" versionScope="nonSxS">
      <InputLocale>$inputLocale</InputLocale>
      <SystemLocale>$Locale</SystemLocale>
      <UILanguage>$UiLanguage</UILanguage>
      <UserLocale>$Locale</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral" versionScope="nonSxS">
      <ComputerName>*</ComputerName>
      <TimeZone>$TimeZone</TimeZone>$productKeyXml
    </component>
    <component name="Microsoft-Windows-TerminalServices-LocalSessionManager"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral" versionScope="nonSxS">
      <fDenyTSConnections>false</fDenyTSConnections>
    </component>
    <component name="Microsoft-Windows-TerminalServices-RDP-WinStationExtensions"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral" versionScope="nonSxS">
      <UserAuthentication>1</UserAuthentication>
    </component>
    <component name="Networking-MPSSVC-Svc"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral" versionScope="nonSxS">
      <FirewallGroups>
        <FirewallGroup wcm:action="add" wcm:keyValue="RemoteDesktop">
          <Active>true</Active>
          <Group>@FirewallAPI.dll,-28752</Group>
          <Profile>all</Profile>
        </FirewallGroup>
      </FirewallGroups>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral" versionScope="nonSxS">
      <InputLocale>$inputLocale</InputLocale>
      <SystemLocale>$Locale</SystemLocale>
      <UILanguage>$UiLanguage</UILanguage>
      <UserLocale>$Locale</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral" versionScope="nonSxS">
      <OOBE>
        <HideEULAPage>true</HideEULAPage>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
        <ProtectYourPC>3</ProtectYourPC>
      </OOBE>
    </component>
  </settings>
</unattend>
"@

    return $content
}

function Write-Utf8NoBomFile {
    param(
        [string]$Path,
        [string]$Content
    )

    $directory = Split-Path -Path $Path -Parent
    if (-not (Test-Path -Path $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $utf8NoBom)
}

# ---------------------------[ Console Menu ]---------------------------
function Test-MenuHostSupported {
    try {
        if ($null -eq $Host -or $null -eq $Host.UI -or $null -eq $Host.UI.RawUI) {
            return $false
        }
        if ($Host.Name -match "ISE") {
            return $false
        }
        return $true
    }
    catch {
        return $false
    }
}

# Truecolor pixel-art logo (two teal server towers). Stored Base64-encoded so the
# script file stays pure ASCII; decoded at render time on ANSI-capable consoles.
$script:serverLogoAnsiB64 = @(
    "G1swbSAbWzBtG1szODsyOzEyNTsyMzc7MjQ3OzQ4OzI7MTI1OzIzNzsyNDdt4paA4paA4paA4paA4paA4paA4paA4paA4paA4paA4paA4paA4paA4paAG1swbRtbMzg7Mjs5NDsyMTY7MjMwOzQ4OzI7OTQ7MjE2OzIzMG3iloDiloDiloAbWzBtICAgICAgICAgICAgICAgICAgG1swbQ==",
    "G1swbSAbWzBtG1szODsyOzE2OzE4NDsyMDc7NDg7MjsxNjsxODQ7MjA3beKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgBtbMG0bWzM4OzI7ODsxMjc7MTQ3OzQ4OzI7ODsxMjc7MTQ3beKWgOKWgOKWgBtbMG0gICAgICAgICAgICAgICAgICAbWzBt",
    "G1swbSAbWzBtG1szODsyOzE2OzE4NDsyMDc7NDg7MjsxNjsxODQ7MjA3beKWgBtbMG0bWzM4OzI7MTkxOzI0NTsyNTE7NDg7Mjs2OzQ2OzU2beKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgBtbMG0bWzM4OzI7Njs0Njs1Njs0ODsyOzY7NDY7NTZt4paA4paA4paA4paAG1swbRtbMzg7MjsxNjsxODQ7MjA3OzQ4OzI7MTY7MTg0OzIwN23iloAbWzBtG1szODsyOzg7MTI3OzE0Nzs0ODsyOzg7MTI3OzE0N23iloDiloDiloAbWzBtICAgICAgICAgICAgICAgICAgG1swbQ==",
    "G1swbSAbWzBtG1szODsyOzE2OzE4NDsyMDc7NDg7MjsxNjsxODQ7MjA3beKWgBtbMG0bWzM4OzI7MTY7MTg0OzIwNzs0ODsyOzE5MTsyNDU7MjUxbeKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgBtbMG0bWzM4OzI7MTY7MTg0OzIwNzs0ODsyOzY7NDY7NTZt4paA4paA4paA4paAG1swbRtbMzg7MjsxNjsxODQ7MjA3OzQ4OzI7MTY7MTg0OzIwN23iloAbWzBtG1szODsyOzg7MTI3OzE0Nzs0ODsyOzg7MTI3OzE0N23iloDiloDiloAbWzBtICAgICAgICAgICAgICAgICAgG1swbQ==",
    "G1swbSAbWzBtG1szODsyOzE2OzE4NDsyMDc7NDg7MjsxNjsxODQ7MjA3beKWgBtbMG0bWzM4OzI7Njs0Njs1Njs0ODsyOzE2OzE4NDsyMDdt4paA4paA4paA4paA4paA4paA4paA4paA4paA4paA4paA4paAG1swbRtbMzg7MjsxNjsxODQ7MjA3OzQ4OzI7MTY7MTg0OzIwN23iloAbWzBtG1szODsyOzg7MTI3OzE0Nzs0ODsyOzg7MTI3OzE0N23iloDiloDiloAbWzBtICAgIBtbMG0bWzM4OzI7MTI1OzIzNzsyNDc7NDg7MjsxMjU7MjM3OzI0N23iloDiloDiloDiloDiloDiloDiloDiloAbWzBtG1szODsyOzk0OzIxNjsyMzA7NDg7Mjs5NDsyMTY7MjMwbeKWgOKWgOKWgBtbMG0gICAbWzBt",
    "G1swbSAbWzBtG1szODsyOzE2OzE4NDsyMDc7NDg7MjsxNjsxODQ7MjA3beKWgBtbMG0bWzM4OzI7MTkxOzI0NTsyNTE7NDg7Mjs2OzQ2OzU2beKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgBtbMG0bWzM4OzI7Njs0Njs1Njs0ODsyOzY7NDY7NTZt4paA4paA4paA4paAG1swbRtbMzg7MjsxNjsxODQ7MjA3OzQ4OzI7MTY7MTg0OzIwN23iloAbWzBtG1szODsyOzg7MTI3OzE0Nzs0ODsyOzg7MTI3OzE0N23iloDiloDiloAbWzBtICAgIBtbMG0bWzM4OzI7MTY7MTg0OzIwNzs0ODsyOzE2OzE4NDsyMDdt4paA4paA4paA4paA4paA4paA4paA4paAG1swbRtbMzg7Mjs4OzEyNzsxNDc7NDg7Mjs4OzEyNzsxNDdt4paA4paA4paAG1swbSAgIBtbMG0=",
    "G1swbSAbWzBtG1szODsyOzE2OzE4NDsyMDc7NDg7MjsxNjsxODQ7MjA3beKWgBtbMG0bWzM4OzI7MTY7MTg0OzIwNzs0ODsyOzE5MTsyNDU7MjUxbeKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgBtbMG0bWzM4OzI7MTY7MTg0OzIwNzs0ODsyOzY7NDY7NTZt4paA4paA4paA4paAG1swbRtbMzg7MjsxNjsxODQ7MjA3OzQ4OzI7MTY7MTg0OzIwN23iloAbWzBtG1szODsyOzg7MTI3OzE0Nzs0ODsyOzg7MTI3OzE0N23iloDiloDiloAbWzBtICAgIBtbMG0bWzM4OzI7MTY7MTg0OzIwNzs0ODsyOzE2OzE4NDsyMDdt4paAG1swbRtbMzg7MjsxOTE7MjQ1OzI1MTs0ODsyOzY7NDY7NTZt4paA4paA4paA4paAG1swbRtbMzg7Mjs2OzQ2OzU2OzQ4OzI7Njs0Njs1Nm3iloDiloAbWzBtG1szODsyOzE2OzE4NDsyMDc7NDg7MjsxNjsxODQ7MjA3beKWgBtbMG0bWzM4OzI7ODsxMjc7MTQ3OzQ4OzI7ODsxMjc7MTQ3beKWgOKWgOKWgBtbMG0gICAbWzBt",
    "G1swbSAbWzBtG1szODsyOzE2OzE4NDsyMDc7NDg7MjsxNjsxODQ7MjA3beKWgBtbMG0bWzM4OzI7Njs0Njs1Njs0ODsyOzE2OzE4NDsyMDdt4paA4paA4paA4paA4paA4paA4paA4paA4paA4paA4paA4paAG1swbRtbMzg7MjsxNjsxODQ7MjA3OzQ4OzI7MTY7MTg0OzIwN23iloAbWzBtG1szODsyOzg7MTI3OzE0Nzs0ODsyOzg7MTI3OzE0N23iloDiloDiloAbWzBtICAgIBtbMG0bWzM4OzI7MTY7MTg0OzIwNzs0ODsyOzE2OzE4NDsyMDdt4paAG1swbRtbMzg7MjsxNjsxODQ7MjA3OzQ4OzI7MTkxOzI0NTsyNTFt4paA4paA4paA4paAG1swbRtbMzg7MjsxNjsxODQ7MjA3OzQ4OzI7Njs0Njs1Nm3iloDiloAbWzBtG1szODsyOzE2OzE4NDsyMDc7NDg7MjsxNjsxODQ7MjA3beKWgBtbMG0bWzM4OzI7ODsxMjc7MTQ3OzQ4OzI7ODsxMjc7MTQ3beKWgOKWgOKWgBtbMG0gICAbWzBt",
    "G1swbSAbWzBtG1szODsyOzE2OzE4NDsyMDc7NDg7MjsxNjsxODQ7MjA3beKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgBtbMG0bWzM4OzI7MTY7MTg0OzIwNzs0ODsyOzI1NTsyMTU7OTVt4paAG1swbRtbMzg7MjsxNjsxODQ7MjA3OzQ4OzI7MTY7MTg0OzIwN23iloAbWzBtG1szODsyOzg7MTI3OzE0Nzs0ODsyOzg7MTI3OzE0N23iloDiloDiloAbWzBtICAgIBtbMG0bWzM4OzI7MTY7MTg0OzIwNzs0ODsyOzE2OzE4NDsyMDdt4paAG1swbRtbMzg7Mjs2OzQ2OzU2OzQ4OzI7MTY7MTg0OzIwN23iloDiloDiloDiloDiloAbWzBtG1szODsyOzY7NDY7NTY7NDg7MjsyNTU7MjE1Ozk1beKWgBtbMG0bWzM4OzI7MTY7MTg0OzIwNzs0ODsyOzE2OzE4NDsyMDdt4paAG1swbRtbMzg7Mjs4OzEyNzsxNDc7NDg7Mjs4OzEyNzsxNDdt4paA4paA4paAG1swbSAgIBtbMG0=",
    "G1swbSAbWzBtG1szODsyOzE2OzE4NDsyMDc7NDg7Mjs1OzY2Ozc5beKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgOKWgBtbMG0bWzM4OzI7ODsxMjc7MTQ3OzQ4OzI7ODsxMjc7MTQ3beKWgOKWgOKWgBtbMG0gICAgG1swbRtbMzg7MjsxNjsxODQ7MjA3OzQ4OzI7NTs2Njs3OW3iloDiloDiloDiloDiloDiloDiloDiloAbWzBtG1szODsyOzg7MTI3OzE0Nzs0ODsyOzg7MTI3OzE0N23iloDiloDiloAbWzBtICAgG1swbQ=="
)
$script:serverLogoAnsiWidth = 36
$script:menuVtEnabled = $false

function Enable-MenuVtProcessing {
    # Turns on virtual terminal processing so truecolor ANSI renders on
    # conhost-based Windows consoles. Safe no-op everywhere else.
    if ($script:menuVtEnabled) { return }
    $script:menuVtEnabled = $true

    try {
        $vt = Add-Type -MemberDefinition @"
[DllImport("kernel32.dll", SetLastError=true)]
public static extern IntPtr GetStdHandle(int nStdHandle);
[DllImport("kernel32.dll", SetLastError=true)]
public static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);
[DllImport("kernel32.dll", SetLastError=true)]
public static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);
"@ -Name VhdxVtConsole -Namespace VhdxBuild -PassThru -ErrorAction Stop
        $handle = $vt::GetStdHandle(-11)
        $mode = [uint32]0
        if ($vt::GetConsoleMode($handle, [ref]$mode)) {
            [void]$vt::SetConsoleMode($handle, ($mode -bor 0x4))
        }
    }
    catch {
        # Older hosts without VT support fall back to the plain ASCII logo
    }
}

function Test-MenuAnsiSupported {
    try {
        if ($env:NO_COLOR) { return $false }
        if ($Host.UI.SupportsVirtualTerminal) { return $true }
        if ($env:WT_SESSION -or $env:TERM_PROGRAM -or $env:TERM) { return $true }
        return $false
    }
    catch {
        return $false
    }
}

function Get-ServerLogoLines {
    # Truecolor pixel-art logo when the console supports ANSI, plain ASCII fallback otherwise.
    param([switch]$Plain)

    if (-not $Plain -and $script:serverLogoAnsiB64.Count -gt 0) {
        $decoded = @()
        foreach ($b64 in $script:serverLogoAnsiB64) {
            $decoded += [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
        }
        return $decoded
    }

    return @(
        "      +--------------+              ",
        "      | ## ## ## ##  |   +--------+ ",
        "      | ## ## ## ##  |   | ## ##  | ",
        "      | ## ## ## ##  |   | ## ##  | ",
        "      | ## ## ## ##  |   | ## ##  | ",
        "      |          (o) |   |    (o) | ",
        "      +--------------+   +--------+ "
    )
}

function Write-ColoredLogoLine {
    param([string]$Line)

    foreach ($ch in $Line.ToCharArray()) {
        $color = "Cyan"
        switch ($ch) {
            "#" { $color = "Cyan" }
            "+" { $color = "DarkCyan" }
            "-" { $color = "DarkCyan" }
            "|" { $color = "DarkCyan" }
            "(" { $color = "Yellow" }
            ")" { $color = "Yellow" }
            "o" { $color = "Yellow" }
            " " { $color = "Cyan" }
            default { $color = "DarkCyan" }
        }
        Write-Host $ch -NoNewline -ForegroundColor $color
    }
}

function Get-AnsiVisibleLength {
    # Counts printable characters only (strips CSI / OSC escape sequences).
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) {
        return 0
    }

    $stripped = [regex]::Replace($Text, '\x1b\[[0-9;?]*[ -/]*[@-~]', '')
    $stripped = [regex]::Replace($stripped, '\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)', '')
    return $stripped.Length
}

function Get-PaddedAnsiLine {
    param(
        [string]$Line,
        [int]$Width
    )

    $visible = Get-AnsiVisibleLength -Text $Line
    if ($visible -ge $Width) {
        return $Line
    }

    return ($Line + (" " * ($Width - $visible)))
}

function Write-FastfetchInfoRow {
    # Fastfetch-style aligned "label: value" (colons and values in one column).
    param(
        [string]$Label,
        [string]$Value,
        [int]$LabelWidth = 8,
        [int]$IndentWidth = 0,
        # Columns already consumed before this call - the logo and the gap after it,
        # which Show-MenuHeader writes itself. Without it this function believes the
        # row starts at column zero.
        [int]$ReservedWidth = 0
    )

    # A value that does not fit WRAPS, and the wrapped part lands in the logo's
    # columns on the next line - straight through the artwork. Truncating is the only
    # honest option: the header is a summary, and a summary that redraws the screen
    # badly is worse than one that says the path ends in three dots.
    # The label is measured, not assumed. $LabelWidth is the column it is padded TO,
    # and a longer label simply overruns it - budgeting for eight when twelve are
    # written leaves the value four columns too long, which is exactly enough to wrap
    # it into the logo.
    $labelCells = [Math]::Max($LabelWidth, $Label.Length)
    $available = (Get-ConsoleWidth) - 1 - $ReservedWidth - $IndentWidth - $labelCells - 2
    if ($available -lt 8) { $available = 8 }
    if ($Value.Length -gt $available) {
        $Value = $Value.Substring(0, $available - 3) + "..."
    }

    if ($IndentWidth -gt 0) {
        Write-Host (" " * $IndentWidth) -NoNewline
    }
    $paddedLabel = ("{0,-$LabelWidth}" -f $Label)
    Write-Studio -Text $paddedLabel -Key "accent" -NoNewline
    Write-Studio -Text ": " -Key "accent" -NoNewline
    Write-Studio -Text $Value -Key "fg"
}

function Show-MenuHeader {
    # Fastfetch-style header: colored server logo (left) + aligned facts (right).
    param(
        [string]$Title = "Builder",
        [hashtable]$StatusLines,
        [string]$Subtitle
    )

    Enable-MenuVtProcessing
    Clear-Host
    Write-Host ""

    $useAnsi = Test-MenuAnsiSupported
    $logo = @(Get-ServerLogoLines -Plain:(-not $useAnsi))
    $logoWidth = 36
    if ($useAnsi) {
        $logoWidth = [int]$script:serverLogoAnsiWidth
    }
    $pad = " " * $logoWidth
    $labelWidth = 8

    $info = New-Object System.Collections.Generic.List[object]
    $info.Add([pscustomobject]@{ Label = "toolkit"; Value = $scriptName; Accent = $true }) | Out-Null
    $info.Add([pscustomobject]@{ Label = "menu"; Value = $Title; Accent = $false }) | Out-Null
    if (-not [string]::IsNullOrWhiteSpace($Subtitle)) {
        $info.Add([pscustomobject]@{ Label = "section"; Value = $Subtitle; Accent = $false }) | Out-Null
    }
    $info.Add([pscustomobject]@{ Label = ""; Value = ""; Accent = $false }) | Out-Null

    if ($StatusLines) {
        foreach ($key in $StatusLines.Keys) {
            $info.Add([pscustomobject]@{
                    Label  = ([string]$key).ToLowerInvariant()
                    Value  = [string]$StatusLines[$key]
                    Accent = $false
                }) | Out-Null
        }
        $info.Add([pscustomobject]@{ Label = ""; Value = ""; Accent = $false }) | Out-Null
    }

    $info.Add([pscustomobject]@{ Label = "host"; Value = $env:COMPUTERNAME; Accent = $false }) | Out-Null
    $info.Add([pscustomobject]@{ Label = "user"; Value = $env:USERNAME; Accent = $false }) | Out-Null
    $info.Add([pscustomobject]@{ Label = "shell"; Value = ("PS " + $PSVersionTable.PSVersion.ToString()); Accent = $false }) | Out-Null

    $rows = [Math]::Max($logo.Count, $info.Count)
    for ($i = 0; $i -lt $rows; $i++) {
        Write-Host "  " -NoNewline

        if ($i -lt $logo.Count) {
            if ($useAnsi) {
                $line = Get-PaddedAnsiLine -Line $logo[$i] -Width $logoWidth
                Write-Host $line -NoNewline
            }
            else {
                $line = $logo[$i]
                if ($line.Length -lt $logoWidth) {
                    $line = $line + (" " * ($logoWidth - $line.Length))
                }
                elseif ($line.Length -gt $logoWidth) {
                    $line = $line.Substring(0, $logoWidth)
                }
                Write-ColoredLogoLine -Line $line
            }
        }
        else {
            Write-Host $pad -NoNewline
        }

        Write-Host "   " -NoNewline

        if ($i -lt $info.Count) {
            $row = $info[$i]
            if ([string]::IsNullOrWhiteSpace($row.Label) -and [string]::IsNullOrWhiteSpace($row.Value)) {
                Write-Host ""
                continue
            }
            if ($row.Accent) {
                Write-Studio -Text $row.Value -Key "fg"
            }
            else {
                # The two-space indent Show-MenuHeader writes before the logo counts too: the
                # row starts at column 2, not column 0 - logo, the three-space gap, that indent.
                Write-FastfetchInfoRow -Label $row.Label -Value $row.Value -LabelWidth $labelWidth -ReservedWidth ($logoWidth + 5)
            }
        }
        else {
            Write-Host ""
        }
    }

    Write-Host ""
    Write-Studio -Text ("  " + ("-" * 62)) -Key "muted"
    Write-Host ""
}

# ---------------------------[ Flicker-Free Repaint ]---------------------------
# Every interactive blade used to redraw itself from the top on each keypress:
# Clear-Host, the logo, the header, then the list. On a short list that reads as a
# blink; on the 251-locale and 419-zone lists it is a full page of writing per arrow
# key, and the screen visibly flashes.
#
# The header and the heading do not change while a list is being walked, so they are
# drawn ONCE and the cursor is parked underneath them. Each keypress rewinds to that
# spot, wipes what is below it and writes the list again - the top of the screen is
# never touched, so there is nothing to flash.
#
# Where the host cannot report or set a cursor position - ISE, a redirected console,
# a terminal with no VT - every one of these returns false and the caller falls back
# to the full redraw it always did.

function Get-MenuCursorAnchor {
    if (-not (Test-MenuHostSupported)) { return $null }
    if (-not (Test-MenuAnsiSupported)) { return $null }
    try { return $Host.UI.RawUI.CursorPosition }
    catch { return $null }
}

function Set-MenuCursorAnchor {
    param($Anchor)

    if ($null -eq $Anchor) { return $false }
    if (-not (Test-MenuHostSupported)) { return $false }
    try {
        $Host.UI.RawUI.CursorPosition = $Anchor
        return $true
    }
    catch {
        # The buffer scrolled and the row the anchor names is gone. Saying so is what
        # makes the caller draw the whole screen again instead of writing the list
        # somewhere arbitrary.
        return $false
    }
}

function Clear-MenuBelowCursor {
    # ESC[0J - erase from the cursor to the end of the screen. Clear-Host would take
    # the header and the logo with it, and redrawing those is the flicker.
    if (-not (Test-MenuAnsiSupported)) { return $false }
    try {
        Write-Host ("{0}[0J" -f [char]27) -NoNewline
        return $true
    }
    catch {
        return $false
    }
}

function Test-MenuWindowScrolled {
    # A repaint that pushes past the bottom scrolls the buffer, and every row above -
    # the anchor included - moves up by however far it went. The anchor is then a lie,
    # so the caller is told to take a fresh one.
    param($TopBefore)

    if ($null -eq $TopBefore) { return $false }
    try { return ($Host.UI.RawUI.WindowPosition.Y -ne $TopBefore) }
    catch { return $true }
}

function Get-MenuWindowTop {
    if (-not (Test-MenuHostSupported)) { return $null }
    try { return [int]$Host.UI.RawUI.WindowPosition.Y }
    catch { return $null }
}

# ---------------------------[ Blade Navigation ]---------------------------
# Every blade answers one of three ways: a value, $null (Esc/Q - the whole wizard is
# cancelled, as it always was) or $script:MenuBackId (Backspace - step back one blade).
# Back is a string rather than a second return channel so a blade that is not offered
# it never produces it, and a caller that does not ask for it never has to look.
$script:MenuBackId = "__back__"

function Test-MenuBack {
    param($Value)
    return ($Value -is [string] -and $Value -eq $script:MenuBackId)
}

function Test-BladeAnswer {
    # True for a real answer - not a cancel, not a step back. An empty array from a
    # multi-select is an answer: "continue with none of these".
    param($Value)
    if ($null -eq $Value) { return $false }
    return -not (Test-MenuBack -Value $Value)
}

function Get-BladeLegend {
    <#
        The key legend under a blade, as one line.

        One builder for every blade so none can leave it out - which is how several
        ended up with a closing rule and nothing under it. Only the keys that belong to
        the blade are passed; Backspace and Esc are appended here, always last and
        always spelt the same.

        Always ONE line: the blades pass few enough keys that the longest legend fits
        an 80-column console. A key that is there but not worth the width - PgUp/PgDn,
        Home/End, Q beside Esc - still works and is simply not listed.
    #>
    param(
        [string[]]$Keys = @(),
        [switch]$AllowBack,
        # No cursor keys (ISE, redirected console): typed commands instead of keys.
        [switch]$LineMode
    )

    $parts = @($Keys | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($LineMode) {
        if ($AllowBack) { $parts += "B back" }
        $parts += "Q cancel"
    }
    else {
        if ($AllowBack) { $parts += "Backspace back" }
        $parts += "Esc cancel"
    }
    return ($parts -join "   ")
}

function Write-BladeLegend {
    # The closing rule, the legend, and the blank line under it - the foot of every
    # blade. The caller writes the blank line ABOVE the rule, as every blade already did.
    param(
        [string[]]$Keys = @(),
        [switch]$AllowBack,
        [switch]$LineMode
    )

    Write-Studio -Text ("  " + ("-" * 62)) -Key "muted"
    Write-Studio -Text ("  " + (Get-BladeLegend -Keys $Keys -AllowBack:$AllowBack -LineMode:$LineMode)) -Key "muted"
    Write-Host ""
}

function Read-BladeText {
    <#
        One typed answer, read key by key rather than through Read-Host, so a typing
        blade keeps the keys every other blade has: Enter answers, Esc cancels the
        wizard, and Backspace on an empty field steps back a blade.

        Returns what was typed (possibly empty - the caller applies its own default),
        $null for Esc, or $script:MenuBackId.

        Backspace deletes first and only steps back once the field is empty AND no
        Backspace has landed in the last 400 ms. Holding the key to clear a long entry
        auto-repeats every ~30 ms, so a held key empties the field and stops there;
        stepping back takes a second, deliberate press.
    #>
    param(
        [string]$Prompt,
        [switch]$AllowBack
    )

    if (-not (Test-MenuHostSupported)) {
        $raw = Read-Host $Prompt
        # A lone B is Back, as on every line-mode blade. Nothing typed here is ever
        # just that letter.
        if ($AllowBack -and ([string]$raw).Trim() -match "^[Bb]$") { return $script:MenuBackId }
        return [string]$raw
    }

    if (-not [string]::IsNullOrEmpty($Prompt)) {
        Write-Studio -Text "${Prompt}: " -Key "fg" -NoNewline
    }
    $buffer = New-Object System.Text.StringBuilder
    $sinceBackspace = $null

    while ($true) {
        $key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
        $virtualKey = [int]$key.VirtualKeyCode
        $character = $key.Character

        if ($virtualKey -eq 13) {
            Write-Host ""
            return $buffer.ToString()
        }
        if ($virtualKey -eq 27) {
            Write-Host ""
            return $null
        }
        if ($virtualKey -eq 8) {
            $recent = ($null -ne $sinceBackspace -and $sinceBackspace.ElapsedMilliseconds -lt 400)
            if ($buffer.Length -gt 0) {
                [void]$buffer.Remove($buffer.Length - 1, 1)
                Write-Host ("{0} {0}" -f [char]8) -NoNewline
            }
            elseif ($AllowBack -and -not $recent) {
                Write-Host ""
                return $script:MenuBackId
            }
            $sinceBackspace = [System.Diagnostics.Stopwatch]::StartNew()
            continue
        }
        # Printable characters only. A cursor key or a function key has a NUL character,
        # and Tab would put a character the field cannot show into the answer.
        if ([int]$character -ge 32) {
            [void]$buffer.Append($character)
            Write-Host $character -NoNewline
        }
    }
}

function Show-Menu {
    param(
        [string]$Title,
        [object[]]$Items,
        [int]$SelectedIndex = 0,
        [hashtable]$StatusLines,
        [string]$Subtitle,
        [scriptblock]$PreItems,
        # Field label printed immediately above the option list, same shape as the
        # VHDX form. The fastfetch header alone is too far from the list to read as
        # a question - without this, pickers get mistaken for something else.
        [string]$Heading,
        [string]$HeadingHint,
        # Backspace returns $script:MenuBackId. Off on a wizard's first blade, where
        # there is nothing to go back to.
        [switch]$AllowBack,
        # Wins over SelectedIndex when it names an item: a blade revisited through
        # Back opens on the answer it was given, not on its default.
        [string]$SelectedId
    )

    if (-not $Items -or $Items.Count -eq 0) {
        throw "Show-Menu requires at least one item."
    }
    if (-not [string]::IsNullOrWhiteSpace($SelectedId)) {
        $idAt = [array]::IndexOf(@($Items | ForEach-Object { [string]$_.Id }), $SelectedId)
        if ($idAt -ge 0) { $SelectedIndex = $idAt }
    }

    # An item carrying Separator = $true is drawn but never lands under the caret: it is
    # a blank line or a plain label used to group a long list. Navigation steps over it,
    # so the arrow keys never stop on something that cannot be chosen.
    $isSelectable = {
        param([int]$At)
        if ($At -lt 0 -or $At -ge $Items.Count) { return $false }
        return -not [bool]$Items[$At].Separator
    }
    # $Step is ALWAYS passed parenthesised at the call sites: a bare -1 is read as a
    # parameter name, lands in $args, and leaves $Step at zero - a walk that never walks.
    $nextSelectable = {
        param([int]$From, [int]$Step)
        $at = $From
        # One full lap at most - a list that is nothing but separators has no answer,
        # and walking for ever looking for one is the wrong way to say so.
        #
        # The counter is $hops and NOT $step: PowerShell variable names are case
        # insensitive, so a `for ($step = 0; ...)` here is the same variable as the
        # $Step parameter and zeroes it on the loop's first statement. The walk then
        # adds nothing each time round and every caret movement silently does nothing.
        for ($hops = 0; $hops -lt $Items.Count; $hops++) {
            $at = $at + $Step
            if ($at -lt 0) { $at = $Items.Count - 1 }
            if ($at -ge $Items.Count) { $at = 0 }
            if (& $isSelectable $at) { return $at }
        }
        return $From
    }

    $index = $SelectedIndex
    if ($index -lt 0) { $index = 0 }
    if ($index -ge $Items.Count) { $index = $Items.Count - 1 }
    if (-not (& $isSelectable $index)) { $index = & $nextSelectable $index 1 }

    $useRawUi = Test-MenuHostSupported
    $maxVisible = 16

    # Type to find, on a list long enough to page - 251 locales and 419 time zones are
    # a long walk by arrow key. Letters build a search shown under the list, and every
    # one moves the caret to the best match: a label that starts with it, then a word
    # inside a label that does (Europe/Berlin for "ber", "(UTC+01:00) Amsterdam,
    # Berlin" for "berlin"), then the text anywhere. The search stays until Up/Down
    # clears it; Backspace edits it, as in a text field, and steps back a blade only
    # once it is empty. Q is a letter here, so only Esc cancels.
    $findable = $useRawUi -and ($Items.Count -gt $maxVisible)
    $findText = ""
    $findMatch = {
        param([string]$Text)
        $needle = $Text.Trim().ToLowerInvariant()
        if ($needle.Length -eq 0) { return -1 }
        foreach ($tier in 1..3) {
            for ($at = 0; $at -lt $Items.Count; $at++) {
                if (-not (& $isSelectable $at)) { continue }
                $label = ([string]$Items[$at].Label).Trim().ToLowerInvariant()
                $hit = switch ($tier) {
                    1 { $label.StartsWith($needle) }
                    2 { @($label -split "[^a-z0-9+]+" | Where-Object { $_.StartsWith($needle) }).Count -gt 0 }
                    3 { $label.Contains($needle) }
                }
                if ($hit) { return $at }
            }
        }
        return -1
    }

    # The header and the heading are the same on every pass, so they are written once
    # and the list below them is what a keypress rewrites. $anchor is where that list
    # starts; a null one means "draw the whole screen", which is also what happens when
    # the host cannot place a cursor or the buffer has scrolled under us.
    $anchor = $null
    $windowTop = $null

    while ($true) {
        $repainted = $false
        if ($null -ne $anchor -and -not (Test-MenuWindowScrolled -TopBefore $windowTop)) {
            if (Set-MenuCursorAnchor -Anchor $anchor) {
                $repainted = (Clear-MenuBelowCursor)
                if (-not $repainted) { $anchor = $null }
            }
            else {
                $anchor = $null
            }
        }

        if (-not $repainted) {
            Show-MenuHeader -Title $Title -StatusLines $StatusLines -Subtitle $Subtitle

            if ($PreItems) {
                & $PreItems
            }

            if (-not [string]::IsNullOrWhiteSpace($Heading)) {
                Write-Studio -Text "  $Heading" -Key "fg"
                if (-not [string]::IsNullOrWhiteSpace($HeadingHint)) {
                    Write-Studio -Text "  $HeadingHint" -Key "muted"
                }
                Write-Host ""
            }

            $anchor = Get-MenuCursorAnchor
        }

        $windowStart = 0
        if ($Items.Count -gt $maxVisible) {
            $windowStart = $index - [math]::Floor($maxVisible / 2)
            if ($windowStart -lt 0) { $windowStart = 0 }
            if (($windowStart + $maxVisible) -gt $Items.Count) {
                $windowStart = $Items.Count - $maxVisible
            }
        }
        $windowEnd = [Math]::Min(($windowStart + $maxVisible - 1), ($Items.Count - 1))

        if ($windowStart -gt 0) {
            Write-Studio -Text "    ..." -Key "muted"
        }

        for ($i = $windowStart; $i -le $windowEnd; $i++) {
            $item  = $Items[$i]
            $label = if ($item.Label) { [string]$item.Label } else { [string]$item }
            $selected = ($i -eq $index)

            if ($item.Separator) {
                # Read the label off the item, NOT from $label above. That line falls
                # back to [string]$item when Label is empty - which is what lets a menu
                # be given plain strings instead of objects - and a blank separator has
                # exactly that empty Label, so it was rendering as the object's own
                # ToString: "@{Id=__gap__; Label=; Separator=True}".
                $separatorText = [string]$item.Label
                # Two spaces of indent so a separator that carries text lines up with
                # the rows around it, and a blank one is simply a blank line.
                if ([string]::IsNullOrWhiteSpace($separatorText)) { Write-Host "" }
                else { Write-Studio -Text "  $separatorText" -Key "accent" }
                continue
            }

            if ($selected) {
                Write-Studio -Text "  > " -Key "accent" -NoNewline
                Write-Studio -Text $label -Key "fg"
            }
            else {
                Write-Host "    " -NoNewline
                Write-Studio -Text $label -Key "muted"
            }
        }

        if ($windowEnd -lt ($Items.Count - 1)) {
            Write-Studio -Text "    ..." -Key "muted"
        }

        if ($findable -and $findText.Length -gt 0) {
            Write-Host ""
            Write-Studio -Text "  find: " -Key "muted" -NoNewline
            Write-Studio -Text $findText -Key "accent" -NoNewline
            if ((& $findMatch $findText) -lt 0) { Write-Studio -Text "   no match" -Key "muted" } else { Write-Host "" }
        }

        Write-Host ""
        if ($findable) {
            Write-BladeLegend -Keys @("Up/Down move", "type to find", "Enter select") -AllowBack:$AllowBack
        }
        elseif ($useRawUi) {
            Write-BladeLegend -Keys @("Up/Down move", "Enter select") -AllowBack:$AllowBack
        }
        else {
            Write-BladeLegend -Keys @("Enter number + Enter") -AllowBack:$AllowBack -LineMode
        }

        # Read when the frame is COMPLETE, never half way through it. A frame taller
        # than the window scrolls as its last lines are written, so a top measured
        # before the list was drawn always disagrees with the one measured after - and
        # the guard then declared a scroll on every single keypress and redrew the
        # whole screen. That is the flicker coming back on exactly the tall blades:
        # the build summary, a long feature list. Measured here the number settles
        # after the first paint and the repaint path is used from then on.
        $windowTop = Get-MenuWindowTop

        if ($useRawUi) {
            $key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
            $virtualKey = [int]$key.VirtualKeyCode
            $charKey = [string]$key.Character

            if ($virtualKey -eq 38) {
                $findText = ""
                $index = & $nextSelectable $index (-1)
                continue
            }
            if ($virtualKey -eq 40) {
                $findText = ""
                $index = & $nextSelectable $index 1
                continue
            }
            if ($virtualKey -eq 33) {
                $target = [Math]::Max(0, $index - $maxVisible)
                if (& $isSelectable $target) { $index = $target }
                else { $index = & $nextSelectable $target 1 }
                continue
            }
            if ($virtualKey -eq 34) {
                $target = [Math]::Min($Items.Count - 1, $index + $maxVisible)
                if (& $isSelectable $target) { $index = $target }
                else { $index = & $nextSelectable $target (-1) }
                continue
            }
            if ($virtualKey -eq 36) {
                $index = if (& $isSelectable 0) { 0 } else { & $nextSelectable 0 1 }
                continue
            }
            if ($virtualKey -eq 35) {
                $last = $Items.Count - 1
                $index = if (& $isSelectable $last) { $last } else { & $nextSelectable $last (-1) }
                continue
            }
            if ($virtualKey -eq 13) {
                if (-not (& $isSelectable $index)) { continue }
                return $Items[$index].Id
            }
            if ($virtualKey -eq 8 -and $findText.Length -gt 0) {
                $findText = $findText.Substring(0, $findText.Length - 1)
                $found = & $findMatch $findText
                if ($found -ge 0) { $index = $found }
                continue
            }
            if ($virtualKey -eq 8 -and $AllowBack) {
                return $script:MenuBackId
            }
            if ($virtualKey -eq 27) {
                return $null
            }
            if ($findable -and [int]$key.Character -ge 32) {
                $findText += [string]$key.Character
                $found = & $findMatch $findText
                if ($found -ge 0) { $index = $found }
                continue
            }
            if ($charKey -eq "q" -or $charKey -eq "Q") {
                return $null
            }
        }
        else {
            $raw = Read-Host "Select"
            if ([string]::IsNullOrWhiteSpace($raw)) { continue }
            if ($raw -match "^[Qq]$") { return $null }
            if ($AllowBack -and $raw -match "^[Bb]$") { return $script:MenuBackId }
            if ($raw -match "^\d+$") {
                $num = [int]$raw
                if ($num -ge 1 -and $num -le $Items.Count -and (& $isSelectable ($num - 1))) {
                    return $Items[$num - 1].Id
                }
            }
        }
    }
}

function Show-NoteBlade {
    <#
        A blade with something to read and nothing to choose: the text, then the legend.
        Enter goes on, Backspace goes back, Esc cancels - the same keys every other blade
        has, with no row to put a caret on. Returns "continue", $null or
        $script:MenuBackId.
    #>
    param(
        [string]$Title,
        [string[]]$Lines,
        [System.Collections.IDictionary]$StatusLines,
        [switch]$AllowBack
    )

    Show-MenuHeader -Title $Title -StatusLines $StatusLines
    foreach ($line in $Lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { Write-Host "" }
        else { Write-Studio -Text "  $line" -Key "muted" }
    }
    Write-Host ""

    if (-not (Test-MenuHostSupported)) {
        Write-BladeLegend -Keys @("Enter continue") -AllowBack:$AllowBack -LineMode
        $raw = Read-Host
        if ($raw -match "^[Qq]$") { return $null }
        if ($AllowBack -and $raw -match "^[Bb]$") { return $script:MenuBackId }
        return "continue"
    }

    Write-BladeLegend -Keys @("Enter continue") -AllowBack:$AllowBack
    while ($true) {
        $key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
        $virtualKey = [int]$key.VirtualKeyCode
        $charKey = [string]$key.Character
        if ($virtualKey -eq 13) { return "continue" }
        if ($virtualKey -eq 8 -and $AllowBack) { return $script:MenuBackId }
        if ($virtualKey -eq 27 -or $charKey -eq "q" -or $charKey -eq "Q") { return $null }
    }
}

function Show-MultiSelectMenu {
    param(
        [string]$Title,
        [object[]]$Items,
        [hashtable]$StatusLines,
        [switch]$AllowEmpty,
        [string]$Subtitle = "",
        # Free lines rendered above the list, for a menu whose consequences do not fit
        # in a subtitle. Kept as an array so the caller controls where each line breaks
        # rather than trusting a terminal width nobody measured.
        [string[]]$Note = @(),
        # One emphasised line above the note - bold where the host can draw it, bright
        # white where it cannot. For the sentence a reader must not skim past.
        [string]$NoteHeadline = "",
        # Free lines rendered directly under a section header, keyed by section name.
        # For the sentence that belongs to one group of rows rather than the whole menu.
        [hashtable]$SectionNotes = @{},
        # Label and hint right above the rows, as Show-Menu draws them.
        [string]$Heading,
        [string]$HeadingHint,
        # Backspace returns $script:MenuBackId - see Show-Menu.
        [switch]$AllowBack
    )

    if (-not $Items -or $Items.Count -eq 0) {
        throw "Show-MultiSelectMenu requires at least one item."
    }

    # A locked row is shown and never reached: it is there to say what is already
    # decided - what the bake installs whatever anyone ticks - beside what is not.
    # The cursor skips it, Space does nothing to it, and it is not in the answer.
    #
    # A row can also be locked ON by another row: ForcedBy names the id whose selection
    # decides it for the reader (CIS Level 2 turns Prefer IPv4 on). While that row is
    # picked this one is drawn ticked and greyed with its ForcedNote; let go of it and the
    # row is the reader's again, with whatever it was set to before.
    $isForced = { param($row) $null -ne $row.PSObject.Properties["ForcedBy"] -and [bool]$selected[[string]$row.ForcedBy] }
    $isLocked = { param($row) [bool]$row.IsLocked -or (& $isForced $row) }

    $selected = @{}
    foreach ($item in $Items) {
        $selected[[string]$item.Id] = [bool]$item.Selected
    }

    # Rows that share a RadioGroup are one choice out of several, drawn (*) / ( ) like the
    # VHDX form's Fixed and Dynamic: Space picks the row and lets go of the others, and
    # the picked row's id is in the answer like any ticked one.
    $radioGroup = { param($row) if ($row.PSObject.Properties["RadioGroup"]) { [string]$row.RadioGroup } else { "" } }
    $toggle = {
        param($row)
        $group = & $radioGroup $row
        if ([string]::IsNullOrEmpty($group)) {
            $selected[[string]$row.Id] = -not $selected[[string]$row.Id]
            return
        }
        foreach ($other in $Items) {
            if ((& $radioGroup $other) -eq $group) { $selected[[string]$other.Id] = $false }
        }
        $selected[[string]$row.Id] = $true
    }

    $index = 0
    while ($index -lt $Items.Count -and (& $isLocked $Items[$index])) { $index++ }
    if ($index -ge $Items.Count) { $index = 0 }

    $useRawUi = Test-MenuHostSupported
    $hasSections = (@($Items | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_.Section) })).Count -gt 0

    # No Continue row: Enter continues from any row, and the legend says so.
    $rows = @($Items)

    # Header and notes once, the rows on every keypress - see the repaint helpers.
    $anchor = $null
    $windowTop = $null

    while ($true) {
        $repainted = $false
        if ($null -ne $anchor -and -not (Test-MenuWindowScrolled -TopBefore $windowTop)) {
            if (Set-MenuCursorAnchor -Anchor $anchor) {
                $repainted = (Clear-MenuBelowCursor)
                if (-not $repainted) { $anchor = $null }
            }
            else {
                $anchor = $null
            }
        }

        if (-not $repainted) {
            Show-MenuHeader -Title $Title -StatusLines $StatusLines -Subtitle $Subtitle

            if (-not [string]::IsNullOrWhiteSpace($NoteHeadline)) {
                if (Test-MenuAnsiSupported) {
                    $esc = [char]27
                    Write-Studio -Text "  $esc[1m$NoteHeadline$esc[0m" -Key "fg"
                }
                else {
                    Write-Studio -Text "  $NoteHeadline" -Key "fg"
                }
                Write-Host ""
            }

            if ($Note.Count -gt 0) {
                foreach ($line in $Note) {
                    # A blank entry is a paragraph break, not two spaces of trailing whitespace.
                    if ([string]::IsNullOrWhiteSpace($line)) { Write-Host "" }
                    else { Write-Studio -Text "  $line" -Key "muted" }
                }
                Write-Host ""
            }

            if (-not [string]::IsNullOrWhiteSpace($Heading)) {
                Write-Studio -Text "  $Heading" -Key "fg"
                if (-not [string]::IsNullOrWhiteSpace($HeadingHint)) {
                    Write-Studio -Text "  $HeadingHint" -Key "muted"
                }
                Write-Host ""
            }

            $anchor = Get-MenuCursorAnchor
        }

        $lastSection = $null
        for ($i = 0; $i -lt $rows.Count; $i++) {
            $item  = $rows[$i]
            $isSelectedRow = ($i -eq $index)
            $indent = if ($hasSections) { "  " } else { "" }

            $section = [string]$item.Section
            if (-not [string]::IsNullOrWhiteSpace($section) -and $section -ne $lastSection) {
                # A blank line before every heading but the first, and none after it:
                # the heading belongs to the rows under it, so the gap goes between the
                # groups rather than between a group's name and its contents. Build-Vms
                # draws its own sections the same way.
                #
                # Accent, as every group header in every list is - Show-Menu's separators,
                # Build-Vms' config groups. White (fg) belongs to the blade's own heading
                # above the list; a group inside the list must not read as another one.
                if ($null -ne $lastSection) { Write-Host "" }
                Write-Studio -Text "  $section" -Key "accent"
                # A section that carries a note keeps its blank lines: the note is a
                # paragraph, and a paragraph jammed against rows reads as a row.
                if ($SectionNotes.ContainsKey($section)) {
                    Write-Host ""
                    foreach ($line in @($SectionNotes[$section])) {
                        if ([string]::IsNullOrWhiteSpace($line)) { Write-Host "" }
                        else { Write-Studio -Text "  $line" -Key "muted" }
                    }
                    Write-Host ""
                }
                $lastSection = $section
            }

            $id    = [string]$item.Id
            $mark  = if (-not [string]::IsNullOrEmpty((& $radioGroup $item))) { if ($selected[$id]) { "(*)" } else { "( )" } }
                     elseif ($selected[$id]) { "[x]" } else { "[ ]" }
            $label = "$mark  $($item.Label)"

            # Drawn like a ticked row that cannot be untucked, and never with the
            # cursor on it - the cursor is a promise that Space will do something.
            if (& $isLocked $item) {
                if (& $isForced $item) { $label = "[x]  $($item.Label)  - $($item.ForcedNote)" }
                Write-Host "    $indent" -NoNewline
                Write-Studio -Text $label -Key "muted"
                continue
            }

            if ($isSelectedRow) {
                Write-Studio -Text "  $indent> " -Key "accent" -NoNewline
                Write-Studio -Text $label -Key "fg"
            }
            else {
                Write-Host "    $indent" -NoNewline
                Write-Studio -Text $label -Key "muted"
            }
        }

        Write-Host ""
        if ($useRawUi) {
            Write-BladeLegend -Keys @("Up/Down move", "Space toggle", "Enter continue") -AllowBack:$AllowBack
        }
        else {
            Write-BladeLegend -Keys @("Number toggles", "blank Enter continues") -AllowBack:$AllowBack -LineMode
        }

        # Read when the frame is COMPLETE, never half way through it. A frame taller
        # than the window scrolls as its last lines are written, so a top measured
        # before the list was drawn always disagrees with the one measured after - and
        # the guard then declared a scroll on every single keypress and redrew the
        # whole screen. That is the flicker coming back on exactly the tall blades:
        # the build summary, a long feature list. Measured here the number settles
        # after the first paint and the repaint path is used from then on.
        $windowTop = Get-MenuWindowTop

        if ($useRawUi) {
            $key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
            $virtualKey = [int]$key.VirtualKeyCode
            $charKey = [string]$key.Character

            if ($virtualKey -eq 38) {
                # Step until the row can be landed on. Bounded by the row count, so a
                # list that somehow locked every row stops rather than spinning.
                for ($step = 0; $step -lt $rows.Count; $step++) {
                    $index = if ($index -le 0) { $rows.Count - 1 } else { $index - 1 }
                    if (-not (& $isLocked $rows[$index])) { break }
                }
                continue
            }
            if ($virtualKey -eq 40) {
                for ($step = 0; $step -lt $rows.Count; $step++) {
                    $index = if ($index -ge ($rows.Count - 1)) { 0 } else { $index + 1 }
                    if (-not (& $isLocked $rows[$index])) { break }
                }
                continue
            }
            if ($virtualKey -eq 32) {
                # Nothing to toggle on a locked row.
                if (& $isLocked $rows[$index]) { continue }
                & $toggle $rows[$index]
                continue
            }
            if ($virtualKey -eq 13) {
                $chosen = @()
                foreach ($item in $Items) {
                    if (& $isLocked $item) { continue }
                    $id = [string]$item.Id
                    if ($selected[$id]) {
                        $chosen += $id
                    }
                }
                if ($chosen.Count -eq 0 -and -not $AllowEmpty) {
                    continue
                }
                # Comma operator: a bare `return @()` unrolls to $null at the call site,
                # which every caller reads as "cancelled". An empty selection is an
                # answer - it means continue with none of these - and has to survive the
                # return intact to say so.
                return ,$chosen
            }
            if ($virtualKey -eq 8 -and $AllowBack) {
                return $script:MenuBackId
            }
            if ($virtualKey -eq 27 -or $charKey -eq "q" -or $charKey -eq "Q") {
                return $null
            }
        }
        else {
            $raw = Read-Host "Toggle number / empty Enter to confirm"
            if ($raw -match "^[Qq]$") { return $null }
            if ($AllowBack -and $raw -match "^[Bb]$") { return $script:MenuBackId }
            if ([string]::IsNullOrWhiteSpace($raw)) {
                $chosen = @()
                foreach ($item in $Items) {
                    if (& $isLocked $item) { continue }
                    $id = [string]$item.Id
                    if ($selected[$id]) {
                        $chosen += $id
                    }
                }
                if ($chosen.Count -eq 0 -and -not $AllowEmpty) { continue }
                return ,$chosen
            }
            if ($raw -match "^\d+$") {
                $num = [int]$raw
                if ($num -ge 1 -and $num -le $Items.Count -and -not (& $isLocked $Items[$num - 1])) {
                    & $toggle $Items[$num - 1]
                }
            }
        }
    }
}

function Get-WindowsDiskLayout {
    <#
        What a Windows gold's disk is made of, to the byte: EFI system partition, Microsoft
        reserved, Windows, recovery.

        The size someone asks for can mean two things. The disk: Windows then gets what the
        other three leave. Or C: itself - the number Explorer shows - and the disk is made
        larger by the other three. Windows then gets a megabyte on top of the round number:
        an NTFS volume is a few sectors smaller than its partition, and Explorer rounds
        down, so exactly 64 GB of partition reads as 63.9 GB.
    #>
    param(
        [int]$SizeGB,
        [bool]$SizeIsVolume
    )

    $efi = [int64]200MB
    $msr = [int64]128MB
    $recovery = [int64]$script:RecoveryPartitionBytes
    # The partition table: a megabyte in front (alignment), the backup header at the end.
    $table = [int64]2MB
    if ($SizeIsVolume) {
        $windows = [int64]$SizeGB * 1GB + 1MB
        $disk = $efi + $msr + $windows + $recovery + $table
    }
    else {
        $disk = [int64]$SizeGB * 1GB
        $windows = $disk - $efi - $msr - $recovery - $table
    }
    return [PSCustomObject]@{ Efi = $efi; Msr = $msr; Windows = $windows; Recovery = $recovery; Disk = $disk }
}

function Write-WindowsDiskLayout {
    # The layout as a bar and four figures. The two small partitions get two cells each -
    # to scale they would be a third of one.
    param([object]$Layout)

    $gb = { param([int64]$bytes) "{0:N2} GB" -f ($bytes / 1GB) }
    $mb = { param([int64]$bytes) "{0:N0} MB" -f ($bytes / 1MB) }
    $width = 56
    $recoveryCells = [math]::Max(3, [int][math]::Round($width * $Layout.Recovery / $Layout.Disk))
    $windowsCells = $width - 4 - $recoveryCells

    Write-Studio -Text "  Disk layout" -Key "fg"
    Write-Host "      " -NoNewline
    Write-Studio -Text ([string][char]0x2588 * 2) -Key "muted" -NoNewline
    Write-Studio -Text ([string][char]0x2592 * 2) -Key "muted" -NoNewline
    Write-Studio -Text ([string][char]0x2588 * $windowsCells) -Key "accent" -NoNewline
    Write-Studio -Text ([string][char]0x2593 * $recoveryCells) -Key "muted"
    foreach ($row in @(
            @("EFI system", (& $mb $Layout.Efi), "muted", ""),
            @("Microsoft reserved", (& $mb $Layout.Msr), "muted", ""),
            @("C:  Windows", (& $gb $Layout.Windows), "fg", "what Explorer shows as C:"),
            @("Recovery", (& $gb $Layout.Recovery), "muted", "WinRE"),
            @("Disk", (& $gb $Layout.Disk), "accent", "the VHDX, and every VM's system disk"))) {
        Write-Host "      " -NoNewline
        Write-Studio -Text ("{0,-20}{1,10}" -f $row[0], $row[1]) -Key $row[2] -NoNewline
        Write-Studio -Text $(if ($row[3]) { "   $($row[3])" } else { "" }) -Key "muted"
    }
}

function Show-VhdxConfigForm {
    # Single-screen VHDX config: size is a typed field, type is a toggle -
    # both live on one form instead of two sequential menu screens.
    param(
        [string]$Title = "Configure VHDX",
        [string]$Subtitle = "Disk size and provisioning type",
        [hashtable]$StatusLines,
        [int]$DefaultSizeGB = 64,
        [int]$MinSizeGB = 20,
        [int]$MaxSizeGB = 2048,
        [string]$DefaultType = "Fixed",
        # Backspace returns $script:MenuBackId - see Show-Menu.
        [switch]$AllowBack,
        # A Windows gold: offer "the size is C: itself" and draw what the disk is made of.
        # A Linux gold has one root partition that the guest grows, and nothing to offer.
        [switch]$ShowWindowsLayout,
        [bool]$DefaultSizeIsVolume = $true
    )

    # No descriptions beside the two names. Fixed and Dynamic are the words Hyper-V
    # itself uses and anyone choosing between them already knows which they want; the
    # sentence after each was two lines of screen restating that.
    $typeOptions = @(
        [PSCustomObject]@{ Id = "Fixed";   Label = "Fixed" }
        [PSCustomObject]@{ Id = "Dynamic"; Label = "Dynamic" }
    )

    if (-not (Test-MenuHostSupported)) {
        Show-MenuHeader -Title $Title -Subtitle $Subtitle -StatusLines $StatusLines
        Write-BladeLegend -Keys @("Enter confirm") -AllowBack:$AllowBack -LineMode
        $sizeGB = Read-BoundedInt -Prompt "VHDX size in GB" -DefaultValue $DefaultSizeGB -MinValue $MinSizeGB -MaxValue $MaxSizeGB -AllowBack:$AllowBack
        if (-not (Test-BladeAnswer -Value $sizeGB)) { return $sizeGB }
        $typeChoice = Read-Host "VHDX type: Fixed or Dynamic [$DefaultType]"
        if ([string]::IsNullOrWhiteSpace($typeChoice)) { $typeChoice = $DefaultType }
        if ($typeChoice -notin @("Fixed", "Dynamic")) { $typeChoice = $DefaultType }
        $lineSizeIsVolume = $false
        if ($ShowWindowsLayout) {
            $volumeChoice = Read-Host "Size is C: only (disk = C: + EFI + MSR + Recovery)? [$(if ($DefaultSizeIsVolume) { 'Y/n' } else { 'y/N' })]"
            $lineSizeIsVolume = if ([string]::IsNullOrWhiteSpace($volumeChoice)) { $DefaultSizeIsVolume } else { $volumeChoice -match "^[Yy]" }
        }
        return [PSCustomObject]@{ SizeGB = $sizeGB; Type = $typeChoice; SizeIsVolume = $lineSizeIsVolume }
    }

    $sizeText = [string]$DefaultSizeGB
    $selectedType = if ($DefaultType -eq "Dynamic") { "Dynamic" } else { "Fixed" }
    $sizeIsVolume = [bool]($ShowWindowsLayout -and $DefaultSizeIsVolume)
    # Rows: the size field, on a Windows gold what the size applies to (C: only, whole
    # disk), then Fixed and Dynamic - Up/Down walks all of them.
    $typeRowOffset = if ($ShowWindowsLayout) { 3 } else { 1 }
    $rowCount = $typeRowOffset + 2
    # Always open on the size field: parking on a type radio made the size look
    # like a fixed label nobody could edit.
    $cursor = 0
    $errorMessage = $null
    # Backspace on the size field deletes digits, and steps back only on a fresh press
    # into an empty field - the same guard Read-BladeText has.
    $sinceBackspace = $null

    # Typing a digit redraws this form. Redrawing the header with it made every
    # keystroke blink the screen - see the repaint helpers above Show-Menu.
    $anchor = $null
    $windowTop = $null

    while ($true) {
        $repainted = $false
        if ($null -ne $anchor -and -not (Test-MenuWindowScrolled -TopBefore $windowTop)) {
            if (Set-MenuCursorAnchor -Anchor $anchor) {
                $repainted = (Clear-MenuBelowCursor)
                if (-not $repainted) { $anchor = $null }
            }
            else {
                $anchor = $null
            }
        }

        if (-not $repainted) {
            Show-MenuHeader -Title $Title -Subtitle $Subtitle -StatusLines $StatusLines
            $anchor = Get-MenuCursorAnchor
        }

        Write-Studio -Text "  Disk size (GB)" -Key "fg"
        Write-Studio -Text "  Editable - type digits to change it, Backspace deletes." -Key "muted"
        Write-Host ""
        if ($cursor -eq 0) {
            Write-Studio -Text "    > " -Key "accent" -NoNewline
            Write-Studio -Text "$($sizeText)_" -Key "fg" -NoNewline
            Write-Studio -Text "   (default $DefaultSizeGB, range $MinSizeGB-$MaxSizeGB)" -Key "muted"
        }
        else {
            Write-Host "      " -NoNewline
            $shownSize = if ([string]::IsNullOrWhiteSpace($sizeText)) { "$DefaultSizeGB" } else { $sizeText }
            Write-Studio -Text $shownSize -Key "muted"
        }
        if ($ShowWindowsLayout) {
            Write-Host ""
            Write-Studio -Text "  Size applies to" -Key "fg"
            foreach ($scope in @(
                    @(1, $true,  "C: only     (disk = C: + EFI + MSR + Recovery)"),
                    @(2, $false, "Whole disk  (C: = disk - EFI - MSR - Recovery)"))) {
                $scopeLabel = "$(if ($sizeIsVolume -eq $scope[1]) { '(*)' } else { '( )' }) $($scope[2])"
                if ($cursor -eq $scope[0]) {
                    Write-Studio -Text "    > " -Key "accent" -NoNewline
                    Write-Studio -Text $scopeLabel -Key "fg"
                }
                else {
                    Write-Host "      " -NoNewline
                    Write-Studio -Text $scopeLabel -Key "muted"
                }
            }
            $shownGB = if ($sizeText -match "^\d+$" -and [int]$sizeText -gt 0) { [int]$sizeText } else { $DefaultSizeGB }
            Write-Host ""
            Write-WindowsDiskLayout -Layout (Get-WindowsDiskLayout -SizeGB $shownGB -SizeIsVolume $sizeIsVolume)
        }
        Write-Host ""
        Write-Studio -Text "  Type" -Key "fg"
        for ($i = 0; $i -lt $typeOptions.Count; $i++) {
            $opt = $typeOptions[$i]
            $rowIndex = $i + $typeRowOffset
            $mark = if ($opt.Id -eq $selectedType) { "(*)" } else { "( )" }
            $label = "$mark $($opt.Label)"
            if ($cursor -eq $rowIndex) {
                Write-Studio -Text "    > " -Key "accent" -NoNewline
                Write-Studio -Text $label -Key "fg"
            }
            else {
                Write-Host "      " -NoNewline
                Write-Studio -Text $label -Key "muted"
            }
        }

        if ($errorMessage) {
            Write-Host ""
            Write-Studio -Text "  $errorMessage" -Key "warn"
        }

        Write-Host ""
        # Typing digits is said on the form itself, beside the field.
        Write-BladeLegend -Keys @("Up/Down move", $(if ($ShowWindowsLayout) { "Space select" } else { "Space type" }), "Enter confirm") -AllowBack:$AllowBack

        # Read when the frame is COMPLETE, never half way through it. A frame taller
        # than the window scrolls as its last lines are written, so a top measured
        # before the list was drawn always disagrees with the one measured after - and
        # the guard then declared a scroll on every single keypress and redrew the
        # whole screen. That is the flicker coming back on exactly the tall blades:
        # the build summary, a long feature list. Measured here the number settles
        # after the first paint and the repaint path is used from then on.
        $windowTop = Get-MenuWindowTop

        $key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
        $virtualKey = [int]$key.VirtualKeyCode
        $charKey = [string]$key.Character

        # Esc only - the form takes typed input, and one cancel key on every blade that
        # does is easier to remember than a Q that works on some fields.
        if ($virtualKey -eq 27) {
            return $null
        }
        if ($virtualKey -eq 38) {
            $cursor = if ($cursor -le 0) { $rowCount - 1 } else { $cursor - 1 }
            continue
        }
        if ($virtualKey -eq 40) {
            $cursor = if ($cursor -ge ($rowCount - 1)) { 0 } else { $cursor + 1 }
            continue
        }
        if ($virtualKey -eq 8) {
            $recent = ($null -ne $sinceBackspace -and $sinceBackspace.ElapsedMilliseconds -lt 400)
            $sinceBackspace = [System.Diagnostics.Stopwatch]::StartNew()
            if ($cursor -eq 0 -and $sizeText.Length -gt 0) {
                $sizeText = $sizeText.Substring(0, $sizeText.Length - 1)
                continue
            }
            if ($AllowBack -and -not ($cursor -eq 0 -and $recent)) { return $script:MenuBackId }
            continue
        }
        if ($cursor -eq 0) {
            if ($charKey -match "^\d$") {
                if ($sizeText.Length -lt 5) { $sizeText += $charKey }
                continue
            }
        }
        elseif ($ShowWindowsLayout -and $cursor -le 2) {
            if ($virtualKey -eq 32) {
                $sizeIsVolume = ($cursor -eq 1)
                continue
            }
        }
        else {
            if ($virtualKey -eq 32) {
                $selectedType = $typeOptions[$cursor - $typeRowOffset].Id
                continue
            }
        }
        if ($virtualKey -eq 13) {
            $candidate = if ([string]::IsNullOrWhiteSpace($sizeText)) { $DefaultSizeGB } else { 0 }
            if ($candidate -eq 0 -and $sizeText -match "^\d+$") { $candidate = [int]$sizeText }
            if ($candidate -lt $MinSizeGB -or $candidate -gt $MaxSizeGB) {
                $errorMessage = "Enter a whole number between $MinSizeGB and $MaxSizeGB."
                $cursor = 0
                continue
            }
            return [PSCustomObject]@{ SizeGB = $candidate; Type = $selectedType; SizeIsVolume = $sizeIsVolume }
        }
    }
}

function Test-WindowsInstallSources {
    param([string]$DriveRoot)

    if ([string]::IsNullOrWhiteSpace($DriveRoot)) {
        return $false
    }

    $root = $DriveRoot.TrimEnd('\')
    if (-not $root.EndsWith(':')) {
        $root = "${root}:"
    }

    # Test-Path -LiteralPath avoids Join-Path throwing on missing drives.
    if (-not (Test-Path -LiteralPath "$root\" -ErrorAction SilentlyContinue)) {
        return $false
    }

    return (
        (Test-Path -LiteralPath "$root\sources\install.wim" -ErrorAction SilentlyContinue) -or
        (Test-Path -LiteralPath "$root\sources\install.esd" -ErrorAction SilentlyContinue)
    )
}

function Get-MountedIsoDriveCandidates {
    # Finds drives that look like a mounted Windows ISO (sources\install.wim|esd).
    # Scans every lettered volume, then A-Z. Missing drives are skipped quietly.
    $candidates = @()
    $seen = @{}

    $volumes = @(Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter })
    foreach ($volume in $volumes) {
        $drive = "$($volume.DriveLetter):".ToUpperInvariant()
        if ($seen.ContainsKey($drive)) { continue }
        if (-not (Test-WindowsInstallSources -DriveRoot $drive)) { continue }

        $label = $volume.FileSystemLabel
        if ([string]::IsNullOrWhiteSpace($label)) {
            if ($volume.DriveType -eq "CD-ROM") {
                $label = "ISO"
            }
            else {
                $label = [string]$volume.DriveType
            }
        }

        $seen[$drive] = $true
        $candidates += [PSCustomObject]@{
            Id    = $drive
            Label = "$drive  $label"
        }
    }

    foreach ($code in 65..90) {
        $drive = "$([char]$code):"
        if ($seen.ContainsKey($drive)) { continue }
        if (-not (Test-WindowsInstallSources -DriveRoot $drive)) { continue }

        $seen[$drive] = $true
        $candidates += [PSCustomObject]@{
            Id    = $drive
            Label = "$drive  Windows sources"
        }
    }

    return $candidates
}

function Read-ConsolePath {
    # Styled to match the arrow-key menus (white label, gray hint, cyan
    # input row) instead of a bare Read-Host prompt. Returns the path, $null for Esc,
    # or $script:MenuBackId.
    param(
        [string]$Prompt,
        [string]$DefaultPath,
        [switch]$AllowBack
    )

    Write-Studio -Text "  $Prompt" -Key "fg"
    if (-not [string]::IsNullOrWhiteSpace($DefaultPath)) {
        Write-Studio -Text "    (blank keeps default: $DefaultPath)" -Key "muted"
    }
    Write-Host ""
    Write-Studio -Text "    > " -Key "accent" -NoNewline

    # Capture the input row so it can be re-drawn on after the footer prints
    # below it - console output is linear, so drawing order isn't display order.
    $inputPosition = $null
    try {
        $inputPosition = $Host.UI.RawUI.CursorPosition
    }
    catch {
        $inputPosition = $null
    }

    # First blank line ends the input row (its Write-Host was -NoNewline); the second
    # is the same breathing room every menu leaves above its footer divider.
    Write-Host ""
    Write-Host ""
    # "Blank keeps the default" is said above the field, next to the default itself.
    Write-BladeLegend -Keys @("Enter confirm") -AllowBack:$AllowBack -LineMode:(-not (Test-MenuHostSupported))

    if ($null -ne $inputPosition) {
        try { $Host.UI.RawUI.CursorPosition = $inputPosition } catch { }
    }

    # An empty prompt: the caret row above already says where to type.
    $raw = Read-BladeText -Prompt "" -AllowBack:$AllowBack
    if (-not (Test-BladeAnswer -Value $raw)) { return $raw }
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return $DefaultPath
    }
    return $raw.Trim().Trim('"')
}

function Write-BladeFooterAbove {
    <#
        Draws the closing rule BELOW the rows the caller is about to type into, then
        puts the cursor back on the first of them - so the frame is on screen while the
        question is still unanswered. Console output is linear and drawing order is not
        display order; Read-ConsolePath does the same thing for the same reason.

        $ReserveLines is how many input rows follow.

        The rewind is GUARDED. The cursor only goes back when the console advanced by
        exactly the number of lines that were written: a host that answers
        CursorPosition with a terminal query can report 1;1 (observed under a pty), and
        a rule drawn from there lands on top of the header. When the numbers disagree
        the rule simply stays where it was drawn, which is the older behaviour - the
        frame closes after the answer rather than before it. Ugly, never wrong.
    #>
    param(
        [int]$ReserveLines = 1,
        # The legend under the rule - see Write-BladeLegend. A typing blade always.
        [string[]]$Keys = @("Enter confirm"),
        [switch]$AllowBack
    )

    $before = $null
    try { $before = $Host.UI.RawUI.CursorPosition } catch { $before = $null }

    $lineMode = -not (Test-MenuHostSupported)

    for ($i = 0; $i -lt $ReserveLines; $i++) { Write-Host "" }
    Write-Host ""
    Write-BladeLegend -Keys $Keys -AllowBack:$AllowBack -LineMode:$lineMode

    if ($null -eq $before) { return }

    $after = $null
    try { $after = $Host.UI.RawUI.CursorPosition } catch { $after = $null }
    if ($null -eq $after) { return }

    # Reserve blanks + the blank above the rule + the rule + the legend + the blank below.
    $expected = $ReserveLines + 4
    if (($after.Y - $before.Y) -ne $expected) { return }

    try { $Host.UI.RawUI.CursorPosition = $before } catch { }
}

function Read-BoundedInt {
    # Loops until a whole number within [MinValue, MaxValue] is entered; blank keeps the
    # default. $null for Esc, $script:MenuBackId for Backspace on an empty field.
    param(
        [string]$Prompt,
        [int]$DefaultValue,
        [int]$MinValue,
        [int]$MaxValue,
        [switch]$AllowBack
    )

    while ($true) {
        $raw = Read-BladeText -Prompt "$Prompt [$DefaultValue] (range $MinValue-$MaxValue)" -AllowBack:$AllowBack
        if (-not (Test-BladeAnswer -Value $raw)) { return $raw }
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return $DefaultValue
        }
        if ($raw -match "^\d+$") {
            $value = [int]$raw
            if ($value -ge $MinValue -and $value -le $MaxValue) {
                return $value
            }
        }
        Write-Studio -Text "  Enter a whole number between $MinValue and $MaxValue." -Key "warn"
    }
}

function Read-ConsoleIpAddress {
    # Loops until a dotted-quad IPv4 address is entered. Blank returns the default,
    # which for an optional field is an empty string - a gateway or a DNS server that
    # nobody wants is a legitimate answer, an address with five octets is not.
    # $null for Esc, $script:MenuBackId for Backspace on an empty field.
    param(
        [string]$Prompt,
        [string]$DefaultValue = "",
        [switch]$AllowEmpty,
        [switch]$AllowBack
    )

    while ($true) {
        $shown = if ([string]::IsNullOrWhiteSpace($DefaultValue)) { "" } else { " [$DefaultValue]" }
        $raw = Read-BladeText -Prompt "$Prompt$shown" -AllowBack:$AllowBack
        if (-not (Test-BladeAnswer -Value $raw)) { return $raw }
        if ([string]::IsNullOrWhiteSpace($raw)) {
            if (-not [string]::IsNullOrWhiteSpace($DefaultValue)) { return $DefaultValue }
            if ($AllowEmpty) { return "" }
            Write-Studio -Text "  An address is required here." -Key "warn"
            continue
        }

        $candidate = $raw.Trim()
        $parsed = [System.Net.IPAddress]::None
        if ([System.Net.IPAddress]::TryParse($candidate, [ref]$parsed) -and
            $parsed.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and
            ($candidate -split "\.").Count -eq 4) {
            return $candidate
        }
        # TryParse alone is too generous: it accepts "10.1" and reads it as 10.0.0.1,
        # which is never what somebody typing a lab address meant.
        Write-Studio -Text "  Enter an IPv4 address as four numbers, for example 10.10.10.25." -Key "warn"
    }
}

function Get-FilePickerEntries {
    # Builds the current folder listing for the arrow-key ISO browser.
    param([string]$CurrentPath)

    $entries = @()

    if ([string]::IsNullOrWhiteSpace($CurrentPath) -or $CurrentPath -eq ":DRIVES") {
        $entries += [PSCustomObject]@{
            Id       = ":CANCEL"
            Kind     = "action"
            Label    = "[ Cancel ]"
            FullPath = ""
        }

        $drives = @(Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue |
            Where-Object { $_.Root -match '^[A-Za-z]:\\$' } |
            Sort-Object -Property Name)

        foreach ($drive in $drives) {
            $root = $drive.Root.TrimEnd('\')
            $labelExtra = ""
            try {
                $vol = Get-Volume -DriveLetter $drive.Name -ErrorAction SilentlyContinue
                if ($vol -and -not [string]::IsNullOrWhiteSpace($vol.FileSystemLabel)) {
                    $labelExtra = "  ($($vol.FileSystemLabel))"
                }
            }
            catch { }

            $entries += [PSCustomObject]@{
                Id       = $root
                Kind     = "drive"
                Label    = ("{0}\{1}" -f $root, $labelExtra).TrimEnd()
                FullPath = "$root\"
            }
        }

        return $entries
    }

    $normalized = $CurrentPath
    if (-not (Test-Path -LiteralPath $normalized -ErrorAction SilentlyContinue)) {
        return @(
            [PSCustomObject]@{
                Id       = ":DRIVES"
                Kind     = "nav"
                Label    = "..  (drives)"
                FullPath = ":DRIVES"
            }
        )
    }

    $parent = Split-Path -Path $normalized -Parent
    if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $normalized) {
        $entries += [PSCustomObject]@{
            Id       = ":DRIVES"
            Kind     = "nav"
            Label    = "..  (drives)"
            FullPath = ":DRIVES"
        }
    }
    else {
        $entries += [PSCustomObject]@{
            Id       = $parent
            Kind     = "nav"
            Label    = ".."
            FullPath = $parent
        }
    }

    try {
        $dirs = @(Get-ChildItem -LiteralPath $normalized -Directory -Force -ErrorAction Stop |
            Sort-Object -Property Name)
        foreach ($dir in $dirs) {
            $entries += [PSCustomObject]@{
                Id       = $dir.FullName
                Kind     = "dir"
                Label    = "[+] $($dir.Name)"
                FullPath = $dir.FullName
            }
        }
    }
    catch {
        $entries += [PSCustomObject]@{
            Id       = ":ERROR"
            Kind     = "action"
            Label    = "(cannot list folders: $($_.Exception.Message))"
            FullPath = ""
        }
    }

    try {
        $isos = @(Get-ChildItem -LiteralPath $normalized -File -Force -ErrorAction Stop |
            Where-Object { $_.Extension -match '^\.iso$' } |
            Sort-Object -Property Name)
        foreach ($iso in $isos) {
            $sizeGb = [math]::Round($iso.Length / 1GB, 2)
            $entries += [PSCustomObject]@{
                Id       = $iso.FullName
                Kind     = "iso"
                Label    = "$($iso.Name)  (${sizeGb} GB)"
                FullPath = $iso.FullName
            }
        }
    }
    catch { }

    return $entries
}

function Get-DefaultIsoBrowseRoot {
    <#
      media\ next to the script is the project's convention for keeping Windows and Features
      on Demand media together. Nothing requires it - but when that folder exists and holds
      at least one .iso, open the browser there instead of at the drive list.
    #>
    $isoFolder = Join-Path -Path $PSScriptRoot -ChildPath "media"
    if (Test-Path -LiteralPath $isoFolder -PathType Container) {
        $found = @(Get-ChildItem -LiteralPath $isoFolder -File -Filter "*.iso" -Recurse -ErrorAction SilentlyContinue |
            Select-Object -First 1)
        if ($found.Count -gt 0) { return $isoFolder }
    }
    return ":DRIVES"
}

function Show-IsoFilePicker {
    # Arrow-key file browser: drives -> folders -> select a .iso file. Backspace climbs
    # a folder; on the drive list, where there is nothing left to climb, it steps back a
    # blade instead ($script:MenuBackId) when -AllowBack is set.
    param(
        [string]$StartPath = ":DRIVES",
        [switch]$AllowBack
    )

    $currentPath = $StartPath
    $index = 0
    $useRawUi = Test-MenuHostSupported
    $anchor = $null
    $windowTop = $null
    $anchoredPath = $null

    while ($true) {
        $entries = @(Get-FilePickerEntries -CurrentPath $currentPath)
        if ($entries.Count -eq 0) {
            $entries = @(
                [PSCustomObject]@{
                    Id       = ":DRIVES"
                    Kind     = "nav"
                    Label    = "..  (drives)"
                    FullPath = ":DRIVES"
                }
            )
        }

        if ($index -ge $entries.Count) { $index = $entries.Count - 1 }
        if ($index -lt 0) { $index = 0 }

        $displayPath = $currentPath
        if ($displayPath -eq ":DRIVES") {
            $displayPath = "This PC (drives)"
        }

        $status = [ordered]@{ path = $displayPath }

        # Unlike the menus, this header is not constant: it carries the folder being
        # browsed. Walking the rows inside one folder repaints the list alone; stepping
        # into a folder changes the header, so the anchor is dropped and the whole
        # screen is drawn again - once per folder rather than once per arrow key.
        $repainted = $false
        if ($null -ne $anchor -and $anchoredPath -eq $displayPath -and -not (Test-MenuWindowScrolled -TopBefore $windowTop)) {
            if (Set-MenuCursorAnchor -Anchor $anchor) {
                $repainted = (Clear-MenuBelowCursor)
                if (-not $repainted) { $anchor = $null }
            }
            else {
                $anchor = $null
            }
        }

        if (-not $repainted) {
            Show-MenuHeader -Title "Select Windows ISO file" -StatusLines $status
            $anchor = Get-MenuCursorAnchor
            $anchoredPath = $displayPath
        }

        $maxVisible = 16
        $windowStart = 0
        if ($entries.Count -gt $maxVisible) {
            $windowStart = $index - [math]::Floor($maxVisible / 2)
            if ($windowStart -lt 0) { $windowStart = 0 }
            if (($windowStart + $maxVisible) -gt $entries.Count) {
                $windowStart = $entries.Count - $maxVisible
            }
        }
        $windowEnd = [Math]::Min(($windowStart + $maxVisible - 1), ($entries.Count - 1))

        if ($windowStart -gt 0) {
            Write-Studio -Text "    ..." -Key "muted"
        }

        for ($i = $windowStart; $i -le $windowEnd; $i++) {
            $entry = $entries[$i]
            $selected = ($i -eq $index)
            $prefix = "    "
            # Palette keys, not ConsoleColor names. The four that were here - Cyan,
            # Yellow, DarkGray, Gray - are not in the table, so Write-Studio fell back
            # to `fg` for every one of them and the list has been drawn in a single
            # colour all along.
            $color = "fg"

            if ($entry.Kind -eq "dir" -or $entry.Kind -eq "drive") {
                $color = "warn"
            }
            elseif ($entry.Kind -eq "nav") {
                # ".." is the way out, so it takes the accent the caret takes.
                $color = "accent"
            }

            if ($selected) {
                Write-Studio -Text "  > " -Key "accent" -NoNewline
                Write-Studio -Text $entry.Label -Key "fg"
            }
            else {
                Write-Host $prefix -NoNewline
                Write-Studio -Text $entry.Label -Key $color
            }
        }

        if ($windowEnd -lt ($entries.Count - 1)) {
            Write-Studio -Text "    ..." -Key "muted"
        }

        Write-Host ""
        # Backspace means "up a folder" here until there is no folder left, so the legend
        # says which one it is right now rather than listing both.
        $atTop = ($currentPath -eq ":DRIVES")
        if ($useRawUi) {
            $pickerKeys = @("Up/Down move", "Enter open/select")
            if (-not $atTop) { $pickerKeys += "Backspace up a folder" }
            Write-BladeLegend -Keys $pickerKeys -AllowBack:($AllowBack -and $atTop)
        }
        else {
            $pickerKeys = @("Number + Enter selects")
            if (-not $atTop) { $pickerKeys += "B up a folder" }
            Write-BladeLegend -Keys $pickerKeys -AllowBack:($AllowBack -and $atTop) -LineMode
        }

        # Read once the frame is complete - a top measured mid-frame disagrees with
        # itself the moment the list is long enough to scroll the window.
        $windowTop = Get-MenuWindowTop

        if ($useRawUi) {
            $key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
            $virtualKey = [int]$key.VirtualKeyCode
            $charKey = [string]$key.Character

            if ($virtualKey -eq 38) {
                $index = if ($index -le 0) { $entries.Count - 1 } else { $index - 1 }
                continue
            }
            if ($virtualKey -eq 40) {
                $index = if ($index -ge ($entries.Count - 1)) { 0 } else { $index + 1 }
                continue
            }
            if ($virtualKey -eq 8) {
                # Backspace = go up, and off the top of the tree = back a blade.
                if ($currentPath -eq ":DRIVES") {
                    if ($AllowBack) { return $script:MenuBackId }
                    continue
                }
                $parent = Split-Path -Path $currentPath -Parent
                if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $currentPath) {
                    $currentPath = ":DRIVES"
                }
                else {
                    $currentPath = $parent
                }
                $index = 0
                continue
            }
            if ($virtualKey -eq 27 -or $charKey -eq "q" -or $charKey -eq "Q") {
                return $null
            }
            if ($virtualKey -ne 13) {
                continue
            }

            $chosen = $entries[$index]
        }
        else {
            $raw = Read-Host "Select"
            if ([string]::IsNullOrWhiteSpace($raw)) { continue }
            if ($raw -match '^[Qq]$') { return $null }
            if ($raw -match '^[Bb]$') {
                if ($currentPath -eq ":DRIVES") {
                    if ($AllowBack) { return $script:MenuBackId }
                    continue
                }
                $parent = Split-Path -Path $currentPath -Parent
                if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $currentPath) {
                    $currentPath = ":DRIVES"
                }
                else {
                    $currentPath = $parent
                }
                $index = 0
                continue
            }
            if ($raw -notmatch '^\d+$') { continue }
            $num = [int]$raw
            if ($num -lt 1 -or $num -gt $entries.Count) { continue }
            $chosen = $entries[$num - 1]
        }

        if ($chosen.Kind -eq "action") {
            if ($chosen.Id -eq ":CANCEL") { return $null }
            continue
        }
        if ($chosen.Kind -eq "nav" -or $chosen.Kind -eq "dir" -or $chosen.Kind -eq "drive") {
            $currentPath = $chosen.FullPath
            $index = 0
            continue
        }
        if ($chosen.Kind -eq "iso") {
            return $chosen.FullPath
        }
    }
}

function Mount-WindowsIsoFile {
    # Mounts an ISO and returns the drive letter root (e.g. E:). Tracks path for cleanup.
    param([string]$IsoFilePath)

    if (-not (Test-Path -LiteralPath $IsoFilePath -PathType Leaf)) {
        throw "ISO file not found: $IsoFilePath"
    }

    Write-Log "Mounting ISO '$IsoFilePath'" -Tag "Run"

    $existing = Get-DiskImage -ImagePath $IsoFilePath -ErrorAction SilentlyContinue
    if ($existing -and $existing.Attached) {
        Write-Log "ISO is already mounted" -Tag "Debug"
    }
    else {
        Mount-DiskImage -ImagePath $IsoFilePath -ErrorAction Stop | Out-Null
        $script:mountedIsoPath = $IsoFilePath
    }

    $volume = $null
    for ($attempt = 1; $attempt -le 10; $attempt++) {
        $diskImage = Get-DiskImage -ImagePath $IsoFilePath -ErrorAction SilentlyContinue
        if ($diskImage) {
            $volume = $diskImage | Get-Volume -ErrorAction SilentlyContinue |
                Where-Object { $_.DriveLetter } |
                Select-Object -First 1
        }
        if ($volume) { break }
        Start-Sleep -Milliseconds 300
    }

    if (-not $volume -or -not $volume.DriveLetter) {
        throw "ISO mounted but no drive letter was assigned"
    }

    $drive = "$($volume.DriveLetter):"
    Write-Log "ISO mounted at '$drive'" -Tag "Ok"

    if (-not (Test-WindowsInstallSources -DriveRoot $drive)) {
        throw "Mounted ISO at '$drive' has no sources\install.wim or install.esd"
    }

    return $drive
}

function Get-OrderedLocaleTags {
    # Catalog default on top, en-US next, then the rest alphabetically - same
    # shape whether the catalog is the in-script 14 or a loaded locales.json.
    $tags = @($script:LocaleCatalog.Keys)
    $head = @($script:DefaultLocale)
    if ($script:DefaultLocale -ne "en-US" -and $tags -contains "en-US") {
        $head += "en-US"
    }
    $rest = @($tags | Where-Object { $_ -notin $head } | Sort-Object)
    return @($head + $rest)
}

function Get-OrderedTimeZoneCatalog {
    # Live Windows time zone database (Id = DISM /Set-TimeZone value), sorted
    # by UTC offset then display name - the same order Windows' own Date &
    # Time settings uses, so the picker feels familiar.
    try {
        $zones = [System.TimeZoneInfo]::GetSystemTimeZones() | Sort-Object BaseUtcOffset, DisplayName
    }
    catch {
        Write-Log "Time zone list: $($_.Exception.Message)" -Tag "Debug"
        return @()
    }

    $catalog = @()
    foreach ($zone in $zones) {
        $catalog += [PSCustomObject]@{ Id = $zone.Id; Label = $zone.DisplayName }
    }
    return $catalog
}

function Start-InteractiveConfiguration {
    param(
        [string]$CurrentTarget,
        [string]$CurrentLocale,
        [string]$CurrentKeyboard,
        [string]$CurrentUiLanguage,
        [string]$CurrentTimeZone,
        [int]$CurrentVhdSizeGB,
        [bool]$CurrentVhdSizeIsVolume = $true,
        [string]$CurrentVhdType,
        [string]$CurrentOutputDirectory,
        [bool]$CurrentEnableRdp = $true,
        [bool]$CurrentEnablePing = $true,
        [bool]$CurrentSuppressServerManagerAtLogon = $false,
        [bool]$CurrentHotpatchReady = $false,
        [bool]$CurrentSuppressWelcomeExperience = $false,
        [bool]$CurrentSuppressFirstSignInAnimation = $false,
        [bool]$CurrentDisableSpotlight = $false,
        [bool]$CurrentDisableSearchBoxSuggestions = $false,
        [bool]$CurrentBlockSignInInputMethods = $false,
        [bool]$CurrentPreferIPv4 = $false,
        [int]$CurrentCisLevel = 0,
        [bool]$CurrentPreventDeviceEncryption = $true,
        [bool]$CurrentSetVmPowerPlan = $true,
        [bool]$CurrentConfigureEdge = $false,
        [int[]]$CurrentMultiSessionImageIndexes = @(),
        [int[]]$CurrentAzureEditionImageIndexes = @()
    )

    # The first blade. Everything below this point is the Windows path; Linux returns
    # its own configuration object and the caller branches on OsFamily.
    #
    # The wizard is a loop over named blades rather than a straight run of them, so that
    # Backspace can step back. $history holds the blades actually shown, in order: a
    # blade skipped on the way forward is skipped on the way back too. Each blade builds
    # its items from the answers so far and opens on its own earlier answer when it has
    # one, so going back and forward again changes only what was changed.
    #
    # Every blade sets $answer (its return: a value, $null for cancel, or
    # $script:MenuBackId) and $goto (the blade after it). The tail of the loop does the
    # rest, so no blade has to know how Back works.
    $history = New-Object System.Collections.Generic.Stack[string]
    $step = "family"

    $familyId = $null
    $isoChoice = $null
    # Not a question: -OutputDirectory decides it, the same as on the Linux path.
    $outputDirectory = $CurrentOutputDirectory
    if ([string]::IsNullOrWhiteSpace($outputDirectory)) {
        $outputDirectory = Join-Path -Path $PSScriptRoot -ChildPath "golds"
    }
    $isoId = $null
    $isoFilePath = $null
    $isoStatus = $null
    $targetId = $null
    $wimPath = ""
    $images = @()
    $editionChoice = $null
    $locale = $null
    $timeZone = $null
    $featureChoice = $null
    $vhdSizeGB = $null
    $vhdType = $null

    while ($true) {
        $canBack = ($history.Count -gt 0)
        $answer = $null
        $goto = $step

        switch ($step) {
            "family" {
                $familyItems = @(
                    [PSCustomObject]@{ Id = "Windows"; Label = "Windows" }
                    [PSCustomObject]@{ Id = "Linux";   Label = "Linux" }
                )
                $answer = Show-Menu -Title "What kind of gold is this?" -Items $familyItems -SelectedId $familyId `
                    -Heading "Operating system" -HeadingHint "Windows builds from an ISO; Linux fetches a cloud image"
                if (Test-BladeAnswer -Value $answer) {
                    $familyId = $answer
                    $goto = if ($answer -eq "Linux") { "linux" } else { "isosource" }
                }
            }
            "linux" {
                # The whole Linux wizard counts as one blade here: it steps back inside
                # itself, and hands Back out only from its own first blade.
                $answer = Start-LinuxInteractiveConfiguration -CurrentLocale $CurrentLocale `
                    -CurrentKeyboard $CurrentKeyboard -CurrentOutputDirectory $CurrentOutputDirectory -AllowBack
                if (Test-BladeAnswer -Value $answer) { return $answer }
            }
            "isosource" {
                $isoCandidates = @(Get-MountedIsoDriveCandidates)
                $pickerItems = @()
                $pickerItems += [PSCustomObject]@{
                    Id    = "__browse__"
                    Label = "Browse for ISO file..."
                }
                foreach ($candidate in $isoCandidates) {
                    $pickerItems += [PSCustomObject]@{
                        Id    = $candidate.Id
                        Label = "Already mounted: $($candidate.Label)"
                    }
                }

                $answer = Show-Menu -Title "Select Windows ISO source" -Items $pickerItems -AllowBack:$canBack `
                    -SelectedId $isoChoice `
                    -Heading "Installation media" -HeadingHint "A Windows ISO - browse for the file, or use one that is already mounted"
                if (Test-BladeAnswer -Value $answer) {
                    $isoChoice = $answer
                    if ($answer -eq "__browse__") {
                        $goto = "isofile"
                    }
                    else {
                        $isoId = $answer
                        $isoFilePath = $null
                        $isoStatus = $isoId
                        $goto = "target"
                    }
                }
            }
            "isofile" {
                $answer = Show-IsoFilePicker -StartPath (Get-DefaultIsoBrowseRoot) -AllowBack
                if ($null -eq $answer) {
                    Write-Log "ISO file selection cancelled - nothing was built" -Tag "Info"
                }
                if (Test-BladeAnswer -Value $answer) {
                    $isoFilePath = $answer
                    try {
                        $isoId = Mount-WindowsIsoFile -IsoFilePath $isoFilePath
                    }
                    catch {
                        Write-Log "Failed to mount ISO '$isoFilePath': $($_.Exception.Message)" -Tag "Error"
                        return $null
                    }
                    $isoStatus = Split-Path -Path $isoFilePath -Leaf
                    $goto = "target"
                }
            }
            "target" {
                $targetItems = @(
                    [PSCustomObject]@{ Id = "HyperV";     Label = "Hyper-V" }
                    [PSCustomObject]@{ Id = "AzureLocal"; Label = "Azure Local" }
                )
                $targetDefault = 0
                if ($CurrentTarget -eq "AzureLocal") { $targetDefault = 1 }
                $answer = Show-Menu -Title "Select deployment target" -Items $targetItems -SelectedIndex $targetDefault `
                    -SelectedId $targetId -AllowBack:$canBack `
                    -Heading "Target platform" -HeadingHint "Where the golds built here will be deployed" `
                    -StatusLines ([ordered]@{ iso = $isoStatus })
                if (Test-BladeAnswer -Value $answer) {
                    $targetId = $answer
                    $wimPath = Resolve-WindowsImagePath -DriveLetter $isoId
                    if ($wimPath -eq "") {
                        Write-Log "No install image found under '$isoId\sources'" -Tag "Error"
                        return $null
                    }
                    $images = @(Get-WindowsImage -ImagePath $wimPath)
                    $goto = "editions"
                }
            }
            "editions" {
                # Plain Pro only. Enterprise, Education, Pro for Workstations and the rest are
                # virtual editions already staged on top of Pro, and DISM's own rule is to change
                # the lowest edition in the family and never one that has already been raised -
                # such an image has no packs left to offer. Pro N is excluded on purpose: only
                # plain Pro is verified to list a multi-session target, and a media-less N gold
                # is nothing this lab deploys.
                $msCandidates = @($images | Where-Object {
                        (Test-IsClientImage -ImageName $_.ImageName) -and
                        ([string]$_.ImageName) -match "(?i)\bpro\s*$"
                    })

                # Server 2025 Datacenter only. Probed on retail 26100 media: Datacenter Core
                # lists ServerTurbineCor and Datacenter Desktop lists ServerTurbine directly,
                # while Standard Core lists only ServerDatacenterCor - no direct Azure Edition
                # hop. Standard Desktop does list ServerTurbine, but it would build the same
                # gold as the Datacenter row and collide with it on disk, so one source edition
                # carries the rows. Only Server 2025 media lists the target at all - 2022 ships
                # Azure Edition as a separate image with no conversion path - so older Server
                # ISOs get no rows.
                $azCandidates = @($images | Where-Object {
                        ([string]$_.ImageName) -match "(?i)windows\s+server\s+2025\s+datacenter"
                    })

                $editionItems = @()
                foreach ($image in $images) {
                    $editionItems += [PSCustomObject]@{
                        Id       = [string]$image.ImageIndex
                        Label    = "Index $($image.ImageIndex): $($image.ImageName)"
                        Selected = ($null -ne $editionChoice -and @($editionChoice) -contains [string]$image.ImageIndex)
                        Section  = "Editions in this ISO"
                    }
                }
                # Virtual edition rows share the screen with the real indexes because they decide
                # what a gold IS, same as picking an index. A row is its own build: the same Pro
                # index can leave once as Pro and once as multi-session, and the gold names
                # (w11-pro / w11-enterprise-ms) keep the two from colliding on disk.
                foreach ($image in $msCandidates) {
                    $rowId = "ms:$($image.ImageIndex)"
                    $editionItems += [PSCustomObject]@{
                        Id       = $rowId
                        Label    = "Index $($image.ImageIndex): Windows 11 Enterprise multi-session"
                        Selected = $(if ($null -ne $editionChoice) { @($editionChoice) -contains $rowId } else { $CurrentMultiSessionImageIndexes -contains [int]$image.ImageIndex })
                        Section  = "Virtual editions"
                    }
                }
                foreach ($image in $azCandidates) {
                    # Core and Desktop Experience are separate rows from separate indexes, so the
                    # label carries the install type the source has - the edition change keeps it.
                    $installType = if (([string]$image.ImageName) -match "(?i)desktop") { " (Desktop Experience)" } else { "" }
                    $rowId = "az:$($image.ImageIndex)"
                    $editionItems += [PSCustomObject]@{
                        Id       = $rowId
                        Label    = "Index $($image.ImageIndex): Windows Server 2025 Datacenter: Azure Edition$installType"
                        Selected = $(if ($null -ne $editionChoice) { @($editionChoice) -contains $rowId } else { $CurrentAzureEditionImageIndexes -contains [int]$image.ImageIndex })
                        Section  = "Virtual editions"
                    }
                }

                # The licensing caveat sits under the section header it belongs to, not at the top
                # of the whole menu. On Azure Local the SKU is where it is licensed to run, so
                # there is nothing to warn about.
                $editionSectionNotes = @{}
                if ($targetId -ne "AzureLocal") {
                    $noteLines = @()
                    if ($msCandidates.Count -gt 0) {
                        $noteLines += "This build targets Hyper-V. Multi-session is licensed for Azure Virtual Desktop,"
                        $noteLines += "so a gold built here is a lab image - not supported in production."
                    }
                    if ($azCandidates.Count -gt 0) {
                        $noteLines += "Azure Edition is supported on Azure and Azure Local only - on plain Hyper-V"
                        $noteLines += "the VM deactivates itself once it notices where it runs."
                    }
                    if ($noteLines.Count -gt 0) {
                        $editionSectionNotes["Virtual editions"] = $noteLines
                    }
                }

                $answer = Show-MultiSelectMenu -Title "Select edition(s) to build" -Items $editionItems `
                    -Heading "Editions" -HeadingHint "Every ticked row is a gold of its own" `
                    -SectionNotes $editionSectionNotes -AllowBack:$canBack `
                    -StatusLines ([ordered]@{ iso = $isoStatus; target = $targetId })
                if (Test-BladeAnswer -Value $answer) {
                    $editionChoice = $answer
                    $selectedIndexes = @($editionChoice | Where-Object { $_ -notlike "ms:*" -and $_ -notlike "az:*" })
                    $multiSessionIndexes = @($editionChoice | Where-Object { $_ -like "ms:*" } | ForEach-Object { [int]($_ -replace "^ms:", "") })
                    $azureEditionIndexes = @($editionChoice | Where-Object { $_ -like "az:*" } | ForEach-Object { [int]($_ -replace "^az:", "") })

                    # All editions in one ISO share a product line, but detect per selected image so a
                    # mixed/unusual WIM still gates features correctly. Virtual edition builds count
                    # too: their source index gates the same even when no plain row is ticked.
                    $chosenIndexUnion = @(@($selectedIndexes | ForEach-Object { [int]$_ }) + $multiSessionIndexes + $azureEditionIndexes | Sort-Object -Unique)
                    $selectedImageObjects = @($images | Where-Object { $chosenIndexUnion -contains [int]$_.ImageIndex })
                    $summaryParts = @(foreach ($image in $images) {
                            if ($selectedIndexes -contains [string]$image.ImageIndex) { "#$($image.ImageIndex) $($image.ImageName)" }
                            if ($multiSessionIndexes -contains [int]$image.ImageIndex) { "#$($image.ImageIndex) Windows 11 Enterprise multi-session" }
                            if ($azureEditionIndexes -contains [int]$image.ImageIndex) { "#$($image.ImageIndex) Windows Server 2025 Datacenter: Azure Edition" }
                        })
                    $editionsSummary = $summaryParts -join "; "
                    $buildHasServer = (@($selectedImageObjects | Where-Object { -not (Test-IsClientImage -ImageName $_.ImageName) })).Count -gt 0
                    $buildHasClient = (@($selectedImageObjects | Where-Object { Test-IsClientImage -ImageName $_.ImageName })).Count -gt 0
                    $buildHasServer2025 = (@($selectedImageObjects | Where-Object { Test-IsServer2025Image -ImageName $_.ImageName })).Count -gt 0
                    # Anything that ships a browser: every client image, and Server with Desktop Experience.
                    $buildHasEdge = (@($selectedImageObjects | Where-Object { -not (Test-IsServerCoreImage -ImageName $_.ImageName) })).Count -gt 0

                    # Status-line value for every later screen: plain indexes as-is, virtual edition
                    # builds marked so "5, 5 ms, 2 az" reads as separate golds from their indexes.
                    $imagesStatus = (@($selectedIndexes) + @($multiSessionIndexes | ForEach-Object { "$_ ms" }) + @($azureEditionIndexes | ForEach-Object { "$_ az" })) -join ", "
                    $goto = "locale"
                }
            }
            "locale" {
                $localeTags = Get-OrderedLocaleTags
                $localeItems = @()
                foreach ($tag in $localeTags) {
                    $localeItems += [PSCustomObject]@{ Id = $tag; Label = "$tag - $(Get-LocaleDisplayName -Locale $tag)" }
                }
                $localeDefaultIndex = [array]::IndexOf($localeTags, $CurrentLocale)
                if ($localeDefaultIndex -lt 0) { $localeDefaultIndex = 0 }
                $answer = Show-Menu -Title "Select locale / keyboard" -Items $localeItems -SelectedIndex $localeDefaultIndex `
                    -SelectedId $locale -AllowBack:$canBack `
                    -Heading "Regional format and keyboard layout" `
                    -HeadingHint "NOT the display language - the image keeps whatever UI language the ISO shipped with." `
                    -StatusLines ([ordered]@{ iso = $isoStatus; target = $targetId; images = $imagesStatus })
                if (Test-BladeAnswer -Value $answer) {
                    $locale = $answer
                    $keyboard = $answer
                    $localeSummary = "$locale - $(Get-LocaleDisplayName -Locale $locale)"
                    $goto = "timezone"
                }
            }
            "timezone" {
                # Time zone picker - same style as the locale picker above, backed by the
                # live Windows time zone database instead of a hardcoded list.
                $timeZoneCatalog = @(Get-OrderedTimeZoneCatalog)
                if ($timeZoneCatalog.Count -gt 0) {
                    $tzDefaultIndex = [array]::IndexOf(@($timeZoneCatalog | ForEach-Object { $_.Id }), $CurrentTimeZone)
                    if ($tzDefaultIndex -lt 0) { $tzDefaultIndex = 0 }
                    $answer = Show-Menu -Title "Select time zone" -Items $timeZoneCatalog -SelectedIndex $tzDefaultIndex `
                        -SelectedId $timeZone -AllowBack:$canBack `
                        -Heading "Default time zone" `
                        -HeadingHint "Baked into the image with DISM /Set-TimeZone. Sorted by UTC offset." `
                        -StatusLines ([ordered]@{ iso = $isoStatus; target = $targetId; locale = $locale })
                    if (Test-BladeAnswer -Value $answer) {
                        $timeZone = $answer
                        $timeZoneSummary = ($timeZoneCatalog | Where-Object { $_.Id -eq $timeZone } | Select-Object -First 1).Label
                        $goto = "features"
                    }
                }
                else {
                    Show-MenuHeader -Title "Select time zone" -StatusLines ([ordered]@{ iso = $isoStatus; target = $targetId; locale = $locale })
                    $answer = Read-ConsolePath -Prompt "Time zone" -DefaultPath $(if ($timeZone) { $timeZone } else { $CurrentTimeZone }) -AllowBack:$canBack
                    if (Test-BladeAnswer -Value $answer) {
                        $timeZone = $answer
                        $timeZoneSummary = $timeZone
                        $goto = "features"
                    }
                }
            }
            "features" {
                # Recommended features apply to every build; optional ones are gated to
                # the build type actually present in the selected edition(s).
                $featureItems = @(
                    [PSCustomObject]@{ Id = "rdp";  Label = "Remote Desktop (RDP)"; Selected = $CurrentEnableRdp;  Section = "Recommended" }
                    [PSCustomObject]@{ Id = "ping"; Label = "ICMP echo (ping)";     Selected = $CurrentEnablePing; Section = "Recommended" }
                )
                # Recommended on the client path, and ticked: a qualifying VM encrypts itself once
                # OOBE finishes and arms for real at domain join, before any policy has had a say.
                # BitLocker is meant to be turned on deliberately, by GPO after deployment, so the
                # gold stays out of the decision rather than pre-empting it.
                if ($buildHasClient) {
                    $featureItems += [PSCustomObject]@{ Id = "autode"; Label = "Prevent automatic BitLocker device encryption"; Selected = $CurrentPreventDeviceEncryption; Section = "Recommended (Client)" }
                    # Also recommended on the client path: the gold's whole life is as a VM, where the
                    # console blanking after ten minutes and the machine sleeping after thirty are
                    # settings written for a laptop lid, and hiberfil.sys is dead weight on every disk
                    # cloned from it.
                    $featureItems += [PSCustomObject]@{ Id = "power"; Label = "VM power plan (High performance, display/sleep never, no hibernation)"; Selected = $CurrentSetVmPowerPlan; Section = "Recommended (Client)" }
                }
                # Applies to both client and server: pin sign-in keyboard to the baked layout.
                $featureItems += [PSCustomObject]@{ Id = "signin"; Label = "Block per-user input methods on sign-in screen (STIG)"; Selected = $CurrentBlockSignInInputMethods; Section = "Optional"; ForcedBy = "cis:2"; ForcedNote = "on with CIS Level 2" }
                # Applies to both: IPv4 ahead of IPv6 in the prefix policies, IPv6 left on.
                $featureItems += [PSCustomObject]@{ Id = "preferipv4"; Label = "Prefer IPv4 over IPv6 (IPv6 stays on)"; Selected = $CurrentPreferIPv4; Section = "Optional"; ForcedBy = "cis:2"; ForcedNote = "on with CIS Level 2" }
                # Edge ships on both sides of the client/server line, but not on Server Core - that
                # install has no browser to manage, so a build made only of Core images is never asked.
                if ($buildHasEdge) {
                    $featureItems += [PSCustomObject]@{ Id = "edge"; Label = "Microsoft Edge Config (Google search, no first run, clean new tab)"; Selected = $CurrentConfigureEdge; Section = "Optional" }
                }
                if ($buildHasServer) {
                    $featureItems += [PSCustomObject]@{ Id = "svrmgr"; Label = "Suppress Server Manager at logon"; Selected = $CurrentSuppressServerManagerAtLogon; Section = "Optional (Server)" }
                }
                # Server 2025 only: Hotpatch needs VBS running, and baked here it runs from the
                # first boot of every VM made from the gold - no restart at provisioning.
                if ($buildHasServer2025) {
                    $featureItems += [PSCustomObject]@{ Id = "hotpatch"; Label = "Hotpatch ready (Virtualization-based Security on, Server 2025)"; Selected = $CurrentHotpatchReady; Section = "Optional (Server)" }
                }
                if ($buildHasClient) {
                    $featureItems += [PSCustomObject]@{ Id = "welcome"; Label = "Suppress Getting Started / Welcome Experience"; Selected = $CurrentSuppressWelcomeExperience; Section = "Optional (Client)"; ForcedBy = "cis:2"; ForcedNote = "on with CIS Level 2" }
                    $featureItems += [PSCustomObject]@{ Id = "signinanim"; Label = "Suppress first sign-in animation"; Selected = $CurrentSuppressFirstSignInAnimation; Section = "Optional (Client)" }
                    $featureItems += [PSCustomObject]@{ Id = "spotlight"; Label = "Turn off Windows Spotlight (Enterprise / Education)"; Selected = $CurrentDisableSpotlight; Section = "Optional (Client)"; ForcedBy = "cis:2"; ForcedNote = "on with CIS Level 2" }
                    $featureItems += [PSCustomObject]@{ Id = "searchsuggest"; Label = "No web suggestions in the search box"; Selected = $CurrentDisableSearchBoxSuggestions; Section = "Optional (Client)" }
                }
                # CIS, one of three: only on the HyperV target, where Build-Vms.ps1 finishes
                # the job on each VM. Images without a benchmark are baked without.
                if ($targetId -eq "HyperV") {
                    $cisSection = "CIS Benchmark (Server 2022 / 2025, Windows 11 Pro / Enterprise / Education - Stand-alone)"
                    $featureItems += [PSCustomObject]@{ Id = "cis:0"; Label = "Off"; Selected = ($CurrentCisLevel -eq 0); Section = $cisSection; RadioGroup = "cis" }
                    $featureItems += [PSCustomObject]@{ Id = "cis:1"; Label = "Level 1"; Selected = ($CurrentCisLevel -eq 1); Section = $cisSection; RadioGroup = "cis" }
                    $featureItems += [PSCustomObject]@{ Id = "cis:2"; Label = "Level 2"; Selected = ($CurrentCisLevel -eq 2); Section = $cisSection; RadioGroup = "cis" }
                }
                # A blade revisited through Back shows what was ticked last time, not the
                # defaults it opened with the first time.
                if ($null -ne $featureChoice) {
                    foreach ($featureItem in $featureItems) { $featureItem.Selected = (@($featureChoice) -contains $featureItem.Id) }
                }
                $answer = Show-MultiSelectMenu -Title "Recommended & optional features" -Items $featureItems -AllowEmpty `
                    -Heading "Features" -HeadingHint "Grouped by relevance to this build" `
                    -AllowBack:$canBack `
                    -StatusLines ([ordered]@{ iso = $isoStatus; target = $targetId; locale = $locale })
                if (Test-BladeAnswer -Value $answer) {
                    $featureChoice = $answer
                    $enableRdp = $featureChoice -contains "rdp"
                    $enablePing = $featureChoice -contains "ping"
                    $suppressServerManager = $featureChoice -contains "svrmgr"
                    $hotpatchReady = $featureChoice -contains "hotpatch"
                    $suppressWelcome = $featureChoice -contains "welcome"
                    $suppressSignInAnimation = $featureChoice -contains "signinanim"
                    $disableSpotlight = $featureChoice -contains "spotlight"
                    $disableSearchSuggestions = $featureChoice -contains "searchsuggest"
                    $blockSignIn = $featureChoice -contains "signin"
                    $preferIPv4 = $featureChoice -contains "preferipv4"
                    $configureEdge = $featureChoice -contains "edge"
                    $preventDeviceEncryption = $featureChoice -contains "autode"
                    $setVmPowerPlan = $featureChoice -contains "power"
                    $cisChoice = "0"
                    foreach ($picked in @($featureChoice)) { if ("$picked" -match "^cis:(\d)$") { $cisChoice = $Matches[1] } }
                    # What Level 2 turns on is on, as the blade showed it greyed.
                    if ($cisChoice -eq "2") {
                        $blockSignIn = $true
                        $preferIPv4 = $true
                        $suppressWelcome = $true
                        $disableSpotlight = $true
                    }
                    $goto = "vhdx"
                }
            }
            "vhdx" {
                # Dedicated VHDX window: size and type together on one form.
                $answer = Show-VhdxConfigForm -Title "Configure VHDX" -Subtitle "Disk size and provisioning type" `
                    -StatusLines ([ordered]@{ iso = $isoStatus; target = $targetId; locale = $locale; timezone = $timeZone }) `
                    -DefaultSizeGB $(if ($vhdSizeGB) { $vhdSizeGB } else { $CurrentVhdSizeGB }) -MinSizeGB 20 -MaxSizeGB 2048 `
                    -DefaultType $(if ($vhdType) { $vhdType } else { $CurrentVhdType }) -AllowBack:$canBack `
                    -ShowWindowsLayout -DefaultSizeIsVolume $(if ($null -ne $vhdSizeIsVolume) { $vhdSizeIsVolume } else { $CurrentVhdSizeIsVolume })
                if (Test-BladeAnswer -Value $answer) {
                    $vhdSizeGB = $answer.SizeGB
                    $vhdSizeIsVolume = [bool]$answer.SizeIsVolume
                    $vhdType = $answer.Type
                    $goto = "confirm"
                }
            }
            "confirm" {
                # Final confirmation screen - every selected setting, then Continue/Cancel.
                $renderSummary = {
                    Write-Studio -Text "  Source" -Key "fg"
                    Write-FastfetchInfoRow -Label "iso"      -Value $isoStatus -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "target"   -Value $targetId -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "editions" -Value $editionsSummary -LabelWidth 24 -IndentWidth 2
                    # Shown only where the rows were actually offered - an ISO with no Pro index
                    # never had virtual edition rows, and a row reading "No" implies it did.
                    if ($msCandidates.Count -gt 0) {
                        Write-FastfetchInfoRow -Label "multi-session" -Value $(if ($multiSessionIndexes.Count -gt 0) {
                            "index " + ($multiSessionIndexes -join ", ") + " built as own gold, upgraded after generalize"
                        } else { "No" }) -LabelWidth 24 -IndentWidth 2
                    }
                    if ($azCandidates.Count -gt 0) {
                        Write-FastfetchInfoRow -Label "azure edition" -Value $(if ($azureEditionIndexes.Count -gt 0) {
                            "index " + ($azureEditionIndexes -join ", ") + " built as own gold, upgraded after generalize"
                        } else { "No" }) -LabelWidth 24 -IndentWidth 2
                    }
                    Write-FastfetchInfoRow -Label "output"   -Value $(if ($targetId -eq "AzureLocal") { Join-Path -Path $outputDirectory -ChildPath "azl" } else { $outputDirectory }) -LabelWidth 24 -IndentWidth 2
                    Write-Host ""
                    Write-Studio -Text "  Region" -Key "fg"
                    Write-FastfetchInfoRow -Label "locale"    -Value $localeSummary -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "time zone" -Value $timeZoneSummary -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "applied" -Value $(if ($targetId -eq "AzureLocal") {
                        "At the VM's first boot - Azure Local overwrites a baked locale"
                    } else { "Baked into the image offline" }) -LabelWidth 24 -IndentWidth 2
                    Write-Host ""
                    Write-Studio -Text "  Features" -Key "fg"
                    Write-FastfetchInfoRow -Label "remote desktop (rdp)" -Value $(if ($enableRdp) { "Enabled" } else { "Disabled" }) -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "icmp echo (ping)"     -Value $(if ($enablePing) { "Enabled" } else { "Disabled" }) -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "block sign-in imes"   -Value $(if ($blockSignIn) { "Enabled" } else { "Disabled" }) -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "prefer ipv4"          -Value $(if ($preferIPv4) { "Enabled" } else { "Disabled" }) -LabelWidth 24 -IndentWidth 2
                    if ($buildHasEdge) {
                        Write-FastfetchInfoRow -Label "edge config"          -Value $(if ($configureEdge) { "Baked (Google, no first run, clean new tab)" } else { "Not baked" }) -LabelWidth 24 -IndentWidth 2
                    }
                    if ($buildHasServer) {
                        Write-FastfetchInfoRow -Label "suppress server mgr" -Value $(if ($suppressServerManager) { "Enabled" } else { "Disabled" }) -LabelWidth 24 -IndentWidth 2
                    }
                    if ($buildHasServer2025) {
                        Write-FastfetchInfoRow -Label "hotpatch ready"      -Value $(if ($hotpatchReady) { "Baked (VBS on)" } else { "Not baked" }) -LabelWidth 24 -IndentWidth 2
                    }
                    if ($buildHasClient) {
                        Write-FastfetchInfoRow -Label "suppress welcome exp" -Value $(if ($suppressWelcome) { "Enabled" } else { "Disabled" }) -LabelWidth 24 -IndentWidth 2
                        Write-FastfetchInfoRow -Label "suppress signin anim" -Value $(if ($suppressSignInAnimation) { "Enabled" } else { "Disabled" }) -LabelWidth 24 -IndentWidth 2
                        Write-FastfetchInfoRow -Label "spotlight" -Value $(if ($disableSpotlight) { "Turned off" } else { "Left to Windows" }) -LabelWidth 24 -IndentWidth 2
                        Write-FastfetchInfoRow -Label "search suggestions" -Value $(if ($disableSearchSuggestions) { "Turned off" } else { "Left to Windows" }) -LabelWidth 24 -IndentWidth 2
                        Write-FastfetchInfoRow -Label "auto bitlocker" -Value $(if ($preventDeviceEncryption) { "Prevented" } else { "Left to Windows" }) -LabelWidth 24 -IndentWidth 2
                        Write-FastfetchInfoRow -Label "power plan" -Value $(if ($setVmPowerPlan) { "High performance, display/sleep never, no hibernation" } else { "Windows default (Balanced)" }) -LabelWidth 24 -IndentWidth 2
                    }
                    if ($targetId -eq "HyperV") {
                        Write-FastfetchInfoRow -Label "cis benchmark" -Value $(if ($null -ne $cisChoice -and $cisChoice -ne "0") { "Level $cisChoice" } else { "Off" }) -LabelWidth 24 -IndentWidth 2
                    }
                    Write-Host ""
                    Write-Studio -Text "  Disk" -Key "fg"
                    $reviewLayout = Get-WindowsDiskLayout -SizeGB $vhdSizeGB -SizeIsVolume ([bool]$vhdSizeIsVolume)
                    Write-FastfetchInfoRow -Label "c: (windows)" -Value ("{0:N2} GB" -f ($reviewLayout.Windows / 1GB)) -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "vhdx size" -Value ("{0:N2} GB  (with EFI, MSR and a {1:N0} GB recovery partition)" -f ($reviewLayout.Disk / 1GB), ($reviewLayout.Recovery / 1GB)) -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "vhdx type" -Value $vhdType -LabelWidth 24 -IndentWidth 2
                    Write-Host ""
                    Write-Studio -Text ("  " + ("-" * 62)) -Key "muted"
                    Write-Host ""
                }

                $confirmItems = @(
                    [PSCustomObject]@{ Id = "continue"; Label = "Continue - start the build" }
                    [PSCustomObject]@{ Id = "cancel";   Label = "Cancel" }
                )
                $answer = Show-Menu -Title "Confirm build settings" -Subtitle "Review everything below" `
                    -Items $confirmItems -SelectedIndex 0 -PreItems $renderSummary -AllowBack:$canBack
                if ($answer -eq "cancel") { return $null }
                if (Test-BladeAnswer -Value $answer) { $goto = "done" }
            }
        }

        if ($null -eq $answer) { return $null }
        if (Test-MenuBack -Value $answer) {
            if ($history.Count -gt 0) { $step = $history.Pop() }
            continue
        }
        $history.Push($step)
        $step = $goto
        if ($step -eq "done") { break }
    }

    return [PSCustomObject]@{
        IsoDrive                     = $isoId
        IsoPath                      = $isoFilePath
        OutputDirectory              = $outputDirectory
        Target                       = $targetId
        ImageIndexes                 = @($selectedIndexes)
        Locale                       = $locale
        KeyboardLayout               = $keyboard
        UiLanguage                   = "Auto"
        TimeZone                     = $timeZone
        VhdSizeGB                    = $vhdSizeGB
        VhdSizeIsVolume              = [bool]$vhdSizeIsVolume
        VhdType                      = $vhdType
        WimPath                      = $wimPath
        AvailableImages              = $images
        EnableRdp                    = $enableRdp
        EnablePing                   = $enablePing
        SuppressServerManagerAtLogon = $suppressServerManager
        HotpatchReady                = [bool]$hotpatchReady
        SuppressWelcomeExperience    = $suppressWelcome
        SuppressFirstSignInAnimation = $suppressSignInAnimation
        DisableSpotlight             = $disableSpotlight
        DisableSearchBoxSuggestions  = $disableSearchSuggestions
        BlockSignInInputMethods      = $blockSignIn
        PreferIPv4                   = $preferIPv4
        CisLevel                     = $(if ($targetId -eq "HyperV" -and $null -ne $cisChoice) { [int]$cisChoice } else { 0 })
        ConfigureEdge                = $configureEdge
        PreventDeviceEncryption      = $preventDeviceEncryption
        SetVmPowerPlan               = $setVmPowerPlan
        MultiSessionImageIndexes     = @($multiSessionIndexes)
        AzureEditionImageIndexes     = @($azureEditionIndexes)
    }
}

# ---------------------------[ Image Download ]---------------------------
#
# Cloud images are fetched by this script rather than by hand, which means a progress
# bar, which on Windows PowerShell 5.1 means NOT using Invoke-WebRequest.
#
# The reason is written down in guest-files\GuestProvision.ps1 as well: IWR repaints
# its Write-Progress bar per chunk and the console I/O dominates, so a large download
# runs many times slower than the link. Setting $ProgressPreference alone fixes the
# speed and leaves no progress at all. 5.1's IWR also has no -Resume and no retry.
#
# So the bytes are moved by hand with HttpWebRequest. Owning the read loop is what
# makes every number on the bar available - bytes, rate, ETA - and it lets the SHA256
# run over the same buffers on the way past, which saves a second pass over a file
# that can be 3 GB.

function Format-ByteSize {
    param([int64]$Bytes)

    if ($Bytes -ge 1073741824) { return ("{0:N1} GiB" -f ($Bytes / 1073741824)) }
    if ($Bytes -ge 1048576)    { return ("{0:N1} MiB" -f ($Bytes / 1048576)) }
    if ($Bytes -ge 1024)       { return ("{0:N1} KiB" -f ($Bytes / 1024)) }
    return "$Bytes B"
}

function Format-Duration {
    param([double]$Seconds)

    if ($Seconds -lt 0 -or [double]::IsInfinity($Seconds) -or [double]::IsNaN($Seconds)) { return "--:--" }
    if ($Seconds -gt 359999) { return "99:59:59" }

    $span = [System.TimeSpan]::FromSeconds([Math]::Round($Seconds))
    if ($span.TotalHours -ge 1) { return ("{0}:{1:00}:{2:00}" -f [int]$span.TotalHours, $span.Minutes, $span.Seconds) }
    return ("{0}:{1:00}" -f $span.Minutes, $span.Seconds)
}

function Format-Count {
    # "1 gold" / "2 golds" - a count with the noun it counts, never "gold(s)".
    param(
        [int]$Count,
        [string]$Noun,
        [string]$Plural = ""
    )

    if ([string]::IsNullOrWhiteSpace($Plural)) { $Plural = $Noun + "s" }
    return "{0} {1}" -f $Count, $(if ($Count -eq 1) { $Noun } else { $Plural })
}

function Write-LogBreak {
    # An empty line between golds, on the console and in the log file alike, so a run
    # that builds several reads as one block per gold.
    if (-not $log) { return }
    Write-Host ""
    if ($enableLogFile) {
        # Queued, not written: the next Write-Log puts it in the file ahead of its own line.
        if ($null -eq $script:LogPending) { $script:LogPending = New-Object System.Collections.Generic.List[string] }
        $script:LogPending.Add("")
    }
}

function Get-ConsoleWidth {
    try {
        $width = $Host.UI.RawUI.WindowSize.Width
        if ($width -gt 20) { return [int]$width }
    }
    catch {
        # No RawUI at all - a redirected host, or ISE. 80 is the safe assumption.
    }
    return 80
}

function Write-ChompBar {
    <#
        The bar itself, drawn the way pacman draws its ILoveCandy one: a mouth eating
        its way along a line of dots, leaving a chewed track behind it.

            [------C  o  o  o  o  o  o  o ]

        Still 7-bit ASCII, for the same reason the rest of this line is - "C", "c", "o"
        and "-" are on every console in existence, and this output runs for minutes on
        a machine nobody has configured yet.

        The dots sit at fixed cells, every third one, so they stay put and the mouth
        eats them as it advances rather than the whole field sliding along. The mouth
        opens and closes on a frame counter rather than on the position: a 32 GB copy
        can sit on the same percentage for a minute, and a bar that has stopped moving
        is exactly when it matters that it is still alive.
    #>
    param(
        [int]$Width,
        [int]$Filled
    )

    if ($Width -lt 1) { return }
    if ($Filled -lt 0) { $Filled = 0 }
    if ($Filled -gt $Width) { $Filled = $Width }

    # The line repaints every 80 ms, so four frames a mouth is roughly three chomps a
    # second. Flapping on every repaint is twelve, which reads as jitter rather than
    # as something eating.
    $script:chompFrame = ([int]$script:chompFrame + 1) % 8
    $mouth = if ($script:chompFrame -lt 4) { "C" } else { "c" }

    # Nothing left to eat: the mouth goes with the last dot rather than sitting on the
    # end of a finished bar. A completed download is a solid line, full width.
    if ($Filled -ge $Width) {
        Write-Studio -Text ("-" * $Width) -Key "fg" -NoNewline
        return
    }

    # The mouth stands on the last eaten cell, so an empty bar still shows it at the
    # start rather than leaving the line blank until the first percent arrives.
    $mouthAt = $Filled - 1
    if ($mouthAt -lt 0) { $mouthAt = 0 }

    if ($mouthAt -gt 0) {
        Write-Studio -Text ("-" * $mouthAt) -Key "fg" -NoNewline
    }
    Write-Studio -Text $mouth -Key "yellow" -NoNewline

    $ahead = $Width - $mouthAt - 1
    if ($ahead -gt 0) {
        $dots = New-Object System.Text.StringBuilder
        for ($cell = $mouthAt + 1; $cell -lt $Width; $cell++) {
            # Counted from the bar's own start, not from the mouth - a dot belongs to a
            # place on the track, and moving with the mouth would make it uneatable.
            if (($cell % 3) -eq 0) { [void]$dots.Append("o") } else { [void]$dots.Append(" ") }
        }
        Write-Studio -Text $dots.ToString() -Key "accent" -NoNewline
    }
}

function Write-DownloadProgressLine {
    <#
        One line, redrawn in place with a carriage return.

        Deliberately 7-bit ASCII. Block-drawing characters look better but depend on
        the console font having them, and this is the one piece of output that runs
        for minutes on a machine nobody has configured yet. Colour still applies -
        the mouth takes the log's own info yellow, the dots ahead of it the accent
        blue, the chewed track behind it the foreground the brackets have, the
        numbers muted:

          [-----------C  o  o  o  o  o  ]  58%  478.2/824.6 MiB  12.4 MiB/s  ETA 0:28
    #>
    param(
        [int64]$BytesRead,
        [int64]$TotalBytes,
        [double]$BytesPerSecond,
        # Only ever seen when the total is unknown - everything else on the line is the
        # same whether the bytes came off a mirror or off another disk.
        [string]$Activity = "downloading",
        [switch]$Final
    )

    $rate = ""
    if ($BytesPerSecond -gt 0) { $rate = "  " + (Format-ByteSize -Bytes ([int64]$BytesPerSecond)) + "/s" }

    if ($TotalBytes -gt 0) {
        $percent = [int][Math]::Floor(($BytesRead * 100.0) / $TotalBytes)
        if ($percent -gt 100) { $percent = 100 }

        # EVERY field here is a fixed width, and that is the whole point. The bar takes
        # whatever the stats leave, so a stats string that grows by a character - 9.9
        # MiB becoming 10.1 MiB, an ETA gaining a digit - steals a cell from the track
        # and the bar visibly twitches between redraws several times a second.
        # Right-aligned numbers, left-aligned units, blanks where a value is absent.
        $counts = "{0,9}/{1,-9}" -f (Format-ByteSize -Bytes $BytesRead), (Format-ByteSize -Bytes $TotalBytes)

        if ($BytesPerSecond -gt 0) { $rate = "{0,9}/s" -f (Format-ByteSize -Bytes ([int64]$BytesPerSecond)) }
        else                       { $rate = " " * 11 }

        if ($Final)                     { $eta = " " * 11 }
        elseif ($BytesPerSecond -gt 0)  { $eta = "ETA {0,-7}" -f (Format-Duration -Seconds (($TotalBytes - $BytesRead) / $BytesPerSecond)) }
        else                            { $eta = "ETA {0,-7}" -f "--:--" }

        # The percentage is the one number somebody reads at a glance, so it carries the
        # foreground the brackets do. Everything after it - the byte counts, the rate,
        # the ETA - is detail and stays muted. Split only at drawing time: the width
        # calculation below needs the whole line's length either way.
        $percentText = "{0,4}%" -f $percent
        $statsRest = "  " + $counts + "  " + $rate + "  " + $eta
        $stats = $percentText + $statsRest

        # The bar gets whatever is left. Two for the brackets, two for the leading
        # indent, one so the line never lands in the last cell - writing there wraps
        # the console and scrolls the bar out of sight.
        $barWidth = (Get-ConsoleWidth) - $stats.Length - 7
        if ($barWidth -lt 10) { $barWidth = 10 }
        if ($barWidth -gt 60) { $barWidth = 60 }

        $filled = [int][Math]::Floor(($BytesRead * [double]$barWidth) / $TotalBytes)
        if ($filled -gt $barWidth) { $filled = $barWidth }
        if ($filled -lt 0) { $filled = 0 }

        Write-Host "`r" -NoNewline
        # The brackets take `fg`, not `border`: they are what gives the bar its ends, and
        # at border they sank into the background beside the track they are meant to bound.
        Write-Studio -Text "  [" -Key "fg" -NoNewline
        Write-ChompBar -Width $barWidth -Filled $filled
        Write-Studio -Text "]" -Key "fg" -NoNewline
        Write-Studio -Text $percentText -Key "fg" -NoNewline
        Write-Studio -Text $statsRest -Key "muted" -NoNewline
        $drawn = 3 + $barWidth + $stats.Length
    }
    else {
        # No Content-Length: a chunked response, or a proxy that stripped it. There is
        # no percentage to show and no end to predict, so the line says what it knows.
        $stats = "  " + (Format-ByteSize -Bytes $BytesRead) + $rate
        Write-Host "`r" -NoNewline
        Write-Studio -Text "  [ $Activity ]" -Key "fg" -NoNewline
        Write-Studio -Text $stats -Key "muted" -NoNewline
        $drawn = 6 + $Activity.Length + $stats.Length
    }

    # Pad out whatever the previous, longer line left behind.
    $slack = (Get-ConsoleWidth) - 1 - $drawn
    if ($slack -gt 0) { Write-Host (" " * $slack) -NoNewline }

    if ($Final) { Write-Host "" }
}

function Copy-FileWithProgress {
    <#
        Copy-Item with the download bar in front of it.

        Worth the code for one reason: the files this copies are golds. A non-
        differencing VM copies a 32 GB disk, and Copy-Item says nothing at all while it
        does - so a build that is working looks identical to a build that has hung, for
        several minutes at a time.

        Same loop as the downloader and the same bar: read a buffer, write it, redraw on
        a clock rather than per buffer. 4 MiB rather than the downloader's 256 KiB,
        because this is disk to disk and the syscalls cost more than the bytes.

        Falls back to Copy-Item when the console cannot draw - and on failure deletes the
        half-written destination, so a copy that died cannot be mistaken for a disk.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination,
        [string]$Activity = "copying",
        [int]$BufferSize = 4194304
    )

    if (-not (Test-MenuHostSupported)) {
        Copy-Item -LiteralPath $Source -Destination $Destination -Force -ErrorAction Stop
        return
    }

    $sourceInfo = Get-Item -LiteralPath $Source -ErrorAction Stop
    $totalBytes = [int64]$sourceInfo.Length

    $directory = Split-Path -Path $Destination -Parent
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }

    $inStream = $null
    $outStream = $null
    $completed = $false
    try {
        $inStream = [System.IO.File]::Open($Source, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        $outStream = [System.IO.File]::Open($Destination, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)

        $buffer = [byte[]]::new($BufferSize)
        $copied = [int64]0
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        $lastDraw = [double]0

        $sampleTimes = New-Object System.Collections.ArrayList
        $sampleBytes = New-Object System.Collections.ArrayList
        $windowSeconds = 3.0

        Write-Host ""
        Write-DownloadProgressLine -BytesRead 0 -TotalBytes $totalBytes -BytesPerSecond 0 -Activity $Activity

        while ($true) {
            $read = $inStream.Read($buffer, 0, $BufferSize)
            if ($read -le 0) { break }
            $outStream.Write($buffer, 0, $read)
            $copied += $read

            $now = $clock.Elapsed.TotalSeconds
            [void]$sampleTimes.Add($now)
            [void]$sampleBytes.Add($copied)
            while ($sampleTimes.Count -gt 2 -and ($now - $sampleTimes[0]) -gt $windowSeconds) {
                $sampleTimes.RemoveAt(0)
                $sampleBytes.RemoveAt(0)
            }

            if ((($now - $lastDraw) * 1000) -ge 80) {
                $lastDraw = $now
                $rate = 0.0
                $span = $now - $sampleTimes[0]
                if ($span -gt 0.2) { $rate = ($copied - $sampleBytes[0]) / $span }
                Write-DownloadProgressLine -BytesRead $copied -TotalBytes $totalBytes -BytesPerSecond $rate -Activity $Activity
            }
        }

        $outStream.Flush()
        $clock.Stop()

        $average = 0.0
        if ($clock.Elapsed.TotalSeconds -gt 0) { $average = $copied / $clock.Elapsed.TotalSeconds }
        Write-DownloadProgressLine -BytesRead $copied -TotalBytes $totalBytes -BytesPerSecond $average -Activity $Activity -Final
        Write-Host ""

        if ($copied -ne $totalBytes) {
            throw "Copied $copied of $totalBytes bytes from '$Source'"
        }
        $completed = $true
        Write-Log "Copied $(Format-ByteSize -Bytes $copied) in $(Format-Duration -Seconds $clock.Elapsed.TotalSeconds) ($(Format-ByteSize -Bytes ([int64]$average))/s)" -Tag "ok"
    }
    finally {
        if ($inStream) { $inStream.Dispose() }
        if ($outStream) { $outStream.Dispose() }
        # A half-copied gold is worse than no gold: it is a file that looks like a disk.
        if (-not $completed -and (Test-Path -LiteralPath $Destination)) {
            Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-ImageDownload {
    <#
        Downloads one file, draws the bar, and returns the checksum it computed on
        the way past.

        The algorithm is a parameter because the distributions do not agree: Ubuntu
        publishes SHA256SUMS and Debian publishes SHA512SUMS, with no SHA256 listing
        anywhere beside it.

        Writes to <name>.part and renames only after the stream has closed cleanly, so
        an interrupted download can never be mistaken for a finished one - which for a
        gold image input is the failure that actually costs something.

        Returns a PSCustomObject with Path, Bytes, Checksum, Algorithm and Seconds.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [Parameter(Mandatory = $true)][string]$Destination,
        [string]$ExpectedChecksum,
        [ValidateSet("SHA256", "SHA512")][string]$Algorithm = "SHA256",
        [int]$BufferSize = 262144
    )

    # .NET Framework 4.x can still negotiate TLS 1.0 by default, and the distribution
    # mirrors are 1.2 or better. Without this the failure is a bare "connection closed"
    # that says nothing about why.
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = `
            [System.Net.SecurityProtocolType]::Tls12 -bor `
            [System.Net.SecurityProtocolType]::Tls11 -bor `
            [System.Net.SecurityProtocolType]::Tls
    }
    catch {
        Write-Log "TLS version unchanged - download may fail" -Tag "Debug"
    }

    $partPath = "$Destination.part"
    if (Test-Path -LiteralPath $partPath) { Remove-Item -LiteralPath $partPath -Force }

    $directory = Split-Path -Path $Destination -Parent
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }

    # The file, not the URL. A mirror URL is three lines of console for one piece of
    # information - which file is being fetched - and the full address is in the log.
    $downloadName = [System.IO.Path]::GetFileName(([System.Uri]$Uri).AbsolutePath)
    if ([string]::IsNullOrWhiteSpace($downloadName)) { $downloadName = [string]$Uri }
    Write-Log "Downloading $downloadName" -Tag "Get"

    $request = [System.Net.HttpWebRequest]::Create($Uri)
    $request.Method = "GET"
    # Some mirrors answer a bare .NET user agent with a 403.
    $request.UserAgent = "HyperV-VM-Studio/1.0 (PowerShell)"
    $request.AllowAutoRedirect = $true
    $request.Timeout = 60000
    # .Timeout only covers getting the first response. A mirror that accepts the
    # connection and then goes quiet is caught by this one instead of hanging forever.
    $request.ReadWriteTimeout = 120000

    $response = $null
    $responseStream = $null
    $fileStream = $null
    $sha = $null

    try {
        $response = $request.GetResponse()

        # After redirects, which the Ubuntu 26.04 URL always takes - it answers 302 to
        # the codename path - the length that matters is the one on the FINAL response.
        # A HEAD against the original URL would describe the wrong thing.
        $totalBytes = [int64]$response.ContentLength
        if ($response.ResponseUri.AbsoluteUri -ne $Uri) {
            Write-Log "Redirected to $($response.ResponseUri.AbsoluteUri)" -Tag "Debug"
        }
        if ($totalBytes -gt 0) {
            Write-Log "$(Format-ByteSize -Bytes $totalBytes) to fetch" -Tag "Debug"
        }
        else {
            Write-Log "No content length - progress shows bytes only" -Tag "Debug"
        }

        $responseStream = $response.GetResponseStream()
        $fileStream = [System.IO.File]::Open($partPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $sha = [System.Security.Cryptography.HashAlgorithm]::Create($Algorithm)
        if ($null -eq $sha) { throw "No provider for $Algorithm on this host" }

        $buffer = [byte[]]::new($BufferSize)
        $bytesRead = [int64]0
        $clock = [System.Diagnostics.Stopwatch]::StartNew()

        # Redraw on a clock, not per buffer. Repainting per chunk is precisely what
        # makes Invoke-WebRequest slow, and rebuilding that by hand would be a poor joke.
        $lastDraw = [double]0
        $drawEveryMs = 80

        # Rate over a sliding window rather than since the start: a cumulative average
        # keeps quoting a speed the transfer no longer has after a stall.
        $sampleTimes = New-Object System.Collections.ArrayList
        $sampleBytes = New-Object System.Collections.ArrayList
        $windowSeconds = 3.0

        # The bar gets a line to itself, top and bottom - it is the one thing on screen
        # that redraws in place, and it should not look like another log row.
        Write-Host ""
        Write-DownloadProgressLine -BytesRead 0 -TotalBytes $totalBytes -BytesPerSecond 0

        while ($true) {
            $got = $responseStream.Read($buffer, 0, $BufferSize)
            if ($got -le 0) { break }

            $fileStream.Write($buffer, 0, $got)
            # Hash the same bytes on the way past. A second pass with Get-FileHash would
            # mean re-reading up to 3 GB for a number we can have for nothing.
            [void]$sha.TransformBlock($buffer, 0, $got, $null, 0)
            $bytesRead += $got

            $now = $clock.Elapsed.TotalSeconds
            [void]$sampleTimes.Add($now)
            [void]$sampleBytes.Add($bytesRead)
            while ($sampleTimes.Count -gt 2 -and ($now - $sampleTimes[0]) -gt $windowSeconds) {
                $sampleTimes.RemoveAt(0)
                $sampleBytes.RemoveAt(0)
            }

            if ((($now - $lastDraw) * 1000) -ge $drawEveryMs) {
                $lastDraw = $now
                $rate = 0.0
                $span = $now - $sampleTimes[0]
                if ($span -gt 0.2) { $rate = ($bytesRead - $sampleBytes[0]) / $span }
                Write-DownloadProgressLine -BytesRead $bytesRead -TotalBytes $totalBytes -BytesPerSecond $rate
            }
        }

        $clock.Stop()
        [void]$sha.TransformFinalBlock((New-Object byte[] 0), 0, 0)
        $hash = ($sha.Hash | ForEach-Object { $_.ToString("x2") }) -join ""

        $average = 0.0
        if ($clock.Elapsed.TotalSeconds -gt 0) { $average = $bytesRead / $clock.Elapsed.TotalSeconds }
        Write-DownloadProgressLine -BytesRead $bytesRead -TotalBytes $totalBytes -BytesPerSecond $average -Final
        Write-Host ""

        $fileStream.Dispose(); $fileStream = $null

        if ($totalBytes -gt 0 -and $bytesRead -ne $totalBytes) {
            throw "The server promised $totalBytes bytes and sent $bytesRead"
        }

        if (-not [string]::IsNullOrWhiteSpace($ExpectedChecksum)) {
            if ($hash -ne $ExpectedChecksum.Trim().ToLowerInvariant()) {
                throw "$Algorithm mismatch - expected $ExpectedChecksum but the download hashes to $hash"
            }
            # Worth being exact about what this proves: the checksum came over the same
            # TLS connection as the file, from the same mirror. It catches corruption,
            # not a compromised mirror, and must never be logged as a verified signature.
            Write-Log "$Algorithm matches the published checksum" -Tag "ok"
        }

        if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Force }
        Move-Item -LiteralPath $partPath -Destination $Destination -Force

        Write-Log "Downloaded $(Format-ByteSize -Bytes $bytesRead) in $(Format-Duration -Seconds $clock.Elapsed.TotalSeconds) ($(Format-ByteSize -Bytes ([int64]$average))/s)" -Tag "ok"

        return [PSCustomObject]@{
            Path      = $Destination
            Bytes     = $bytesRead
            Checksum  = $hash
            Algorithm = $Algorithm
            Seconds   = $clock.Elapsed.TotalSeconds
        }
    }
    finally {
        if ($fileStream) { $fileStream.Dispose() }
        if ($responseStream) { $responseStream.Dispose() }
        if ($response) { $response.Close() }
        if ($sha) { $sha.Dispose() }
        # A .part left behind is a failed attempt, and leaving it would let a later run
        # mistake it for something. The finished file has already been renamed by here.
        if (Test-Path -LiteralPath $partPath) { Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue }
    }
}

# ---------------------------[ Cloud Image Conversion ]---------------------------
#
# Linux golds start life as a cloud image: Ubuntu publishes qcow2, Debian publishes
# both qcow2 and a bare raw. Hyper-V reads neither, and Convert-VHD only converts
# between disk formats it already understands - so the qcow2 has to become a raw
# disk first, and the raw disk has to be given the 512-byte footer that makes it a
# fixed VHD before Convert-VHD will touch it.
#
# Doing that in PowerShell rather than with qemu-img is a deliberate choice. A
# standalone qemu-img.exe does not exist: the current Windows build is a 197 MB
# installer whose qemu-img links about twenty MinGW DLLs, and the only true
# standalone zip is frozen at QEMU 2.3.0 from 2015. On a public repo, "download this
# exe from a third party" is a worse story than a few hundred auditable lines, and
# the decode below runs within a factor of two of qemu-img's own speed anyway.

function Get-BigEndianUInt32 {
    # qcow2 is big-endian throughout. These read from a byte[] rather than a stream
    # because every structure here - the header, the L1 table, an L2 table - is
    # slurped once and then indexed.
    param([byte[]]$Buffer, [int]$Offset)

    return ([uint32]$Buffer[$Offset] * 16777216) + `
           ([uint32]$Buffer[$Offset + 1] * 65536) + `
           ([uint32]$Buffer[$Offset + 2] * 256) + `
           ([uint32]$Buffer[$Offset + 3])
}

function Get-BigEndianInt64 {
    # For header fields whose top bit cannot be set - sizes and offsets. A table
    # entry carries flag bits up there and is read inline in the decode loop, which
    # masks them off first.
    param([byte[]]$Buffer, [int]$Offset)

    $value = [int64]0
    for ($i = 0; $i -lt 8; $i++) {
        $value = ($value * 256) + [int64]$Buffer[$Offset + $i]
    }
    return $value
}

function Set-BigEndianUInt32 {
    param([byte[]]$Buffer, [int]$Offset, [uint32]$Value)

    $Buffer[$Offset]     = [byte](($Value -shr 24) -band 0xFF)
    $Buffer[$Offset + 1] = [byte](($Value -shr 16) -band 0xFF)
    $Buffer[$Offset + 2] = [byte](($Value -shr 8) -band 0xFF)
    $Buffer[$Offset + 3] = [byte]($Value -band 0xFF)
}

function Set-BigEndianInt64 {
    param([byte[]]$Buffer, [int]$Offset, [int64]$Value)

    for ($i = 7; $i -ge 0; $i--) {
        $Buffer[$Offset + $i] = [byte]($Value -band 0xFF)
        $Value = $Value -shr 8
    }
}

function Convert-Qcow2ToRawImage {
    <#
        qcow2 -> raw, in place of qemu-img convert -O raw.

        Scope is the qcow2 the distributions actually publish: version 2 or 3, one
        file, no backing file, no encryption, no snapshots, incompatible_features
        of zero. That last field is the one that matters - it declares external data
        files, extended L2 entries and zstd compression, and Ubuntu's and Debian's
        cloud images have all three off, which is what makes a short decoder
        possible. Every one of those conditions is asserted below rather than
        assumed: an image that breaks one throws instead of producing a disk that is
        quietly wrong.

        Only non-zero clusters are written. The output is created at full virtual
        size and unallocated clusters are left as holes, which on a measured Ubuntu
        26.04 image is 1.4 GiB of the 3.5 GiB that never has to be written at all.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Qcow2Path,
        [Parameter(Mandatory = $true)][string]$RawPath
    )

    $inStream = [System.IO.File]::Open($Qcow2Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        $header = [byte[]]::new(104)
        $read = 0
        while ($read -lt 104) {
            $got = $inStream.Read($header, $read, 104 - $read)
            if ($got -le 0) { throw "'$Qcow2Path' is too short to be a qcow2 image" }
            $read += $got
        }

        if ($header[0] -ne 0x51 -or $header[1] -ne 0x46 -or $header[2] -ne 0x49 -or $header[3] -ne 0xFB) {
            throw "'$Qcow2Path' is not a qcow2 image - the magic is not QFI\xfb"
        }

        $version           = Get-BigEndianUInt32 -Buffer $header -Offset 4
        $backingFileOffset = Get-BigEndianInt64  -Buffer $header -Offset 8
        $clusterBits       = Get-BigEndianUInt32 -Buffer $header -Offset 20
        $virtualSize       = Get-BigEndianInt64  -Buffer $header -Offset 24
        $cryptMethod       = Get-BigEndianUInt32 -Buffer $header -Offset 32
        $l1Size            = Get-BigEndianUInt32 -Buffer $header -Offset 36
        $l1TableOffset     = Get-BigEndianInt64  -Buffer $header -Offset 40
        $snapshotCount     = Get-BigEndianUInt32 -Buffer $header -Offset 60

        # Version 2 has no incompatible_features field - its header stops at 72.
        $incompatible = [int64]0
        if ($version -ge 3) { $incompatible = Get-BigEndianInt64 -Buffer $header -Offset 72 }

        if ($version -lt 2 -or $version -gt 3) { throw "Unsupported qcow2 version $version in '$Qcow2Path'" }
        if ($backingFileOffset -ne 0)          { throw "'$Qcow2Path' has a backing file, which is not supported" }
        if ($cryptMethod -ne 0)                { throw "'$Qcow2Path' is encrypted, which is not supported" }
        if ($snapshotCount -ne 0)              { throw "'$Qcow2Path' carries $snapshotCount snapshot(s), which is not supported" }
        if ($incompatible -ne 0)               { throw "'$Qcow2Path' sets incompatible_features = $incompatible (external data file, extended L2 entries or zstd compression) - none of which are supported" }
        if ($clusterBits -lt 9 -or $clusterBits -gt 21) { throw "'$Qcow2Path' has an out-of-range cluster size of 2^$clusterBits bytes" }
        if (($virtualSize % 512) -ne 0)        { throw "'$Qcow2Path' has a virtual size of $virtualSize bytes, which is not a whole number of sectors" }

        $clusterSize = [int]1 -shl [int]$clusterBits
        $l2Entries   = [int]($clusterSize / 8)
        $l2Bits      = [int]$clusterBits - 3

        # Where a compressed cluster's host offset stops and its length begins, per
        # the spec: x = 62 - (cluster_bits - 8), offset in bits 0..x-1 and the
        # 512-byte sector count in the bits above it up to 61.
        $csizeShift = 62 - ([int]$clusterBits - 8)
        $offsetMask = ([int64]1 -shl $csizeShift) - 1
        $csizeMask  = ([int64]1 -shl (62 - $csizeShift)) - 1

        Write-Log "qcow2 v$version - $clusterSize B clusters, $l1Size L1" -Tag "Debug"

        $l1Bytes = [int]$l1Size * 8
        $l1Table = [byte[]]::new($l1Bytes)
        [void]$inStream.Seek($l1TableOffset, [System.IO.SeekOrigin]::Begin)
        $read = 0
        while ($read -lt $l1Bytes) {
            $got = $inStream.Read($l1Table, $read, $l1Bytes - $read)
            if ($got -le 0) { throw "Unexpected end of file reading the L1 table of '$Qcow2Path'" }
            $read += $got
        }

        # Ask NTFS for a sparse file so the holes cost nothing on disk as well as
        # nothing to write - on a measured Ubuntu image that is 1.4 GiB of the 3.5 GiB.
        # It has to happen BEFORE the write handle exists: fsutil opens the file
        # itself, and it cannot while this script holds it unshared. Best effort only,
        # because a volume that will not do it still produces a correct image.
        $created = [System.IO.File]::Create($RawPath)
        $created.Dispose()
        try {
            $null = & fsutil.exe sparse setflag "$RawPath" 2>&1
        }
        catch {
            Write-Log "Sparse flag refused - writing '$RawPath' in full" -Tag "Debug"
        }

        $outStream = [System.IO.File]::Open($RawPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $outStream.SetLength($virtualSize)

            # Two buffers, allocated once. Allocating per cluster is what made an
            # early version of this take six minutes instead of four seconds: on an
            # image with 32813 compressed clusters the allocations and the per-cluster
            # function calls cost far more than the inflate does.
            $plainBuffer = [byte[]]::new($clusterSize)
            $compressedBuffer = [byte[]]::new(([int]$csizeMask + 1) * 512)

            $plainCount = 0; $compressedCount = 0; $zeroCount = 0; $unallocatedCount = 0
            $totalClusters = [int64][Math]::Ceiling($virtualSize / [double]$clusterSize)

            for ($l1Index = 0; $l1Index -lt $l1Size; $l1Index++) {
                $l1At = $l1Index * 8
                $l1Entry = [int64]($l1Table[$l1At] -band 0x3F)
                for ($i = 1; $i -lt 8; $i++) { $l1Entry = ($l1Entry * 256) + [int64]$l1Table[$l1At + $i] }
                $l2Offset = $l1Entry -band 0x00FFFFFFFFFFFE00

                if ($l2Offset -eq 0) {
                    # No L2 table: every guest cluster it would have covered is a hole.
                    $unallocatedCount += $l2Entries
                    continue
                }

                $l2Table = [byte[]]::new($clusterSize)
                [void]$inStream.Seek($l2Offset, [System.IO.SeekOrigin]::Begin)
                $read = 0
                while ($read -lt $clusterSize) {
                    $got = $inStream.Read($l2Table, $read, $clusterSize - $read)
                    if ($got -le 0) { throw "Unexpected end of file reading an L2 table of '$Qcow2Path'" }
                    $read += $got
                }

                for ($l2Index = 0; $l2Index -lt $l2Entries; $l2Index++) {
                    $guestCluster = ([int64]$l1Index -shl $l2Bits) + $l2Index
                    if ($guestCluster -ge $totalClusters) { break }

                    $entryAt = $l2Index * 8
                    $flagByte = $l2Table[$entryAt]

                    # The entry with its two flag bits - 63 copied, 62 compressed -
                    # masked off, so it stays a positive Int64. Read inline rather
                    # than through a function: this runs once per cluster.
                    $entry = [int64]($flagByte -band 0x3F)
                    $entry = ($entry * 4294967296) + `
                             ([int64]$l2Table[$entryAt + 1] * 16777216) + `
                             ([int64]$l2Table[$entryAt + 2] * 65536) + `
                             ([int64]$l2Table[$entryAt + 3] * 256) + `
                             [int64]$l2Table[$entryAt + 4]
                    $entry = ($entry * 16777216) + `
                             ([int64]$l2Table[$entryAt + 5] * 65536) + `
                             ([int64]$l2Table[$entryAt + 6] * 256) + `
                             [int64]$l2Table[$entryAt + 7]

                    # An unallocated entry is eight zero bytes, which after masking is
                    # an entry of zero with no compressed flag.
                    if ($entry -eq 0 -and ($flagByte -band 0x40) -eq 0) { $unallocatedCount++; continue }

                    $guestOffset = $guestCluster * [int64]$clusterSize

                    if (($flagByte -band 0x40) -ne 0) {
                        # Compressed. The run starts mid-sector as often as not, so
                        # its length is the sector-rounded span less that leading slack.
                        $coffset = $entry -band $offsetMask
                        $sectors = (($entry -shr $csizeShift) -band $csizeMask) + 1
                        $csize = [int](($sectors * 512) - ($coffset -band 511))

                        [void]$inStream.Seek($coffset, [System.IO.SeekOrigin]::Begin)
                        $read = 0
                        while ($read -lt $csize) {
                            $got = $inStream.Read($compressedBuffer, $read, $csize - $read)
                            if ($got -le 0) { throw "Unexpected end of file reading a compressed cluster of '$Qcow2Path'" }
                            $read += $got
                        }

                        # The buffer still holds the previous cluster. A deflate run is
                        # allowed to end before it has filled a whole cluster - the rest
                        # is zero - so without this clear, a short one would inherit the
                        # bytes behind it.
                        [array]::Clear($plainBuffer, 0, $clusterSize)

                        # qcow2 compresses with RAW deflate, no zlib header and no
                        # trailer, which is exactly what DeflateStream reads. ZLibStream
                        # is .NET 6 and would be the wrong reader even if it were here.
                        $memory = [System.IO.MemoryStream]::new($compressedBuffer, 0, $csize, $false)
                        $deflate = [System.IO.Compression.DeflateStream]::new($memory, [System.IO.Compression.CompressionMode]::Decompress)
                        try {
                            $filled = 0
                            while ($filled -lt $clusterSize) {
                                $got = $deflate.Read($plainBuffer, $filled, $clusterSize - $filled)
                                if ($got -le 0) { break }
                                $filled += $got
                            }
                        }
                        finally {
                            $deflate.Dispose()
                            $memory.Dispose()
                        }

                        [void]$outStream.Seek($guestOffset, [System.IO.SeekOrigin]::Begin)
                        $outStream.Write($plainBuffer, 0, $clusterSize)
                        $compressedCount++
                        continue
                    }

                    # Version 3 marks a read-as-zero cluster with bit 0. Version 2 has
                    # no such flag, so it is only honoured for v3.
                    if ($version -ge 3 -and ($l2Table[$entryAt + 7] -band 0x01) -ne 0) {
                        $zeroCount++
                        continue
                    }

                    $hostOffset = $entry -band 0x00FFFFFFFFFFFE00
                    if ($hostOffset -eq 0) { $unallocatedCount++; continue }

                    [void]$inStream.Seek($hostOffset, [System.IO.SeekOrigin]::Begin)
                    $read = 0
                    while ($read -lt $clusterSize) {
                        $got = $inStream.Read($plainBuffer, $read, $clusterSize - $read)
                        if ($got -le 0) { throw "Unexpected end of file reading a cluster of '$Qcow2Path'" }
                        $read += $got
                    }
                    [void]$outStream.Seek($guestOffset, [System.IO.SeekOrigin]::Begin)
                    $outStream.Write($plainBuffer, 0, $clusterSize)
                    $plainCount++
                }
            }

            $outStream.Flush()
            Write-Log "Clusters: $compressedCount zip, $plainCount raw, $zeroCount zero, $unallocatedCount gap" -Tag "Debug"
        }
        finally {
            $outStream.Dispose()
        }
    }
    finally {
        $inStream.Dispose()
    }

    return $virtualSize
}

function Get-VhdDiskGeometry {
    # The CHS geometry a VHD footer carries, straight out of the VHD specification's
    # own pseudo-code. It stopped describing real hardware decades ago, but the
    # footer has the field and a parser may check it against the size, so it is
    # calculated rather than invented.
    param([Parameter(Mandatory = $true)][int64]$DiskSize)

    # PowerShell has no integer division operator, and a cast ROUNDS rather than
    # truncates - [int](116508 / 16) is 7282, not 7281. Every division in this
    # function is meant to be integer division, and a geometry that rounds up
    # describes more sectors than the disk has. Subtracting the remainder first
    # makes the division exact, so the cast has nothing left to round.
    $divide = {
        param([int64]$Numerator, [int64]$Denominator)
        return [int64](($Numerator - ($Numerator % $Denominator)) / $Denominator)
    }

    $totalSectors = & $divide $DiskSize 512

    # The format tops out at 65535 x 16 x 255 sectors, a little over 127 GB.
    $maxSectors = [int64]65535 * 16 * 255
    if ($totalSectors -gt $maxSectors) { $totalSectors = $maxSectors }

    if ($totalSectors -ge ([int64]65535 * 16 * 63)) {
        $sectorsPerTrack = 255
        $heads = 16
        $cylinderTimesHeads = & $divide $totalSectors $sectorsPerTrack
    }
    else {
        $sectorsPerTrack = 17
        $cylinderTimesHeads = & $divide $totalSectors $sectorsPerTrack
        $heads = & $divide ($cylinderTimesHeads + 1023) 1024
        if ($heads -lt 4) { $heads = 4 }

        if ($cylinderTimesHeads -ge ($heads * 1024) -or $heads -gt 16) {
            $sectorsPerTrack = 31
            $heads = 16
            $cylinderTimesHeads = & $divide $totalSectors $sectorsPerTrack
        }
        if ($cylinderTimesHeads -ge ($heads * 1024)) {
            $sectorsPerTrack = 63
            $heads = 16
            $cylinderTimesHeads = & $divide $totalSectors $sectorsPerTrack
        }
    }

    return [PSCustomObject]@{
        Cylinders       = [int](& $divide $cylinderTimesHeads $heads)
        Heads           = [int]$heads
        SectorsPerTrack = [int]$sectorsPerTrack
    }
}

function Add-FixedVhdFooter {
    <#
        Appends the 512-byte footer that turns a raw disk image into a fixed VHD,
        which is the one image format Convert-VHD will read that can be produced
        without a Hyper-V API.

        The checksum is the part worth getting right: it is the one's complement of
        the sum of all 512 footer bytes with the checksum field itself zeroed. A
        footer with a wrong checksum is rejected outright, and the error says
        nothing about which field was wrong.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RawPath,
        [Parameter(Mandatory = $true)][int64]$DiskSize
    )

    if (($DiskSize % 512) -ne 0) {
        throw "A VHD must be a whole number of sectors - $DiskSize bytes is not"
    }

    $footer = [byte[]]::new(512)

    [System.Text.Encoding]::ASCII.GetBytes("conectix").CopyTo($footer, 0)
    Set-BigEndianUInt32 -Buffer $footer -Offset 8  -Value ([uint32]2)          # features: the reserved bit, which must be set
    Set-BigEndianUInt32 -Buffer $footer -Offset 12 -Value ([uint32]0x00010000) # file format version 1.0

    # A fixed disk has no dynamic header to point at, and the spec spells that as
    # every bit set rather than zero.
    for ($i = 16; $i -lt 24; $i++) { $footer[$i] = 0xFF }

    # The VHD epoch is 2000-01-01, not 1970.
    $epoch = New-Object System.DateTime(2000, 1, 1, 0, 0, 0, [System.DateTimeKind]::Utc)
    $stamp = [int64]([System.DateTime]::UtcNow - $epoch).TotalSeconds
    Set-BigEndianUInt32 -Buffer $footer -Offset 24 -Value ([uint32]$stamp)

    [System.Text.Encoding]::ASCII.GetBytes("win ").CopyTo($footer, 28)         # creator application
    Set-BigEndianUInt32 -Buffer $footer -Offset 32 -Value ([uint32]0x000A0000) # creator version 10.0
    [System.Text.Encoding]::ASCII.GetBytes("Wi2k").CopyTo($footer, 36)         # creator host OS: Windows

    Set-BigEndianInt64 -Buffer $footer -Offset 40 -Value $DiskSize             # original size
    Set-BigEndianInt64 -Buffer $footer -Offset 48 -Value $DiskSize             # current size

    $geometry = Get-VhdDiskGeometry -DiskSize $DiskSize
    $footer[56] = [byte](($geometry.Cylinders -shr 8) -band 0xFF)
    $footer[57] = [byte]($geometry.Cylinders -band 0xFF)
    $footer[58] = [byte]$geometry.Heads
    $footer[59] = [byte]$geometry.SectorsPerTrack

    Set-BigEndianUInt32 -Buffer $footer -Offset 60 -Value ([uint32]2)          # disk type: fixed
    (New-Object System.Guid((New-Guid).ToString())).ToByteArray().CopyTo($footer, 68)
    $footer[84] = 0                                                            # not in saved state

    # Checksum last, over the footer as it now stands with bytes 64..67 still zero.
    # 0xFFFFFFFF written as a literal is Int32 -1 in PowerShell, not UInt32
    # 4294967295, and the subtraction then lands somewhere below zero. The mask has
    # to be spelled in decimal to stay unsigned.
    $sum = [uint32]0
    foreach ($byte in $footer) { $sum = [uint32]($sum + $byte) }
    Set-BigEndianUInt32 -Buffer $footer -Offset 64 -Value ([uint32]([uint32]4294967295 - $sum))

    $stream = [System.IO.File]::Open($RawPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try {
        if ($stream.Length -ne $DiskSize) {
            throw "'$RawPath' is $($stream.Length) bytes but the footer declares $DiskSize - refusing to write a footer that does not describe the file"
        }
        [void]$stream.Seek(0, [System.IO.SeekOrigin]::End)
        $stream.Write($footer, 0, 512)
        $stream.Flush()
    }
    finally {
        $stream.Dispose()
    }

    Write-Log "VHD footer: $DiskSize bytes, CHS $($geometry.Cylinders)/$($geometry.Heads)/$($geometry.SectorsPerTrack)" -Tag "Debug"
}

# ---------------------------[ Linux Golds ]---------------------------
#
# A Linux gold is built from a distribution cloud image rather than from installation
# media: there is no unattended setup to run, because a cloud image is already
# installed. What it needs instead is a format conversion and, later, one boot with a
# cloud-init seed attached.
#
# The images used here are the GENERIC ones, not the vendor's azure builds. Ubuntu
# only publishes an azure variant for 24.04, and that variant pins cloud-init to the
# Azure datasource, which would mean provisioning through an ovf-env.xml and a wire
# server this lab does not have. The generic route costs a decode and a bake boot and
# buys every release, Debian as well, and one seed format for all of them.

function Get-LinuxImageCatalog {
    <#
        One entry per gold this script can build.

        The distributions do not publish alike and the catalog says so rather than
        pretending they do: Ubuntu republishes a release directory in place, Debian
        cuts dated snapshots and keeps a `latest/` alias beside them, Rocky puts a
        `.latest` in the file name itself, and Fedora stamps a build number into both
        the image and its checksum file. The download URL is therefore per-entry,
        never a template with the version substituted in - and Fedora's is the one
        that has to be revisited on every release, because 43-1.6 becomes 43-1.7 if
        a respin happens.

        Family, not Distro, is what the bake branches on. Rocky and Fedora differ
        from each other in the way Ubuntu and Debian do - a version and a URL - and
        not in any of the ways a bake cares about, so `rhel` covers both and will
        cover Alma and Azure Linux when they arrive. Distro stays for the things
        that really are per-distribution: the menu heading, the apt mirror, and
        Ubuntu's language packs.

        DiskGB is what the gold - and so every VM differencing off it - will be. The
        cloud images themselves are 3 GiB or so and grow on first boot; the number
        here is the size the disk is expanded to before that ever happens.
    #>

    return @(
        [PSCustomObject]@{
            Id            = "ubuntu-2604"
            Name          = "Ubuntu 26.04 LTS (Resolute)"
            ImageId       = "ubuntu2604"
            Distro        = "ubuntu"
            Family        = "debian"
            Version       = "26.04"
            Url           = "https://cloud-images.ubuntu.com/releases/26.04/release/ubuntu-26.04-server-cloudimg-amd64.img"
            ChecksumUrl   = "https://cloud-images.ubuntu.com/releases/26.04/release/SHA256SUMS"
            Algorithm     = "SHA256"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 32
            # Ubuntu's cloud image carries grub-efi-amd64-signed AND grub-pc, so it
            # boots either generation. Gen2 is the default anyway.
            Generation    = 2
            BakePackages  = @("linux-azure", "linux-cloud-tools-azure")
        }
        [PSCustomObject]@{
            Id            = "ubuntu-2404"
            Name          = "Ubuntu 24.04 LTS (Noble)"
            ImageId       = "ubuntu2404"
            Distro        = "ubuntu"
            Family        = "debian"
            Version       = "24.04"
            Url           = "https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-amd64.img"
            ChecksumUrl   = "https://cloud-images.ubuntu.com/releases/24.04/release/SHA256SUMS"
            Algorithm     = "SHA256"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 32
            Generation    = 2
            BakePackages  = @("linux-azure", "linux-cloud-tools-azure")
        }
        [PSCustomObject]@{
            Id            = "debian-13"
            Name          = "Debian 13 (Trixie)"
            ImageId       = "debian13"
            Distro        = "debian"
            Family        = "debian"
            Version       = "13"
            # genericcloud, NOT the variant Debian calls `nocloud`. That one contains no
            # cloud-init at all and boots to a passwordless root console - a pure naming
            # collision with cloud-init's NoCloud datasource, which is what we do use.
            Url           = "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
            # Debian publishes SHA512SUMS and no SHA256SUMS, and no signature beside
            # either - checked again on 2026-09-21.
            ChecksumUrl   = "https://cloud.debian.org/images/cloud/trixie/latest/SHA512SUMS"
            Algorithm     = "SHA512"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 32
            # Debian ships no grub-pc in ANY trixie cloud variant, so it is UEFI only.
            Generation    = 2
            # hyperv-daemons for the integration services, and the keyboard machinery
            # because Debian's genericcloud image ships NONE of it - no kbd, no
            # console-setup, no keyboard-configuration - so cloud-init's keyboard module
            # has nothing to work with and the keymap silently does nothing. Ubuntu's
            # image already carries all three.
            BakePackages  = @("hyperv-daemons", "kbd", "console-setup", "keyboard-configuration")
        }
        [PSCustomObject]@{
            Id            = "debian-12"
            Name          = "Debian 12 (Bookworm)"
            ImageId       = "debian12"
            Distro        = "debian"
            Family        = "debian"
            Version       = "12"
            Url           = "https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-genericcloud-amd64.qcow2"
            ChecksumUrl   = "https://cloud.debian.org/images/cloud/bookworm/latest/SHA512SUMS"
            Algorithm     = "SHA512"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 32
            Generation    = 2
            BakePackages  = @("hyperv-daemons", "kbd", "console-setup", "keyboard-configuration")
        }
        [PSCustomObject]@{
            Id            = "fedora-44"
            Name          = "Fedora 44 (Cloud Base)"
            ImageId       = "fedora44"
            Distro        = "fedora"
            Family        = "rhel"
            Version       = "44"
            # Base-Generic, not Base-UEFI-UKI: the UKI variant boots a unified kernel
            # image with its command line sealed inside, which is the one thing a gold
            # that has to take a serial console from the host must not do.
            #
            # download.fedoraproject.org is the mirror redirector rather than a mirror,
            # so this URL keeps working when any single mirror does not. The 1.7 is the
            # compose's build number and it is part of BOTH names - it moves on a
            # respin, and this entry moves with it.
            Url           = "https://download.fedoraproject.org/pub/fedora/linux/releases/44/Cloud/x86_64/images/Fedora-Cloud-Base-Generic-44-1.7.x86_64.qcow2"
            ChecksumUrl   = "https://download.fedoraproject.org/pub/fedora/linux/releases/44/Cloud/x86_64/images/Fedora-Cloud-44-1.7-x86_64-CHECKSUM"
            Algorithm     = "SHA256"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 32
            Generation    = 2
            # No kernel to swap: Fedora's stock kernel carries the Hyper-V drivers, and
            # there is no azure-flavoured build to install in the way Ubuntu has one.
            # hyperv-daemons is a meta package over hypervkvpd, hypervvssd and
            # hypervfcopyd. The keyboard machinery Debian needs is not listed because
            # cloud-init drives localectl on this family, not console-setup.
            BakePackages  = @("hyperv-daemons")
        }
        [PSCustomObject]@{
            Id            = "fedora-43"
            Name          = "Fedora 43 (Cloud Base)"
            ImageId       = "fedora43"
            Distro        = "fedora"
            Family        = "rhel"
            Version       = "43"
            Url           = "https://download.fedoraproject.org/pub/fedora/linux/releases/43/Cloud/x86_64/images/Fedora-Cloud-Base-Generic-43-1.6.x86_64.qcow2"
            ChecksumUrl   = "https://download.fedoraproject.org/pub/fedora/linux/releases/43/Cloud/x86_64/images/Fedora-Cloud-43-1.6-x86_64-CHECKSUM"
            Algorithm     = "SHA256"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 32
            Generation    = 2
            BakePackages  = @("hyperv-daemons")
        }
        [PSCustomObject]@{
            Id            = "rocky-10"
            Name          = "Rocky Linux 10 (GenericCloud)"
            ImageId       = "rocky10"
            Distro        = "rocky"
            Family        = "rhel"
            Version       = "10"
            # GenericCloud-Base rather than GenericCloud-LVM: the LVM variant puts the
            # root filesystem on a logical volume, which growpart cannot extend without
            # the lvm work the seed does not do.
            #
            # `.latest` is part of the published FILE NAME here, not a directory alias,
            # and the .CHECKSUM beside it names the same `.latest` file - so the entry
            # needs no dated URL and the checksum still matches what was downloaded.
            Url           = "https://dl.rockylinux.org/pub/rocky/10/images/x86_64/Rocky-10-GenericCloud-Base.latest.x86_64.qcow2"
            ChecksumUrl   = "https://dl.rockylinux.org/pub/rocky/10/images/x86_64/Rocky-10-GenericCloud-Base.latest.x86_64.qcow2.CHECKSUM"
            Algorithm     = "SHA256"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 32
            Generation    = 2
            BakePackages  = @("hyperv-daemons")
        }
        [PSCustomObject]@{
            Id            = "rocky-9"
            Name          = "Rocky Linux 9 (GenericCloud)"
            ImageId       = "rocky9"
            Distro        = "rocky"
            Family        = "rhel"
            Version       = "9"
            Url           = "https://dl.rockylinux.org/pub/rocky/9/images/x86_64/Rocky-9-GenericCloud-Base.latest.x86_64.qcow2"
            ChecksumUrl   = "https://dl.rockylinux.org/pub/rocky/9/images/x86_64/Rocky-9-GenericCloud-Base.latest.x86_64.qcow2.CHECKSUM"
            Algorithm     = "SHA256"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 32
            Generation    = 2
            BakePackages  = @("hyperv-daemons")
        }
        [PSCustomObject]@{
            Id            = "alma-10"
            Name          = "AlmaLinux 10 (GenericCloud)"
            ImageId       = "alma10"
            Distro        = "alma"
            Family        = "rhel"
            Version       = "10"
            # GenericCloud, xfs on plain partitions (no LVM), so growpart and resizefs
            # do the whole job. `-latest` is an alias the CHECKSUM file lists by that
            # same name, so no dated URL is needed.
            Url           = "https://repo.almalinux.org/almalinux/10/cloud/x86_64/images/AlmaLinux-10-GenericCloud-latest.x86_64.qcow2"
            ChecksumUrl   = "https://repo.almalinux.org/almalinux/10/cloud/x86_64/images/CHECKSUM"
            Algorithm     = "SHA256"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 32
            Generation    = 2
            BakePackages  = @("hyperv-daemons")
        }
        [PSCustomObject]@{
            Id            = "alma-9"
            Name          = "AlmaLinux 9 (GenericCloud)"
            ImageId       = "alma9"
            Distro        = "alma"
            Family        = "rhel"
            Version       = "9"
            Url           = "https://repo.almalinux.org/almalinux/9/cloud/x86_64/images/AlmaLinux-9-GenericCloud-latest.x86_64.qcow2"
            ChecksumUrl   = "https://repo.almalinux.org/almalinux/9/cloud/x86_64/images/CHECKSUM"
            Algorithm     = "SHA256"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 32
            Generation    = 2
            BakePackages  = @("hyperv-daemons")
        }
        [PSCustomObject]@{
            Id            = "oracle-10"
            Name          = "Oracle Linux 10 (KVM template)"
            ImageId       = "oracle10"
            Distro        = "oracle"
            Family        = "rhel"
            Version       = "10"
            # Oracle's KVM template, pinned to one update release. Oracle publishes no
            # checksum FILE - the SHA256 is only in the table on
            # yum.oracle.com/oracle-linux-templates.html - so the value is pinned here
            # beside the versioned URL, and the next update release changes both.
            Url           = "https://yum.oracle.com/templates/OracleLinux/OL10/u1/x86_64/OL10U1_x86_64-kvm-b291.qcow2"
            ChecksumUrl   = "https://yum.oracle.com/oracle-linux-templates.html"
            Checksum      = "8e59326c4bf7cfa58a6cac404db8ed583fe3a5f4c460e2b73c64988785bb4f0f"
            Algorithm     = "SHA256"
            SourceFormat  = "qcow2"
            # The template is already 37 GiB (vg_main: a 32 GiB root LV and 4 GiB of
            # swap), and a gold never shrinks, so the default sits just above it.
            DefaultDiskGB = 40
            Generation    = 2
            # kernel-uek-modules: the template carries only the -core halves of UEK,
            # and i2c-dev is not in them. fwupd (which the template ships, and which
            # keeps the VM's UEFI dbx current) asks for i2c_dev on every boot through
            # /usr/lib/modules-load.d/fwupd-i2c.conf - "Failed to find module
            # 'i2c_dev'" in the error journal until the module exists. Rocky and Alma
            # keep i2c-dev in kernel-modules-core, which is why only Oracle needs this.
            # The plain package, not the kernel-uek metapackage: that one also pulls
            # the desktop, usb and wireless module sets. Installed, it follows every
            # kernel update like any installonly package.
            BakePackages  = @("hyperv-daemons", "kernel-uek-modules")
            # Root is an LV, and cloud-init's growpart skips it outright ("Resizing
            # mapped device ... skipped as it is not encrypted"), so a bigger gold
            # would keep a 32 GiB root. The partition, the PV and the root LV are grown
            # here instead, and xfs with it (-r). bootcmd, so it runs before anything
            # is installed; it only acts when / really is on device-mapper.
            BakeBootCommands = @(
                '[ -e /etc/growroot-disabled ] || root=$(findmnt -no SOURCE /); case "${root:-}" in /dev/mapper/*) pv=$(pvs --noheadings -o pv_name 2>/dev/null | head -n1 | tr -d " "); part=$(basename "$(readlink -f "$pv")"); disk=$(lsblk -dno PKNAME "/dev/$part"); num=$(cat "/sys/class/block/$part/partition"); growpart "/dev/$disk" "$num"; pvresize "$pv" && lvextend -r -l +100%FREE "$root"; echo BAKE-LVM-ROOT $(lvs --noheadings -o lv_size "$root" 2>/dev/null | tr -d " ") ;; esac'
            )
        }
        [PSCustomObject]@{
            Id            = "oracle-9"
            Name          = "Oracle Linux 9 (KVM template)"
            ImageId       = "oracle9"
            Distro        = "oracle"
            Family        = "rhel"
            Version       = "9"
            Url           = "https://yum.oracle.com/templates/OracleLinux/OL9/u8/x86_64/OL9U8_x86_64-kvm-b293.qcow2"
            ChecksumUrl   = "https://yum.oracle.com/oracle-linux-templates.html"
            Checksum      = "b12103391327abee8090686759c0d62dac9a7af2bf0f45fdf6b0d085a0fbb52b"
            Algorithm     = "SHA256"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 40
            Generation    = 2
            # kernel-uek-modules for i2c-dev - see Oracle 10 above.
            BakePackages  = @("hyperv-daemons", "kernel-uek-modules")
            BakeBootCommands = @(
                '[ -e /etc/growroot-disabled ] || root=$(findmnt -no SOURCE /); case "${root:-}" in /dev/mapper/*) pv=$(pvs --noheadings -o pv_name 2>/dev/null | head -n1 | tr -d " "); part=$(basename "$(readlink -f "$pv")"); disk=$(lsblk -dno PKNAME "/dev/$part"); num=$(cat "/sys/class/block/$part/partition"); growpart "/dev/$disk" "$num"; pvresize "$pv" && lvextend -r -l +100%FREE "$root"; echo BAKE-LVM-ROOT $(lvs --noheadings -o lv_size "$root" 2>/dev/null | tr -d " ") ;; esac'
            )
        }
        [PSCustomObject]@{
            Id            = "opensuse-leap-16"
            Name          = "openSUSE Leap 16.0 (Minimal VM, Cloud)"
            ImageId       = "leap16"
            Distro        = "opensuse"
            Family        = "suse"
            Version       = "16.0"
            # The Minimal-VM Cloud build: cloud-init 25.1 (distro sles), NetworkManager,
            # XFS root on one partition that growpart and resizefs extend, and a
            # Microsoft-signed shim, so Secure Boot stays on. The unversioned name is an
            # alias the project keeps pointing at the newest build, and the .sha256
            # beside it names the same unversioned file. Leap 16.0 reaches end of life
            # on 2027-10-31; 16.1 replaces this entry before then.
            Url           = "https://download.opensuse.org/distribution/leap/16.0/appliances/Leap-16.0-Minimal-VM.x86_64-Cloud.qcow2"
            ChecksumUrl   = "https://download.opensuse.org/distribution/leap/16.0/appliances/Leap-16.0-Minimal-VM.x86_64-Cloud.qcow2.sha256"
            Algorithm     = "SHA256"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 32
            Generation    = 2
            # hyper-v is openSUSE's name for the KVP, VSS and fcopy daemons. The stock
            # kernel carries the Hyper-V drivers, so there is no kernel to swap.
            BakePackages  = @("hyper-v")
        }
        [PSCustomObject]@{
            Id            = "arch"
            Name          = "Arch Linux (rolling)"
            ImageId       = "arch"
            Distro        = "arch"
            Family        = "arch"
            # There is no version to pin and no point pretending otherwise. The
            # sidecar records "rolling", and a gold built from it is only as current
            # as the day it was baked - which on a rolling release is a shorter shelf
            # life than the others have.
            Version       = "rolling"
            # cloudimg, NOT the `basic` image published beside it: basic carries no
            # cloud-init, so a NoCloud seed would be read by nothing and the VM would
            # come up with no user, no host name and no network config.
            #
            # `latest/` keeps an unversioned alias beside the dated snapshots, and the
            # .SHA256 next to it names the same unversioned file, so the checksum still
            # matches what was downloaded.
            Url           = "https://geo.mirror.pkgbuild.com/images/latest/Arch-Linux-x86_64-cloudimg.qcow2"
            ChecksumUrl   = "https://geo.mirror.pkgbuild.com/images/latest/Arch-Linux-x86_64-cloudimg.qcow2.SHA256"
            Algorithm     = "SHA256"
            SourceFormat  = "qcow2"
            DefaultDiskGB = 32
            Generation    = 2
            # THE reason this entry needs a field the others do not. Arch ships no
            # Microsoft-signed shim - there is nothing for the MicrosoftUEFICertificate-
            # Authority template to validate - so a Gen 2 VM with Secure Boot on does
            # not boot it at all. Every other gold here leaves this alone and stays on.
            SecureBoot    = $false
            # hyperv is Arch's name for the integration daemons, and it is the only
            # thing this image is missing. cloud-guest-utils - growpart - was in the
            # list too until the first bake answered the question: pacman reported
            # `cloud-guest-utils-0.33-3 is up to date -- reinstalling`, so the cloud
            # image already carries it and asking for it only bought a reinstall.
            BakePackages  = @("hyperv")
        }
    )
}

function Get-LinuxFamilyProfile {
    <#
        Everything the bake does differently for one package family, in one place.

        The alternative was a `$Entry.Distro -eq "ubuntu"` at each of the ten call
        sites that are Debian-shaped today, which is the version that rots the first
        time a fourth family shows up. The catalog stays data; the shell fragments
        live here beside each other where they can be compared.

        Unknown families get the Debian profile rather than a throw: a catalog entry
        added without a Family is a typo, and the bake failing at apt tells you that
        louder than a menu that will not open.
    #>
    param([string]$Family)

    $key = ([string]$Family).Trim().ToLowerInvariant()

    if ($key -eq "arch") {
        return [PSCustomObject]@{
            Family          = "arch"
            # The group that means "may use sudo". Debian and Ubuntu call it sudo;
            # the RHEL family and Arch call it wheel, and on those two it is the group
            # /etc/sudoers already grants with its shipped `%wheel` line. cloud-init
            # creates a group it does not find, so naming the wrong one does not fail -
            # it quietly leaves an empty `sudo` group in the gold and grants nothing
            # through it.
            AdminGroup      = "wheel"
            UsesAptModule   = $false
            # pacman reads /etc/pacman.d/mirrorlist, which the image ships with a
            # worldwide list already ranked. Replacing it would mean writing a file
            # rather than setting a key, and the apt mirror catalog next door has no
            # Arch column to read anyway.
            OffersMirror    = $false
            # No postinst scripts at all: pacman installs files and runs hooks, and
            # Arch's packaging policy is that a package never enables or starts its
            # own units. Nothing to hold back - and the flip side is ServiceCommands
            # below, because nothing enables them either.
            UsesPolicyRcD   = $false
            PackageProbe    = 'for p in {0}; do if pacman -Q $p >/dev/null 2>&1; then echo BAKE-PKG $p ok; else echo BAKE-PKG $p MISSING; fi; done'
            # /boot/vmlinuz-linux is a FIXED name here - it carries no version and
            # never changes, so there is nothing to read it out of. The package version
            # is the answer, and it is the one that moves when an upgrade lands a new
            # kernel. It reads 6.17.1.arch1-1 where uname would say 6.17.1-arch1-1;
            # same kernel, pacman's spelling.
            KernelReport    = 'k=$(pacman -Q linux 2>/dev/null | cut -d" " -f2); [ -n "$k" ] || k=$(uname -r); echo BAKE-KERNEL $k'
            # Arch's `hyperv` package ships hv_kvp_daemon.service and
            # hv_vss_daemon.service and enables neither, because no Arch package
            # enables anything. Without this the gold would carry the daemons and run
            # none of them - installed, inert, and invisible until someone asks why
            # Hyper-V shows no IP address for the VM. No --now: the bake has no use for
            # them running, only for the enable symlinks reaching the gold.
            # stderr is NOT swallowed: systemctl prints its "Created symlink" lines
            # there, and on the first Arch bake the redirect meant the transcript could
            # not show whether the enable had done anything at all.
            ServiceCommands = @(
                'systemctl enable hv_kvp_daemon.service hv_vss_daemon.service || true'
            )
            # Both, because which renderer cloud-init picks here depends on what the
            # image happens to carry: Arch declares only a netplan renderer config but
            # takes the DEFAULT priority list, so netplan wins if the netplan package
            # is installed and networkd - writing 10-cloud-init-<link>.network - wins
            # if it is not. Removing a file that was never written costs nothing;
            # leaving the gold with the bake's addressing does not.
            NetworkArtifacts = @(
                "/etc/netplan/50-cloud-init.yaml",
                "/etc/systemd/network/10-cloud-init-*.network"
            )
            # Nothing to install. Arch's glibc carries every locale's source and
            # locale-gen generates whatever /etc/locale.gen names, so a language is a
            # generate step rather than a package - which is why the per-VM seed's
            # Arch branch appends to that file instead.
            LanguagePackFormat = ""
            BootCommands    = @()
            # Nothing. pacman installs no meta-packages here and leaves no orphans to
            # collect: `hyperv` is asked for by name and nothing else came with it.
            CleanupCommands = @()
        }
    }

    if ($key -eq "suse") {
        # Read off a Leap 16.0 Minimal-VM Cloud image booted under a NoCloud seed on
        # 2026-09-27, not assumed from SLES documentation.
        return [PSCustomObject]@{
            Family          = "suse"
            # wheel exists on the image. openSUSE's own sudoers grants it nothing - the
            # stock rule is `ALL ALL=(ALL) ALL` with `Defaults targetpw`, the ROOT
            # password - so sudo comes from the rule cloud-init writes for the account,
            # the same as on every other family.
            AdminGroup      = "wheel"
            UsesAptModule   = $false
            # zypper resolves cdn.opensuse.org through MirrorCache, which already routes
            # by geography, so there is no single host worth pinning.
            OffersMirror    = $false
            # rpm presets decide what is enabled and nothing starts mid-transaction.
            UsesPolicyRcD   = $false
            PackageProbe    = 'for p in {0}; do if rpm -q $p >/dev/null 2>&1; then echo BAKE-PKG $p ok; else echo BAKE-PKG $p MISSING; fi; done'
            # openSUSE keeps the Debian-style symlink: /boot/vmlinuz -> vmlinuz-<ver>.
            KernelReport    = 'v=$(readlink /boot/vmlinuz 2>/dev/null); case "$v" in vmlinuz-?*) v=${v#vmlinuz-} ;; *) v=$(uname -r) ;; esac; echo BAKE-KERNEL $v'
            # The hyper-v package ships its units DISABLED (preset disabled), like Arch
            # and unlike Fedora's hyperv-daemons. Without this the gold carries the
            # daemons and runs none of them, and Hyper-V shows no IP for the VM.
            ServiceCommands = @(
                'systemctl enable hv_kvp_daemon.service hv_vss_daemon.service || true'
            )
            # cloud-init renders to NetworkManager keyfiles here (renderer
            # 'network-manager', cloud-init-eth0.nmconnection); wicked is not installed.
            NetworkArtifacts = @(
                "/etc/NetworkManager/system-connections/cloud-init-*.nmconnection",
                "/etc/NetworkManager/conf.d/99-cloud-init.conf"
            )
            # One package for every language: glibc-locale carries all the compiled
            # locales, glibc-locale-base only C and en_US. No {0} on purpose - the
            # language decides WHETHER it is needed, not which package it is.
            LanguagePackFormat = "glibc-locale"
            # The serial getty off for THIS boot only (--runtime lives in /run and is
            # gone on the gold's next boot). It is not tidiness: when getty takes ttyS0
            # it hangs the port up, the tee below loses its output, and cloud-init's
            # final stage died with it mid-zypper on a probe bake - which then printed
            # BAKE-OK over a gold with nothing installed. bootcmd runs before getty
            # comes up. The VMs get no serial getty at all: the end of the bake takes
            # console=ttyS0 off the kernel command line.
            BootCommands    = @(
                'systemctl mask --runtime --now serial-getty@ttyS0.service'
            )
            CleanupCommands = @()
            # The kernel line reads `console=ttyS0,115200 console=tty0`, and the LAST
            # console= is /dev/console - so everything cloud-init prints goes to the
            # video console and not one BAKE-PKG, BAKE-LOCALE or BAKE-KERNEL line
            # reached the pipe on a probe boot. cloud-init's own output setting tees
            # it to the serial port as well; the other images put ttyS0 last already.
            TeeToSerial     = $true
        }
    }

    if ($key -eq "rhel") {
        return [PSCustomObject]@{
            Family = "rhel"
            # cloud-init's apt module writes deb822 sources; on this family the
            # equivalent would be yum_repos, and there is nothing to point it at.
            # Fedora and Rocky both resolve their mirrors through metalink, which
            # already routes by geography - pinning one host is a downgrade, not a
            # setting, so the mirror question is not asked at all.
            AdminGroup      = "wheel"
            UsesAptModule   = $false
            OffersMirror    = $false
            # dnf does not start a service it just installed - there are no
            # postinst scripts calling invoke-rc.d, only systemd presets, which
            # decide what is ENABLED and never start anything mid-transaction. So
            # the policy-rc.d that saves 90 seconds on Ubuntu has nothing to do
            # here, and writing it would only leave a file behind to remove.
            UsesPolicyRcD   = $false
            # rpm -q is the whole check: it exits non-zero for a package that is not
            # installed, and there is no config-files half-state for it to be caught
            # out by the way dpkg has one.
            PackageProbe    = 'for p in {0}; do if rpm -q $p >/dev/null 2>&1; then echo BAKE-PKG $p ok; else echo BAKE-PKG $p MISSING; fi; done'
            # There is no /boot/vmlinuz symlink on this family. grubby reads the
            # BootLoaderSpec entries and prints the default kernel's path, which is
            # the same question asked of the thing that will actually answer it.
            # Matched on the last /vmlinuz- rather than on /boot/vmlinuz-: Fedora 44
            # puts /boot on the root btrfs, and grubby then prints
            # /boot/boot/vmlinuz-<version> - the old pattern missed it and the line
            # reported the bake's running kernel instead of the upgraded one.
            KernelReport    = 'k=$(grubby --default-kernel 2>/dev/null); case "$k" in */vmlinuz-?*) k=${k##*/vmlinuz-} ;; *) k=$(uname -r) ;; esac; echo BAKE-KERNEL $k'
            # cloud-init renders network config to NetworkManager keyfiles here, not
            # to netplan. The conf.d drop-in goes too: it is cloud-init's own file
            # and it names the instance it was written for.
            NetworkArtifacts = @(
                "/etc/NetworkManager/system-connections/cloud-init-*.nmconnection",
                "/etc/NetworkManager/conf.d/99-cloud-init.conf",
                "/etc/sysconfig/network-scripts/ifcfg-*"
            )
            # glibc-langpack-de rather than language-pack-de, and unlike Debian this
            # family genuinely needs it: there is no locale-gen to generate a locale
            # the image did not ship.
            LanguagePackFormat = "glibc-langpack-{0}"
            # The dnf counterpart to the Debian family's Acquire timeouts, and it is
            # here for a measured reason rather than for symmetry. A Rocky 10 bake with
            # no working resolver spent 4:51 on the BaseOS mirrorlist, three times over
            # - package_update, package_upgrade and the install - for fifteen minutes
            # of a run that had already failed. dnf's own default is a 30-second
            # connect timeout and ten retries, per mirror, which is how that adds up.
            #
            # Appended rather than written: Rocky's /etc/dnf/dnf.conf has one section,
            # [main], and these keys belong in it. A file of our own would have to
            # restate gpgcheck and best, which is how a bake ends up quietly disabling
            # a signature check nobody asked it to touch.
            BootCommands    = @(
                'printf "\ntimeout=20\nretries=2\n" >> /etc/dnf/dnf.conf'
            )
            # Nothing: hyperv-daemons enables its own units through systemd presets.
            ServiceCommands = @()
            # Nothing here either, and deliberately. dnf keeps installonly_limit
            # kernels on purpose and `dnf autoremove` on this family has a habit of
            # proposing rather more than the leftovers of one install. The apt
            # counterpart below exists because a real gold came out with a message
            # about it; this one has not, so it stays empty.
            CleanupCommands = @()
        }
    }

    return [PSCustomObject]@{
        Family             = "debian"
        AdminGroup         = "sudo"
        UsesAptModule      = $true
        OffersMirror       = $true
        UsesPolicyRcD      = $true
        PackageProbe       = 'for p in {0}; do if dpkg -s $p 2>/dev/null | grep -q "^Status: install ok installed"; then echo BAKE-PKG $p ok; else echo BAKE-PKG $p MISSING; fi; done'
        KernelReport       = 'v=$(readlink /boot/vmlinuz 2>/dev/null); case "$v" in vmlinuz-?*) v=${v#vmlinuz-} ;; *) v=$(uname -r) ;; esac; echo BAKE-KERNEL $v'
        NetworkArtifacts   = @("/etc/netplan/50-cloud-init.yaml")
        # Ubuntu only, and Get-LinuxLanguagePack is what knows that: Debian has no
        # language-pack-* at all, it has locales and locale-gen.
        LanguagePackFormat = "language-pack-{0}"
        # policy-rc.d, removed again by the first runcmd. 101 is the Debian convention
        # for "do not start this service", and invoke-rc.d and deb-systemd-invoke -
        # which is what dpkg's postinst scripts call - both honour it.
        #
        # The daemon it is aimed at is hv-kvp-daemon. Its unit carries
        # `BindsTo=sys-devices-virtual-misc-vmbus\x21hv_kvp.device`, and systemd only
        # has a .device unit for a device udev tagged with TAG+="systemd". The rule
        # that does that tagging ships in linux-cloud-tools-common - the package being
        # installed right now - so it arrives long after the hv_kvp uevent was handled
        # at boot. The device is there, the tag is not, the device unit never appears,
        # and the 90-second default device timeout runs out in full. Bake-only: a VM
        # built from the gold boots with the rule already in place.
        BootCommands       = @(
            'printf "#!/bin/sh\nexit 101\n" > /usr/sbin/policy-rc.d && chmod 0755 /usr/sbin/policy-rc.d'
        )
        # Nothing: dpkg's postinst scripts enable what they install, which is the
        # whole reason policy-rc.d above has to stop them starting it too.
        ServiceCommands    = @()
        # Nothing. The generic kernel linux-azure leaves behind cannot be autoremoved
        # here - the bake is running on it and apt protects the running kernel - so
        # Build-Vms.ps1 does it on the VM's first boot, which is on the azure kernel.
        CleanupCommands    = @()
    }
}

function Test-NameResolutionFailure {
    # True when a thrown error is "the remote name could not be resolved" and nothing
    # else. PowerShell wraps a .NET method's exception in a MethodInvocationException,
    # so the WebException is one level down rather than on the record itself.
    param([Parameter(Mandatory = $true)][object]$ErrorRecord)

    $exception = $ErrorRecord.Exception
    while ($null -ne $exception) {
        if ($exception -is [System.Net.WebException] -and
            $exception.Status -eq [System.Net.WebExceptionStatus]::NameResolutionFailure) {
            return $true
        }
        $exception = $exception.InnerException
    }
    return $false
}

function Invoke-WithDnsRetry {
    <#
        Runs a web fetch, and on a name resolution failure only, flushes the Windows DNS
        client cache and runs it once more.

        This exists for one observed failure. Every other host in the catalog is an A
        record; cloud.debian.org is a CNAME to a rotating sponsor mirror, and the CNAME
        and the mirror's addresses are cached with their own TTLs. When the addresses
        expire while the CNAME is still held, getaddrinfo answers 11001 and .NET reports
        "The remote name could not be resolved: 'cloud.debian.org'" - on a host whose
        DNS is working, and which resolves the same name a second later.

        Anything that is not a resolution failure is rethrown untouched: a 404 or a dead
        mirror must not be retried into looking like a DNS problem.
    #>
    param([Parameter(Mandatory = $true)][scriptblock]$Action)

    try { return (& $Action) }
    catch {
        if (-not (Test-NameResolutionFailure -ErrorRecord $_)) { throw }
        Write-Log "Name resolution failed - flushing the DNS cache and retrying once" -Tag "Warn"
        try { Clear-DnsClientCache -ErrorAction Stop }
        catch { & ipconfig.exe /flushdns | Out-Null }
        Start-Sleep -Seconds 2
        return (& $Action)
    }
}

function Get-WebText {
    # For the small text files beside an image - a SHA256SUMS is a few kilobytes. The
    # image itself goes through Invoke-ImageDownload, which draws a bar; drawing one
    # for four kilobytes would be silly.
    param([Parameter(Mandatory = $true)][string]$Uri)

    try {
        [System.Net.ServicePointManager]::SecurityProtocol = `
            [System.Net.SecurityProtocolType]::Tls12 -bor `
            [System.Net.SecurityProtocolType]::Tls11 -bor `
            [System.Net.SecurityProtocolType]::Tls
    }
    catch { }

    $request = [System.Net.HttpWebRequest]::Create($Uri)
    $request.Method = "GET"
    $request.UserAgent = "HyperV-VM-Studio/1.0 (PowerShell)"
    $request.Timeout = 30000
    $request.ReadWriteTimeout = 30000

    $response = $null
    $reader = $null
    try {
        $response = $request.GetResponse()
        $reader = New-Object System.IO.StreamReader($response.GetResponseStream())
        return $reader.ReadToEnd()
    }
    finally {
        if ($reader) { $reader.Dispose() }
        if ($response) { $response.Close() }
    }
}

function Get-PublishedChecksum {
    <#
        Pulls one file's checksum out of a published listing, in either of the two
        formats these distributions use.

        Ubuntu and Debian publish coreutils format - `<hash>  <name>`, one line per
        file. Fedora and Rocky publish BSD format - `SHA256 (<name>) = <hash>` - and
        Fedora wraps the whole listing in a PGP clearsigned document. The armour
        lines and the `# <name>: <n> bytes` comments beside each entry match neither
        pattern and fall through, which is the entire handling they need.

        The signature is not checked. Fedora signs its CHECKSUM and Rocky publishes
        a detached .asc beside it, and verifying either needs a GPG this host does
        not have; what the checksum buys without it is still the thing that matters
        here, which is that the file on disk is the file that was published.

        Returns an empty string when the listing cannot be fetched or the file is not
        in it. That is not fatal on purpose: a mirror being briefly unreachable should
        not stop a build, it should mean the download is unverified and says so.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ChecksumUrl,
        [Parameter(Mandatory = $true)][string]$FileName
    )

    try {
        $text = Invoke-WithDnsRetry -Action { Get-WebText -Uri $ChecksumUrl }
    }
    catch {
        Write-Log "Could not fetch '$ChecksumUrl': $($_.Exception.Message)" -Tag "Warn"
        return ""
    }

    $escapedName = [regex]::Escape($FileName)
    foreach ($line in ($text -split "`n")) {
        $trimmed = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }

        # BSD: "SHA256 (<name>) = <hash>". Matched first because its own first field
        # is a word rather than a hash, so the coreutils branch below would read the
        # algorithm name as the digest and hand back "sha256".
        if ($trimmed -match "^[A-Za-z0-9]+\s+\($escapedName\)\s*=\s*([0-9A-Fa-f]+)$") {
            return $Matches[1].ToLowerInvariant()
        }

        # "<hash> *<name>" or "<hash>  <name>" - the star marks binary mode and is not
        # part of the name.
        $parts = $trimmed -split "\s+", 2
        if ($parts.Count -lt 2) { continue }
        $name = $parts[1].TrimStart("*").Trim()
        if ($name -eq $FileName) { return $parts[0].Trim().ToLowerInvariant() }
    }

    Write-Log "'$FileName' is not listed in $ChecksumUrl" -Tag "Warn"
    return ""
}

function Get-CachedLinuxImage {
    <#
        Returns the path to a usable copy of the image, downloading it only when there
        is not one already. A cached file counts as usable when it hashes to the
        published checksum; with no published checksum to compare against, a cached
        file is re-used on the strength of its existence and the run says so.
    #>
    param(
        [Parameter(Mandatory = $true)][object]$Entry,
        [Parameter(Mandatory = $true)][string]$CacheDirectory
    )

    if (-not (Test-Path -LiteralPath $CacheDirectory)) {
        Write-Log "Creating image cache directory '$CacheDirectory'" -Tag "Run"
        New-Item -ItemType Directory -Path $CacheDirectory -Force | Out-Null
    }

    $fileName = [System.IO.Path]::GetFileName(([System.Uri]$Entry.Url).AbsolutePath)
    $imagePath = Join-Path -Path $CacheDirectory -ChildPath $fileName

    # A pinned checksum where the distribution publishes no checksum FILE. Oracle
    # prints its SHA256 values only in the HTML table on oracle-linux-templates.html,
    # beside a versioned image URL - so the catalog carries both, and moving to the
    # next update release means changing the two together.
    if ($Entry.PSObject.Properties["Checksum"] -and -not [string]::IsNullOrWhiteSpace([string]$Entry.Checksum)) {
        Write-Log "Pinned checksum for $fileName" -Tag "Info"
        $expected = ([string]$Entry.Checksum).Trim().ToLowerInvariant()
    }
    else {
        Write-Log "Published checksum for $fileName" -Tag "Get"
        $expected = Get-PublishedChecksum -ChecksumUrl $Entry.ChecksumUrl -FileName $fileName
    }

    if (Test-Path -LiteralPath $imagePath) {
        if ([string]::IsNullOrWhiteSpace($expected)) {
            Write-Log "Re-using the cached '$fileName' - there is no published checksum to check it against" -Tag "Warn"
            return $imagePath
        }
        Write-Log "Hashing cached '$fileName'" -Tag "Run"
        $actual = (Get-FileHash -LiteralPath $imagePath -Algorithm $Entry.Algorithm).Hash.ToLowerInvariant()
        if ($actual -eq $expected) {
            Write-Log "Cached '$fileName' is current - reusing" -Tag "ok"
            return $imagePath
        }
        # Debian re-cuts its images a few times a month and `latest/` moves with them,
        # so a stale cache is expected rather than suspicious.
        Write-Log "Cached '$fileName' is stale - fetching" -Tag "Info"
    }

    $null = Invoke-WithDnsRetry -Action {
        Invoke-ImageDownload -Uri $Entry.Url -Destination $imagePath `
            -ExpectedChecksum $expected -Algorithm $Entry.Algorithm
    }
    return $imagePath
}

function New-LinuxGoldManifest {
    # The Linux counterpart to New-WindowsGoldManifest. For a Linux gold the decisive
    # field is osFamily, which is what tells Build-Vms.ps1 not to go looking for an
    # unattend.xml to write into the disk. build is the distribution's version; the
    # kernel the bake left installed is the finer-grained answer, recorded when known.
    param(
        [Parameter(Mandatory = $true)][object]$Entry,
        [string]$Language,
        [string]$Locale,
        [string]$KeyboardLayout,
        [string]$TimeZone,
        [string]$Kernel,
        [bool]$UpdatesApplied,
        [string[]]$Features = @(),
        [string]$SourceChecksum
    )

    $secureBoot = $(if ($null -ne $Entry.PSObject.Properties["SecureBoot"] -and $null -ne $Entry.SecureBoot) { [bool]$Entry.SecureBoot } else { $true })
    return [ordered]@{
        label          = ""
        osFamily       = "linux"
        imageId        = [string]$Entry.ImageId
        displayName    = [string]$Entry.Name
        build          = [string]$Entry.Version
        # language and locale are SEPARATE on Linux: language becomes LANG, locale
        # becomes the LC_* format family. A reader that conflates them gets German
        # error messages it did not ask for.
        language       = $Language
        locale         = $Locale
        keyboardLayout = $KeyboardLayout
        timeZone       = $TimeZone
        localeMode     = "cloud-init"
        distro         = $Entry.Distro
        # The package family, which is what Build-Vms.ps1 needs and cannot work out
        # from the distro without carrying a copy of the catalog: the per-VM seed
        # generates its format locale with locale-gen on one family and localectl on
        # the other, and it learns which from here.
        family         = $Entry.Family
        # Whether a VM built from this gold can boot with Secure Boot on. False only
        # for a distribution that ships no signed shim, and recorded here because the
        # per-VM config decides Secure Boot and has no other way to know.
        secureBoot     = $secureBoot
        # These images boot through shim, signed by Microsoft's third-party UEFI CA; the
        # Windows template does not trust it. Empty when Secure Boot has to stay off.
        secureBootTemplate = $(if ($secureBoot) { "MicrosoftUEFICertificateAuthority" } else { "" })
        requiresTpm    = $false
        # The bake leaves nothing machine-specific behind (machine-id, host keys, initrd),
        # and a stock cloud image never had any.
        generalized    = $true
        kernel         = $Kernel
        updatesApplied = $UpdatesApplied
        features       = @($Features)
        sourceUrl      = $Entry.Url
        sourceFormat   = $Entry.SourceFormat
        sourceChecksum = $SourceChecksum
        checksumAlgorithm = $Entry.Algorithm
    }
}

function New-LinuxGoldImage {
    <#
        cloud image -> gold VHDX.

        Four steps, and the middle two are the ones that do not exist anywhere else in
        this project: decode the qcow2 to a raw disk, give the raw disk a fixed-VHD
        footer, hand the result to Convert-VHD, then grow it.

        Convert-VHD reads a fixed VHD and writes a dynamic VHDX, which is why the
        footer is worth the trouble - it is the one image format that can be produced
        from PowerShell alone and that Hyper-V will then take seriously.
    #>
    param(
        [Parameter(Mandatory = $true)][object]$Entry,
        [Parameter(Mandatory = $true)][string]$ImagePath,
        [Parameter(Mandatory = $true)][string]$OutputDirectory,
        [Parameter(Mandatory = $true)][int]$DiskSizeGB,
        # Fixed, like the Windows path. A gold is written once and copied for every VM
        # after it, so the one disk whose layout is worth paying for up front is this
        # one - and the form defaults to Fixed too, so this is what it agrees with.
        [ValidateSet("Dynamic", "Fixed")][string]$VhdType = "Fixed",
        [string]$GoldName,
        [string]$WorkDirectory
    )

    # The caller names the working disk (Get-LinuxGoldName, bake-hv-<buildId>); the gold's final name is
    # its hash, given once the bake is done. The bare imageId is a last resort.
    if ([string]::IsNullOrWhiteSpace($GoldName)) { $GoldName = [string]$Entry.ImageId }

    if ([string]::IsNullOrWhiteSpace($WorkDirectory)) { $WorkDirectory = $OutputDirectory }
    if (-not (Test-Path -LiteralPath $OutputDirectory)) {
        New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
    }

    $vhdxPath = Join-Path -Path $OutputDirectory -ChildPath ("{0}.vhdx" -f $GoldName)
    $intermediateVhd = Join-Path -Path $WorkDirectory -ChildPath ("{0}.tmp.vhd" -f $GoldName)

    if (Test-Path -LiteralPath $vhdxPath) {
        Write-Log "Removing a working disk an earlier run left behind: '$vhdxPath'" -Tag "Info"
        Remove-Item -LiteralPath $vhdxPath -Force
    }
    if (Test-Path -LiteralPath $intermediateVhd) { Remove-Item -LiteralPath $intermediateVhd -Force }

    try {
        if ($Entry.SourceFormat -eq "qcow2") {
            Write-Log "Decoding $($Entry.SourceFormat) to a raw disk" -Tag "Run"
            $clock = [System.Diagnostics.Stopwatch]::StartNew()
            $virtualSize = Convert-Qcow2ToRawImage -Qcow2Path $ImagePath -RawPath $intermediateVhd
            $clock.Stop()
            Write-Log "Decoded $(Format-ByteSize -Bytes $virtualSize) in $(Format-Duration -Seconds $clock.Elapsed.TotalSeconds)" -Tag "ok"
        }
        else {
            # Debian also publishes a bare .raw. Nothing to decode - it only needs the
            # footer, so it takes the same path from here on.
            Write-Log "Copying the raw disk image" -Tag "Run"
            Copy-FileWithProgress -Source $ImagePath -Destination $intermediateVhd -Activity "copying image"
            $virtualSize = (Get-Item -LiteralPath $intermediateVhd).Length
        }

        Add-FixedVhdFooter -RawPath $intermediateVhd -DiskSize $virtualSize

        # The decoder writes a sparse file, so the image's holes cost no writes. Hyper-V
        # takes no sparse disk file, though: Convert-VHD on Windows Server 2025 (build
        # 26100.33828, seen 2026-11-27) refuses it with 0xC03A001A, "virtual hard disk
        # files must be uncompressed and unencrypted and must not be sparse". The flag
        # comes off once the file is complete; the holes stay unwritten zeros either way.
        $null = & fsutil.exe sparse setflag "$intermediateVhd" 0 2>&1

        # Fixed writes the whole file out here rather than growing on demand, so this
        # step and the resize below are both slower and land the full size on disk.
        Write-Log "Converting to a $($VhdType.ToLowerInvariant()) VHDX" -Tag "Run"
        Convert-VHD -Path $intermediateVhd -DestinationPath $vhdxPath -VHDType $VhdType -ErrorAction Stop

        $targetBytes = [int64]$DiskSizeGB * 1GB
        if ($targetBytes -gt $virtualSize) {
            Write-Log "Growing the gold to $DiskSizeGB GB" -Tag "Run"
            # Only the disk grows here. The partition and the filesystem inside it are
            # grown by the guest on first boot - cloud-init's growpart and resizefs,
            # which every one of these images ships with enabled.
            Resize-VHD -Path $vhdxPath -SizeBytes $targetBytes -ErrorAction Stop
        }
        else {
            Write-Log "The image is already $(Format-ByteSize -Bytes $virtualSize) - not shrinking it to $DiskSizeGB GB" -Tag "Warn"
        }

        Write-Log "Built '$vhdxPath'" -Tag "ok"
        return $vhdxPath
    }
    finally {
        if (Test-Path -LiteralPath $intermediateVhd) {
            Remove-Item -LiteralPath $intermediateVhd -Force -ErrorAction SilentlyContinue
        }
    }
}

function Import-LinuxTimeZoneCatalog {
    <#
        The IANA zone list, from data\linux-timezones.json.

        It is a separate catalog from the Windows one on purpose. Windows names a zone
        "W. Europe Standard Time"; cloud-init wants "Europe/Berlin", and the two are
        not mechanically convertible on this host - TimeZoneInfo.TryConvertWindowsIdToIanaId
        is .NET 6 and up, so Windows PowerShell 5.1 cannot do it. The alternative was
        shipping a CLDR windowsZones mapping of some 450 rows; a native list is smaller,
        exact, and never goes stale against a Windows ID that was renamed.

        The cost, stated: an IANA list carries no offsets, so it sorts by region and
        city rather than by UTC offset the way the Windows picker does.
    #>
    if ($script:LinuxTimeZones -and $script:LinuxTimeZones.Count -gt 0) { return }

    $script:LinuxTimeZones = @()
    $catalogPath = Join-Path -Path $PSScriptRoot -ChildPath "data\linux-timezones.json"

    if (-not (Test-Path -LiteralPath $catalogPath)) {
        Write-Log "No data\linux-timezones.json - falling back to UTC only" -Tag "Warn"
        $script:LinuxTimeZones = @([PSCustomObject]@{ Id = "UTC"; Label = "UTC" })
        return
    }

    try {
        $doc = Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        Write-Log "data\linux-timezones.json is not valid JSON ($($_.Exception.Message)) - falling back to UTC only" -Tag "Warn"
        $script:LinuxTimeZones = @([PSCustomObject]@{ Id = "UTC"; Label = "UTC" })
        return
    }

    $zones = @()
    foreach ($zone in @($doc.zones)) {
        $offset = [int]$zone.offsetMinutes
        $sign = "+"
        if ($offset -lt 0) { $sign = "-"; $offset = -$offset }
        # [Math]::Floor, not a cast: [int](330 / 60) is 6, because a PowerShell cast
        # rounds. India would read UTC+06:30 instead of +05:30, and every half-hour and
        # three-quarter-hour zone with it.
        $label = "{0,-32} UTC{1}{2:00}:{3:00}" -f $zone.id, $sign, [int][Math]::Floor($offset / 60), ($offset % 60)
        $zones += [PSCustomObject]@{
            Id        = [string]$zone.id
            Label     = $label
            Countries = @($zone.countries)
        }
    }

    $script:LinuxTimeZones = @($zones)
    Write-Log "Loaded $($zones.Count) IANA time zones" -Tag "Debug"
}

function Get-LinuxGoldFeatureCatalog {
    <#
        The Linux half of the optional features picker, and the same idea as the Windows
        one next door: decisions baked into the gold once, rather than repeated per VM.

        Most entries install nothing: they are a file the bake writes or a line it
        edits, so they work whether or not a mirror is reachable. Packages names the
        exception - fastfetch is a program, and a program has to be fetched. Those
        names join the bake's own install list, which means the existing BAKE-PKG
        probe reports one that did not arrive instead of a gold quietly missing it.

        An entry can name a Distro, a Family or an explicit ImageIds list; the picker
        leaves it out for anything else rather than offering a tick that would do
        nothing. Distro is for what is genuinely one distribution's - motd-news is
        Ubuntu's alone - Family for what a whole package family shares, and ImageIds
        for what is decided per RELEASE rather than per distribution: fastfetch is in
        Ubuntu from 25.10 and in Debian from 13, so the 24.04 and 12 golds are left
        off the list rather than offered a tick that installs nothing.
    #>

    return @(
        [PSCustomObject]@{
            # Off, like every other entry. Nothing here is a default: a gold should
            # come out as the distribution ships it unless somebody ticked otherwise.
            Id        = "aliases"
            Label     = "Shell aliases"
            DefaultOn = $false
            Distro    = ""
            Family    = ""
            ImageIds  = @()
            Packages  = @()
        }
        [PSCustomObject]@{
            # Path in bold blue, then a > that is green after a success and red
            # after a failure. Deliberately nothing else: no git, which is what would
            # have cost two processes on every prompt in every shell.
            #
            # It goes into /etc/skel/.bashrc and nowhere else - not /etc/profile.d,
            # which would apply it to root and to every existing account as well. The
            # per-VM user is the one whose prompt this is, and cloud-init copies skel
            # into that account's home when it creates it on the gold's first boot.
            #
            # PROMPT_COMMAND rather than a static PS1 with a $(...) in it: the colour
            # depends on $?, and a substitution inside PS1 is a subshell on every
            # prompt. A function that picks between two literal strings forks nothing.
            Id        = "prompt"
            Label     = "Coloured prompt"
            DefaultOn = $false
            Distro    = ""
            Family    = ""
            ImageIds  = @()
            Packages  = @()
        }
        [PSCustomObject]@{
            # Readline keys as PowerShell has them: Ctrl+Left/Right by word,
            # Ctrl+Backspace/Delete delete a word, Home and End. A file of its own,
            # included from /etc/inputrc, so the distribution's bindings stay.
            Id        = "pskeys"
            Label     = "PowerShell-style keys"
            DefaultOn = $false
            Distro    = ""
            Family    = ""
            ImageIds  = @()
            Packages  = @()
        }
        [PSCustomObject]@{
            # The only entry that installs anything, and off by default because it is
            # a banner rather than a setting.
            #
            # It runs from /etc/skel/.bashrc, which is what the per-VM user inherits
            # when cloud-init creates that account on first boot - not from
            # /etc/profile.d, where it would print a second time in any shell that
            # reads both. The line guards twice: `case $- in *i*` so it never prints
            # into a non-interactive shell, which is what turns an scp or an sftp
            # into a protocol error, and `command -v fastfetch` so a gold whose
            # install did not arrive gets a quiet shell rather than an error on
            # every login.
            #
            # ImageIds, not Distro: Ubuntu packaged fastfetch from 25.10 and Debian
            # from 13, so the older golds cannot have it from their own archives.
            # Rocky has it in EPEL and Ubuntu 24.04 in fastfetch's own PPA, and the
            # bake adds either one for this tick alone. Debian 12 has neither, so it
            # gets the .deb from fastfetch's own GitHub release instead - see the
            # runcmd in Get-BakeUserData.
            Id        = "fastfetch"
            Label     = "fastfetch at login"
            DefaultOn = $false
            Distro    = ""
            Family    = ""
            ImageIds  = @("ubuntu2604", "ubuntu2404", "debian13", "debian12", "fedora44", "fedora43", "rocky10", "rocky9", "alma10", "alma9", "oracle10", "oracle9", "leap16", "arch")
            Packages  = @("fastfetch")
        }
        [PSCustomObject]@{
            # Measured, not assumed: /etc/default/motd-news ships ENABLED=1 with
            # URLS="https://motd.ubuntu.com" and WAIT=5, so every login on an isolated
            # network waits up to five seconds on a fetch that cannot succeed. The
            # adverts beside it are the Pro/ESM contract line, landscape sysinfo, the
            # updates-available count and the HWE end-of-life notice.
            # Off by default: it edits files the distribution ships and disables
            # scripts it installed, which is a decision to take on purpose rather
            # than to inherit. The five-second login stall is the reason to take it.
            #
            # The chmod list is not the whole answer and cannot be. Ubuntu's
            # /etc/update-motd.d is filled by half a dozen packages - base-files,
            # update-notifier-common, ubuntu-pro-client, landscape-common, fwupd -
            # and naming each script is a list that goes stale with the next release.
            # So the tick also drops a .hushlogin: pam_motd skips the MOTD entirely
            # when it finds one, static and dynamic alike, and sshd skips its own
            # "Last login" line for the same file. One file, whatever the scripts.
            #
            # The Debian family, not Ubuntu alone. Debian shows the uname line from
            # update-motd.d/10-uname, the static /etc/motd licence text and "Last
            # login", and the .hushlogin alone takes all three - verified on a Debian
            # 13 VM on 2026-09-24. The motd-news and chmod half is Ubuntu's and stays
            # Ubuntu's.
            #
            # Rocky too, for the console more than for SSH: cockpit's "Activate the
            # web console" line and "Last login" also land on the Hyper-V Manager
            # console after every login. util-linux login finds the .hushlogin,
            # skips its own motd and lastlog, and opens the PAM session with
            # PAM_SILENT, which pam_motd honours - so the same file quiets the console
            # there. The cockpit line printed above the login prompt comes from
            # /etc/issue.d, which no .hushlogin can reach, and stays.
            #
            # Fedora and Arch are left off: they print nothing to quiet.
            Id        = "quietmotd"
            Label     = "Quiet SSH login"
            DefaultOn = $false
            Distro    = ""
            Family    = ""
            ImageIds  = @("ubuntu2604", "ubuntu2404", "debian13", "debian12", "rocky10", "rocky9")
            Packages  = @()
        }
        [PSCustomObject]@{
            # yay, the AUR helper, and the only way to it is the AUR itself: it is not
            # in Arch's official repositories. yay-bin rather than yay - the same
            # program, prebuilt, so the bake does not fetch a Go toolchain to compile
            # it. yay replaces itself on its own updates afterwards.
            #
            # git and base-devel are listed as packages because they belong on the
            # gold regardless: git fetches the PKGBUILD, and base-devel is what yay
            # needs every time it builds an AUR package later, so a gold with yay and
            # without it would only fail on the first use. The build itself is in
            # runcmd and runs as the bake account, because makepkg refuses root.
            Id        = "yay"
            Label     = "yay (AUR helper)"
            DefaultOn = $false
            Distro    = "arch"
            Family    = ""
            ImageIds  = @()
            Packages  = @("git", "base-devel")
        }
        [PSCustomObject]@{
            # pacman's own easter egg: ILoveCandy in [options] draws the progress bar
            # as Pac-Man eating dots. Color comes with it - Arch ships that line
            # commented out, and the two together are how pacman is meant to look.
            # Both only change how pacman looks.
            Id        = "ilovecandy"
            Label     = "Pac-Man progress bar and colour"
            DefaultOn = $false
            Distro    = "arch"
            Family    = ""
            ImageIds  = @()
            Packages  = @()
        }
    )
}

function Get-LinuxDistroDisplayName {
    <#
        The heading a distribution appears under. Known names are spelled the way the
        project spells them; anything else is title-cased, so a distribution added to
        the catalog tomorrow gets a sensible heading without touching this function.
    #>
    param([string]$Distro)

    $key = ([string]$Distro).Trim().ToLowerInvariant()
    switch ($key) {
        "ubuntu" { return "Ubuntu" }
        "debian" { return "Debian" }
        "rocky"  { return "Rocky Linux" }
        "oracle" { return "Oracle Linux" }
        "alma"   { return "AlmaLinux" }
        "fedora" { return "Fedora" }
        "arch"   { return "Arch Linux" }
        "opensuse" { return "openSUSE" }
        "other"  { return "Other" }
    }
    if ([string]::IsNullOrWhiteSpace($key)) { return "Other" }
    return ($key.Substring(0, 1).ToUpperInvariant() + $key.Substring(1))
}

function Get-LinuxGoldName {
    # The working disk a Linux gold is built and baked under, without the extension:
    # bake-hv-7c41e09a - the same shape Get-GoldWorkingName gives a Windows gold.
    # Complete-GoldImage renames it to hv-<hash>.vhdx once the bake has finished, so a
    # gold whose bake failed is never named like one.
    param([string]$Target)

    $working = Get-GoldWorkingName -Target $Target -BuildId (New-GoldBuildId)
    return [System.IO.Path]::GetFileNameWithoutExtension($working)
}

function Get-AptMirrorCatalog {
    <#
        Country mirrors for the bake, because the stock cloud image points at
        archive.ubuntu.com / deb.debian.org and a badly routed one turns a five minute
        kernel install into a long wait.

        Ubuntu and Debian do NOT use the same host names, and neither has a mirror
        everywhere. Every entry below was probed on 2026-09-22 and only the ones that
        answered are listed; a blank means that distribution has no country mirror there
        and the run falls back to the distribution's own default, which is correct
        rather than broken.

        The pair worth remembering: the United Kingdom is `gb.archive.ubuntu.com` on
        Ubuntu and `ftp.uk.debian.org` on Debian. Ubuntu has nothing usable for Denmark
        or Portugal, and Debian has nothing for India, South Africa, Latvia, Argentina,
        Indonesia, Vietnam or Israel.
    #>

    return @(
        [PSCustomObject]@{ Code = "ar"; Name = "Argentina"; Ubuntu = "ar.archive.ubuntu.com"; Debian = "" }
        [PSCustomObject]@{ Code = "au"; Name = "Australia"; Ubuntu = "au.archive.ubuntu.com"; Debian = "ftp.au.debian.org" }
        [PSCustomObject]@{ Code = "at"; Name = "Austria"; Ubuntu = "at.archive.ubuntu.com"; Debian = "ftp.at.debian.org" }
        [PSCustomObject]@{ Code = "be"; Name = "Belgium"; Ubuntu = "be.archive.ubuntu.com"; Debian = "ftp.be.debian.org" }
        [PSCustomObject]@{ Code = "br"; Name = "Brazil"; Ubuntu = "br.archive.ubuntu.com"; Debian = "ftp.br.debian.org" }
        [PSCustomObject]@{ Code = "bg"; Name = "Bulgaria"; Ubuntu = "bg.archive.ubuntu.com"; Debian = "ftp.bg.debian.org" }
        [PSCustomObject]@{ Code = "ca"; Name = "Canada"; Ubuntu = "ca.archive.ubuntu.com"; Debian = "ftp.ca.debian.org" }
        [PSCustomObject]@{ Code = "cl"; Name = "Chile"; Ubuntu = "cl.archive.ubuntu.com"; Debian = "ftp.cl.debian.org" }
        [PSCustomObject]@{ Code = "cn"; Name = "China"; Ubuntu = "cn.archive.ubuntu.com"; Debian = "ftp.cn.debian.org" }
        [PSCustomObject]@{ Code = "hr"; Name = "Croatia"; Ubuntu = "hr.archive.ubuntu.com"; Debian = "ftp.hr.debian.org" }
        [PSCustomObject]@{ Code = "cz"; Name = "Czechia"; Ubuntu = "cz.archive.ubuntu.com"; Debian = "ftp.cz.debian.org" }
        [PSCustomObject]@{ Code = "dk"; Name = "Denmark"; Ubuntu = ""; Debian = "ftp.dk.debian.org" }
        [PSCustomObject]@{ Code = "ee"; Name = "Estonia"; Ubuntu = "ee.archive.ubuntu.com"; Debian = "ftp.ee.debian.org" }
        [PSCustomObject]@{ Code = "fi"; Name = "Finland"; Ubuntu = "fi.archive.ubuntu.com"; Debian = "ftp.fi.debian.org" }
        [PSCustomObject]@{ Code = "fr"; Name = "France"; Ubuntu = "fr.archive.ubuntu.com"; Debian = "ftp.fr.debian.org" }
        [PSCustomObject]@{ Code = "de"; Name = "Germany"; Ubuntu = "de.archive.ubuntu.com"; Debian = "ftp.de.debian.org" }
        [PSCustomObject]@{ Code = "gr"; Name = "Greece"; Ubuntu = "gr.archive.ubuntu.com"; Debian = "ftp.gr.debian.org" }
        [PSCustomObject]@{ Code = "hk"; Name = "Hong Kong"; Ubuntu = "hk.archive.ubuntu.com"; Debian = "ftp.hk.debian.org" }
        [PSCustomObject]@{ Code = "hu"; Name = "Hungary"; Ubuntu = "hu.archive.ubuntu.com"; Debian = "ftp.hu.debian.org" }
        [PSCustomObject]@{ Code = "is"; Name = "Iceland"; Ubuntu = "is.archive.ubuntu.com"; Debian = "ftp.is.debian.org" }
        [PSCustomObject]@{ Code = "in"; Name = "India"; Ubuntu = "in.archive.ubuntu.com"; Debian = "" }
        [PSCustomObject]@{ Code = "id"; Name = "Indonesia"; Ubuntu = "id.archive.ubuntu.com"; Debian = "" }
        [PSCustomObject]@{ Code = "ie"; Name = "Ireland"; Ubuntu = "ie.archive.ubuntu.com"; Debian = "ftp.ie.debian.org" }
        [PSCustomObject]@{ Code = "il"; Name = "Israel"; Ubuntu = "il.archive.ubuntu.com"; Debian = "" }
        [PSCustomObject]@{ Code = "it"; Name = "Italy"; Ubuntu = "it.archive.ubuntu.com"; Debian = "ftp.it.debian.org" }
        [PSCustomObject]@{ Code = "jp"; Name = "Japan"; Ubuntu = "jp.archive.ubuntu.com"; Debian = "ftp.jp.debian.org" }
        [PSCustomObject]@{ Code = "lv"; Name = "Latvia"; Ubuntu = "lv.archive.ubuntu.com"; Debian = "" }
        [PSCustomObject]@{ Code = "lt"; Name = "Lithuania"; Ubuntu = "lt.archive.ubuntu.com"; Debian = "ftp.lt.debian.org" }
        [PSCustomObject]@{ Code = "mx"; Name = "Mexico"; Ubuntu = "mx.archive.ubuntu.com"; Debian = "ftp.mx.debian.org" }
        [PSCustomObject]@{ Code = "nl"; Name = "Netherlands"; Ubuntu = "nl.archive.ubuntu.com"; Debian = "ftp.nl.debian.org" }
        [PSCustomObject]@{ Code = "nz"; Name = "New Zealand"; Ubuntu = "nz.archive.ubuntu.com"; Debian = "ftp.nz.debian.org" }
        [PSCustomObject]@{ Code = "no"; Name = "Norway"; Ubuntu = "no.archive.ubuntu.com"; Debian = "ftp.no.debian.org" }
        [PSCustomObject]@{ Code = "pl"; Name = "Poland"; Ubuntu = "pl.archive.ubuntu.com"; Debian = "ftp.pl.debian.org" }
        [PSCustomObject]@{ Code = "pt"; Name = "Portugal"; Ubuntu = ""; Debian = "ftp.pt.debian.org" }
        [PSCustomObject]@{ Code = "ro"; Name = "Romania"; Ubuntu = "ro.archive.ubuntu.com"; Debian = "ftp.ro.debian.org" }
        [PSCustomObject]@{ Code = "ru"; Name = "Russia"; Ubuntu = "ru.archive.ubuntu.com"; Debian = "ftp.ru.debian.org" }
        [PSCustomObject]@{ Code = "sg"; Name = "Singapore"; Ubuntu = "sg.archive.ubuntu.com"; Debian = "ftp.sg.debian.org" }
        [PSCustomObject]@{ Code = "sk"; Name = "Slovakia"; Ubuntu = "sk.archive.ubuntu.com"; Debian = "ftp.sk.debian.org" }
        [PSCustomObject]@{ Code = "si"; Name = "Slovenia"; Ubuntu = "si.archive.ubuntu.com"; Debian = "ftp.si.debian.org" }
        [PSCustomObject]@{ Code = "za"; Name = "South Africa"; Ubuntu = "za.archive.ubuntu.com"; Debian = "" }
        [PSCustomObject]@{ Code = "kr"; Name = "South Korea"; Ubuntu = "kr.archive.ubuntu.com"; Debian = "ftp.kr.debian.org" }
        [PSCustomObject]@{ Code = "es"; Name = "Spain"; Ubuntu = "es.archive.ubuntu.com"; Debian = "ftp.es.debian.org" }
        [PSCustomObject]@{ Code = "se"; Name = "Sweden"; Ubuntu = "se.archive.ubuntu.com"; Debian = "ftp.se.debian.org" }
        [PSCustomObject]@{ Code = "ch"; Name = "Switzerland"; Ubuntu = "ch.archive.ubuntu.com"; Debian = "ftp.ch.debian.org" }
        [PSCustomObject]@{ Code = "tw"; Name = "Taiwan"; Ubuntu = "tw.archive.ubuntu.com"; Debian = "ftp.tw.debian.org" }
        [PSCustomObject]@{ Code = "th"; Name = "Thailand"; Ubuntu = "th.archive.ubuntu.com"; Debian = "ftp.th.debian.org" }
        [PSCustomObject]@{ Code = "tr"; Name = "Turkey"; Ubuntu = "tr.archive.ubuntu.com"; Debian = "ftp.tr.debian.org" }
        [PSCustomObject]@{ Code = "ua"; Name = "Ukraine"; Ubuntu = "ua.archive.ubuntu.com"; Debian = "ftp.ua.debian.org" }
        [PSCustomObject]@{ Code = "gb"; Name = "United Kingdom"; Ubuntu = "gb.archive.ubuntu.com"; Debian = "ftp.uk.debian.org" }
        [PSCustomObject]@{ Code = "us"; Name = "United States"; Ubuntu = "us.archive.ubuntu.com"; Debian = "ftp.us.debian.org" }
        [PSCustomObject]@{ Code = "vn"; Name = "Vietnam"; Ubuntu = "vn.archive.ubuntu.com"; Debian = "" }
    )
}

function Get-AptMirrorUri {
    <#
        The apt URI for a distribution in a region, or an empty string when there is no
        mirror for that pair - which is the signal to leave the image's own default
        alone rather than to invent a host name that does not resolve.
    #>
    param([object]$Entry, [string]$RegionCode)

    if ($null -eq $Entry) { return "" }
    if ([string]::IsNullOrWhiteSpace($RegionCode) -or $RegionCode -eq "default") { return "" }

    $region = @(Get-AptMirrorCatalog) | Where-Object { $_.Code -eq $RegionCode } | Select-Object -First 1
    if ($null -eq $region) { return "" }

    if ($Entry.Distro -eq "ubuntu") {
        if ([string]::IsNullOrWhiteSpace($region.Ubuntu)) { return "" }
        return "http://$($region.Ubuntu)/ubuntu/"
    }
    if ($Entry.Distro -eq "debian") {
        if ([string]::IsNullOrWhiteSpace($region.Debian)) { return "" }
        return "http://$($region.Debian)/debian/"
    }
    return ""
}

function Get-AptSecurityUri {
    <#
        Where security updates come from once the primary mirror has been moved, or an
        empty string for a distribution that has no apt mirror to move.

        This has to be said out loud whenever `primary` is. cloud-init does not keep
        the image's security source when only the primary is given - it points
        security at the primary as well. On Debian that is a 404: country mirrors do
        not carry trixie-security, `apt-get update` exits 100, and the upgrade that
        follows runs on lists with no security suite in them. A Debian 13 gold came
        out with "0 upgraded" and a bind9 eight days behind its DSA that way. Ubuntu's
        country mirrors do carry -security, so there it worked - just not from the
        distribution's own security host.

        The hosts are the distributions' own defaults, the same ones a VM without a
        mirror choice uses.
    #>
    param([object]$Entry)

    if ($null -eq $Entry) { return "" }
    if ($Entry.Distro -eq "ubuntu") { return "http://security.ubuntu.com/ubuntu/" }
    if ($Entry.Distro -eq "debian") { return "https://deb.debian.org/debian-security/" }
    return ""
}

function Get-AptMirrorYaml {
    <#
        The primary and security keys of a cloud-init apt block, unindented, for a
        caller to indent into wherever it is writing one. Two callers - the bake's own
        user-data and the drop-in that carries the mirror into every VM - and the two
        must never disagree.
    #>
    param([object]$Entry, [string]$MirrorUri)

    $yaml = @(
        "primary:"
        "  - arches: [default]"
        "    uri: $MirrorUri"
    )
    $securityUri = Get-AptSecurityUri -Entry $Entry
    if (-not [string]::IsNullOrWhiteSpace($securityUri)) {
        $yaml += @(
            "security:"
            "  - arches: [default]"
            "    uri: $securityUri"
        )
    }
    return $yaml
}

function Get-LinuxLanguagePack {
    <#
        The package that has to be installed for a language to exist on the gold, or
        an empty string when there is nothing to install.

        Three different answers, and the difference is real rather than cosmetic:

        Ubuntu splits translations into language-pack-de and friends, so a gold in
        German needs one. Debian ships the same glibc locales as Ubuntu but no
        language-pack-* at all - `locales` is already there and locale-gen generates
        whatever is asked for offline, so the answer is nothing. The RHEL family
        ships only the locales in glibc-langpack-en and has no locale-gen to make
        more, so glibc-langpack-de is not an optional extra there, it is the only way
        that locale comes to exist.

        en is always empty: these images are built in English and already have it.
    #>
    param([object]$Entry, [string]$LanguageTag)

    if ($null -eq $Entry) { return "" }
    if ([string]::IsNullOrWhiteSpace($LanguageTag)) { return "" }

    $language = ($LanguageTag -split "-")[0].ToLowerInvariant()
    if ($language -eq "en") { return "" }

    # Debian is the one that wants nothing, and it is a distro rather than a family
    # answer: Ubuntu is the same family and wants a package.
    if ($Entry.Distro -eq "debian") { return "" }

    $format = [string](Get-LinuxFamilyProfile -Family $Entry.Family).LanguagePackFormat
    if ([string]::IsNullOrWhiteSpace($format)) { return "" }
    return ($format -f $language)
}

function Get-DefaultLinuxTimeZone {
    <#
        The zone a picker should open on, worked out from the regional format's own
        country - de-DE opens on Europe/Berlin, en-GB on Europe/London.

        zone1970.tab lists the countries each zone covers and puts the zone's PRIMARY
        country first, which is the whole reason the catalog keeps that array: Europe/Berlin
        covers DE first, while Europe/Zurich also lists DE further down. Matching the
        first entry gets the country's own zone rather than a neighbour's.

        Returns an empty string when nothing matches, and the caller falls back.
    #>
    param([string]$LocaleTag)

    if ([string]::IsNullOrWhiteSpace($LocaleTag)) { return "" }
    $parts = $LocaleTag -split "-"
    if ($parts.Count -lt 2) { return "" }
    $country = $parts[$parts.Count - 1].ToUpperInvariant()

    # A country with several zones is listed alphabetically, which makes the United
    # States open on America/Adak - a handful of Aleutian islands - and Brazil on
    # America/Araguaina. Neither is a defensible default, and the file carries nothing
    # that says which zone a country mostly lives in, so the big ones are named here.
    $primary = @{
        "US" = "America/New_York";  "BR" = "America/Sao_Paulo";  "CA" = "America/Toronto"
        "AU" = "Australia/Sydney";  "RU" = "Europe/Moscow";      "CN" = "Asia/Shanghai"
        "MX" = "America/Mexico_City"; "ES" = "Europe/Madrid";    "PT" = "Europe/Lisbon"
        "ID" = "Asia/Jakarta";      "AR" = "America/Argentina/Buenos_Aires"
        "CL" = "America/Santiago";  "NZ" = "Pacific/Auckland";   "KZ" = "Asia/Almaty"
        "UA" = "Europe/Kyiv";       "CD" = "Africa/Kinshasa";    "PF" = "Pacific/Tahiti"
    }
    if ($primary.ContainsKey($country)) {
        $named = $primary[$country]
        foreach ($zone in @($script:LinuxTimeZones)) {
            if ([string]$zone.Id -eq $named) { return $named }
        }
    }

    foreach ($zone in @($script:LinuxTimeZones)) {
        if (@($zone.Countries).Count -gt 0 -and [string]$zone.Countries[0] -eq $country) { return [string]$zone.Id }
    }
    # Nothing has this country as its primary - take any zone that covers it at all.
    foreach ($zone in @($script:LinuxTimeZones)) {
        if (@($zone.Countries) -contains $country) { return [string]$zone.Id }
    }
    return ""
}

function Get-LinuxLocaleName {
    # de-DE -> de_DE.UTF-8. The locale catalog is keyed by the Windows tag, and glibc
    # spells the same thing with an underscore and an explicit charset.
    param([string]$LocaleTag)

    if ([string]::IsNullOrWhiteSpace($LocaleTag)) { return "en_US.UTF-8" }
    return ($LocaleTag -replace "-", "_") + ".UTF-8"
}

function Import-LinuxRegionFile {
    <#
        data\linux-region.json: where the Linux region menus open, and which keyboard a
        locale tag becomes. Loaded once. The file only moves the menus' starting point -
        every value can still be picked - so a site in another country edits the file
        rather than the script.

        Absent or unreadable, the menus open where they always did (en-US for the
        language, the locale catalog's default for the rest) and keyboards fall back to
        the region part of the tag. A broken file must not take a bake down with it.
    #>
    if ($null -ne $script:LinuxRegion) { return }
    $script:LinuxRegion = [PSCustomObject]@{
        Language  = "en-US"
        Locale    = $script:DefaultLocale
        Keyboard  = $script:DefaultLocale
        TimeZone  = ""
        Keyboards = @{}
    }
    $path = Join-Path -Path $PSScriptRoot -ChildPath "data\linux-region.json"
    if (-not (Test-Path -LiteralPath $path)) {
        Write-Log "No linux-region.json - the Linux region menus open on en-US / $($script:DefaultLocale)" -Tag "Warn"
        return
    }
    try {
        $data = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    }
    catch {
        Write-Log "linux-region.json is not valid JSON ($($_.Exception.Message)) - using the built-in region defaults" -Tag "Warn"
        return
    }

    # A default only counts when the menu can actually open on it: a tag that is not
    # in the locale catalog is reported and the built-in one kept.
    foreach ($field in @("language", "locale", "keyboard")) {
        $value = ([string]$data.defaults.$field).Trim()
        if ([string]::IsNullOrWhiteSpace($value)) { continue }
        if ($script:LocaleCatalog -and -not $script:LocaleCatalog.Contains($value)) {
            Write-Log "linux-region.json: defaults.$field '$value' is not in the locale catalog - ignored" -Tag "Warn"
            continue
        }
        $script:LinuxRegion.($field.Substring(0, 1).ToUpperInvariant() + $field.Substring(1)) = $value
    }
    $script:LinuxRegion.TimeZone = ([string]$data.defaults.timeZone).Trim()

    if ($null -ne $data.keyboards) {
        foreach ($property in $data.keyboards.PSObject.Properties) {
            $k = $property.Value
            $x11 = ([string]$k.x11).Trim()
            if ([string]::IsNullOrWhiteSpace($x11)) {
                Write-Log "linux-region.json: keyboards.$($property.Name) has no x11 layout - ignored" -Tag "Warn"
                continue
            }
            $console = @(@($k.console) | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
            if ($console.Count -eq 0) { $console = @($x11) }
            $script:LinuxRegion.Keyboards[$property.Name] = [PSCustomObject]@{
                X11     = $x11
                Variant = ([string]$k.x11Variant).Trim()
                Console = $console
            }
        }
    }
    Write-Log ("Linux region defaults: language {0}, locale {1}, keyboard {2}, time zone {3} ({4} keyboard mappings)" -f `
        $script:LinuxRegion.Language, $script:LinuxRegion.Locale, $script:LinuxRegion.Keyboard,
        $(if ($script:LinuxRegion.TimeZone) { $script:LinuxRegion.TimeZone } else { "from the locale" }),
        $script:LinuxRegion.Keyboards.Count) -Tag "Debug"
}

function Get-LinuxKeyboard {
    <#
        The keyboard a locale tag becomes on a Linux gold, from data\linux-region.json.

        Two name spaces, because the families set the keyboard in two different places:
        Debian and Ubuntu write an XKB layout (XKBLAYOUT, plus XKBVARIANT) to
        /etc/default/keyboard, and every other family sets a console keymap through
        localectl set-keymap. They are not the same names - Arch's kbd has "uk" and no
        "gb", openSUSE's list has "gb" and no "uk", Rocky has both - so the console side
        is a list, and the bake takes the first name the image actually has.

        A tag the file does not list falls back to its region part (de-DE -> de) for both.
    #>
    param([string]$LocaleTag)

    Import-LinuxRegionFile
    if ($script:LinuxRegion.Keyboards.ContainsKey($LocaleTag)) { return $script:LinuxRegion.Keyboards[$LocaleTag] }

    $parts = $LocaleTag -split "-"
    $name = if ($parts.Count -ge 2) { $parts[$parts.Count - 1].ToLowerInvariant() } else { "us" }
    return [PSCustomObject]@{ X11 = $name; Variant = ""; Console = @($name) }
}

function Get-LinuxKeymap {
    # The keyboard as one short label for the menus and the log: the XKB layout, with
    # its variant when there is one ("ch (fr)").
    param([string]$LocaleTag)

    $k = Get-LinuxKeyboard -LocaleTag $LocaleTag
    if ($k.Variant) { return "$($k.X11) ($($k.Variant))" }
    return $k.X11
}

function New-CloudInitSeedDisk {
    <#
        Writes the cloud-init seed as a small FAT32 VHDX instead of an ISO.

        cloud-init's NoCloud datasource does not care which of the two it gets. Its own
        code looks for `TYPE=vfat` FIRST and `TYPE=iso9660` second, then intersects that
        with a case-insensitive `LABEL=cidata` - so a formatted disk and a mastered disc
        are equally valid seeds. Given the choice, a VHDX is the better one here: this
        project produces VHDX, a VM ends up with disks rather than a disc drive nobody
        asked for, and it needs no IMAPI2FS, no COM and no compiled IStream helper.

        The label must be exactly CIDATA. Without it the datasource does not recognise
        the volume and the VM boots unprovisioned, with nothing said about why.

        64 MB because Windows will not format FAT32 much below 32 MB, and a dynamic
        VHDX only occupies what it holds - which for three small text files is nothing.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$VhdxPath,
        [Parameter(Mandatory = $true)][string]$UserData,
        [Parameter(Mandatory = $true)][string]$MetaData,
        [string]$NetworkConfig,
        # A folder whose content rides along beside the three seed files (the CIS bundle).
        [string]$ExtraDirectory
    )

    $directory = Split-Path -Path $VhdxPath -Parent
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    if (Test-Path -LiteralPath $VhdxPath) { Remove-Item -LiteralPath $VhdxPath -Force }

    $mounted = $false
    try {
        New-VHD -Path $VhdxPath -SizeBytes 64MB -Dynamic -ErrorAction Stop | Out-Null

        $disk = Mount-VHD -Path $VhdxPath -Passthru -ErrorAction Stop
        $mounted = $true

        # MBR, not GPT: this is a data volume the firmware never boots from, and MBR
        # keeps it to one partition with no reserved space to reason about.
        Initialize-Disk -Number $disk.Number -PartitionStyle MBR -ErrorAction Stop | Out-Null
        $partition = New-Partition -DiskNumber $disk.Number -UseMaximumSize -AssignDriveLetter -ErrorAction Stop
        $null = Format-Volume -Partition $partition -FileSystem FAT32 -NewFileSystemLabel "CIDATA" `
            -Confirm:$false -Force -ErrorAction Stop

        # Re-read it: the drive letter is assigned by the partition call above, and the
        # object captured before the format does not always carry it.
        $partition = Get-Partition -DiskNumber $disk.Number | Where-Object { $_.DriveLetter } | Select-Object -First 1
        if (-not $partition -or -not $partition.DriveLetter) {
            throw "The seed volume was created but Windows assigned it no drive letter"
        }
        $root = "$($partition.DriveLetter):\"

        # LF endings and no BOM. cloud-init parses YAML, and a BOM at the top of
        # user-data makes the first line unparseable.
        $encoding = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Join-Path $root "user-data"), ($UserData -replace "`r`n", "`n"), $encoding)
        [System.IO.File]::WriteAllText((Join-Path $root "meta-data"), ($MetaData -replace "`r`n", "`n"), $encoding)
        if (-not [string]::IsNullOrWhiteSpace($NetworkConfig)) {
            [System.IO.File]::WriteAllText((Join-Path $root "network-config"), ($NetworkConfig -replace "`r`n", "`n"), $encoding)
        }
        if (-not [string]::IsNullOrWhiteSpace($ExtraDirectory)) {
            Copy-Item -Path (Join-Path -Path $ExtraDirectory -ChildPath "*") -Destination $root -Recurse -Force -ErrorAction Stop
        }

        Write-Log "Wrote cloud-init seed disk '$VhdxPath'" -Tag "Run"
        return $VhdxPath
    }
    finally {
        if ($mounted) {
            # Always, and before anything else touches the file: a seed still mounted on
            # the host is a file the VM cannot be given.
            try { Dismount-VHD -Path $VhdxPath -ErrorAction Stop }
            catch { Write-Log "Could not dismount the seed disk '$VhdxPath': $($_.Exception.Message)" -Tag "Error" }
        }
    }
}

function Get-BakeUserData {
    <#
        The bake boot's cloud-config.

        This is where a generic cloud image gets what the vendor's azure image would
        have come with: the azure kernel on Ubuntu, hyperv-daemons on Debian. Then it
        erases its own first-boot identity - cloud-init state, machine-id, SSH host keys
        - so that every VM cloned from this gold generates its own rather than sharing
        the gold's. That is the Linux half of what sysprep /generalize does for Windows.

        walinuxagent is deliberately NOT installed. That package is what pins cloud-init
        to the Azure datasource, and the whole point of the generic route is to keep
        NoCloud working.

        BAKE-OK is the sentinel the host greps the serial console for. It is echoed only
        after the installs have returned, so its absence means the bake did not finish -
        which is the difference between shipping a gold and shipping a broken one.
    #>
    param(
        [object]$Entry,
        [bool]$ApplyUpdates,
        [string[]]$ExtraPackages,
        [string]$MirrorUri,
        [string[]]$Features = @(),
        # The region the gold carries: LANG, the LC_* format locale, the keymap and
        # the time zone, already in Linux spelling (en_US.UTF-8, de, Europe/Berlin).
        # Empty means leave the image's own.
        [string]$Language = "",
        [string]$Locale = "",
        [string]$Keymap = "",
        # The XKB variant to go with it ("fr" for Swiss French), and the console keymap
        # names to try in order on the families that set a console keymap.
        [string]$KeymapVariant = "",
        [string[]]$ConsoleKeymaps = @(),
        [string]$TimeZone = "",
        # CIS Level 1 or 2: this boot hardens and powers off, a second boot checks and
        # seals (guest-files\CisLinuxBake.sh). 0 is the one-boot bake.
        [int]$CisLevel = 0
    )

    # $profile would shadow PowerShell's own automatic variable.
    $familyProfile = Get-LinuxFamilyProfile -Family $Entry.Family

    $wantAliases = (@($Features) -contains "aliases")
    $wantQuietMotd = (@($Features) -contains "quietmotd")
    $wantFastfetch = (@($Features) -contains "fastfetch")
    $wantPrompt = (@($Features) -contains "prompt")
    $wantPsKeys = (@($Features) -contains "pskeys")
    $wantYay = (@($Features) -contains "yay") -and (([string]$Entry.Distro) -eq "arch")
    $wantCandy = (@($Features) -contains "ilovecandy") -and (([string]$Entry.Distro) -eq "arch")

    $packages = @()
    foreach ($package in @($Entry.BakePackages)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$package)) { $packages += [string]$package }
    }
    foreach ($package in @($ExtraPackages)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$package)) { $packages += ([string]$package).Trim() }
    }
    # A ticked feature can name packages of its own, and they go in the SAME list as
    # everything else - so the install is one transaction and the BAKE-PKG probe says
    # by name which of them arrived.
    # Debian 12 has no fastfetch in any repository it can use, so the package name
    # must not reach apt there - one unknown name fails the whole install. It comes
    # from the GitHub release in runcmd instead, and curl comes with it: bookworm's
    # generic cloud image does not always carry it.
    $fastfetchFromGitHub = $wantFastfetch -and ([string]$Entry.ImageId) -eq "debian12"
    foreach ($feature in @(Get-LinuxGoldFeatureCatalog)) {
        if (-not (@($Features) -contains $feature.Id)) { continue }
        foreach ($package in @($feature.Packages)) {
            if ([string]::IsNullOrWhiteSpace([string]$package)) { continue }
            if ($fastfetchFromGitHub -and ([string]$package).Trim() -eq "fastfetch") { continue }
            $packages += ([string]$package).Trim()
        }
    }
    if ($fastfetchFromGitHub) { $packages += "curl" }
    $packages = @($packages | Select-Object -Unique)

    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add("#cloud-config")
    if ($familyProfile.PSObject.Properties["TeeToSerial"] -and $familyProfile.TeeToSerial) {
        [void]$lines.Add("output: {all: '| tee -a /var/log/cloud-init-output.log /dev/ttyS0'}")
    }
    # A console login, purely so a bake that stalls can be looked at. The first run that
    # hung sat at a login prompt nobody could get past, which turned a five-minute
    # diagnosis into guesswork.
    #
    # It is DELETED at the end of the bake, and that deletion is not optional.
    # `cloud-init clean` does not remove users - its source only clears logs, the
    # generated net and ssh config, /var/lib/cloud and machine-id - so without an
    # explicit userdel this account, with this password and passwordless sudo, would
    # survive into the gold and into every VM built from it. Reachable over SSH, too,
    # now that the bake fixes Ubuntu's password-auth drop-in.
    #
    # The deletion runs LAST on purpose: a bake that hangs never reaches it, so the
    # login is still there on exactly the runs where it is needed.
    [void]$lines.Add("users:")
    [void]$lines.Add("  - name: bake")
    [void]$lines.Add("    groups: [$($familyProfile.AdminGroup)]")
    [void]$lines.Add("    shell: /bin/bash")
    [void]$lines.Add("    sudo: 'ALL=(ALL) NOPASSWD:ALL'")
    [void]$lines.Add("    lock_passwd: false")
    [void]$lines.Add("chpasswd:")
    [void]$lines.Add("  expire: false")
    [void]$lines.Add("  users:")
    [void]$lines.Add("    - name: bake")
    [void]$lines.Add("      password: 'bake'")
    [void]$lines.Add("      type: text")
    # The mirror and the apt timeouts, for the Debian family only. cloud-init has a
    # yum_repos module for the RHEL family, but it adds repositories rather than
    # replacing the mirror, and Fedora and Rocky resolve theirs through metalink -
    # which already routes by geography and has a whole mirror list to fail over to.
    # Writing one host into that is a downgrade, so this block is simply not there
    # for them, and Get-LinuxFamilyProfile says so once rather than here and again
    # at the picker.
    if ($familyProfile.UsesAptModule) {
        # Through cloud-init's own apt module rather than by editing files. That
        # matters on these images: Ubuntu 26.04 and Debian 13 both write their
        # sources in deb822 format (/etc/apt/sources.list.d/*.sources), not the
        # one-line format, and the module knows which one this release uses. A sed
        # over sources.list would edit a file that is no longer read.
        #
        # Setting it here only covers the bake. The apt module runs again on every
        # VM's first boot and rewrites the sources from whatever config it has then,
        # which for a VM is none - so a Debian 13 VM came up on deb.debian.org from a
        # gold baked against ftp.de.debian.org. The drop-in under write_files below is
        # what carries the choice into the VMs.
        #
        # `security` goes with `primary`, always - Get-AptSecurityUri says why.
        [void]$lines.Add("apt:")
        if (-not [string]::IsNullOrWhiteSpace($MirrorUri)) {
            foreach ($line in @(Get-AptMirrorYaml -Entry $Entry -MirrorUri $MirrorUri)) {
                [void]$lines.Add("  " + $line)
            }
        }
        # Bounded timeouts, so an unreachable mirror costs minutes rather than most
        # of an hour. Read out of the image itself: package_update_upgrade_install is
        # the FIRST module in cloud_final_modules and power_state_change is the LAST,
        # so nothing after apt runs until apt is done - no runcmd, no sentinel, no
        # poweroff. And nothing outside will cut it short either: cloud-final.service
        # is Type=oneshot, for which systemd disables the start timeout by default.
        #
        # apt does NOT wait for ever on its own - its HTTP method carries a timeout
        # of its own (ServerState starts at 30 s) - but that is per connection, and
        # it is spent again on every index file and every retry, which is how a dead
        # mirror turns into a VM that looks hung for a long time without ever being
        # hung.
        #
        # Acquire::http::Timeout covers both the connection and the data timer, so
        # shrinking it and capping the retries bounds the whole thing. A failed apt
        # still lets cloud-init reach power_state, which is what turns a long silence
        # into a verdict.
        [void]$lines.Add("  conf: |")
        [void]$lines.Add("    Acquire::http::Timeout `"20`";")
        [void]$lines.Add("    Acquire::https::Timeout `"20`";")
        [void]$lines.Add("    Acquire::Retries `"2`";")
        # fastfetch on 24.04 comes from the PPA its own author publishes - noble's
        # archive never carried it. cloud-init adds a ppa: source through
        # add-apt-repository, which fetches the signing key from Launchpad, so there
        # is no key to ship here. The source stays in the gold, so fastfetch keeps
        # getting updates on every VM built from it.
        if ($wantFastfetch -and ([string]$Entry.ImageId) -eq "ubuntu2404") {
            [void]$lines.Add("  sources:")
            [void]$lines.Add("    fastfetch:")
            [void]$lines.Add("      source: 'ppa:zhangsongcui3371/fastfetch'")
        }
    }
    [void]$lines.Add("package_update: true")
    if ($ApplyUpdates) { [void]$lines.Add("package_upgrade: true") }
    if ($packages.Count -gt 0) {
        [void]$lines.Add("packages:")
        foreach ($package in $packages) { [void]$lines.Add("  - '$package'") }
    }
    # Whatever this family has to settle before the package manager runs. bootcmd, not
    # write_files, because bootcmd is the first module of the init stage while the
    # package install is the first module of the FINAL stage - and because write_files
    # is conditional here, so a second write_files key would collide with the aliases
    # one below. What each family puts here, and why, is in Get-LinuxFamilyProfile.
    $bootCommands = @($familyProfile.BootCommands)
    # What one image needs on top of its family - Oracle's LVM root, for one.
    if ($Entry.PSObject.Properties["BakeBootCommands"]) { $bootCommands += @($Entry.BakeBootCommands) }
    # fastfetch is not in Rocky's own repositories - it is in EPEL, and EPEL is one
    # package away. In bootcmd rather than runcmd because the repository has to exist
    # before the package module runs, and that module is the first thing in the final
    # stage; a runcmd would enable EPEL long after the install it was for had failed.
    if ($wantFastfetch -and ([string]$Entry.Distro) -in @("rocky", "alma")) {
        $bootCommands += 'dnf install -y epel-release'
    }
    # Oracle ships EPEL as its own release package, one per major version.
    if ($wantFastfetch -and ([string]$Entry.Distro) -eq "oracle") {
        $bootCommands += ('dnf install -y oracle-epel-release-el' + [string]$Entry.Version)
    }
    # CIS: the bundle off the seed disk into the image. bootcmd runs on every boot; the
    # helper does it once.
    if ($CisLevel -gt 0) {
        $bootCommands += 'mkdir -p /run/hv-seed && mount -o ro /dev/disk/by-label/CIDATA /run/hv-seed && bash /run/hv-seed/hv-cis-bake.sh install; umount /run/hv-seed 2>/dev/null; true'
    }
    if ($bootCommands.Count -gt 0) {
        [void]$lines.Add("bootcmd:")
        foreach ($command in $bootCommands) {
            [void]$lines.Add("  - [ sh, -c, '" + $command + "' ]")
        }
    }
    # One write_files key for however many of the file features are ticked - a second
    # one would be a duplicate mapping key, which is a YAML error rather than a merge.
    # The region is the gold's, not the VM's. Build-Vms.ps1 no longer sets any of it,
    # and an Azure Local gold never meets Build-Vms.ps1 at all - so what is applied
    # here is what every VM from this gold has, whoever provisions it.
    #
    # The time zone through cloud-init's own module, which does the right thing on
    # every family here. The keyboard and the locale are NOT given to their modules:
    #  - the keyboard module runs in the config stage, before the package install in
    #    the final stage, and on Debian it restarts console-setup - which the bake is
    #    only about to install. It failed on both Debian bakes and took
    #    cloud-config.service down with it. Rocky's cloud.cfg leaves it out entirely.
    #  - the locale module is broken on Debian in every cloud-init before 26.2 (it runs
    #    `locale-gen <name>`, and Debian's locale-gen ignores its arguments).
    # So runcmd does both, after the packages, the same way on every family.
    $wantRegion = -not [string]::IsNullOrWhiteSpace($Language)
    if (-not [string]::IsNullOrWhiteSpace($TimeZone)) { [void]$lines.Add("timezone: $TimeZone") }

    $wantMirrorDropIn = $familyProfile.UsesAptModule -and -not [string]::IsNullOrWhiteSpace($MirrorUri)
    $wantGrubDropIn = ([string]$familyProfile.Family) -eq "debian"
    if ($wantAliases -or $wantPrompt -or $wantPsKeys -or $wantFastfetch -or $wantMirrorDropIn -or $wantRegion -or $wantGrubDropIn) {
        [void]$lines.Add("write_files:")
    }
    if ($wantGrubDropIn) {
        # The kernel command line for Debian and Ubuntu - see the BAKE-CMDLINE step for
        # why it is a drop-in there. Sourced by grub-mkconfig after /etc/default/grub,
        # so it takes the serial console out of whatever the package set.
        [void]$lines.Add("  - path: /etc/default/grub.d/99-hv-studio-console.cfg")
        [void]$lines.Add("    permissions: '0644'")
        [void]$lines.Add("    content: |")
        [void]$lines.Add("      # Baked by HyperV-VM-Studio: a VM without a COM port gets no serial console.")
        [void]$lines.Add('      GRUB_CMDLINE_LINUX="$(echo "$GRUB_CMDLINE_LINUX" | sed -E "s/ ?(console|earlyprintk)=ttyS0[^ ]*//g")"')
        [void]$lines.Add('      GRUB_CMDLINE_LINUX_DEFAULT="$(echo "$GRUB_CMDLINE_LINUX_DEFAULT" | sed -E "s/ ?(console|earlyprintk)=ttyS0[^ ]*//g")"')
        if (([string]$Entry.Distro) -ne "ubuntu") {
            [void]$lines.Add("      # quiet, as on an installed system (the cloud image drops it).")
            [void]$lines.Add('      case " $GRUB_CMDLINE_LINUX_DEFAULT $GRUB_CMDLINE_LINUX " in *" quiet "*) ;; *) GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT quiet" ;; esac')
        }
    }
    if ($wantRegion) {
        # cloud-init's locale module, switched off for good. With no `locale:` key it
        # still runs on every new instance and re-applies what it thinks the default
        # is - which on Arch rewrites /etc/locale.gen with LANG alone and loses the
        # format locale, and on Debian runs the broken locale-gen again. `locale:
        # false` is the module's own off switch. It is read from the bake's config
        # stage onwards too, which is fine: runcmd sets the locale in the bake.
        # Provisioning that does pass a `locale:` of its own still wins, because
        # user-data is merged over cloud.cfg.d.
        [void]$lines.Add("  - path: /etc/cloud/cloud.cfg.d/91-hv-studio-locale.cfg")
        [void]$lines.Add("    permissions: '0644'")
        [void]$lines.Add("    content: |")
        [void]$lines.Add("      # Baked by HyperV-VM-Studio: the locale is the gold's; cloud-init leaves it alone.")
        # Quoted: cloud-init 22.4.2 (Debian 12) types `locale` as a string and warns
        # "Invalid cloud-config" on a boolean, while the module's own check,
        # util.is_false, takes the string "false" the same way on every version.
        [void]$lines.Add("      locale: 'false'")
    }
    if ($wantMirrorDropIn) {
        # The mirror, for every VM built from this gold. cloud.cfg.d is system config,
        # read on every boot and left alone by `cloud-init clean`, so the apt module on
        # a VM's first boot regenerates the sources from the same primary and security
        # the bake used instead of from the image defaults. The bake's own run is
        # unaffected: write_files is an init-stage module, and by then this boot's
        # config has already been read.
        [void]$lines.Add("  - path: /etc/cloud/cloud.cfg.d/90-hv-studio-apt.cfg")
        [void]$lines.Add("    permissions: '0644'")
        [void]$lines.Add("    content: |")
        [void]$lines.Add("      # Baked by HyperV-VM-Studio: the package mirror picked for this gold.")
        [void]$lines.Add("      apt:")
        foreach ($line in @(Get-AptMirrorYaml -Entry $Entry -MirrorUri $MirrorUri)) {
            [void]$lines.Add("        " + $line)
        }
    }
    if ($wantAliases) {
        # profile.d covers an SSH session, which is a login shell, and every user that
        # already exists. /etc/skel is what the per-VM user gets: cloud-init creates that
        # account on FIRST BOOT, which is after this bake, so skel reaches it - and skel
        # is also what covers a non-login interactive shell, where profile.d is not read.
        # Hence both, and the skel line sources the same file rather than copying it, so
        # there is one place to read and no chance of the two drifting.
        [void]$lines.Add("  - path: /etc/profile.d/99-hv-studio-aliases.sh")
        [void]$lines.Add("    permissions: '0644'")
        [void]$lines.Add("    content: |")
        [void]$lines.Add("      # Baked by HyperV-VM-Studio. Same aliases on every distribution this builds,")
        [void]$lines.Add("      # which is the point: Ubuntu ships ll/la/l and Debian ships them commented out.")
        [void]$lines.Add("      alias ls='ls --color=auto'")
        [void]$lines.Add("      alias grep='grep --color=auto'")
        [void]$lines.Add("      alias ll='ls -la'")
        [void]$lines.Add("      alias la='ls -A'")
        [void]$lines.Add("      alias ..='cd ..'")
        [void]$lines.Add("      alias cd..='cd ..'")
    }
    if ($wantPsKeys) {
        # Several escape sequences per key: terminals do not agree on what Ctrl+arrow,
        # Ctrl+Backspace, Home and End send.
        [void]$lines.Add("  - path: /etc/inputrc.d/hv-studio-keys.inputrc")
        [void]$lines.Add("    permissions: '0644'")
        [void]$lines.Add("    content: |")
        [void]$lines.Add('      # Baked by HyperV-VM-Studio: PowerShell-style keys.')
        [void]$lines.Add('      # Ctrl+Left / Ctrl+Right: a word back / forward')
        [void]$lines.Add('      "\e[1;5D": backward-word')
        [void]$lines.Add('      "\e[5D": backward-word')
        [void]$lines.Add('      "\e[1;5C": forward-word')
        [void]$lines.Add('      "\e[5C": forward-word')
        [void]$lines.Add('      # Ctrl+Backspace / Ctrl+Delete: delete a word back / forward')
        [void]$lines.Add('      "\C-h": backward-kill-word')
        [void]$lines.Add('      "\e[127;5u": backward-kill-word')
        [void]$lines.Add('      "\e[7;5~": backward-kill-word')
        [void]$lines.Add('      "\e[3;5~": kill-word')
        [void]$lines.Add('      # Home / End')
        [void]$lines.Add('      "\e[H": beginning-of-line')
        [void]$lines.Add('      "\e[F": end-of-line')
        [void]$lines.Add('      "\eOH": beginning-of-line')
        [void]$lines.Add('      "\eOF": end-of-line')
    }
    if ($wantFastfetch) {
        # fastfetch's own config, in skel so the per-VM user gets it when cloud-init
        # creates that account. Written here rather than left to the default view,
        # which leads with a GPU, a display resolution and a terminal name - three
        # things a headless VM either does not have or cannot tell you anything
        # useful about.
        #
        # The box characters are \u escapes, not literal bytes. This script is ASCII
        # from end to end and carries no BOM, and Windows PowerShell 5.1 reads a file
        # without one as ANSI - a literal U+2502 in here would reach the guest as
        # mojibake. JSON unescapes them on the guest's side, where the locale is
        # UTF-8 and the console font has the glyphs.
        #
        # Each key walks the same run as a stock fastfetch - blue, magenta, cyan,
        # green, yellow, red - so the rows read as groups instead of one wall of cyan.
        # The frame and its bars are grey and the section names the terminal's own
        # foreground: {#0;90} ahead of the bar clears the default key colour fastfetch
        # opens every key with, and {#0} after it hands the label back untinted.
        #
        # User and host take the distribution's colour, the same one its logo is drawn
        # in. Named here rather than left to fastfetch: most logos also set the title
        # colour, Fedora's does not, and its user@host came out plain white.
        # The @ between them is bold in the terminal's own foreground, like the values.
        #
        # key.width is a column, not a byte count: fastfetch moves the cursor there with
        # CSI G (2.21 onwards, and every packaged version here is newer), so the escapes
        # inside a key cost nothing. 16 leaves room for the bar and "Packages".
        $titleColor = switch ([string]$Entry.Distro) {
            "ubuntu" { "1;31" }
            "debian" { "1;31" }
            "fedora" { "1;34" }
            "rocky"  { "1;32" }
            "opensuse" { "1;32" }
            "oracle" { "1;31" }
            "alma"   { "1;34" }
            "arch"   { "1;36" }
            default  { "1" }
        }
        # fastfetch top-aligns the logo and has no setting to centre it, so the
        # padding is worked out here. The logo is centred on the box - the 19 lines
        # from the System corner down to the bottom one, NOT the user@host line above
        # them - which starts two lines down (the leading break, then the title).
        #
        #   19 lines  Fedora, Rocky, Arch      2   exact fit
        #   17        Debian's swirl           3   one line above, one below
        #   11        Oracle's ring            6   four and four
        #   18        openSUSE's chameleon     2   one short at the bottom - an even
        #                                          height cannot split an odd box
        #   20        Ubuntu, Alma             1   one line taller than the box
        #
        # A logo taller than the box sticks out at the TOP, level with user@host, and
        # never below the bottom corner. Heights measured on the VMs on 2026-09-27 and
        # against fastfetch 2.69 on 2026-09-28; a fastfetch release that redraws a logo
        # changes its row here.
        $logoPaddingTop = switch ([string]$Entry.Distro) {
            "debian" { 3 }
            "oracle" { 6 }
            "ubuntu" { 1 }
            "alma"   { 1 }
            default  { 2 }
        }
        [void]$lines.Add("  - path: /etc/skel/.config/fastfetch/config.jsonc")
        [void]$lines.Add("    permissions: '0644'")
        [void]$lines.Add("    content: |")
        [void]$lines.Add('      {')
        # openSUSE gets the Geeko chameleon rather than fastfetch's auto-detected
        # opensuse-leap mark, by choice; 18 rows, so the one line of padding centres it.
        $logoSource = if (([string]$Entry.Distro) -eq "opensuse") { '"source": "opensuse", ' } else { "" }
        [void]$lines.Add('        "logo": { ' + $logoSource + '"padding": { "top": ' + $logoPaddingTop + ' } },')
        [void]$lines.Add('        "display": { "separator": "  ", "key": { "width": 16 } },')
        [void]$lines.Add('        "modules": [')
        [void]$lines.Add('          "break",')
        [void]$lines.Add('          { "type": "title", "color": { "user": "' + $titleColor + '", "at": "1", "host": "' + $titleColor + '" } },')
        [void]$lines.Add('          { "type": "custom", "format": "{#90}\u250c\u2500{#} {#1}System{#} {#90}\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500{#}" },')
        [void]$lines.Add('          { "type": "os", "key": "{#0;90}\u2502{#0}  {#1;34}OS" },')
        [void]$lines.Add('          { "type": "kernel", "key": "{#0;90}\u2502{#0}  {#1;34}Kernel" },')
        [void]$lines.Add('          { "type": "host", "key": "{#0;90}\u2502{#0}  {#1;35}Platform" },')
        [void]$lines.Add('          { "type": "uptime", "key": "{#0;90}\u2502{#0}  {#1;35}Uptime" },')
        [void]$lines.Add('          { "type": "packages", "key": "{#0;90}\u2502{#0}  {#1;35}Packages" },')
        [void]$lines.Add('          { "type": "shell", "key": "{#0;90}\u2502{#0}  {#1;36}Shell" },')
        [void]$lines.Add('          { "type": "locale", "key": "{#0;90}\u2502{#0}  {#1;36}Locale" },')
        [void]$lines.Add('          { "type": "datetime", "key": "{#0;90}\u2502{#0}  {#1;36}Time", "format": "{year}-{month-pretty}-{day-pretty} {hour-pretty}:{minute-pretty}" },')
        [void]$lines.Add('          { "type": "custom", "format": "{#90}\u251c\u2500{#} {#1}Resources{#} {#90}\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500{#}" },')
        [void]$lines.Add('          { "type": "cpu", "key": "{#0;90}\u2502{#0}  {#1;32}CPU" },')
        [void]$lines.Add('          { "type": "memory", "key": "{#0;90}\u2502{#0}  {#1;33}Memory" },')
        [void]$lines.Add('          { "type": "disk", "key": "{#0;90}\u2502{#0}  {#1;33}Disk", "folders": "/" },')
        [void]$lines.Add('          { "type": "custom", "format": "{#90}\u251c\u2500{#} {#1}Network{#} {#90}\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500{#}" },')
        [void]$lines.Add('          { "type": "localip", "key": "{#0;90}\u2502{#0}  {#1;31}IP" },')
        [void]$lines.Add('          { "type": "command", "key": "{#0;90}\u2502{#0}  {#1;31}Gateway", "text": "ip route show default 2>/dev/null | awk ''{print $3; exit}''" },')
        [void]$lines.Add('          { "type": "dns", "key": "{#0;90}\u2502{#0}  {#1;31}DNS" },')
        # The domain, read at every login rather than baked: the gold is made before
        # any VM joins. realm list --name-only prints the joined realm and nothing on a
        # workgroup VM, needs no root, and is missing altogether where realmd was never
        # installed - both of which read as "none", dimmed so it is not mistaken for a
        # domain called that. /usr/sbin and /sbin go on PATH for this one command:
        # realm lives in /usr/sbin, and Debian leaves both off a normal user's PATH, so
        # a joined Debian VM said "none" without them. The row is always there, so the frame is the same height
        # joined or not and the logo padding above holds for both.
        [void]$lines.Add('          { "type": "command", "key": "{#0;90}\u2502{#0}  {#1;31}Domain", "text": "d=$(PATH=\"$PATH:/usr/sbin:/sbin\" realm list --name-only 2>/dev/null | head -n 1); if [ -n \"$d\" ]; then printf ''%s'' \"$d\"; else printf ''\\033[2;37mnone\\033[0m''; fi" },')
        [void]$lines.Add('          { "type": "custom", "format": "{#90}\u2514\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2500{#}" },')
        [void]$lines.Add('          "break",')
        [void]$lines.Add('          { "type": "colors", "paddingLeft": 2 }')
        [void]$lines.Add('        ]')
        [void]$lines.Add('      }')
    }
    if ($wantPrompt) {
        # append: true, so this is the last thing in skel's .bashrc and therefore the
        # last word on PS1 - Debian and Ubuntu both set one further up that same file,
        # and a prompt written above theirs would simply be overwritten.
        #
        # write_files rather than a runcmd echo: the body is several lines with quotes,
        # brackets and escapes in it, and every one of those would have to survive
        # YAML, sh -c and echo in turn to land the way it was written.
        [void]$lines.Add("  - path: /etc/skel/.bashrc")
        [void]$lines.Add("    append: true")
        [void]$lines.Add("    content: |")
        [void]$lines.Add('      ')
        [void]$lines.Add("      # Baked by HyperV-VM-Studio. Bold blue path, then a >: green after a")
        [void]$lines.Add("      # command that succeeded, red after one that did not.")
        [void]$lines.Add('      #')
        [void]$lines.Add("      # A plain ASCII > rather than a chevron glyph. U+276F was here first and")
        [void]$lines.Add("      # drew as an empty box over SSH from Windows, whose console fonts do not")
        [void]$lines.Add("      # carry it - and a > needs no locale check, it is one byte everywhere.")
        [void]$lines.Add('      #')
        [void]$lines.Add("      # Exact colours (38;2;R;G;B - Tokyo Night's blue, green and red) rather")
        [void]$lines.Add("      # than the palette's 34/32/31. A palette colour is whatever the client's")
        [void]$lines.Add("      # theme says it is, and the Windows console turns bold blue into its own")
        [void]$lines.Add("      # harsh bright blue; an exact colour is drawn as sent by every terminal")
        [void]$lines.Add("      # that matters here. Bold stays on for the ones that can draw it.")
        [void]$lines.Add('      __hv_prompt() {')
        [void]$lines.Add('          if [ $? -eq 0 ]; then')
        [void]$lines.Add('              PS1="\[\e[1;38;2;122;162;247m\]\w\[\e[0m\] \[\e[1;38;2;158;206;106m\]>\[\e[0m\] "')
        [void]$lines.Add('          else')
        [void]$lines.Add('              PS1="\[\e[1;38;2;122;162;247m\]\w\[\e[0m\] \[\e[1;38;2;247;118;142m\]>\[\e[0m\] "')
        [void]$lines.Add('          fi')
        [void]$lines.Add('      }')
        [void]$lines.Add('      # Added, not assigned: whatever is in PROMPT_COMMAND already stays. And')
        [void]$lines.Add('      # first: Fedora and the EL rebuilds keep a window-title printf there, and')
        [void]$lines.Add('      # after it $? would be the printf''s - always 0, a > that never turns red.')
        [void]$lines.Add('      case "$PROMPT_COMMAND" in')
        [void]$lines.Add('          *__hv_prompt*) ;;')
        [void]$lines.Add('          "") PROMPT_COMMAND=__hv_prompt ;;')
        [void]$lines.Add('          *) PROMPT_COMMAND="__hv_prompt; $PROMPT_COMMAND" ;;')
        [void]$lines.Add('      esac')
    }

    [void]$lines.Add("runcmd:")
    if ($CisLevel -ge 2) {
        # Level 2's volumes are made on the second boot, on a disk the host grows in
        # between: here the root stops growing and lvm2 arrives while there is a network.
        [void]$lines.Add("  - [ bash, /usr/local/lib/hv-cis/hyperv-bake.sh, prepare ]")
    }
    # Everything below prints to the console, which is ttyS0 on these images, which is
    # the pipe the host is reading.
    # SINGLE quotes throughout. In a double-quoted PowerShell string $(uname -r) is a
    # subexpression and expands HERE, stamping the build host's own kernel into the
    # guest's config - which on a Windows host is not even a sensible string. It has to
    # reach the guest shell literally.

    # The service block goes first: the only thing it was there to hold back is the
    # package install, and that is the module before this one.
    if ($familyProfile.UsesPolicyRcD) {
        [void]$lines.Add("  - [ sh, -c, 'rm -f /usr/sbin/policy-rc.d' ]")
    }
    # The locale, after the packages - on the RHEL family the format locale comes from
    # a glibc-langpack the package module has just installed. LANG is the language,
    # the nine LC_* format variables are the format locale, and LC_MESSAGES is left
    # unset so messages stay on LANG.
    #
    # How a locale comes to exist differs per family, and so does the file:
    #  - Debian and Ubuntu: the locale.gen line, then locale-gen with the names. Debian
    #    reads only the file; Ubuntu reads only the names. Both are given, so one
    #    command is right on both. update-locale writes /etc/default/locale.
    #  - Arch: locale.gen and locale-gen too, then localectl.
    #  - RHEL: nothing to generate - the langpack IS the locale - just localectl.
    # localectl's fallback writes /etc/locale.conf the way localectl would have.
    if ($wantRegion) {
        $formatLocale = if ([string]::IsNullOrWhiteSpace($Locale)) { $Language } else { $Locale }
        $formatVariables = @("LC_TIME","LC_NUMERIC","LC_MONETARY","LC_PAPER","LC_MEASUREMENT",
                             "LC_ADDRESS","LC_TELEPHONE","LC_NAME","LC_IDENTIFICATION")
        $assignments = "LANG=$Language " + (($formatVariables | ForEach-Object { "$_=$formatLocale" }) -join " ")
        $wantedLocales = @(@($Language, $formatLocale) | Select-Object -Unique) -join " "
        $localeGen = 'for l in ' + $wantedLocales + '; do grep -q "^$l UTF-8" /etc/locale.gen || sed -i "s/^# *$l UTF-8/$l UTF-8/" /etc/locale.gen; grep -q "^$l UTF-8" /etc/locale.gen || echo "$l UTF-8" >> /etc/locale.gen; done; locale-gen ' + $wantedLocales
        $localeConf = 'localectl set-locale ' + $assignments + ' || printf "%s\n" ' + $assignments + ' > /etc/locale.conf'
        switch ([string]$familyProfile.Family) {
            "debian" { $localeCommand = $localeGen + '; update-locale ' + $assignments }
            "arch"   { $localeCommand = $localeGen + '; ' + $localeConf }
            default  { $localeCommand = $localeConf }
        }
        [void]$lines.Add("  - [ sh, -c, '" + $localeCommand + "' ]")
        # The keyboard. On Debian and Ubuntu it is one file, /etc/default/keyboard:
        # console-setup reads it for the console and systemd-localed reports from it,
        # so the layout is written there directly. Not through localectl: on Ubuntu
        # 24.04 set-x11-keymap also tries to convert to a console keymap, gets
        # "Setting console keymaps is not supported in Debian" and changes nothing -
        # a gold came out with KEYMAP=us that way. keyboard-configuration always
        # writes an XKBLAYOUT line, and the append covers a file that has none.
        # Everywhere else the console keymap is a setting of its own (vconsole.conf),
        # and set-keymap is the one call: localectl converts it to the matching X11
        # layout by itself. A separate set-x11-keymap only adds a failure - Rocky 9's
        # localed validates X11 layouts through libxkbcommon, which the cloud image
        # lacks, and answers "Local keyboard configuration not supported on this
        # system" for a layout the console had already accepted.
        #
        # The two sides take different names (see Get-LinuxKeyboard): Debian's file is
        # XKB, the console keymap list differs per image. The console side tries each
        # candidate against the image's own list and says which one it took, or
        # BAKE-KEYMAP-MISSING when none fits - which the host turns into a warning.
        if (-not [string]::IsNullOrWhiteSpace($Keymap)) {
            if ([string]$familyProfile.Family -eq "debian") {
                foreach ($pair in @(@("XKBLAYOUT", $Keymap), @("XKBVARIANT", $KeymapVariant))) {
                    [void]$lines.Add("  - [ sh, -c, 'if grep -q ^" + $pair[0] + "= /etc/default/keyboard 2>/dev/null; then sed -i s/^" + $pair[0] + "=.*/" + $pair[0] + "=" + $pair[1] + "/ /etc/default/keyboard; else echo " + $pair[0] + "=" + $pair[1] + " >> /etc/default/keyboard; fi' ]")
                }
            }
            else {
                $candidates = @($ConsoleKeymaps | Where-Object { $_ })
                if ($candidates.Count -eq 0) { $candidates = @($Keymap) }
                [void]$lines.Add('  - [ sh, -c, ''k=""; for c in ' + ($candidates -join " ") + '; do if localectl list-keymaps 2>/dev/null | grep -qx "$c"; then k=$c; break; fi; done; if [ -n "$k" ] && localectl set-keymap "$k"; then echo BAKE-KEYMAP $k; else echo BAKE-KEYMAP-MISSING ' + ($candidates -join ",") + '; fi'' ]')
            }
        }
        # BAKE-LOCALE says by name whether each locale exists on the gold, which is
        # the thing that failed silently on Debian; the host fails the bake on a
        # MISSING. BAKE-REGION is what the gold will show, for the transcript.
        [void]$lines.Add('  - [ sh, -c, ''for l in ' + $wantedLocales + '; do n=$(echo $l | sed s/UTF-8/utf8/); if locale -a | grep -qx $n; then echo BAKE-LOCALE $l ok; else echo BAKE-LOCALE $l MISSING; fi; done'' ]')
        [void]$lines.Add('  - [ sh, -c, ''echo BAKE-REGION $(grep -h -E "^(LANG|LC_TIME)=" /etc/default/locale /etc/locale.conf 2>/dev/null | sort -u | tr "\n" " ") TZ=$(readlink /etc/localtime | sed "s#.*zoneinfo/##") KEYMAP=$(sed -n "s/^XKBLAYOUT=//p" /etc/default/keyboard 2>/dev/null | tr -d \"; [ -f /etc/default/keyboard ] || localectl status 2>/dev/null | sed -n "s/.*VC Keymap: //p")'' ]')
    }
    # BAKE-KERNEL is the kernel the GOLD will boot, not the one the bake is running on.
    # The bake never reboots, so `uname -r` here is always the kernel the image shipped
    # with - it reported 7.0.0-31-generic on a run that had just installed the azure
    # kernel and set it as the default, and the host logged that as "guest kernel", which
    # is the one thing this line exists to say.
    #
    # How it is answered is the family's business: on Debian, /boot/vmlinuz is
    # maintained by the kernel postinst and points at the newest installed kernel,
    # which is the same one grub-mkconfig puts first; on the RHEL family there is no
    # such symlink and grubby reads the BootLoaderSpec entries and prints the default
    # kernel's path outright. Both guard the same way - an unexpected answer falls
    # back to the running kernel, so the sentinel stays parseable rather than emitting
    # an empty field the host would read the next word into.
    [void]$lines.Add("  - [ sh, -c, '" + $familyProfile.KernelReport + "' ]")
    [void]$lines.Add('  - [ sh, -c, ''echo BAKE-RUNNING-KERNEL $(uname -r)'' ]')
    # fastfetch on Debian 12, from the .deb its maintainers attach to every GitHub
    # release. That build asks for libc6 >= 2.35 and bookworm has 2.36, so the plain
    # build is enough, not the "polyfilled" one meant for older glibc. apt-get install
    # on the file rather than dpkg -i, so a dependency it names is fetched too. No
    # repository comes with it: the gold keeps the version it was baked with until the
    # next bake. The BAKE-PKG line is its own, since the probe below never saw the name.
    if ($fastfetchFromGitHub) {
        [void]$lines.Add("  - [ sh, -c, 'curl -fsSL -o /tmp/fastfetch.deb https://github.com/fastfetch-cli/fastfetch/releases/latest/download/fastfetch-linux-amd64.deb && DEBIAN_FRONTEND=noninteractive apt-get install -y /tmp/fastfetch.deb; rm -f /tmp/fastfetch.deb; if dpkg -s fastfetch >/dev/null 2>&1; then echo BAKE-PKG fastfetch ok; else echo BAKE-PKG fastfetch MISSING; fi' ]")
    }
    # yay before the probe, so its BAKE-PKG line sits beside the others. As the bake
    # account, with a login shell for a HOME: makepkg will not build as root, and -si
    # installs the result and anything it depends on through the bake account's
    # passwordless sudo. The clone lands in that account's home, which the userdel at
    # the end takes with it. pacman is asked afterwards rather than trusting makepkg's
    # exit code, so a failed AUR fetch shows up as MISSING like any other package.
    # Straight under [options], where pacman reads it; the grep keeps a second bake
    # from the same image from adding it twice. Color is already in the file, only
    # commented out, so it is uncommented where it stands.
    if ($wantCandy) {
        [void]$lines.Add('  - [ sh, -c, ''grep -q "^ILoveCandy" /etc/pacman.conf || sed -i "/^\[options\]/a ILoveCandy" /etc/pacman.conf; sed -i "s/^#Color$/Color/" /etc/pacman.conf'' ]')
    }
    if ($wantYay) {
        [void]$lines.Add('  - [ sh, -c, ''runuser -l bake -c "git clone https://aur.archlinux.org/yay-bin.git && cd yay-bin && makepkg -si --noconfirm"; if pacman -Q yay-bin >/dev/null 2>&1; then echo BAKE-PKG yay-bin ok; else echo BAKE-PKG yay-bin MISSING; fi'' ]')
    }
    # What replaced `dpkg -l | grep -c hyperv`. That counted lines matching "hyperv" in
    # the package list, which on Ubuntu is zero however well the bake went - the daemons
    # come from linux-cloud-tools-*, and nothing Ubuntu ships is named hyperv. It printed
    # 0 on a successful bake, so it could not have caught a failed one either. This asks
    # dpkg about the packages this bake was actually told to install, by name, and says
    # MISSING for each one that is not installed - which the host turns into a warning
    # beside a gold that came out short.
    if ($packages.Count -gt 0) {
        $packageList = ($packages -join " ")
        # dpkg -s rather than dpkg-query -f, because every way of writing the format
        # string needs either a dollar-brace the guest shell would expand first or a
        # nested single quote inside a YAML single-quoted scalar. `Status: install ok
        # installed` is the line dpkg prints for a package that is installed and
        # configured, and nothing else prints it - a package that was removed but kept
        # its config files says `deinstall ok config-files`.
        [void]$lines.Add("  - [ sh, -c, '" + ($familyProfile.PackageProbe -f $packageList) + "' ]")
    }
    # After the probe, so a family whose packages have to be enabled by hand says so
    # on the console line above before it tries.
    foreach ($command in @($familyProfile.ServiceCommands)) {
        [void]$lines.Add("  - [ sh, -c, '" + $command + "' ]")
    }
    # After the probe, so BAKE-PKG has already said what arrived before anything is
    # removed - a gold that came out short and a gold that tidied up after itself
    # should not look the same in the transcript.
    foreach ($command in @($familyProfile.CleanupCommands)) {
        [void]$lines.Add("  - [ sh, -c, '" + $command + "' ]")
    }
    # Ubuntu: the azure kernel only. The cloud image marks linux-virtual as manually
    # installed, so the generic kernel stayed beside azure on every VM, and every
    # kernel update was downloaded and installed twice. Purging the three virtual
    # metapackages is all that happens here: the generic kernel itself is what this
    # bake is running on, and apt will not remove a running kernel - it just becomes
    # "no longer needed", and the autoremove Build-Vms.ps1 runs on the VM's first boot,
    # which is on azure, takes it. The fallback that remains is the previous azure
    # version, which apt keeps after every kernel update.
    #
    # Only when linux-image-azure is actually installed: a bake whose azure install
    # failed must keep the generic kernel it will otherwise boot.
    if (([string]$Entry.Distro) -eq "ubuntu") {
        [void]$lines.Add("  - [ sh, -c, 'dpkg -s linux-image-azure >/dev/null 2>&1 && DEBIAN_FRONTEND=noninteractive apt-get -y purge linux-virtual linux-image-virtual linux-headers-virtual; true' ]")
    }

    # No sshd edits here, and that is a correction rather than an omission.
    #
    # An earlier version commented `PasswordAuthentication` out of the image's
    # /etc/ssh/sshd_config.d/60-cloudimg-settings.conf, on the reading that cloud-init
    # wrote ssh_pwauth into the MAIN sshd_config and therefore lost to that drop-in.
    # That reading was wrong. cloud-init's update_ssh_config calls
    # _ensure_cloud_init_ssh_config_file first, which - whenever sshd_config carries the
    # `Include sshd_config.d/*.conf` line - redirects the write to
    # /etc/ssh/sshd_config.d/50-cloud-init.conf. 50 sorts before 60, sshd keeps the
    # FIRST value it obtains, so cloud-init's file already wins. `ssh_pwauth` in the
    # per-VM seed works on these images with nothing baked in to help it.
    #
    # Removing that edit also removes a way to be less safe: with the vendor line
    # commented out, a VM that ever boots WITHOUT a seed would fall back to sshd's own
    # default of yes, rather than staying closed the way the image shipped.
    [void]$lines.Add("  - [ sh, -c, 'systemctl enable --now ssh 2>/dev/null || systemctl enable --now sshd 2>/dev/null || true' ]")
    # Generalize: the gold must carry no identity of its own.
    if ($wantAliases) {
        [void]$lines.Add('  - [ sh, -c, "grep -q 99-hv-studio-aliases /etc/skel/.bashrc || echo \". /etc/profile.d/99-hv-studio-aliases.sh\" >> /etc/skel/.bashrc" ]')
    }
    if ($wantPsKeys) {
        # openSUSE ships its inputrc in /usr/etc: an /etc copy replaces it, so it starts
        # as that copy. A ~/.inputrc of a user's own replaces both - readline reads one file.
        [void]$lines.Add('  - [ sh, -c, "[ -f /etc/inputrc ] || cp /usr/etc/inputrc /etc/inputrc 2>/dev/null || touch /etc/inputrc; grep -q hv-studio-keys.inputrc /etc/inputrc || printf ''\\n$include /etc/inputrc.d/hv-studio-keys.inputrc\\n'' >> /etc/inputrc" ]')
    }
    if ($wantFastfetch) {
        # /etc/skel, like the aliases line above: it is what cloud-init copies into the
        # per-VM user's home when it creates that account on the gold's first boot.
        # The `case $- in *i*` is what keeps a banner out of a non-interactive shell -
        # printing into one is how an scp or an sftp session becomes a protocol error -
        # and `command -v` keeps a gold whose install did not arrive quiet rather than
        # printing "fastfetch: not found" at every login.
        # printf, not blank lines in the config: a trailing break there is absorbed by
        # whatever logo rows are still unprinted, so the gap only appears on a
        # distribution whose module list happens to be taller than its logo. Two
        # blank lines between the colour blocks and the prompt - the same gap the
        # studio's own fastfetch leaves.
        [void]$lines.Add('  - [ sh, -c, "grep -q hv-studio-fastfetch /etc/skel/.bashrc || echo ''command -v fastfetch >/dev/null 2>&1 && case $- in *i*) fastfetch; printf \"\\n\\n\" ;; esac # hv-studio-fastfetch'' >> /etc/skel/.bashrc" ]')
    }
    if ($wantQuietMotd -and ([string]$Entry.Distro) -eq "ubuntu") {
        # ENABLED=0 stops the fetch itself; the chmod stops the scripts that print the
        # adverts. 00-header and the reboot-required notice are deliberately left alone -
        # the first says what the machine is and the second is the one line on a login
        # banner that has ever mattered.
        [void]$lines.Add('  - [ sh, -c, "sed -i s/^ENABLED=1/ENABLED=0/ /etc/default/motd-news 2>/dev/null || true" ]')
        [void]$lines.Add('  - [ sh, -c, "chmod -x /etc/update-motd.d/50-motd-news /etc/update-motd.d/91-contract-ua-esm-status /etc/update-motd.d/50-landscape-sysinfo /etc/update-motd.d/90-updates-available /etc/update-motd.d/95-hwe-eol /etc/update-motd.d/10-help-text 2>/dev/null || true" ]')
    }
    if ($wantQuietMotd) {
        # What the chmod list cannot cover: everything else that prints on an SSH
        # login. pam_motd honours .hushlogin for the dynamic motd, the static
        # /etc/motd and /etc/legal; sshd honours the same file for "Last login".
        # /etc/skel is the per-VM user; /root is the account someone reaches for when
        # that user is the thing being debugged.
        [void]$lines.Add('  - [ sh, -c, "touch /etc/skel/.hushlogin /root/.hushlogin" ]')
    }
    # The kernel command line, from a cloud's to a console VM's. Every cloud image here
    # boots with console=ttyS0 (Rocky with nothing else), for a cloud that captures the
    # serial log - but a VM built here has its COM ports unconnected, so the kernel sees
    # no UART behind ttyS0 (`uart:unknown` in /proc/tty/driver/serial). Two things
    # followed from that on every VM: systemd-getty-generator made a serial getty for the
    # console= entry, and agetty failed with EIO and was restarted until the start limit;
    # and on Rocky /dev/console itself pointed at the missing UART. With console= gone
    # the generator makes no serial getty and the console is the Hyper-V screen.
    # Oracle's templates also enable serial-getty@ttyS0 outright (a symlink in
    # getty.target.wants that no package owns), so that enable is undone too - a
    # disable, which leaves the unit usable once a COM port is attached.
    #
    # `quiet` is the other half: every installed (non-cloud) system of these families
    # has it, and the cloud images drop it, so the Hyper-V screen got every info-level
    # line of the boot. Not on Ubuntu: its installed default is "quiet splash", which the
    # cloud image overrides in grub.d on purpose and replaces with its own
    # 10-console-messages.conf printk setting - Ubuntu's own answer, left as it is.
    #
    # Last, after every package install - a kernel installed later takes its command
    # line from these same files. The bake itself is unaffected: this boot's command
    # line is already set, and BAKE-OK is written to ttyS0 directly. A VM that gets a
    # COM port for debugging needs console=ttyS0 added back.
    #
    # Debian and Ubuntu get a grub.d drop-in instead of edits (write_files, above): on
    # Debian /etc/default/grub is a conffile of grub-cloud-amd64, and an edited conffile
    # turns the package's next update into a dpkg prompt that unattended-upgrades will
    # not answer. Their grub-mkconfig sources /etc/default/grub.d/*.cfg after it, so the
    # drop-in filters whatever the package sets. Everywhere else the files are edited:
    # RHEL's are not package files, and Arch and openSUSE keep an edited one and put
    # the packaged version beside it (.pacnew / .rpmnew) without asking.
    $wantQuiet = ([string]$Entry.Distro) -ne "ubuntu"
    $grubDropIn = ([string]$familyProfile.Family) -eq "debian"
    $cmdlineFiles = if ($grubDropIn) { "/etc/kernel/cmdline" } else { "/etc/default/grub /etc/default/grub.d/*.cfg /etc/kernel/cmdline" }
    $cmdline = @(
        ('f=""; for x in ' + $cmdlineFiles + '; do [ -f "$x" ] && f="$f $x"; done')
        'if command -v grubby >/dev/null; then for a in $(grubby --info=ALL | grep -oE "(console|earlyprintk)=ttyS0[^ \"]*" | sort -u); do grubby --update-kernel=ALL --remove-args="$a"; done; fi'
        '[ -n "$f" ] && sed -i -E "s/ ?(console|earlyprintk)=ttyS0[^ \"]*//g" $f'
        'systemctl disable serial-getty@ttyS0.service'
    )
    if ($wantQuiet) {
        $cmdline += @(
            'command -v grubby >/dev/null && grubby --update-kernel=ALL --args=quiet'
            'if [ ! -f /etc/default/grub.d/99-hv-studio-console.cfg ] && [ -f /etc/default/grub ] && ! grep -qE "^GRUB_CMDLINE_LINUX(_DEFAULT)?=.*\bquiet\b" /etc/default/grub; then v=GRUB_CMDLINE_LINUX; grep -q "^GRUB_CMDLINE_LINUX_DEFAULT=" /etc/default/grub && v=GRUB_CMDLINE_LINUX_DEFAULT; sed -i -E "s/^$v=\"/&quiet /" /etc/default/grub; fi'
            '[ -f /etc/kernel/cmdline ] && ! grep -qw quiet /etc/kernel/cmdline && sed -i "s/ *\$/ quiet/" /etc/kernel/cmdline'
        )
    }
    # grubby has already rewritten the BLS entries; everything else regenerates grub.cfg
    # with its distribution's own tool.
    $cmdline += @(
        'if command -v grubby >/dev/null; then :; elif command -v update-bootloader >/dev/null; then update-bootloader --refresh; elif command -v update-grub >/dev/null; then update-grub; elif command -v grub-mkconfig >/dev/null; then grub-mkconfig -o /boot/grub/grub.cfg; fi'
        'if command -v grubby >/dev/null; then a=$(grubby --info=DEFAULT | sed -n "s/^args=//p" | tr -d "\""); else a=$(grep -m1 -E "^\s+linux\s" /boot/grub*/grub.cfg | sed -E "s/^\s+linux\s+\S+\s+//"); fi; echo "BAKE-CMDLINE $a"'
    )
    [void]$lines.Add("  - [ sh, -c, '" + ($cmdline -join "; ") + "; true' ]")
    # cloud-init's ntp module, where the image leaves it out. Build-Vms.ps1 points a
    # joined VM's clock at the domain through the `ntp:` key, and a key whose module is
    # not in cloud_config_modules is silently ignored: Oracle Linux 9's cloud.cfg lists
    # no ntp module (Oracle 10's does), so t-oracle9 kept the image's internet pool
    # while every other joined VM synced from the DC (found 2026-09-27). Inserted
    # before timezone, where Oracle 10 has it; a no-op on every image that lists it.
    [void]$lines.Add('  - [ sh, -c, "if ! sed -n \"/^cloud_config_modules:/,/^[a-z_]*:/p\" /etc/cloud/cloud.cfg | grep -qE \"^ *- *\\[? *ntp\\b\"; then sed -i \"/^cloud_config_modules:/,/^[a-z_]*:/{s/^\\( *\\)- timezone$/\\1- ntp\\n\\1- timezone/}\" /etc/cloud/cloud.cfg && sed -n \"/^cloud_config_modules:/,/^[a-z_]*:/p\" /etc/cloud/cloud.cfg | grep -qE \"^ *- ntp$\" && echo BAKE-NTP-MODULE-ADDED || echo BAKE-NTP-MODULE-MISSING; fi" ]')
    # Generalize: the gold must carry no identity of its own. Collected rather than
    # written straight into runcmd, because a CIS bake runs these on its SECOND boot -
    # after the check, from a script - and a plain bake runs them here.
    $seal = New-Object System.Collections.Generic.List[string]
    [void]$seal.Add("cloud-init clean --logs --machine-id")
    [void]$seal.Add("rm -f /etc/ssh/ssh_host_*")
    foreach ($artifact in @($familyProfile.NetworkArtifacts)) {
        [void]$seal.Add("rm -f $artifact")
    }
    # The bake's resolver, emptied rather than left for the VM. Rocky 9's cloud-init
    # renders to ifcfg files, and that renderer READS the existing /etc/resolv.conf and
    # keeps its nameservers ahead of the seed's - so a Rocky 9 VM came up asking the
    # bake network's DNS first, and a realm join against AD timed out on discovery.
    # Emptied, not removed, and only when it is a plain file: on Fedora it is
    # systemd-resolved's symlink, and deleting that would unhook resolved.
    # NetworkManager on Rocky 10, Fedora and openSUSE writes it afresh at boot either
    # way; on openSUSE it is a plain file NetworkManager generated for the bake network.
    if ($familyProfile.Family -in @("rhel", "suse")) {
        [void]$seal.Add("[ -L /etc/resolv.conf ] || : > /etc/resolv.conf")
    }
    [void]$seal.Add("truncate -s 0 /etc/machine-id")
    # The bake's hostname, same reasoning: /etc/hostname still said "bake", so every VM
    # logged its first seconds as "bake" until cloud-init set the real name. Emptied,
    # systemd falls back to its built-in name (localhost, or the distribution's own)
    # for those seconds instead.
    [void]$seal.Add(": > /etc/hostname")
    # The bake's own journal, with the identity it belonged to. Where the journal is
    # persistent (Rocky, Fedora, Debian, Ubuntu, openSUSE, Arch) journald keeps it in
    # /var/log/journal/<machine-id>, and resetting the machine-id does not move it: every
    # VM came up carrying the bake boot beside its own, so the bake's errors (a bfq
    # write refused mid-growpart, hostname "bake") read as the VM's. The directory
    # itself stays - it is what makes the journal persistent - and journald creates the
    # VM's own subdirectory on its first boot. The host keeps the bake's transcript.
    #
    # --relinquish-var first: journald holds those files open, and an rm under it lost
    # a race on the 2026-09-27 parallel round - it wrote again 6 s later and recreated
    # the bake's directory in the Ubuntu 26.04 gold. Relinquished, journald logs the
    # rest of the bake to /run and has nothing under /var/log/journal left to recreate.
    [void]$seal.Add("journalctl --relinquish-var && rm -rf /var/log/journal/*")
    if ($CisLevel -gt 0) {
        # The bake's audit trail and any integrity database are the bake's, not a VM's.
        [void]$seal.Add("find /var/log/audit -type f -delete 2>/dev/null; rm -f /var/lib/aide/aide.db /var/lib/aide/aide.db.new /var/lib/aide/aide.db.gz /var/lib/aide/aide.db.new.gz")
    }
    # Ubuntu 26.04 builds its initrd with dracut in hostonly mode, which copies the live
    # /etc/hostname and /etc/machine-id into it - the bake's "bake" and its id, as they
    # were when the kernel was installed. Every VM's initrd then set the hostname "bake"
    # and logged under the bake's machine-id until the real root took over. Rebuilt
    # here, after both are empty, with the distribution's own command (dracut's
    # update-initramfs). The other dracut distributions here carry an empty
    # machine-id placeholder already and initramfs-tools copies neither file.
    if (([string]$Entry.Distro) -eq "ubuntu") {
        [void]$seal.Add("if dpkg -s dracut >/dev/null 2>&1; then update-initramfs -u -k all && echo BAKE-INITRD-REBUILT || echo BAKE-INITRD-FAILED; fi")
    }
    # SELinux labels on the mount points hidden under btrfs subvolumes. Fedora Cloud's
    # image build creates /var and /home in the root subvolume before labelling
    # anything, and once the var and home subvolumes are mounted over them no
    # restorecon ever reaches those directories again. They stay unlabeled_t, and every
    # boot systemd-userdbd - which runs before var.mount - is denied a search there: 45
    # AVCs per boot on a Fedora 43 VM (directories dated 2025-10-23, the image build).
    # They get the label the policy itself names for the path (matchpathcon). Checked
    # on that VM: 45 AVCs before, 0 after a reboot. A no-op anywhere without SELinux,
    # without btrfs, or with the labels already right.
    $relabel = 'if command -v matchpathcon >/dev/null && selinuxenabled 2>/dev/null && [ "$(findmnt -no FSTYPE /)" = btrfs ]; then ' +
               'dev=$(findmnt -no SOURCE / | sed "s/\[.*//"); rs=$(findmnt -no FSROOT /); t=$(mktemp -d); ' +
               'if mount -o subvolid=5 "$dev" "$t"; then findmnt -rn -t btrfs -o TARGET | grep -vx / | while read -r m; do h="$t$rs$m"; [ -d "$h" ] || continue; want=$(matchpathcon -n "$m"); have=$(stat -c %C "$h"); ' +
               'if [ "$have" != "$want" ]; then chcon "$want" "$h" && echo "BAKE-RELABEL $m $have -> $want" || echo "BAKE-RELABEL-FAILED $m"; fi; done; umount "$t"; fi; rmdir "$t"; fi'
    [void]$seal.Add($relabel)
    # The diagnostic account goes here, at the end, once everything that might have
    # needed it has succeeded. -f because the account may own a running process, -r to
    # take its home directory with it, and the sudoers drop-in is cloud-init's own file
    # for the users it provisioned - it names this account and nothing else.
    [void]$seal.Add("userdel -f -r bake 2>/dev/null || true")
    [void]$seal.Add("rm -f /etc/sudoers.d/90-cloud-init-users")
    if ($CisLevel -gt 0) {
        # Harden now, power off, and let the second boot check the system as it then is:
        # the bundle's finish unit runs the check, then this same generalize, then says
        # BAKE-OK. The script travels on the seed disk; its output joins the bake report.
        $script:LastBakeGeneralizeScript = "#!/bin/bash`n# HyperV-VM-Studio: generalize the gold (CIS bake, second boot).`nexec >> /run/hv-bake.report 2>&1`n" + ($seal -join "`n") + "`n"
        [void]$lines.Add("  - [ bash, /usr/local/lib/hv-cis/hyperv-bake.sh, harden ]")
    }
    else {
        foreach ($command in $seal) {
            [void]$lines.Add("  - [ sh, -c, '" + $command + "' ]")
        }
        # Both, on purpose. /dev/console resolves to whichever console= came LAST on the
        # kernel command line, so on an image that ends up with console=tty1 the sentinel
        # would land on the video console and never reach the pipe the host is reading -
        # and a bake that worked would be reported as a failure. Naming the port directly
        # removes the guess; the redirect to /dev/console stays for the operator watching
        # the Hyper-V window.
        [void]$lines.Add("  - [ sh, -c, 'echo BAKE-OK > /dev/console' ]")
        [void]$lines.Add("  - [ sh, -c, 'echo BAKE-OK > /dev/ttyS0 || true' ]")
    }
    [void]$lines.Add("power_state:")
    [void]$lines.Add("  mode: poweroff")
    [void]$lines.Add("  timeout: 30")
    [void]$lines.Add("  condition: true")

    return ($lines -join "`n") + "`n"
}

function Format-BakeMacWithColons {
    # Hyper-V reports a MAC as 00155D0A0B0C; netplan matches on 00:15:5d:0a:0b:0c.
    param([string]$MacAddress)

    $clean = ([string]$MacAddress) -replace "[^0-9A-Fa-f]", ""
    if ($clean.Length -ne 12) { return "" }
    # All zeroes is what Hyper-V reports for an adapter whose DYNAMIC address has not
    # been generated yet, which is the case for every VM that has not started. It
    # passes every format check and matches no adapter on earth, so it is rejected
    # here rather than written into a netplan file that silently matches nothing.
    if ($clean -eq "000000000000") { return "" }
    $pairs = @()
    for ($i = 0; $i -lt 12; $i += 2) { $pairs += $clean.Substring($i, 2).ToLowerInvariant() }
    return ($pairs -join ":")
}

function New-BakeMacAddress {
    # Hyper-V OUI 00-15-5D plus three random bytes - the same shape Build-Vms.ps1 uses
    # for the VMs it provisions.
    $bytes = 1..3 | ForEach-Object { Get-Random -Minimum 0 -Maximum 256 }
    return ("00155D{0:X2}{1:X2}{2:X2}" -f $bytes[0], $bytes[1], $bytes[2])
}

function Get-BakeNetworkConfig {
    <#
        The bake VM's network-config, netplan v2, as NoCloud's THIRD seed file - not
        inside user-data, where cloud-init would ignore it and the VM would come up on
        DHCP with nothing said about why.

        Returns an empty string for DHCP, and no file is written: the image's own
        default already is DHCP, so saying it again only adds something to get wrong.

        The adapter is matched by MAC because the kernel's name for it is not knowable
        from the host - which is why the VM has to exist before this is rendered.
    #>
    param(
        [object]$Config,
        [string]$MacAddress
    )

    if ([bool]$Config.BakeUseDhcp) { return "" }

    $ipAddress = ([string]$Config.BakeIpAddress).Trim()
    if ([string]::IsNullOrWhiteSpace($ipAddress)) { return "" }

    $prefix = 24
    if ($Config.BakePrefixLength) { $prefix = [int]$Config.BakePrefixLength }
    $gateway = ([string]$Config.BakeGateway).Trim()

    $dns = @()
    foreach ($server in @($Config.BakeDnsServers)) {
        $trimmed = ([string]$server).Trim()
        if (-not [string]::IsNullOrWhiteSpace($trimmed)) { $dns += $trimmed }
    }

    $mac = Format-BakeMacWithColons -MacAddress $MacAddress

    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add("version: 2")
    [void]$lines.Add("ethernets:")
    [void]$lines.Add("  primary:")
    [void]$lines.Add("    match:")
    if (-not [string]::IsNullOrWhiteSpace($mac)) {
        [void]$lines.Add("      macaddress: '$mac'")
    }
    else {
        # No usable MAC. netplan needs SOME match or it treats the key as an interface
        # name and matches nothing at all - so match every ethernet instead. The bake VM
        # has exactly one adapter, which is what makes that safe here and not elsewhere.
        [void]$lines.Add("      name: 'e*'")
    }
    [void]$lines.Add("    dhcp4: false")
    [void]$lines.Add("    dhcp6: false")
    [void]$lines.Add("    addresses: ['$ipAddress/$prefix']")
    if (-not [string]::IsNullOrWhiteSpace($gateway)) {
        # `gateway4` is deprecated and newer netplan warns on it or drops it, so the
        # default route is written as a route.
        #
        # 0.0.0.0/0 rather than the `to: default` netplan also accepts, and that is
        # not a style choice. On the Debian family cloud-init hands the v2 config to
        # netplan more or less as written, so netplan's own vocabulary is all that
        # matters. On the RHEL family there is no netplan: cloud-init has to parse the
        # v2 config itself and render NetworkManager keyfiles, and the parser only
        # learned to resolve `default` into a network in 25.3 (network_state.py,
        # `if addr == "default"`). Rocky 10 ships cloud-init 24.4, which raises
        # `Address default is not a valid ip network`, fails stage init-local, and
        # leaves the machine on DHCP with the static address silently unapplied.
        # 0.0.0.0/0 is a network on every version and netplan takes it too.
        [void]$lines.Add("    routes:")
        [void]$lines.Add("      - to: 0.0.0.0/0")
        [void]$lines.Add("        via: '$gateway'")
    }
    if ($dns.Count -gt 0) {
        [void]$lines.Add("    nameservers:")
        [void]$lines.Add("      addresses: [" + (($dns | ForEach-Object { "'$_'" }) -join ", ") + "]")
    }

    return ($lines -join "`n") + "`n"
}

function Read-VmSerialConsole {
    <#
        Reads the guest's serial console from the named pipe a VM's COM1 is bound to,
        and returns everything it saw.

        This exists because the bake boot is otherwise BLIND. cloud-init powers the VM
        off whether it succeeded or apt could not reach a mirror; the host sees `Off`
        either way and would ship the gold regardless. Ubuntu and Debian cloud kernels
        already carry console=ttyS0, so the whole boot log arrives here for nothing.

        Returns the transcript. The caller decides what the absence of a sentinel means.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$PipeName,
        [Parameter(Mandatory = $true)][string]$VmName,
        [int]$TimeoutMinutes = 30
    )

    $transcript = New-Object System.Text.StringBuilder
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    $pipe = $null

    try {
        $pipe = New-Object System.IO.Pipes.NamedPipeClientStream(".", $PipeName, [System.IO.Pipes.PipeDirection]::In)
        # The VM creates the pipe when it starts, so the first connect can lose the race.
        $pipe.Connect(120000)

        $buffer = New-Object byte[] 4096
        $started = Get-Date
        $lastReport = Get-Date
        while ((Get-Date) -lt $deadline) {
            # The VM powering off closes the pipe, which is what ends this loop - a read
            # returning zero is the normal exit, not a failure.
            $read = $pipe.Read($buffer, 0, $buffer.Length)
            if ($read -le 0) { break }
            [void]$transcript.Append([System.Text.Encoding]::UTF8.GetString($buffer, 0, $read))

            # Say something every couple of minutes. A bake installs a kernel over a
            # network and can legitimately take a while; a console that prints nothing
            # for half an hour is indistinguishable from one that has hung.
            if (((Get-Date) - $lastReport).TotalSeconds -ge 120) {
                $lastReport = Get-Date
                $elapsed = [int]((Get-Date) - $started).TotalMinutes
                Write-Log "Bake running $elapsed min, $($transcript.Length) bytes" -Tag "Info"
            }
        }
    }
    catch {
        # A serial transcript is diagnostics. Losing it must not fail a bake that the
        # power state can still speak for.
        Write-Log "Serial console '$VmName': $($_.Exception.Message)" -Tag "Debug"
    }
    finally {
        if ($pipe) { $pipe.Dispose() }
    }

    return $transcript.ToString()
}

function Invoke-LinuxBakeBoot {
    <#
        Boots the gold once with a throwaway seed attached, so it can install what the
        generic cloud image does not ship, and then erase its own identity.

        The VM is temporary in every sense: it is created here, it is removed in the
        finally block whatever happens, and it exists only to give the image a kernel
        and a CPU for a few minutes.

        Needs a vSwitch with a route to the distribution mirrors. There is no way to
        install a kernel without one, so a missing switch fails loudly here rather than
        producing a gold that looks finished and is not.
    #>
    param(
        [Parameter(Mandatory = $true)][object]$Entry,
        [Parameter(Mandatory = $true)][string]$VhdxPath,
        [Parameter(Mandatory = $true)][string]$SwitchName,
        [object]$Config,
        [bool]$ApplyUpdates = $false,
        [string[]]$ExtraPackages = @(),
        [int]$TimeoutMinutes = 30,
        # CIS Level 1 or 2: two boots, the bundle in and the report out on the seed disk.
        [int]$CisLevel = 0,
        # Level 2: what the disk grows to between the boots, for the separate volumes.
        [int]$CisGrowToGB = 0
    )

    # Named like its working disk, so VM, disk and bake log are one name.
    $vmName = [System.IO.Path]::GetFileNameWithoutExtension($VhdxPath)
    $pipeName = "bake-" + [Guid]::NewGuid().ToString("N").Substring(0, 12)
    # The VM and its seed live under <VM path>\bake\bake-hv-<buildId>, like the Windows
    # sysprep VM - never beside the lab's VMs, and never in the golds folder.
    $vmRoot = Get-BakeVmRootPath
    $seedPath = Join-Path -Path (Join-Path -Path $vmRoot -ChildPath $vmName) -ChildPath "seed.vhdx"
    $created = $false

    try {
        # The VM is created BEFORE the seed, because a static address has to be pinned to
        # the adapter's MAC and that MAC does not exist until Hyper-V has assigned one.
        $cpuCount = Get-BakeVmCpuCount
        Write-Log "Creating '$vmName' ($cpuCount vCPU, $([math]::Round($script:BakeVmMemoryLinux / 1GB)) GB, switch '$SwitchName')" -Tag "Run"
        Write-Log "Bake VM in '$vmRoot', Gen 2" -Tag "Debug"
        New-Item -ItemType Directory -Path (Split-Path -Parent $seedPath) -Force | Out-Null
        New-VM -Name $vmName -Generation 2 -MemoryStartupBytes $script:BakeVmMemoryLinux -VHDPath $VhdxPath -SwitchName $SwitchName `
            -Path $vmRoot -ErrorAction Stop | Out-Null
        $created = $true

        Set-VMProcessor -VMName $vmName -Count $cpuCount -ErrorAction Stop
        Set-VMMemory -VMName $vmName -DynamicMemoryEnabled $false -ErrorAction Stop

        # The third-party UEFI CA, not the Windows template - these images are signed
        # through shim, and the Windows template simply does not boot them.
        #
        # Unless the entry says it has no shim to validate, which is a property of the
        # distribution rather than a preference: Arch signs nothing, so Secure Boot on
        # a Gen 2 VM stops its image before the kernel, and the only correct answer is
        # off. A missing SecureBoot field means on, so every other gold is unaffected
        # and a new entry has to opt out on purpose.
        $wantSecureBoot = $true
        if ($null -ne $Entry.PSObject.Properties["SecureBoot"] -and $null -ne $Entry.SecureBoot) {
            $wantSecureBoot = [bool]$Entry.SecureBoot
        }
        if ($wantSecureBoot) {
            Set-VMFirmware -VMName $vmName -EnableSecureBoot On -SecureBootTemplate "MicrosoftUEFICertificateAuthority" -ErrorAction Stop
        }
        else {
            Write-Log "Secure Boot off for this bake - $($Entry.Name) ships no signed shim" -Tag "Info"
            Set-VMFirmware -VMName $vmName -EnableSecureBoot Off -ErrorAction Stop
        }

        # Pin a static MAC before reading one. A dynamic MAC is generated by the host
        # when the VM first STARTS, so reading it straight after New-VM gives all
        # zeroes - and the seed has to be written before the VM boots. Build-Vms.ps1
        # settles the same problem the same way for every VM it provisions.
        $adapter = Get-VMNetworkAdapter -VMName $vmName -ErrorAction Stop | Select-Object -First 1
        try {
            Set-VMNetworkAdapter -VMNetworkAdapter $adapter -StaticMacAddress (New-BakeMacAddress) -ErrorAction Stop
            $adapter = Get-VMNetworkAdapter -VMName $vmName -ErrorAction Stop | Select-Object -First 1
        }
        catch {
            Write-Log "Could not pin a static MAC on the bake adapter: $($_.Exception.Message) - the seed will match by adapter name instead" -Tag "Warn"
        }
        $bakeVlanId = 0
        if ($Config -and $Config.BakeVlanId) { $bakeVlanId = [int]$Config.BakeVlanId }
        if ($bakeVlanId -gt 0) {
            Set-VMNetworkAdapterVlan -VMNetworkAdapter $adapter -Access -VlanId $bakeVlanId -ErrorAction Stop
            Write-Log "Bake adapter tagged with VLAN $bakeVlanId" -Tag "Run"
        }

        $networkConfig = ""
        if ($Config) { $networkConfig = Get-BakeNetworkConfig -Config $Config -MacAddress ([string]$adapter.MacAddress) }
        if ([string]::IsNullOrWhiteSpace($networkConfig)) {
            Write-Log "Bake network: DHCP" -Tag "Info"
        }
        else {
            Write-Log ("Bake IP {0}/{1} via {2}" -f $Config.BakeIpAddress, $Config.BakePrefixLength, $Config.BakeGateway) -Tag "Info"
        Write-Log ("Bake DNS {0}" -f (@($Config.BakeDnsServers) -join ", ")) -Tag "Info"
        }

        $mirrorUri = ""
        if ($Config) { $mirrorUri = Get-AptMirrorUri -Entry $Entry -RegionCode ([string]$Config.BakeMirrorRegion) }
        if (-not (Get-LinuxFamilyProfile -Family $Entry.Family).OffersMirror) {
            Write-Log "Package mirror: chosen by the distribution's metalink" -Tag "Info"
        }
        elseif ([string]::IsNullOrWhiteSpace($mirrorUri)) {
            Write-Log "apt mirror: the distribution's default" -Tag "Info"
        }
        else {
            Write-Log "apt mirror: $mirrorUri" -Tag "Info"
        }

        $bakeFeatures = @()
        if ($Config) { $bakeFeatures = @($Config.BakeFeatures) }
        if (@($bakeFeatures).Count -gt 0) { Write-Log "Baking optional features: $(@($bakeFeatures) -join ', ')" -Tag "Info" }

        $region = @{}
        if ($Config -and -not [string]::IsNullOrWhiteSpace([string]$Config.Language)) {
            $region = @{
                Language = Get-LinuxLocaleName -LocaleTag ([string]$Config.Language)
                Locale   = Get-LinuxLocaleName -LocaleTag $(if ([string]::IsNullOrWhiteSpace([string]$Config.Locale)) { [string]$Config.Language } else { [string]$Config.Locale })
                TimeZone = [string]$Config.TimeZone
            }
            if (-not [string]::IsNullOrWhiteSpace([string]$Config.KeyboardLayout)) {
                $keyboard = Get-LinuxKeyboard -LocaleTag ([string]$Config.KeyboardLayout)
                $region.Keymap = $keyboard.X11
                $region.KeymapVariant = $keyboard.Variant
                $region.ConsoleKeymaps = @($keyboard.Console)
            }
            Write-Log ("Baking region: LANG {0}, formats {1}, keymap {2}, time zone {3}" -f $region.Language, $region.Locale, (Get-LinuxKeymap -LocaleTag ([string]$Config.KeyboardLayout)), $region.TimeZone) -Tag "Info"
        }
        $userData = Get-BakeUserData -Entry $Entry -ApplyUpdates $ApplyUpdates -ExtraPackages $ExtraPackages -MirrorUri $mirrorUri -Features $bakeFeatures -CisLevel $CisLevel @region
        $metaData = "instance-id: bake-" + [DateTime]::UtcNow.ToString("yyyyMMddHHmmss") + "`nlocal-hostname: bake`n"
        $seedExtra = ""
        if ($CisLevel -gt 0) {
            $seedExtra = New-CisLinuxSeedFolder -Entry $Entry -Level $CisLevel -GeneralizeScript $script:LastBakeGeneralizeScript `
                -Directory (Join-Path -Path (Split-Path -Parent $seedPath) -ChildPath "seed-cis")
        }
        $null = New-CloudInitSeedDisk -VhdxPath $seedPath -UserData $userData -MetaData $metaData -NetworkConfig $networkConfig -ExtraDirectory $seedExtra

        # The boot device is named BEFORE the seed is attached, and by path rather than
        # by position: with two disks on the controller, "the first one" stops meaning
        # the gold, and a VM that boots the 64 MB seed finds no operating system on it.
        $bootDisk = Get-VMHardDiskDrive -VMName $vmName -ErrorAction Stop |
            Where-Object { $_.Path -eq $VhdxPath } | Select-Object -First 1
        if ($null -eq $bootDisk) { throw "The bake VM has no disk at '$VhdxPath' to boot from" }
        Set-VMFirmware -VMName $vmName -FirstBootDevice $bootDisk -ErrorAction Stop

        Add-VMHardDiskDrive -VMName $vmName -Path $seedPath -ErrorAction Stop

        Set-VMComPort -VMName $vmName -Number 1 -Path "\\.\pipe\$pipeName" -ErrorAction Stop

        # One boot of the bake VM: start, read the serial port until the guest goes down,
        # and make sure it is off. $null when it had to be stopped.
        $bootOnce = {
            Start-VM -Name $vmName -ErrorAction Stop

            $read = Read-VmSerialConsole -PipeName $pipeName -VmName $vmName -TimeoutMinutes $TimeoutMinutes

            # The pipe closing usually means the guest went down, but wait on the power state
            # as well: that is the thing that actually says the disk is no longer in use.
            $deadline = (Get-Date).AddMinutes(5)
            while ((Get-Date) -lt $deadline) {
                $vm = Get-VM -Name $vmName -ErrorAction SilentlyContinue
                if ($null -eq $vm -or $vm.State -eq "Off") { break }
                Start-Sleep -Seconds 5
            }

            $vm = Get-VM -Name $vmName -ErrorAction SilentlyContinue
            if ($vm -and $vm.State -ne "Off") {
                Write-Log "The bake VM did not power off within the timeout - stopping it" -Tag "Warn"
                Stop-VM -Name $vmName -TurnOff -Force -ErrorAction SilentlyContinue
                return $null
            }
            return [string]$read
        }

        Write-Log "Starting '$vmName' - cloud-init bake, up to $TimeoutMinutes min, installing $($Entry.BakePackages -join ', ')" -Tag "Run"
        $transcript = & $bootOnce
        if ($null -eq $transcript) {
            Write-Log "The gold may be incomplete: cloud-init never reported finishing" -Tag "Error"
            return $false
        }

        # CIS: that boot hardened the system and powered off. The second one checks it as
        # it then is - kernel parameters, mounts and the audit lock only hold after a boot -
        # and seals the gold. In between, Level 2's disk grows: its volumes are made before
        # the filesystems mount, in the space behind a root that has stopped growing.
        if ($CisLevel -gt 0 -and $transcript -match "BAKE-CIS-REBOOT") {
            foreach ($match in ([regex]::Matches($transcript, "CIS-FIX-FAILED\s*([^\r\n]*)"))) {
                Write-Log "CIS fix failed: $($match.Groups[1].Value.Trim())" -Tag "Warn"
            }
            foreach ($match in ([regex]::Matches($transcript, "CIS-FIX-DONE\s*([^\r\n]*)"))) {
                Write-Log "CIS fix: $($match.Groups[1].Value.Trim())" -Tag "Info"
            }
            if ($CisLevel -ge 2 -and $CisGrowToGB -gt 0) {
                $targetBytes = [int64]$CisGrowToGB * 1GB
                if ((Get-VHD -Path $VhdxPath -ErrorAction Stop).Size -lt $targetBytes) {
                    Write-Log "Growing the gold to $CisGrowToGB GB for the CIS Level 2 volumes" -Tag "Run"
                    Resize-VHD -Path $VhdxPath -SizeBytes $targetBytes -ErrorAction Stop
                }
            }
            Write-Log "Starting '$vmName' again - CIS check and seal, up to $TimeoutMinutes min" -Tag "Run"
            $second = & $bootOnce
            if ($null -eq $second) {
                Write-Log "The gold is NOT baked: the CIS check never finished" -Tag "Error"
                return $false
            }
            $transcript += "`n" + $second
        }

        # Beside the run's own log, not beside the gold. The golds folder holds disks
        # and their sidecars; a 127 KB console transcript is neither, and leaving it
        # there means every gold ships with a stray file that looks like part of it.
        # Named for the gold and stamped, so several bakes of the same image do not
        # overwrite each other the way a fixed name would.
        $logPath = Join-Path -Path $logFileDirectory -ChildPath (
            "{0}-{1}.log" -f [System.IO.Path]::GetFileNameWithoutExtension($VhdxPath), (Get-Date -Format "yyyyMMdd-HHmm"))
        if (-not (Test-Path -LiteralPath $logFileDirectory)) {
            New-Item -ItemType Directory -Path $logFileDirectory -Force | Out-Null
        }
        try {
            [System.IO.File]::WriteAllText($logPath, $transcript, (New-Object System.Text.UTF8Encoding($false)))
            Write-Log "Bake transcript -> '$logPath'" -Tag "Info"
        }
        catch {
            Write-Log "Bake transcript: $($_.Exception.Message)" -Tag "Debug"
        }

        # A failed package-manager step does not stop cloud-init: it logs the error and
        # carries on, so BAKE-OK still prints and the VM still powers off. That is how
        # a Debian 13 gold shipped with no security updates - `apt-get update` exited
        # 100 on the security suite, the upgrade ran on the lists it had, and the host
        # called it a success. cloud-init's distro layer is the one that runs apt and
        # dnf, so an ERROR from it means the gold is not as current as it claims.
        $packageErrors = @()
        foreach ($match in ([regex]::Matches($transcript, "distros\[ERROR\]:\s*([^\r\n]+)"))) {
            $packageErrors += $match.Groups[1].Value.Trim()
        }
        if ($packageErrors.Count -gt 0) {
            foreach ($packageError in $packageErrors) { Write-Log "Bake: $packageError" -Tag "Error" }
            Write-Log "The package manager failed during the bake - the gold may be missing updates. See '$logPath'" -Tag "Error"
            return $false
        }

        # A locale the gold was asked for and does not have is a gold that lies about
        # its region, on every VM built from it - and with nothing per VM to repair it
        # any more, that is a failed bake rather than a warning.
        $missingLocales = @()
        foreach ($match in ([regex]::Matches($transcript, "BAKE-LOCALE\s+(\S+)\s+MISSING"))) {
            $missingLocales += $match.Groups[1].Value
        }
        if ($missingLocales.Count -gt 0) {
            Write-Log "The bake could not generate $($missingLocales -join ', ') - the gold would have no such locale. See '$logPath'" -Tag "Error"
            return $false
        }
        if ($transcript -match "BAKE-REGION\s+([^\r\n]+)") { Write-Log "Gold region: $($Matches[1].Trim())" -Tag "Info" }

        if ($CisLevel -gt 0) {
            if ($transcript -match "BAKE-LAYOUT-FAILED\s*([^\r\n]*)") {
                Write-Log "CIS Level 2: the separate volumes were not made - $($Matches[1].Trim()). See '$logPath'" -Tag "Error"
                return $false
            }
            if ($transcript -notmatch "BAKE-OK") {
                Write-Log "The CIS bake did not finish - the gold is NOT baked. See '$logPath'" -Tag "Error"
                return $false
            }
            if (-not (Read-CisLinuxSeedResult -SeedPath $seedPath -Entry $Entry -Level $CisLevel)) { return $false }
        }

        if ($transcript -match "BAKE-OK") {
            # BAKE-PKG first. The sentinel says cloud-init reached the end; it does not
            # say apt got what it was sent for, and a gold missing the azure kernel boots
            # perfectly well right up to the point where someone asks why it has no
            # Hyper-V daemons. A miss is a warning rather than a failure: the gold is
            # real and usable, it is just short, and which of those matters is the
            # operator's call.
            $missing = @()
            foreach ($match in ([regex]::Matches($transcript, "BAKE-PKG\s+(\S+)\s+MISSING"))) {
                $missing += $match.Groups[1].Value
            }
            if ($missing.Count -gt 0) {
                Write-Log "The bake finished without installing $($missing -join ', ') - the gold is missing them" -Tag "Warn"
            }

            # The generalize steps report what they did, and each of them runs in a shell
            # that carries on past a failure - so the reports are read here, or a step
            # that failed would pass unseen. Warnings, like BAKE-PKG: the gold boots, it
            # is just not what it was meant to be.
            if ($transcript -match "BAKE-CMDLINE\s*([^\r\n]*)") {
                if ($Matches[1] -match "ttyS0") {
                    Write-Log "The gold's kernel command line still names ttyS0 - its VMs get a serial console with no port behind it" -Tag "Warn"
                }
            }
            else {
                Write-Log "The kernel command line step did not report - the gold may still boot with console=ttyS0" -Tag "Warn"
            }
            foreach ($failure in @(
                @{ Pattern = "BAKE-INITRD-FAILED";        Text = "The initrd could not be rebuilt - VMs boot with the bake's hostname and machine-id in it" },
                @{ Pattern = "BAKE-RELABEL-FAILED\s+(\S+)"; Text = "An SELinux label could not be set on a hidden mount point" },
                @{ Pattern = "BAKE-NTP-MODULE-MISSING";   Text = "cloud-init's ntp module could not be enabled - joined VMs keep the image's time servers" },
                @{ Pattern = "BAKE-KEYMAP-MISSING";       Text = "None of the console keymaps for the chosen keyboard exists on this image - the gold keeps its own (see data\linux-region.json)" }
            )) {
                if ($transcript -match $failure.Pattern) { Write-Log $failure.Text -Tag "Warn" }
            }

            $kernel = ""
            if ($transcript -match "BAKE-KERNEL\s+(\S+)") { $kernel = $Matches[1] }
            # Read back by Invoke-LinuxGoldRun for the sidecar.
            $script:LastBakeKernel = $kernel
            if ($kernel) { Write-Log "Bake finished - guest kernel $kernel" -Tag "ok" }
            else { Write-Log "Bake finished" -Tag "ok" }
            return $true
        }

        # Powered off without the sentinel: cloud-init ran and something in it failed,
        # most often apt with no route to a mirror.
        Write-Log "The bake VM powered off without reporting BAKE-OK - the gold is NOT baked. See '$logPath'" -Tag "Error"
        return $false
    }
    catch {
        Write-Log "Bake boot failed: $($_.Exception.Message)" -Tag "Error"
        return $false
    }
    finally {
        if ($created) {
            # The VM must go before anything else touches the VHDX, and it must go even
            # when the bake threw - a bake VM left attached to a gold quietly locks it.
            try {
                $vm = Get-VM -Name $vmName -ErrorAction SilentlyContinue
                if ($vm) {
                    if ($vm.State -ne "Off") { Stop-VM -Name $vmName -TurnOff -Force -ErrorAction SilentlyContinue }
                    # -RemoveVHD is NOT passed: the VHDX is the gold, not a scratch disk.
                    Remove-VM -Name $vmName -Force -ErrorAction Stop
                    Write-Log "Removed the temporary bake VM '$vmName'" -Tag "Run"
                }
            }
            catch {
                Write-Log "Could not remove the bake VM '$vmName': $($_.Exception.Message) - remove it by hand before using this gold" -Tag "Error"
            }
        }
        if (Test-Path -LiteralPath $seedPath) {
            Remove-Item -LiteralPath $seedPath -Force -ErrorAction SilentlyContinue
        }
        # The VM's folder, and bake\ itself once it is empty. The VM is already gone, so
        # this only tidies; it keeps any folder that still holds a disk.
        Remove-TemporaryVm -VmName $vmName -VmRoot $vmRoot
    }
}

function Start-LinuxInteractiveConfiguration {
    <#
        The Linux half of the first blade.

        Deliberately much shorter than the Windows form, because most of what that one
        asks does not exist here: there is no UI language to choose (a cloud image
        carries one locale and no MUI packs), no RDP or ping toggle (ufw is inactive on
        these images, so there is nothing to open), no Server Manager, Welcome screen,
        first-sign-in or sign-in-keyboard policy, no device encryption, no AVMA key, no
        Edge policy and no virtual edition hop. What is left is the machine's region
        settings and its disk.
    #>
    param(
        [string]$CurrentLocale,
        [string]$CurrentKeyboard,
        [string]$CurrentOutputDirectory,
        # The first blade here hands Back out to the caller's own first blade.
        [switch]$AllowBack
    )

    $catalog = @(Get-LinuxImageCatalog)

    # The same loop over named blades the Windows path runs - see the note there. Here
    # some blades are not shown at all (no mirror question for a metalink family, no bake
    # questions when the bake is skipped); those set $asked = $false, pass straight on to
    # $goto, and never enter $history, so Back steps over them the way forward did.
    $history = New-Object System.Collections.Generic.Stack[string]
    $step = "distro"

    $distroId = $null
    $entry = $null
    $targetId = $null
    $language = $null
    $locale = $null
    $keyboard = $null
    $timeZone = $null
    $diskGB = $null
    $vhdType = $null
    $switchName = $null
    $addressChoice = $null
    $applyUpdates = $false
    $bakeExtraPackages = @()
    $bakeUseDhcp = $true
    $bakeIpAddress = ""
    $bakePrefixLength = 24
    $bakeGateway = ""
    $bakeDnsServers = @()
    $bakeVlanId = 0
    $bakeMirrorRegion = "default"
    $bakeFeatures = @()
    $featureAnswer = $null

    while ($true) {
        $canBack = ($history.Count -gt 0) -or $AllowBack
        $asked = $true
        $answer = $null
        $goto = $step

        switch ($step) {
            "distro" {
                # Grouped under the distribution rather than listed flat. Three releases read fine
                # either way; a dozen do not, and the catalog is meant to grow.
                #
                # Group order follows the CATALOG, not the alphabet, so the list stays in the order
                # the catalog author chose - newest first within a distribution, and whichever
                # distribution they put first at the top.
                $distroItems = @()
                $seenDistros = @()
                foreach ($entry in $catalog) {
                    $key = [string]$entry.Distro
                    if ([string]::IsNullOrWhiteSpace($key)) { $key = "other" }
                    if ($seenDistros -notcontains $key) { $seenDistros += $key }
                }

                foreach ($key in $seenDistros) {
                    if ($distroItems.Count -gt 0) {
                        $distroItems += [PSCustomObject]@{ Id = "__gap__"; Label = ""; Separator = $true }
                    }
                    $distroItems += [PSCustomObject]@{ Id = "__head__"; Label = (Get-LinuxDistroDisplayName -Distro $key); Separator = $true }

                    foreach ($entry in $catalog) {
                        $entryKey = [string]$entry.Distro
                        if ([string]::IsNullOrWhiteSpace($entryKey)) { $entryKey = "other" }
                        if ($entryKey -ne $key) { continue }
                        # Indented in the LABEL rather than by the renderer, so Show-Menu keeps its
                        # single way of drawing a row and the caret still lands in one column.
                        $distroItems += [PSCustomObject]@{ Id = $entry.Id; Label = ("  " + $entry.Name) }
                    }
                }

                $answer = Show-Menu -Title "Select a Linux distribution" -Items $distroItems -SelectedId $distroId `
                    -AllowBack:$canBack `
                    -Heading "Distribution" -HeadingHint "The cloud image this gold is built from"
                if (Test-BladeAnswer -Value $answer) {
                    $distroId = $answer
                    $entry = $catalog | Where-Object { $_.Id -eq $distroId } | Select-Object -First 1
                    $goto = "target"
                }
            }
            "target" {
                # The same question the Windows path asks, and it decides the same two things:
                # the gold's prefix, and whether Build-Vms.ps1 will ever provision from it.
                $targetItems = @(
                    [PSCustomObject]@{ Id = "HyperV";     Label = "Hyper-V" }
                    [PSCustomObject]@{ Id = "AzureLocal"; Label = "Azure Local" }
                )
                $targetDefault = 0
                if ($CurrentTarget -eq "AzureLocal") { $targetDefault = 1 }
                $answer = Show-Menu -Title "Select deployment target" -Items $targetItems -SelectedIndex $targetDefault `
                    -SelectedId $targetId -AllowBack:$canBack `
                    -Heading "Target platform" -HeadingHint "Where this gold will be deployed - it decides the gold's name prefix" `
                    -StatusLines ([ordered]@{ distro = $entry.Name })
                if (Test-BladeAnswer -Value $answer) {
                    $targetId = $answer
                    $goto = if ($targetId -eq "AzureLocal") { "azurelocal" } else { "language" }
                }
            }
            "azurelocal" {
                # Worth saying once, plainly. Build-Vms.ps1 provisions hv- golds and nothing
                # else, so an azl- gold never meets this project's seed machinery: whatever
                # Azure Local does for cloud-init is what that VM gets. The bake still runs -
                # it happens on this Hyper-V host - so the kernel, the daemons and the SSH
                # settings baked in are the only ones such a VM will ever have.
                #
                # A blade of its own that waits for Enter, rather than a header followed by
                # the next blade: the next blade clears the screen, so the note was drawn and
                # wiped in the same instant and nobody ever read it.
                $answer = Show-NoteBlade -Title "Azure Local" -AllowBack:$canBack `
                    -StatusLines ([ordered]@{ distro = $entry.Name }) -Lines @(
                        "An Azure Local gold is not provisioned by Build-Vms.ps1 - it only builds hv-* golds.",
                        "It lands in golds\azl\ with a trimmed sidecar - azureImageName there is a ready --name for the upload.",
                        "What the bake puts in is all such a VM carries, so pick the bake options with that in mind."
                    )
                if (Test-BladeAnswer -Value $answer) { $goto = "language" }
            }
            "language" {
                # Three separate questions, because on Linux they really are three separate things.
                #
                # glibc splits what Windows calls "display language" and "regional format" across
                # LC_* variables: LANG (and LC_MESSAGES under it) decides what language a program
                # SPEAKS, while LC_TIME, LC_NUMERIC, LC_MONETARY, LC_PAPER and the rest decide how
                # it FORMATS. Setting one locale sets both, which is why asking once was wrong -
                # wanting German dates without German error messages is the normal case, and it is
                # exactly what a single `locale:` line cannot express.
                #
                # All three pick from the same catalog. What differs is which variable each one
                # ends up in, and that is decided in Get-CloudInitUserData rather than here.
                $localeItems = @()
                foreach ($tag in (Get-OrderedLocaleTags)) {
                    # -Locale, not -LocaleTag. Get-LocaleDisplayName is a simple function, so an
                    # unknown parameter name is NOT rejected - it goes into $args and the real
                    # parameter keeps its default, which here meant every row looked up the empty
                    # string and logged a fallback. The Linux helpers beside it do take -LocaleTag;
                    # the two spellings sitting next to each other are what made this easy to write.
                    $localeItems += [PSCustomObject]@{ Id = $tag; Label = "$tag - $(Get-LocaleDisplayName -Locale $tag)" }
                }
                # Where the four menus open: data\linux-region.json, unless -Locale or
                # -KeyboardLayout were given on the command line. Only the starting point - every
                # entry can still be picked.
                Import-LinuxRegionFile
                $startLocale = if ($script:LocaleGiven) { $CurrentLocale } else { $script:LinuxRegion.Locale }
                $startKeyboard = if ($script:KeyboardGiven) { $CurrentKeyboard } else { $script:LinuxRegion.Keyboard }

                # 1. Language - LANG, so what the system SAYS, and the gold's middle segment.
                # The shipped file says en-US: English logs stay greppable and every upstream error
                # message matches what a search engine has seen.
                $languageDefault = [array]::IndexOf(@($localeItems.Id), $script:LinuxRegion.Language)
                if ($languageDefault -lt 0) { $languageDefault = 0 }
                $answer = Show-Menu -Title "Select the system language" -Items $localeItems -SelectedIndex $languageDefault `
                    -SelectedId $language -AllowBack:$canBack `
                    -Heading "Language" -HeadingHint "LANG - the language of messages, logs and man pages. Leave it on en-US unless you want translated error text" `
                    -StatusLines ([ordered]@{ distro = $entry.Name })
                if (Test-BladeAnswer -Value $answer) {
                    $language = $answer
                    $goto = "locale"
                }
            }
            "locale" {
                # 2. Locale - the LC_* format family, so what the system SHOWS. Dates, decimal
                # separators, currency, paper size.
                $localeDefault = [array]::IndexOf(@($localeItems.Id), $startLocale)
                if ($localeDefault -lt 0) { $localeDefault = 0 }
                $answer = Show-Menu -Title "Select the regional format" -Items $localeItems -SelectedIndex $localeDefault `
                    -SelectedId $locale -AllowBack:$canBack `
                    -Heading "Locale" -HeadingHint "LC_TIME, LC_NUMERIC, LC_MONETARY and the rest - dates, numbers and currency, not the language" `
                    -StatusLines ([ordered]@{ distro = $entry.Name; language = (Get-LinuxLocaleName -LocaleTag $language) })
                if (Test-BladeAnswer -Value $answer) {
                    $locale = $answer
                    $goto = "keyboard"
                }
            }
            "keyboard" {
                # 3. Keyboard - the console keymap.
                $keyboardDefault = [array]::IndexOf(@($localeItems.Id), $startKeyboard)
                if ($keyboardDefault -lt 0) { $keyboardDefault = [array]::IndexOf(@($localeItems.Id), $locale) }
                if ($keyboardDefault -lt 0) { $keyboardDefault = 0 }
                $answer = Show-Menu -Title "Select the console keyboard layout" -Items $localeItems -SelectedIndex $keyboardDefault `
                    -SelectedId $keyboard -AllowBack:$canBack `
                    -Heading "Keyboard" -HeadingHint "The console keymap - irrelevant over SSH, it matters at the Hyper-V console" `
                    -StatusLines ([ordered]@{
                        distro   = $entry.Name
                        language = (Get-LinuxLocaleName -LocaleTag $language)
                        format   = (Get-LinuxLocaleName -LocaleTag $locale)
                    })
                if (Test-BladeAnswer -Value $answer) {
                    $keyboard = $answer
                    $goto = "timezone"
                }
            }
            "timezone" {
                # Loaded HERE rather than at the top of this function. It parses a 54 KB catalogue
                # into 419 objects and logs a line when it is done, and at the top that line landed
                # on the PREVIOUS menu's screen - so choosing Linux printed a log row, paused, and
                # only then cleared and drew the next blade. Three paints for one keypress, which
                # reads as a flicker. Here the pause belongs to the blade that needs the data, and
                # the log line is cleared by the menu that follows it.
                Import-LinuxTimeZoneCatalog

                # 419 zones sorted by region put UTC near the bottom and Europe in the middle, which
                # meant scrolling a long way to reach the one this lab actually uses. The default is
                # linux-region.json's timeZone when it names one, else the chosen locale's own zone
                # where that can be worked out, else UTC - and Home/End still reach the ends.
                $timeZoneDefault = -1
                if ($script:LinuxRegion.TimeZone) {
                    $timeZoneDefault = [array]::IndexOf(@($script:LinuxTimeZones.Id), $script:LinuxRegion.TimeZone)
                    if ($timeZoneDefault -lt 0) { Write-Log "linux-region.json: timeZone '$($script:LinuxRegion.TimeZone)' is not an IANA zone in the catalog - ignored" -Tag "Warn" }
                }
                if ($timeZoneDefault -lt 0) { $timeZoneDefault = [array]::IndexOf(@($script:LinuxTimeZones.Id), (Get-DefaultLinuxTimeZone -LocaleTag $locale)) }
                if ($timeZoneDefault -lt 0) { $timeZoneDefault = [array]::IndexOf(@($script:LinuxTimeZones.Id), "UTC") }
                if ($timeZoneDefault -lt 0) { $timeZoneDefault = 0 }
                $answer = Show-Menu -Title "Select the time zone" -Items $script:LinuxTimeZones -SelectedIndex $timeZoneDefault `
                    -SelectedId $timeZone -AllowBack:$canBack `
                    -Heading "Time zone" -HeadingHint "IANA name, as cloud-init and systemd want it" `
                    -StatusLines ([ordered]@{
                        distro   = $entry.Name
                        language = (Get-LinuxLocaleName -LocaleTag $language)
                        format   = (Get-LinuxLocaleName -LocaleTag $locale)
                        keyboard = (Get-LinuxKeymap -LocaleTag $keyboard)
                    })
                if (Test-BladeAnswer -Value $answer) {
                    $timeZone = $answer
                    $goto = "vhdx"
                }
            }
            "vhdx" {
                # The same single-screen form the Windows path uses - size and provisioning type
                # together - rather than a second way of asking the same two questions. Fixed and
                # Dynamic mean exactly what they mean for a Windows gold, and both targets take
                # either: an Azure Local gold is a VHDX like any other.
                $answer = Show-VhdxConfigForm -Title "Configure VHDX" `
                    -Subtitle "Size applies to every VM built from this gold" `
                    -StatusLines ([ordered]@{
                        distro   = $entry.Name
                        target   = $targetId
                        language = (Get-LinuxLocaleName -LocaleTag $language)
                        format   = (Get-LinuxLocaleName -LocaleTag $locale)
                        timezone = $timeZone
                    }) `
                    -DefaultSizeGB $(if ($diskGB) { $diskGB } else { $entry.DefaultDiskGB }) -MinSizeGB 8 -MaxSizeGB 2048 `
                    -DefaultType $(if ($vhdType) { $vhdType } else { "Fixed" }) -AllowBack:$canBack
                if (Test-BladeAnswer -Value $answer) {
                    $diskGB = $answer.SizeGB
                    $vhdType = $answer.Type
                    $goto = "switch"
                }
            }
            "switch" {
                # The bake boot needs a switch with a route to the distribution mirrors. There is no
                # way to install a kernel without one, so the question is asked rather than guessed,
                # and "skip" is an explicit answer rather than something that happens by accident.
                # Grouped by type, External first: only an External switch reaches the
                # mirrors without help, so it is the one a bake almost always wants and the
                # caret starts on it. Internal and Private follow for a lab that routes or
                # proxies them; Skip sits apart at the bottom.
                #
                # $vmSwitch, NOT $switch: inside a switch statement $switch is the automatic
                # enumerator driving it, and a loop variable of that name replaces it.
                $allSwitches = @(Get-VMSwitch -ErrorAction SilentlyContinue)
                $switchItems = @()
                foreach ($switchType in @("External", "Internal", "Private")) {
                    $ofType = @($allSwitches | Where-Object { [string]$_.SwitchType -eq $switchType } | Sort-Object -Property Name)
                    if ($ofType.Count -eq 0) { continue }
                    if ($switchItems.Count -gt 0) {
                        $switchItems += [PSCustomObject]@{ Id = "__gap__"; Label = ""; Separator = $true }
                    }
                    $switchItems += [PSCustomObject]@{ Id = "__head__"; Label = $switchType; Separator = $true }
                    foreach ($vmSwitch in $ofType) {
                        # Indented in the label, as the distribution list does it.
                        $switchItems += [PSCustomObject]@{ Id = $vmSwitch.Name; Label = ("  " + $vmSwitch.Name) }
                    }
                }
                if ($switchItems.Count -gt 0) {
                    $switchItems += [PSCustomObject]@{ Id = "__gap__"; Label = ""; Separator = $true }
                }
                $switchItems += [PSCustomObject]@{ Id = "__skip__"; Label = "Skip the bake boot - leave the stock kernel and no hyperv-daemons" }

                $answer = Show-Menu -Title "Select a virtual switch for the bake boot" -Items $switchItems `
                    -SelectedId $switchName -AllowBack:$canBack `
                    -Heading "Bake network" -HeadingHint "The gold boots once to install $($entry.BakePackages -join ', ') - it needs to reach the mirrors" `
                    -StatusLines ([ordered]@{ distro = $entry.Name; disk = "$diskGB GB" })
                if (Test-BladeAnswer -Value $answer) {
                    $switchName = $answer
                    # Not a question any more. The answer was yes on every bake that has been
                    # run here, and a gold that ships packages the image was already shipping
                    # updates for is a gold that hands every VM built from it the same pending
                    # upgrade. No bake, no updates - there is no boot to run them in.
                    $applyUpdates = ($switchName -ne "__skip__")
                    $goto = if ($switchName -eq "__skip__") { "confirm" } else { "address" }
                }
            }
            "address" {
                # The bake VM has to reach the distribution mirrors, and a switch alone does not
                # promise that. A lab with no DHCP leaves apt retrying mirrors it cannot see,
                # cloud-init's final stage never finishes, power_state never fires, and the VM
                # sits at a login prompt looking like a hang - which is exactly what it did.
                $addressItems = @(
                    [PSCustomObject]@{ Id = "dhcp";   Label = "DHCP - the network hands out an address" }
                    [PSCustomObject]@{ Id = "static"; Label = "Static address - enter it here" }
                )
                $answer = Show-Menu -Title "How does the bake VM get an address?" -Items $addressItems `
                    -SelectedId $addressChoice -AllowBack:$canBack `
                    -Heading "Bake addressing" -HeadingHint "It only has to last one boot, but it does have to reach the mirrors" `
                    -StatusLines ([ordered]@{ distro = $entry.Name; switch = $switchName })
                if (Test-BladeAnswer -Value $answer) {
                    $addressChoice = $answer
                    $bakeUseDhcp = ($addressChoice -eq "dhcp")
                    $goto = "network"
                }
            }
            "network" {
                # One field at a time, the whole blade redrawn for each, so Backspace on an
                # empty field can go to the field before it - and from the first field, to
                # the blade before this one. Fields already answered stay on screen above
                # the one being typed. VLAN is asked either way: a tagged port with DHCP
                # behind it still needs the tag.
                # @() around the if: an if expression unrolls a one-element array, and the
                # DHCP list would arrive as the string "vlan" - indexed, its first letter.
                $fields = @(if ($bakeUseDhcp) { "vlan" } else { "ip", "prefix", "gateway", "dns", "vlan" })
                $fieldAt = 0
                $answer = "ok"
                while ($fieldAt -lt $fields.Count) {
                    Show-MenuHeader -Title "Bake network" -StatusLines ([ordered]@{
                        distro     = $entry.Name
                        switch     = $switchName
                        addressing = $(if ($bakeUseDhcp) { "DHCP" } else { "static" })
                    })
                    Write-Studio -Text "  These settings are thrown away with the bake VM." -Key "muted"
                    Write-Studio -Text "  The gold keeps none of them - every VM built from it is addressed on its own card." -Key "muted"
                    Write-Host ""
                    for ($doneAt = 0; $doneAt -lt $fieldAt; $doneAt++) {
                        $doneText = switch ($fields[$doneAt]) {
                            "ip"      { "  IP address: $bakeIpAddress" }
                            "prefix"  { "  Prefix length: $bakePrefixLength" }
                            "gateway" { "  Default gateway: $(if ($bakeGateway) { $bakeGateway } else { '(none)' })" }
                            "dns"     { "  DNS servers: $(if (@($bakeDnsServers).Count -gt 0) { @($bakeDnsServers) -join ' ' } else { '(none)' })" }
                        }
                        Write-Studio -Text $doneText -Key "muted"
                    }

                    Write-BladeFooterAbove -ReserveLines 1 -AllowBack
                    $fieldAnswer = switch ($fields[$fieldAt]) {
                        "ip"      { Read-ConsoleIpAddress -Prompt "  IP address" -DefaultValue $bakeIpAddress -AllowBack }
                        "prefix"  { Read-BoundedInt -Prompt "  Prefix length" -DefaultValue $bakePrefixLength -MinValue 1 -MaxValue 32 -AllowBack }
                        "gateway" { Read-ConsoleIpAddress -Prompt "  Default gateway (blank for none)" -AllowEmpty -AllowBack }
                        "dns"     { Read-BladeText -Prompt "  DNS servers (space separated, blank for none)" -AllowBack }
                        "vlan"    { Read-BoundedInt -Prompt "  VLAN ID (0 for untagged)" -DefaultValue $bakeVlanId -MinValue 0 -MaxValue 4094 -AllowBack }
                    }
                    if ($null -eq $fieldAnswer) { $answer = $null; break }
                    if (Test-MenuBack -Value $fieldAnswer) {
                        if ($fieldAt -eq 0) { $answer = $script:MenuBackId; break }
                        $fieldAt--
                        continue
                    }
                    switch ($fields[$fieldAt]) {
                        "ip"      { $bakeIpAddress = $fieldAnswer }
                        "prefix"  { $bakePrefixLength = $fieldAnswer }
                        "gateway" { $bakeGateway = $fieldAnswer }
                        "dns" {
                            $bakeDnsServers = @()
                            foreach ($dnsEntry in @(([string]$fieldAnswer) -split "[\s,]+")) {
                                $trimmedDns = ([string]$dnsEntry).Trim()
                                if (-not [string]::IsNullOrWhiteSpace($trimmedDns)) { $bakeDnsServers += $trimmedDns }
                            }
                        }
                        "vlan"    { $bakeVlanId = $fieldAnswer }
                    }
                    $fieldAt++
                }
                $goto = "review"
            }
            "review" {
                # Review, then continue or fix one field. Typed-in addresses are the one place in
                # this blade where a single wrong character costs a whole bake - the VM boots,
                # apt cannot resolve anything, and the run only says so half an hour later. So
                # they get read back before they are used, and any one of them can be changed
                # without walking through the other four again.
                while ($true) {
                    $dnsShown = if ($bakeDnsServers.Count -gt 0) { $bakeDnsServers -join " " } else { "(none)" }
                    $gatewayShown = if ([string]::IsNullOrWhiteSpace($bakeGateway)) { "(none)" } else { $bakeGateway }
                    $vlanShown = if ($bakeVlanId -gt 0) { [string]$bakeVlanId } else { "untagged" }

                    # Settings first, then a blank line, then the way out. Continue sits under
                    # what it is confirming rather than above it, and it starts selected so the
                    # common answer is one keypress.
                    $reviewItems = @()
                    $reviewItems += [PSCustomObject]@{ Id = "mode"; Label = ("Addressing        {0}" -f $(if ($bakeUseDhcp) { "DHCP" } else { "static" })) }
                    if (-not $bakeUseDhcp) {
                        $reviewItems += [PSCustomObject]@{ Id = "ip";      Label = ("IP address        {0}" -f $bakeIpAddress) }
                        $reviewItems += [PSCustomObject]@{ Id = "prefix";  Label = ("Prefix length     /{0}" -f $bakePrefixLength) }
                        $reviewItems += [PSCustomObject]@{ Id = "gateway"; Label = ("Default gateway   {0}" -f $gatewayShown) }
                        $reviewItems += [PSCustomObject]@{ Id = "dns";     Label = ("DNS servers       {0}" -f $dnsShown) }
                    }
                    $reviewItems += [PSCustomObject]@{ Id = "vlan"; Label = ("VLAN              {0}" -f $vlanShown) }
                    $reviewItems += [PSCustomObject]@{ Id = "__gap__"; Label = ""; Separator = $true }
                    $reviewItems += [PSCustomObject]@{ Id = "__ok__"; Label = "Continue with these settings" }

                    $reviewHint = "Enter on a row to change it, or continue"
                    if (-not $bakeUseDhcp -and $bakeDnsServers.Count -eq 0) {
                        # Not a hard block - a mirror named by IP would still work - but apt
                        # resolves host names, so this is the setting that quietly kills a bake.
                        $reviewHint = "No DNS server - apt resolves by name, so the bake will almost certainly fail"
                    }

                    $answer = Show-Menu -Title "Review the bake network" -Items $reviewItems `
                        -SelectedIndex ($reviewItems.Count - 1) -AllowBack:$canBack `
                        -Heading "Bake network" -HeadingHint $reviewHint `
                        -StatusLines ([ordered]@{ distro = $entry.Name; switch = $switchName })
                    if (-not (Test-BladeAnswer -Value $answer)) { break }
                    if ($answer -eq "__ok__") {
                        if (-not $bakeUseDhcp -and [string]::IsNullOrWhiteSpace($bakeIpAddress)) {
                            # Static with no address is the one combination that cannot proceed:
                            # netplan would be handed an empty addresses list.
                            continue
                        }
                        break
                    }

                    # One field edited in place. Backspace on the empty field leaves it as it
                    # was and comes back here; Esc still cancels the whole wizard.
                    Show-MenuHeader -Title "Bake network" -StatusLines ([ordered]@{
                        distro     = $entry.Name
                        switch     = $switchName
                        addressing = $(if ($bakeUseDhcp) { "DHCP" } else { "static" })
                    })

                    $edited = "kept"
                    switch ($answer) {
                        "mode" {
                            # Keep what was typed rather than discarding it: switching back to
                            # static should not mean typing the address again. Static with no
                            # address yet asks for one now - Continue would refuse without it.
                            $bakeUseDhcp = -not $bakeUseDhcp
                            if (-not $bakeUseDhcp -and [string]::IsNullOrWhiteSpace($bakeIpAddress)) {
                                Write-BladeFooterAbove -ReserveLines 1 -AllowBack
                                $edited = Read-ConsoleIpAddress -Prompt "  IP address" -AllowBack
                                if (Test-BladeAnswer -Value $edited) { $bakeIpAddress = $edited }
                                elseif (Test-MenuBack -Value $edited) { $bakeUseDhcp = $true }
                            }
                        }
                        "ip" {
                            Write-BladeFooterAbove -ReserveLines 1 -AllowBack
                            $edited = Read-ConsoleIpAddress -Prompt "  IP address" -DefaultValue $bakeIpAddress -AllowBack
                            if (Test-BladeAnswer -Value $edited) { $bakeIpAddress = $edited }
                        }
                        "prefix" {
                            Write-BladeFooterAbove -ReserveLines 1 -AllowBack
                            $edited = Read-BoundedInt -Prompt "  Prefix length" -DefaultValue $bakePrefixLength -MinValue 1 -MaxValue 32 -AllowBack
                            if (Test-BladeAnswer -Value $edited) { $bakePrefixLength = $edited }
                        }
                        "gateway" {
                            Write-BladeFooterAbove -ReserveLines 1 -AllowBack
                            $edited = Read-ConsoleIpAddress -Prompt "  Default gateway (blank for none)" -AllowEmpty -AllowBack
                            if (Test-BladeAnswer -Value $edited) { $bakeGateway = $edited }
                        }
                        "dns" {
                            Write-BladeFooterAbove -ReserveLines 1 -AllowBack
                            $edited = Read-BladeText -Prompt "  DNS servers (space separated, blank for none)" -AllowBack
                            if (Test-BladeAnswer -Value $edited) {
                                $bakeDnsServers = @()
                                foreach ($dnsEntry in @(([string]$edited) -split "[\s,]+")) {
                                    $trimmedDns = ([string]$dnsEntry).Trim()
                                    if (-not [string]::IsNullOrWhiteSpace($trimmedDns)) { $bakeDnsServers += $trimmedDns }
                                }
                            }
                        }
                        "vlan" {
                            Write-BladeFooterAbove -ReserveLines 1 -AllowBack
                            $edited = Read-BoundedInt -Prompt "  VLAN ID (0 for untagged)" -DefaultValue $bakeVlanId -MinValue 0 -MaxValue 4094 -AllowBack
                            if (Test-BladeAnswer -Value $edited) { $bakeVlanId = $edited }
                        }
                    }
                    if ($null -eq $edited) { $answer = $null; break }
                }
                if (Test-BladeAnswer -Value $answer) {
                    $addressChoice = if ($bakeUseDhcp) { "dhcp" } else { "static" }
                    $goto = "packages"
                }
            }
            "mirror" {
                # Which mirror apt talks to. The stock cloud image points at archive.ubuntu.com
                # or deb.debian.org, and a badly routed one turns a kernel install into a long
                # wait - which is what a slow bake usually is.
                #
                # Asked for the Debian family only. Fedora and Rocky reach their mirrors
                # through metalink, which already picks by geography and keeps a list to fail
                # over to; a question whose every answer is worse than the default is not a
                # question. $bakeMirrorRegion stays "default", which Get-AptMirrorUri turns
                # into an empty URI, which leaves the apt block out entirely.
                #
                # After the features blade, because that is where CIS is chosen: the
                # benchmark wants every apt source on https and a country mirror serves http
                # only, so with CIS on there is nothing to ask - the default stays.
                $goto = "confirm"
                if (-not (Get-LinuxFamilyProfile -Family $entry.Family).OffersMirror) {
                    $bakeMirrorRegion = "default"
                    $asked = $false
                }
                elseif ($null -ne $cisChoice -and $cisChoice -ne "0") {
                    $bakeMirrorRegion = "default"
                    $asked = $false
                }
                else {
                    $mirrorItems = @([PSCustomObject]@{ Id = "default"; Label = "Default - archive.ubuntu.com / deb.debian.org" })
                    foreach ($region in @(Get-AptMirrorCatalog)) {
                        # NOT $host. That is the automatic variable holding the host object, and
                        # PowerShell resolves variables dynamically - shadowing it here would hand
                        # a string to every function called from this scope, including the one
                        # that reads $Host.UI to decide whether the console can do colour.
                        $mirrorHost = if ($entry.Distro -eq "ubuntu") { [string]$region.Ubuntu } else { [string]$region.Debian }
                        # A region with no mirror for THIS distribution is not offered: picking it
                        # would silently fall back, which looks like the setting did nothing.
                        if ([string]::IsNullOrWhiteSpace($mirrorHost)) { continue }
                        $mirrorItems += [PSCustomObject]@{ Id = $region.Code; Label = "$($region.Name)  -  $mirrorHost" }
                    }

                    # Default from the region the format locale already named - de-DE means
                    # Germany, and typing that twice is the kind of question a picker should
                    # answer itself.
                    $localeCountry = ""
                    $localeParts = $locale -split "-"
                    if ($localeParts.Count -ge 2) { $localeCountry = $localeParts[$localeParts.Count - 1].ToLowerInvariant() }
                    $mirrorDefault = [array]::IndexOf(@($mirrorItems.Id), $localeCountry)
                    if ($mirrorDefault -lt 0) { $mirrorDefault = 0 }

                    $answer = Show-Menu -Title "Which apt mirror should the bake use?" -Items $mirrorItems -SelectedIndex $mirrorDefault `
                        -SelectedId $(if ($bakeMirrorRegion -ne "default") { $bakeMirrorRegion } else { "" }) -AllowBack:$canBack `
                        -Heading "Package mirror" -HeadingHint "Pre-selected from the regional format. It is baked into the gold, so every VM inherits it" `
                        -StatusLines ([ordered]@{ distro = $entry.Name; switch = $switchName })
                    if (Test-BladeAnswer -Value $answer) { $bakeMirrorRegion = $answer }
                }
            }
            "packages" {
                Show-MenuHeader -Title "Extra packages" -StatusLines ([ordered]@{ distro = $entry.Name; switch = $switchName })
                Write-Studio -Text "  Anything every VM from this gold should already have." -Key "muted"
                Write-Studio -Text "  Space separated. Blank for none." -Key "muted"
                if (@($bakeExtraPackages).Count -gt 0) {
                    Write-Studio -Text ("  Last answer: {0}" -f (@($bakeExtraPackages) -join " ")) -Key "muted"
                }
                Write-Host ""
                Write-BladeFooterAbove -ReserveLines 1 -AllowBack
                $answer = Read-BladeText -Prompt "  Extra packages" -AllowBack
                if (Test-BladeAnswer -Value $answer) {
                    $bakeExtraPackages = @(([string]$answer) -split "[\s,]+" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                    $goto = "features"
                }
            }
            "features" {
                # Optional features, the Linux counterpart to the Windows picker. Only with a
                # bake: these are file edits, not package installs, but they need a boot to be
                # applied, so a skipped bake means a skipped feature.
                $featureItems = @()
                # What the bake installs whatever anyone ticks, shown first and locked. It is
                # the answer to "did the Hyper-V tools get in?" asked BEFORE the build rather
                # than after it, and on Ubuntu it is also where the azure kernel becomes
                # visible - the one thing that makes that gold different from the stock image.
                foreach ($package in @($entry.BakePackages)) {
                    if ([string]::IsNullOrWhiteSpace([string]$package)) { continue }
                    $featureItems += [PSCustomObject]@{
                        Id       = "baked:$package"
                        Label    = [string]$package
                        Selected = $true
                        IsLocked = $true
                        Section  = "Required"
                    }
                }
                foreach ($feature in @(Get-LinuxGoldFeatureCatalog)) {
                    if (-not [string]::IsNullOrWhiteSpace($feature.Distro) -and $feature.Distro -ne $entry.Distro) { continue }
                    if (-not [string]::IsNullOrWhiteSpace($feature.Family) -and $feature.Family -ne $entry.Family) { continue }
                    # Per-release rather than per-distribution: a feature that only exists in
                    # some of a distribution's releases names the golds it works on.
                    if (@($feature.ImageIds).Count -gt 0 -and -not (@($feature.ImageIds) -contains $entry.ImageId)) { continue }
                    $featureItems += [PSCustomObject]@{
                        Id       = $feature.Id
                        Label    = $feature.Label
                        Selected = [bool]$feature.DefaultOn
                        Section  = "Optional"
                    }
                }
                # CIS, one of three - where the bundle has this image's benchmark. The feature
                # blade is only reached with a bake, which is what the hardening needs.
                if (Test-CisLinuxBenchmark -ImageId ([string]$entry.ImageId)) {
                    $featureItems += [PSCustomObject]@{ Id = "cis:0"; Label = "Off"; Selected = ($CisLevel -eq 0); Section = "CIS Benchmark"; RadioGroup = "cis" }
                    $featureItems += [PSCustomObject]@{ Id = "cis:1"; Label = "Level 1 Server"; Selected = ($CisLevel -eq 1); Section = "CIS Benchmark"; RadioGroup = "cis" }
                    $featureItems += [PSCustomObject]@{ Id = "cis:2"; Label = "Level 2 Server  (separate volumes, 40 GB at least; no snaps, no containers)"; Selected = ($CisLevel -eq 2); Section = "CIS Benchmark"; RadioGroup = "cis" }
                }
                $goto = "mirror"
                if (@($featureItems | Where-Object { -not $_.IsLocked }).Count -eq 0) {
                    $bakeFeatures = @()
                    $cisChoice = $null
                    $asked = $false
                }
                else {
                    if ($null -ne $featureAnswer) {
                        foreach ($featureItem in $featureItems) {
                            if (-not $featureItem.IsLocked) { $featureItem.Selected = (@($featureAnswer) -contains $featureItem.Id) }
                        }
                    }
                    $answer = Show-MultiSelectMenu -Title "Optional features" -Items $featureItems -AllowEmpty `
                        -Heading "Features" -HeadingHint "Baked into the gold, not per VM - Required is installed whatever is ticked" `
                        -AllowBack:$canBack `
                        -StatusLines ([ordered]@{ distro = $entry.Name; language = $language })
                    if (Test-BladeAnswer -Value $answer) {
                        $featureAnswer = $answer
                        $bakeFeatures = @($answer | Where-Object { "$_" -notmatch "^cis:" })
                        $cisChoice = "0"
                        foreach ($picked in @($answer)) { if ("$picked" -match "^cis:(\d)$") { $cisChoice = $Matches[1] } }
                    }
                }
            }
            "confirm" {
                # A skipped bake leaves nothing for the bake questions to have set.
                if ($switchName -eq "__skip__") {
                    $bakeExtraPackages = @()
                    $bakeFeatures = @()
                }
                $outputDirectory = $CurrentOutputDirectory
                if ([string]::IsNullOrWhiteSpace($outputDirectory)) {
                    $outputDirectory = Join-Path -Path $PSScriptRoot -ChildPath "golds"
                }
                # Worked out once: the summary shows it and the config carries it, and two
                # Join-Path calls for one path is one of them waiting to disagree with the other.
                $cacheDirectory = Join-Path -Path $PSScriptRoot -ChildPath "media"

                # Final confirmation, the same shape the Windows path uses: every setting rendered
                # above a Continue/Cancel menu, so the last thing before a build that downloads
                # hundreds of megabytes and boots a VM is a chance to read it back.
                $renderLinuxSummary = {
                    Write-Studio -Text "  Image" -Key "fg"
                    Write-FastfetchInfoRow -Label "distribution" -Value $entry.Name -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "target"       -Value $targetId -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "gold name"    -Value ("{0}-<sha256>.vhdx" -f (Get-GoldTargetPrefix -Target $targetId)) -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "source"       -Value $entry.Url -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "image cache"  -Value $cacheDirectory -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "output"       -Value $(if ($targetId -eq "AzureLocal") { Join-Path -Path $outputDirectory -ChildPath "azl" } else { $outputDirectory }) -LabelWidth 24 -IndentWidth 2
                    Write-Host ""

                    Write-Studio -Text "  Region" -Key "fg"
                    Write-FastfetchInfoRow -Label "language (LANG)" -Value (Get-LinuxLocaleName -LocaleTag $language) -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "format (LC_*)"   -Value (Get-LinuxLocaleName -LocaleTag $locale) -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "keyboard"        -Value (Get-LinuxKeymap -LocaleTag $keyboard) -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "time zone"       -Value $timeZone -LabelWidth 24 -IndentWidth 2
                    Write-Host ""

                    Write-Studio -Text "  Disk" -Key "fg"
                    $cisRaisesDisk = ($cisChoice -eq "2" -and $switchName -ne "__skip__" -and [int]$diskGB -lt 40)
                    Write-FastfetchInfoRow -Label "gold size" -Value $(if ($cisRaisesDisk) { "40 GB  (raised from $diskGB GB - CIS Level 2 puts /var, /home and the logs on volumes of their own)" } else { "$diskGB GB" }) -LabelWidth 24 -IndentWidth 2
                    Write-FastfetchInfoRow -Label "vhdx type" -Value $vhdType -LabelWidth 24 -IndentWidth 2
                    Write-Host ""

                    Write-Studio -Text "  Bake" -Key "fg"
                    if ([string]::IsNullOrWhiteSpace($switchName) -or $switchName -eq "__skip__") {
                        Write-FastfetchInfoRow -Label "bake boot" -Value "Skipped - stock kernel, no hyperv-daemons" -LabelWidth 24 -IndentWidth 2
                    }
                    else {
                        Write-FastfetchInfoRow -Label "switch"   -Value $switchName -LabelWidth 24 -IndentWidth 2
                        if ($bakeUseDhcp) {
                            Write-FastfetchInfoRow -Label "addressing" -Value "DHCP" -LabelWidth 24 -IndentWidth 2
                        }
                        else {
                            Write-FastfetchInfoRow -Label "addressing" -Value "$bakeIpAddress/$bakePrefixLength" -LabelWidth 24 -IndentWidth 2
                            Write-FastfetchInfoRow -Label "gateway" -Value $(if ([string]::IsNullOrWhiteSpace($bakeGateway)) { "(none)" } else { $bakeGateway }) -LabelWidth 24 -IndentWidth 2
                            Write-FastfetchInfoRow -Label "dns" -Value $(if (@($bakeDnsServers).Count -gt 0) { @($bakeDnsServers) -join " " } else { "(none)" }) -LabelWidth 24 -IndentWidth 2
                        }
                        Write-FastfetchInfoRow -Label "vlan" -Value $(if ($bakeVlanId -gt 0) { [string]$bakeVlanId } else { "untagged" }) -LabelWidth 24 -IndentWidth 2

                        # Only where it was asked. A row reading "distribution default" beside a
                        # Fedora gold invites the question of where the setting is, and the answer
                        # is that there is no setting - metalink picked the mirror.
                        if ((Get-LinuxFamilyProfile -Family $entry.Family).OffersMirror) {
                            $mirrorShown = Get-AptMirrorUri -Entry $entry -RegionCode $bakeMirrorRegion
                            if ([string]::IsNullOrWhiteSpace($mirrorShown)) { $mirrorShown = "distribution default" }
                            Write-FastfetchInfoRow -Label "apt mirror" -Value $mirrorShown -LabelWidth 24 -IndentWidth 2
                        }

                        Write-FastfetchInfoRow -Label "installs" -Value (@($entry.BakePackages) -join ", ") -LabelWidth 24 -IndentWidth 2
                        $languagePackShown = Get-LinuxLanguagePack -Entry $entry -LanguageTag $language
                        if (-not [string]::IsNullOrWhiteSpace($languagePackShown)) {
                            Write-FastfetchInfoRow -Label "language pack" -Value $languagePackShown -LabelWidth 24 -IndentWidth 2
                        }
                        if (@($bakeExtraPackages).Count -gt 0) {
                            Write-FastfetchInfoRow -Label "extra packages" -Value (@($bakeExtraPackages) -join ", ") -LabelWidth 24 -IndentWidth 2
                        }
                        Write-FastfetchInfoRow -Label "apply updates" -Value "Yes - full package upgrade" -LabelWidth 24 -IndentWidth 2
                        if ($null -ne $cisChoice -and $cisChoice -ne "0") {
                            Write-FastfetchInfoRow -Label "cis benchmark" -Value "Level $cisChoice Server" -LabelWidth 24 -IndentWidth 2
                        }
                        $featureShown = "none"
                        if (@($bakeFeatures).Count -gt 0) {
                            $featureLabels = @()
                            foreach ($feature in @(Get-LinuxGoldFeatureCatalog)) {
                                if (@($bakeFeatures) -contains $feature.Id) { $featureLabels += $feature.Id }
                            }
                            $featureShown = $featureLabels -join ", "
                        }
                        Write-FastfetchInfoRow -Label "features" -Value $featureShown -LabelWidth 24 -IndentWidth 2
                    }
                    Write-Host ""
                    Write-Studio -Text ("  " + ("-" * 62)) -Key "muted"
                    Write-Host ""
                }

                $confirmItems = @(
                    [PSCustomObject]@{ Id = "continue"; Label = "Continue - start the build" }
                    [PSCustomObject]@{ Id = "cancel";   Label = "Cancel" }
                )
                $answer = Show-Menu -Title "Confirm build settings" -Subtitle "Review everything below" `
                    -Items $confirmItems -SelectedIndex 0 -PreItems $renderLinuxSummary -AllowBack:$canBack
                if ($answer -eq "cancel") { return $null }
                if (Test-BladeAnswer -Value $answer) { $goto = "done" }
            }
        }

        if (-not $asked) { $step = $goto; continue }
        if ($null -eq $answer) { return $null }
        if (Test-MenuBack -Value $answer) {
            # Off the first blade: the caller's own first blade gets it.
            if ($history.Count -eq 0) { return $script:MenuBackId }
            $step = $history.Pop()
            continue
        }
        $history.Push($step)
        $step = $goto
        if ($step -eq "done") { break }
    }

    return [PSCustomObject]@{
        OsFamily        = "Linux"
        Entry           = $entry
        Target          = $targetId
        Language        = $language
        Locale          = $locale
        KeyboardLayout  = $keyboard
        TimeZone        = $timeZone
        # CIS Level 2: 40 GB at least, as the review screen said.
        DiskSizeGB      = $(if ($cisChoice -eq "2" -and $switchName -ne "__skip__" -and [int]$diskGB -lt 40) { 40 } else { $diskGB })
        VhdType         = $vhdType
        OutputDirectory = $outputDirectory
        CacheDirectory  = $cacheDirectory
        BakeSwitchName  = $(if ($switchName -eq "__skip__") { "" } else { $switchName })
        BakeApplyUpdates = $applyUpdates
        BakeExtraPackages = $bakeExtraPackages
        BakeUseDhcp      = $bakeUseDhcp
        BakeIpAddress    = $bakeIpAddress
        BakePrefixLength = $bakePrefixLength
        BakeGateway      = $bakeGateway
        BakeDnsServers   = $bakeDnsServers
        BakeVlanId       = $bakeVlanId
        BakeMirrorRegion = $bakeMirrorRegion
        BakeFeatures     = $bakeFeatures
        CisLevel         = $(if ($null -ne $cisChoice -and $switchName -ne "__skip__") { [int]$cisChoice } else { 0 })
    }
}

function Invoke-LinuxGoldRun {
    # The whole Linux path, from a finished configuration to a gold on disk. Kept apart
    # from the Windows body rather than threaded through it: the two share the output
    # directory and nothing else.
    param([Parameter(Mandatory = $true)][object]$Config)

    $entry = $Config.Entry

    $target = [string]$Config.Target
    if ([string]::IsNullOrWhiteSpace($target)) { $target = "HyperV" }
    $goldName = Get-LinuxGoldName -Target $target

    # One fact per line, the same shape the Windows path logs.
    Write-Log "$($entry.Name) -> '$goldName'" -Tag "Info"
    Write-Log "Target: $(if ($target -eq 'AzureLocal') { 'Azure Local' } else { 'Hyper-V' })" -Tag "Info"
    Write-Log "Language: $($Config.Language)" -Tag "Info"
    Write-Log "Locale: $($Config.Locale)" -Tag "Info"
    Write-Log "Keymap: $(Get-LinuxKeymap -LocaleTag $Config.KeyboardLayout)" -Tag "Info"
    Write-Log "Time zone: $($Config.TimeZone)" -Tag "Info"
    $diskType = if ($Config.VhdType) { $Config.VhdType } else { "Fixed" }
    Write-Log ("Disk: {0} GB {1}" -f $Config.DiskSizeGB, $diskType) -Tag "Info"
    Write-Log ("Output: {0}" -f (Get-GoldTargetDirectory -OutputDirectory $Config.OutputDirectory -Target $target)) -Tag "Info"

    foreach ($command in @("Convert-VHD", "Resize-VHD")) {
        if (-not (Get-Command -Name $command -ErrorAction SilentlyContinue)) {
            Write-Log "'$command' is not available - the Hyper-V PowerShell module is required to build a gold" -Tag "Error"
            return $false
        }
    }
    # Before the download, not at the bake boot after it.
    if (-not [string]::IsNullOrWhiteSpace([string]$Config.BakeSwitchName)) {
        if (-not (Test-BakeVmMemory -Bytes $script:BakeVmMemoryLinux)) { return $false }
    }

    # CIS: only with a bake, and only where the bundle has this image's benchmark.
    $goldCisLevel = 0
    if ([int]$Config.CisLevel -gt 0) {
        if ([string]::IsNullOrWhiteSpace([string]$Config.BakeSwitchName)) {
            Write-Log "CIS Level $([int]$Config.CisLevel) not applied: it needs the bake" -Tag "Warn"
        }
        elseif (-not (Test-CisLinuxBenchmark -ImageId ([string]$entry.ImageId))) {
            Write-Log "No CIS benchmark for '$($entry.ImageId)' - this gold is baked without" -Tag "Warn"
        }
        else {
            $goldCisLevel = [int]$Config.CisLevel
            try { $null = Get-CisSite }
            catch {
                Write-Log "CIS: $($_.Exception.Message)" -Tag "Error"
                return $false
            }
            Write-Log "CIS Benchmark: Level $goldCisLevel Server" -Tag "Info"
            # A country mirror serves http only, and the benchmark wants every apt source on
            # https - the two cannot both be had.
            if (-not [string]::IsNullOrWhiteSpace((Get-AptMirrorUri -Entry $entry -RegionCode ([string]$Config.BakeMirrorRegion)))) {
                Write-Log "CIS needs https apt sources and a country mirror serves http only - this gold keeps the distribution's default mirror" -Tag "Warn"
                $Config.BakeMirrorRegion = "default"
            }
        }
    }

    try {
        $imagePath = Get-CachedLinuxImage -Entry $entry -CacheDirectory $Config.CacheDirectory
    }
    catch {
        Write-Log "Could not obtain the cloud image: $($_.Exception.Message)" -Tag "Error"
        return $false
    }

    try {
        $checksum = (Get-FileHash -LiteralPath $imagePath -Algorithm $entry.Algorithm).Hash.ToLowerInvariant()
        # Level 2: the root is 12 GB on the first boot and stays that; the host grows the
        # disk afterwards and the rest becomes /home, /var, /var/tmp, /var/log and
        # /var/log/audit. 40 GB at least. An image larger than the root (Oracle's template,
        # whose root is an LV filling it) keeps its size and gets the volumes on top.
        $firstDiskGB = [int]$Config.DiskSizeGB
        if ($goldCisLevel -ge 2) { $firstDiskGB = 12 }

        $vhdxPath = New-LinuxGoldImage -Entry $entry -ImagePath $imagePath `
            -OutputDirectory (Get-GoldTargetDirectory -OutputDirectory $Config.OutputDirectory -Target $target) -DiskSizeGB $firstDiskGB `
            -VhdType $(if ($Config.VhdType) { [string]$Config.VhdType } else { "Fixed" }) -GoldName $goldName
    }
    catch {
        Write-Log "Failed to build the gold: $($_.Exception.Message)" -Tag "Error"
        return $false
    }

    # Named and described once the disk is final - after the bake, which is what
    # changes it. A bake that fails leaves the working disk with no sidecar, which
    # Build-Vms.ps1 never offers as a gold.
    $complete = {
        param([string]$Kernel, [bool]$Baked)
        $manifest = New-LinuxGoldManifest -Entry $entry -Language $Config.Language -Locale $Config.Locale `
            -KeyboardLayout $Config.KeyboardLayout -TimeZone $Config.TimeZone -Kernel $Kernel -SourceChecksum $checksum `
            -UpdatesApplied ($Baked -and [bool]$Config.BakeApplyUpdates) -Features @($Config.BakeFeatures | Where-Object { $_ })
        $cis = $script:LastBakeCis
        if ($Baked -and $null -ne $cis) {
            $manifest["cis"] = [ordered]@{ benchmarkId = $cis.BenchmarkId; level = $cis.Level }
            # The benchmark sets a bootloader password; normal boots do not ask for it,
            # editing a boot entry does. One per gold, the same on every VM from it.
            if (-not [string]::IsNullOrWhiteSpace($cis.GrubPassword)) { $manifest["cis"]["grubPassword"] = $cis.GrubPassword }
        }
        $goldPath = Complete-GoldImage -WorkingPath $vhdxPath -Target $target -Manifest $manifest `
            -Generation ([int]$entry.Generation)
        if ([string]::IsNullOrWhiteSpace($goldPath)) { return $false }
        if ($Baked -and $null -ne $cis) {
            [System.IO.File]::WriteAllText("$goldPath.cis.json", $cis.Report, (New-Object System.Text.UTF8Encoding($false)))
            if (-not [string]::IsNullOrWhiteSpace($cis.GrubPassword)) {
                Write-Log "GRUB password of this gold is in its sidecar (cis.grubPassword)" -Tag "Info"
            }
        }
        return $true
    }

    if ([string]::IsNullOrWhiteSpace([string]$Config.BakeSwitchName)) {
        # Said plainly rather than left for a puzzled reader: without the bake the gold
        # still carries the distribution's stock kernel and no Hyper-V integration
        # daemons, so no heartbeat, no shutdown integration and no KVP from its VMs.
        Write-Log "Bake skipped - this gold keeps the stock kernel and has no hyperv-daemons" -Tag "Warn"
        return (& $complete "" $false)
    }

    # Ubuntu keeps translations out of the packages and in language-pack-<lang>, and its
    # cloud image ships none of them - so a gold asked for a language other than English
    # would set LANG and still speak English. Debian ships translations inside the
    # packages themselves and needs nothing extra. The bake is where this belongs: it is
    # the one boot with a network.
    $bakePackages = @($Config.BakeExtraPackages)
    $languagePack = Get-LinuxLanguagePack -Entry $entry -LanguageTag ([string]$Config.Language)
    if (-not [string]::IsNullOrWhiteSpace($languagePack)) {
        Write-Log "Adding $languagePack for $($Config.Language)" -Tag "Info"
        $bakePackages += $languagePack
    }
    # The format locale as well, on the family where a locale only exists as a
    # package. An en-US gold with de-DE formats needs glibc-langpack-de, or localectl
    # refuses the LC_* lines - and on openSUSE glibc-locale, for the same reason.
    # Ubuntu's language-pack is translations, not locale data, so a format locale
    # there needs only locale-gen, which the bake runs anyway.
    if ($entry.Family -in @("rhel", "suse")) {
        $formatPack = Get-LinuxLanguagePack -Entry $entry -LanguageTag ([string]$Config.Locale)
        if (-not [string]::IsNullOrWhiteSpace($formatPack) -and $bakePackages -notcontains $formatPack) {
            Write-Log "Adding $formatPack for the $($Config.Locale) formats" -Tag "Info"
            $bakePackages += $formatPack
        }
    }

    $cisGrowToGB = 0
    if ($goldCisLevel -ge 2) {
        $imageGB = [int][math]::Ceiling((Get-VHD -Path $vhdxPath -ErrorAction Stop).Size / 1GB)
        $cisGrowToGB = [math]::Max([int]$Config.DiskSizeGB, 40)
        if ($imageGB -gt 12) { $cisGrowToGB = [math]::Max($cisGrowToGB, $imageGB + 28) }
    }

    $script:LastBakeKernel = ""
    $script:LastBakeCis = $null
    $baked = Invoke-LinuxBakeBoot -Entry $entry -VhdxPath $vhdxPath -SwitchName ([string]$Config.BakeSwitchName) `
        -Config $Config -ApplyUpdates ([bool]$Config.BakeApplyUpdates) -ExtraPackages $bakePackages `
        -CisLevel $goldCisLevel -CisGrowToGB $cisGrowToGB
    if (-not $baked) {
        Write-Log "'$vhdxPath' was built but the bake did not finish - left unnamed and without a sidecar, so Build-Vms.ps1 will not use it" -Tag "Error"
        return $false
    }

    return (& $complete ([string]$script:LastBakeKernel) $true)
}

# ---------------------------[ Disk Helpers ]---------------------------
function New-ImageVhdx {
    param(
        [string]$VhdPath,
        [int64]$SizeBytes,
        [string]$VhdType
    )

    if (Test-Path -Path $VhdPath) {
        Write-Log "Removing existing file '$VhdPath'" -Tag "Run"
        Remove-Item -Path $VhdPath -Force
    }

    Write-Log "$VhdType VHDX ($("{0:N2}" -f ($SizeBytes / 1GB)) GB)" -Tag "Run"

    if ($VhdType -eq "Dynamic") {
        New-VHD -Path $VhdPath -SizeBytes $SizeBytes -Dynamic | Out-Null
    }
    else {
        New-VHD -Path $VhdPath -SizeBytes $SizeBytes -Fixed | Out-Null
    }
}

function Add-FreeDriveLetter {
    # A fixed letter is taken on some host sooner or later - S: was, on an S2D node, and
    # bcdboot then wrote to whatever volume did hold it. Asked letter by letter, because
    # a letter can be reserved without showing up as a drive.
    param($Partition)

    $used = [IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name.Substring(0, 1).ToUpperInvariant() }
    foreach ($letter in [char[]](90..68) | Where-Object { $used -notcontains [string]$_ }) {
        try {
            # -ErrorAction Stop spelled out: the storage cmdlets do not inherit the caller's preference
            $Partition | Set-Partition -NewDriveLetter $letter -ErrorAction Stop
            return "${letter}:"
        }
        catch {
            Write-Log "Drive letter ${letter}: refused: $($_.Exception.Message)" -Tag "Debug"
        }
    }

    throw "No free drive letter on this host for the mounted VHDX"
}

# Where the VHDX being built is mounted, set by Initialize-VhdxLayout: "X:" each.
$script:ImageSystemVolume = ""
$script:ImageOsDrive = ""

function Initialize-VhdxLayout {
    param(
        [string]$VhdPath,
        # The Windows partition's exact size, when the gold was asked for by the size of
        # C:. 0: Windows takes what the disk has left after the recovery partition.
        [int64]$WindowsBytes = 0
    )

    Write-Log "Mounting and partitioning" -Tag "Run"

    $mountedDisk = Mount-VHD -Path $VhdPath -Passthru | Get-Disk
    Initialize-Disk -Number $mountedDisk.Number -PartitionStyle GPT

    $efiPartition = New-Partition -DiskNumber $mountedDisk.Number -Size 200MB `
        -GptType "{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}"
    Format-Volume -Partition $efiPartition -FileSystem FAT32 `
        -NewFileSystemLabel "System" -Confirm:$false | Out-Null
    $script:ImageSystemVolume = Add-FreeDriveLetter -Partition $efiPartition

    Write-Log "Creating Microsoft Reserved (MSR) partition" -Tag "Debug"
    New-Partition -DiskNumber $mountedDisk.Number -Size 128MB `
        -GptType "{e3c9e316-0b5c-4db8-817d-f92df00215ae}" | Out-Null

    # Windows takes everything but the recovery partition's share, which goes behind it -
    # the order Microsoft lays a disk out in, so that C: can be grown later by moving one
    # small partition instead of none being possible.
    $osBytes = [int64]([math]::Floor(((Get-Disk -Number $mountedDisk.Number).LargestFreeExtent - $script:RecoveryPartitionBytes) / 1MB)) * 1MB
    if ($WindowsBytes -gt 0) { $osBytes = $WindowsBytes }
    $osPartition = New-Partition -DiskNumber $mountedDisk.Number -Size $osBytes
    Format-Volume -Partition $osPartition -FileSystem NTFS `
        -NewFileSystemLabel "Windows" -Confirm:$false | Out-Null
    $script:ImageOsDrive = Add-FreeDriveLetter -Partition $osPartition

    Write-Log "Creating the recovery partition ($([math]::Round($script:RecoveryPartitionBytes / 1GB)) GB)" -Tag "Debug"
    $recoveryPartition = New-Partition -DiskNumber $mountedDisk.Number -UseMaximumSize -GptType $script:RecoveryPartitionGptType
    Format-Volume -Partition $recoveryPartition -FileSystem NTFS `
        -NewFileSystemLabel "Recovery" -Confirm:$false | Out-Null
    # Required partition, no drive letter - what marks it as the recovery partition to
    # Disk Management and keeps a letter off it in every VM. The storage cmdlets set
    # only the second half, so diskpart does both.
    $attributes = @("select disk $($mountedDisk.Number)", "select partition $($recoveryPartition.PartitionNumber)", "gpt attributes=0x8000000000000001") | diskpart.exe
    if ($LASTEXITCODE -ne 0) {
        throw "diskpart could not set the recovery partition's attributes (exit $LASTEXITCODE): $(($attributes | Out-String).Trim())"
    }

    Write-Log "EFI partition on $($script:ImageSystemVolume), MSR partition, OS partition on $($script:ImageOsDrive), recovery partition behind it" -Tag "Debug"
}

# The recovery partition, behind Windows. WinRE is some 700 MB by now, and its updates (the
# Safe OS ones) want free space beside it - a partition they do not fit in fails them
# (KB5034441). 2 GB leaves room for years of those.
$script:RecoveryPartitionBytes = 2GB
$script:RecoveryPartitionGptType = "{de94bba4-06d1-4d40-a16a-bfd50179d6ac}"

function Install-WindowsRecoveryEnvironment {
    <#
        WinRE out of the applied image onto the recovery partition, as Microsoft's own
        deployment scripts do it. Left on C: it is gone exactly when it is needed - with a
        BitLocker lockout or a damaged volume - and its servicing updates expect a
        partition of their own.

        The partition has no drive letter and gets none: it is reached through a folder
        for as long as this takes. reagentc then records where the image is, in the
        image's own ReAgent.xml (/Target), so the gold's first boot finds it there.
    #>
    param(
        [string]$VhdPath,
        [string]$OsRoot = "$($script:ImageOsDrive)\Windows"
    )

    $source = Join-Path -Path $OsRoot -ChildPath "System32\Recovery\Winre.wim"
    if (-not (Test-Path -LiteralPath $source)) {
        throw "The image has no Winre.wim at '$source' - there is no recovery environment to put on the recovery partition"
    }

    $disk = Get-VHD -Path $VhdPath -ErrorAction Stop
    $partition = Get-Partition -DiskNumber $disk.DiskNumber | Where-Object { $_.GptType -eq $script:RecoveryPartitionGptType } | Select-Object -First 1
    if ($null -eq $partition) { throw "No recovery partition on '$VhdPath'" }

    Write-Log "Moving WinRE onto the recovery partition" -Tag "Run"
    $accessPath = Join-Path -Path $env:TEMP -ChildPath ("hv-recovery-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
    New-Item -ItemType Directory -Path $accessPath -Force | Out-Null
    $attached = $false
    try {
        $partition | Add-PartitionAccessPath -AccessPath $accessPath -ErrorAction Stop
        $attached = $true
        $target = Join-Path -Path $accessPath -ChildPath "Recovery\WindowsRE"
        New-Item -ItemType Directory -Path $target -Force | Out-Null
        Copy-Item -LiteralPath $source -Destination (Join-Path -Path $target -ChildPath "Winre.wim") -Force -ErrorAction Stop

        # The host's reagentc first, the image's own second - the same two copies, in
        # the same order and for the same reason, as Set-BootFiles and bcdboot: a host
        # with App Control refuses to run a program off a mounted image.
        $registered = $false
        foreach ($candidate in @(
                [pscustomobject]@{ Name = "host"; Path = (Join-Path -Path $env:SystemRoot -ChildPath "System32\reagentc.exe") },
                [pscustomobject]@{ Name = "image"; Path = (Join-Path -Path $OsRoot -ChildPath "System32\reagentc.exe") })) {
            if (-not (Test-Path -LiteralPath $candidate.Path)) { continue }
            # Under "Stop", Windows PowerShell turns reagentc's first stderr line into a
            # terminating error, and the other copy never gets its turn (seen on a Server
            # 2022 host older than its ISO: "Windows RE is already enabled").
            $output = & { $ErrorActionPreference = "Continue"; & $candidate.Path /Setreimage /Path $target /Target $OsRoot 2>&1 }
            if ($LASTEXITCODE -eq 0) {
                Write-Log "WinRE registered on the recovery partition ($($candidate.Name) reagentc)" -Tag "Ok"
                $registered = $true
                break
            }
            Write-Log "The $($candidate.Name) reagentc failed (exit $LASTEXITCODE): $(($output | Out-String).Trim())" -Tag "Warn"
        }
        if (-not $registered) {
            # Fallback only. A Server 2022 reagentc run from a full Windows answers for the
            # host's own WinRE whatever /Target says ("already enabled", exit 183), so the
            # image cannot be told where its WinRE is. Windows can find that out itself: it
            # enables WinRE during specialize from the Winre.wim still in System32\Recovery.
            # The copy made above goes, so that it finds the partition empty.
            Remove-Item -LiteralPath (Join-Path -Path $accessPath -ChildPath "Recovery") -Recurse -Force -ErrorAction SilentlyContinue
            Write-Log "reagentc could not register WinRE from this host - left to Windows, which enables it at first boot" -Tag "Warn"
        }
    }
    finally {
        if ($attached) { $partition | Remove-PartitionAccessPath -AccessPath $accessPath -ErrorAction SilentlyContinue }
        Remove-Item -LiteralPath $accessPath -Force -ErrorAction SilentlyContinue
    }
}

function Install-WindowsImageToVhdx {
    param(
        [string]$WimPath,
        [int]$ImageIndex
    )

    Write-Log "Applying image index $ImageIndex" -Tag "Run"
    Expand-WindowsImage -ImagePath $WimPath -Index $ImageIndex -ApplyPath "$($script:ImageOsDrive)\" | Out-Null
}

function Set-TempBootUnattend {
    param([string]$Content)

    $pantherPath = "$($script:ImageOsDrive)\Windows\Panther"
    $unattendPath = Join-Path -Path $pantherPath -ChildPath "unattend.xml"

    if (-not (Test-Path -Path $pantherPath)) {
        New-Item -ItemType Directory -Path $pantherPath -Force | Out-Null
    }

    Write-Log "Boot unattend -> '$unattendPath'" -Tag "Debug"
    Write-Utf8NoBomFile -Path $unattendPath -Content $Content
}

function Set-HyperVDeployUnattend {
    param([string]$Content)

    $deployPath = "$($script:ImageOsDrive)\Windows\Deploy\unattend.xml"
    Write-Log "Deploy unattend -> '$deployPath'" -Tag "Run"
    Write-Utf8NoBomFile -Path $deployPath -Content $Content
}

function Get-BcdBootFailureReason {
    # bcdboot that never ran prints nothing, so the exit code is the only evidence there
    # is. 0xC0E90002 is STATUS_SYSTEM_INTEGRITY_POLICY_VIOLATION: the kernel refused to
    # launch the binary. Here that means a code integrity policy (WDAC, Smart App
    # Control) blocked the copy of bcdboot.exe living inside the mounted image.
    param([int]$ExitCode)

    if ($ExitCode -eq -1058471934) {
        return " / 0xC0E90002 STATUS_SYSTEM_INTEGRITY_POLICY_VIOLATION - a code integrity policy on this host blocked the executable"
    }

    return ""
}

function Invoke-BcdBoot {
    # Returns the exit code and the output rather than throwing, so the caller can try
    # the other copy of the tool before it gives up on the disk.
    param(
        [string]$BcdBootPath,
        [string]$OsRoot,
        [string]$SystemVolume
    )

    Write-Log "$BcdBootPath $OsRoot /s $SystemVolume /f UEFI" -Tag "Debug"
    $output = & $BcdBootPath $OsRoot /s $SystemVolume /f UEFI 2>&1
    return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
}

function Set-BootFiles {
    # Two copies of bcdboot can do this job: the host's, and the one inside the image
    # that was just applied. The host's goes first, because a code integrity policy on
    # the host refuses to execute a binary that lives on a mounted VHDX - the kernel
    # stops it before its first instruction, so it prints nothing at all and returns
    # 0xC0E90002. The image's copy is still the better tool when the image is newer
    # than the host, so it is tried second rather than dropped.
    param(
        [string]$OsRoot = "$($script:ImageOsDrive)\Windows",
        [string]$SystemVolume = $script:ImageSystemVolume
    )

    Write-Log "Writing UEFI boot files" -Tag "Run"

    $candidates = @(
        [pscustomobject]@{ Name = "host"; Path = (Join-Path -Path $env:SystemRoot -ChildPath "System32\bcdboot.exe") },
        [pscustomobject]@{ Name = "image"; Path = (Join-Path -Path $OsRoot -ChildPath "System32\bcdboot.exe") }
    )

    $lastResult = $null
    foreach ($candidate in $candidates) {
        if (-not (Test-Path -LiteralPath $candidate.Path)) {
            Write-Log "No $($candidate.Name) bcdboot at '$($candidate.Path)'" -Tag "Debug"
            continue
        }

        $lastResult = Invoke-BcdBoot -BcdBootPath $candidate.Path -OsRoot $OsRoot -SystemVolume $SystemVolume
        if ($lastResult.ExitCode -eq 0) {
            Write-Log "Boot files written ($($candidate.Name) bcdboot)" -Tag "Ok"
            break
        }

        $reason = Get-BcdBootFailureReason -ExitCode $lastResult.ExitCode
        $detail = ($lastResult.Output | Out-String).Trim()
        if ([string]::IsNullOrWhiteSpace($detail)) { $detail = "no output" }
        Write-Log "The $($candidate.Name) bcdboot failed (exit $($lastResult.ExitCode)$reason): $detail" -Tag "Warn"
    }

    # Judged on what is actually on the EFI partition, not on an exit code. A gold that
    # leaves here without a loader boots to the Hyper-V UEFI summary and nothing else,
    # and it is cheaper to lose the build than to find that out from a VM.
    $loaderPath = "$SystemVolume\EFI\Microsoft\Boot\bootmgfw.efi"
    if (-not (Test-Path -LiteralPath $loaderPath)) {
        $why = if ($null -eq $lastResult) {
            "no bcdboot.exe was found to run"
        }
        else {
            "last exit $($lastResult.ExitCode)$(Get-BcdBootFailureReason -ExitCode $lastResult.ExitCode)"
        }
        throw "No boot loader at '$loaderPath' after bcdboot - $why. The disk would not boot."
    }

    Write-Log "Boot loader present at '$loaderPath'" -Tag "Debug"
}

function Invoke-DismRaw {
    # Every dism.exe call goes through here, including the ones whose output is the
    # point. Returns the exit code and the output instead of throwing, so a caller that
    # asks the image a question can read the answer.
    #
    # Retries exit 87 once or twice, and only that. Two DISM sessions against the same
    # offline image in quick succession can collide: the first still has the image's
    # registry hives mapped ("Hive already mounted at HKLM\{guid}W:/Windows/..."), the
    # second cannot get write access to them, and the provider reports error 5, access
    # denied - which dism.exe surfaces to the caller as 87. Nothing was applied when
    # that happens, so trying again after the first session lets go is safe.
    #
    # 87 is also plain "invalid parameter", which no amount of waiting fixes. The cost
    # of not telling them apart is a few wasted seconds on a call that was wrong anyway.
    param(
        [string[]]$Arguments,
        [int]$MaxAttempts = 3,
        [int]$RetryDelaySeconds = 10
    )

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        Write-Log "dism.exe $($Arguments -join ' ')" -Tag "Debug"
        $output = & dism.exe @Arguments 2>&1
        $exitCode = $LASTEXITCODE

        if ($exitCode -eq 0 -or $exitCode -ne 87 -or $attempt -eq $MaxAttempts) {
            return [pscustomobject]@{ ExitCode = $exitCode; Output = $output }
        }

        Write-Log "dism.exe exit 87 - the image's hives may still be held by the previous session; retrying in $RetryDelaySeconds s ($attempt of $($MaxAttempts - 1))" -Tag "Warn"
        Start-Sleep -Seconds $RetryDelaySeconds
    }
}

function Invoke-Dism {
    # For the calls that only have to succeed.
    param([string[]]$Arguments)

    $result = Invoke-DismRaw -Arguments $Arguments
    if ($result.ExitCode -ne 0) {
        throw "dism.exe failed (exit $($result.ExitCode)): $($result.Output)"
    }
}

function Dismount-ImageHive {
    param([string]$HiveRoot)

    [gc]::Collect()
    [gc]::WaitForPendingFinalizers()
    & reg.exe unload $HiveRoot | Out-Null
}

function Get-VirtualEditionTarget {
    # What DISM would let this image become, filtered down to the one edition the
    # build spec asks for. Every SKU here goes by more than one name - the registry
    # calls multi-session ServerRdsh where DISM says EnterpriseMultiSession, and
    # Azure Edition surfaces as ServerTurbine - so match the family and hand back
    # the string DISM printed, because that is what /Set-Edition has to be given.
    #
    # Returns $null when the image cannot become the target. That is an answer, not
    # a failure: an image whose edition packs were never staged simply has no path
    # there, and the caller decides what to do about it.
    param(
        [string]$OsRoot,
        [string]$EditionUpgrade
    )

    Write-Log "Checking via DISM which editions the image can become" -Tag "Get"
    $result = Invoke-DismRaw -Arguments @("/Image:$OsRoot", "/Get-TargetEditions")
    if ($result.ExitCode -ne 0) {
        throw "dism.exe /Get-TargetEditions failed (exit $($result.ExitCode)): $($result.Output)"
    }

    $pattern = [string]$script:VirtualEditionCatalog[$EditionUpgrade].TargetPattern
    # No log line for the hit itself - every caller reports the answer with its own
    # context (index, or the reason a build stopped), and two lines saying the same
    # thing four seconds apart read like a stutter.
    foreach ($line in $result.Output) {
        if ("$line" -match $pattern) {
            return $Matches[1]
        }
    }
    return $null
}

function Get-TargetEditionSummary {
    # Just the edition ids, for the message that says why a build stopped. A list of
    # what the image CAN become is the only useful thing to print next to what it
    # cannot.
    param([string]$OsRoot)

    $result = Invoke-DismRaw -Arguments @("/Image:$OsRoot", "/Get-TargetEditions")
    $editions = @()
    foreach ($line in $result.Output) {
        if ("$line" -match "Target Edition\s*:\s*(\S+)") {
            $editions += $Matches[1]
        }
    }
    if ($editions.Count -eq 0) { return "none" }
    return ($editions -join ", ")
}

function Convert-ToVirtualEdition {
    # Runs AFTER generalize, on purpose. Applying the edition before sysprep is what
    # left the image owing Windows a restart that sysprep refuses to work around; a
    # base edition generalizes cleanly and takes the edition change afterwards, and
    # the staged work then completes during specialize on the deployed VM's first
    # boot, where a restart costs nothing.
    #
    # No product key: offline edition changes don't take one, and on Azure Local the
    # VM activates from the host's verification token rather than from anything baked
    # in here.
    param(
        [string]$VhdPath,
        [string]$EditionUpgrade
    )

    $converted = $false
    $mounted = $false
    try {
        $mountRoot = Get-MountedOsRoot -VhdPath $VhdPath
        $mounted = $true

        # The apply phase already asked which edition this image can become, and stored
        # the answer. Asking again would be the same question about the same disk -
        # sysprep does not stage or unstage edition packs. If /Set-Edition disagrees it
        # says so itself, and that error lands in the catch below.
        $targetEdition = [string]$script:EditionUpgradeTarget
        if ([string]::IsNullOrWhiteSpace($targetEdition)) {
            # Only reachable if this is called outside the build pipeline.
            $targetEdition = Get-VirtualEditionTarget -OsRoot $mountRoot -EditionUpgrade $EditionUpgrade
        }
        if ([string]::IsNullOrWhiteSpace($targetEdition)) {
            throw "No $($script:VirtualEditionCatalog[$EditionUpgrade].DisplayName) target edition for this image (can become: $(Get-TargetEditionSummary -OsRoot $mountRoot))"
        }

        Write-Log "Changing offline edition to '$targetEdition'" -Tag "Run"
        Invoke-Dism -Arguments @("/Image:$mountRoot", "/Set-Edition:$targetEdition")

        # DISM, not the SOFTWARE hive. EditionID is a string anyone can write - the
        # registry method of faking a virtual edition writes exactly that and nothing
        # else - while /Get-CurrentEdition resolves the virtual edition to its base and
        # checks the edition package is really installed. The extra session is what can
        # collide with the next one; Invoke-DismRaw retries that.
        $editionRead = Invoke-DismRaw -Arguments @("/Image:$mountRoot", "/Get-CurrentEdition")
        $currentEdition = @($editionRead.Output |
                Where-Object { "$_" -match "Current Edition\s*:\s*(\S+)" } |
                ForEach-Object { $Matches[1] }) | Select-Object -First 1
        Write-Log "Edition now '$currentEdition'" -Tag "Info"

        $statePath = Join-Path -Path $mountRoot -ChildPath "Windows\Setup\State\State.ini"
        if (Test-Path -LiteralPath $statePath) {
            $stateLine = (Get-Content -LiteralPath $statePath -ErrorAction SilentlyContinue |
                Where-Object { $_ -match "ImageState" } | Select-Object -First 1)
            Write-Log "Generalized state after the edition change: $stateLine" -Tag "Info"
            if ("$stateLine" -notmatch "GENERALIZE") {
                Write-Log "Image no longer reports a generalized state - the gold is not release-ready" -Tag "Warn"
            }
        }
        else {
            Write-Log "No Windows\Setup\State\State.ini to read the generalized state from" -Tag "Warn"
        }

        $converted = $true
        Write-Log "Edition change to '$targetEdition' applied offline" -Tag "Ok"
    }
    catch {
        Write-Log "Edition change failed for '$VhdPath': $($_.Exception.Message)" -Tag "Error"
    }
    finally {
        if ($mounted) {
            try { Dismount-VHD -Path $VhdPath -ErrorAction SilentlyContinue }
            catch { Write-Log "Dismount failed after edition change: '$VhdPath'" -Tag "Debug" }
        }
    }

    return $converted
}

function Set-OfflineDeviceEncryptionPolicy {
    # Windows 11 24H2 dropped the HSTI/Modern Standby and DMA prerequisites for
    # automatic device encryption, and a Gen 2 VM with Secure Boot and a vTPM meets
    # everything that is left. So a client VM built from this gold encrypts itself
    # once OOBE finishes - with a clear key at first, then for real the moment the
    # machine joins a domain or Entra, because that is when the recovery key can be
    # escrowed and the TPM protector created. Nobody is asked.
    #
    # This lab arms BitLocker by policy after deployment, so the image opting itself in
    # first is a race, not a head start: it encrypts under whatever defaults Windows
    # picked, before any GPO has said which method or which recovery destination. The
    # tick is therefore on by default on the client path. A generalized 24H2 image can
    # also carry a BCD that only boots while the volume is unencrypted, and an image
    # that encrypts itself is the one that finds out.
    param([string]$MountRoot)

    $systemHive = Join-Path -Path $MountRoot -ChildPath "Windows\System32\config\SYSTEM"
    $hiveRoot = "HKLM\OfflineImageBitLocker"

    Write-Log "Loading offline SYSTEM hive for device encryption policy" -Tag "Debug"
    & reg.exe load $hiveRoot $systemHive | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to load offline SYSTEM hive (exit $LASTEXITCODE)"
    }

    try {
        Write-Log "Baking PreventDeviceEncryption=1" -Tag "Run"
        & reg.exe add "$hiveRoot\ControlSet001\Control\BitLocker" /v PreventDeviceEncryption /t REG_DWORD /d 1 /f | Out-Null
    }
    finally {
        Dismount-ImageHive -HiveRoot $hiveRoot
    }
}

function Set-OfflineEdgePolicy {
    <#
      A Microsoft Edge baseline, written as machine policy into the offline SOFTWARE hive.

      Every value below is an Edge policy under HKLM\SOFTWARE\Policies\Microsoft\Edge -
      the same keys the Microsoft Edge ADMX writes - so Edge reads them as managed settings,
      the pages show "managed by your organization", and a real domain GPO overrides them
      later without a fight. Edge is not installed on Server Core and the key is inert
      there, which is why the tick is offered for every image rather than gated on client.

      Search: ManagedSearchEngines is the list, with Google marked is_default. The
      DefaultSearchProvider* values ride along because NewTabPageSearchBox is documented to
      take effect only when DefaultSearchProviderEnabled and DefaultSearchProviderSearchURL
      are set; "redirect" then hands the new tab box to the address bar, which searches with
      the default engine instead of Bing.
    #>
    param([string]$MountRoot)

    # One source for the URLs - the ManagedSearchEngines JSON repeats them.
    $googleSearchUrl  = "https://www.google.com/search?q={searchTerms}"
    $googleSuggestUrl = "https://www.google.com/complete/search?output=chrome&q={searchTerms}"
    $managedSearchEngines = '[{"suggest_url": "' + $googleSuggestUrl + '", "image_search_url": "", "name": "Google", "keyword": "google", "is_default": true, "search_url": "' + $googleSearchUrl + '"}]'

    # Name / value / type, each with the Group Policy setting it corresponds to, so a row
    # here can be matched against gpedit without going looking for it.
    $edgePolicies = @(
        @{ Name = "ManagedSearchEngines";             Value = $managedSearchEngines; Type = "String"; Policy = "Manage Search Engines - Google only, set as default" }
        @{ Name = "DefaultSearchProviderEnabled";     Value = 1;                     Type = "DWord";  Policy = "Enable the default search provider" }
        @{ Name = "DefaultSearchProviderName";        Value = "Google";              Type = "String"; Policy = "Default search provider name" }
        @{ Name = "DefaultSearchProviderSearchURL";   Value = $googleSearchUrl;      Type = "String"; Policy = "Default search provider search URL" }
        @{ Name = "DefaultSearchProviderSuggestURL";  Value = $googleSuggestUrl;     Type = "String"; Policy = "Default search provider URL for suggestions" }
        @{ Name = "QuickSearchShowMiniMenu";          Value = 0;                     Type = "DWord";  Policy = "Enables Microsoft Edge mini menu - Disabled" }
        @{ Name = "HideFirstRunExperience";           Value = 1;                     Type = "DWord";  Policy = "Hide the First-run experience and splash screen - Enabled" }
        @{ Name = "NewTabPageSearchBox";              Value = "redirect";            Type = "String"; Policy = "Configure the new tab page search box experience - Address bar" }
        @{ Name = "NewTabPageContentEnabled";         Value = 0;                     Type = "DWord";  Policy = "Allow Microsoft content on the new tab page - Disabled" }
        @{ Name = "NewTabPageAllowedBackgroundTypes"; Value = 3;                     Type = "DWord";  Policy = "Background types allowed for the new tab page layout - Disable all background image types" }
        @{ Name = "NewTabPageHideDefaultTopSites";    Value = 1;                     Type = "DWord";  Policy = "Hide the default top sites from the new tab page - Enabled" }
        @{ Name = "DiagnosticData";                   Value = 1;                     Type = "DWord";  Policy = "Send required and optional diagnostic data about browser usage - Required data" }
    )

    $softwareHive = Join-Path -Path $MountRoot -ChildPath "Windows\System32\config\SOFTWARE"
    $hiveRoot = "HKLM\OfflineImageEdge"

    Write-Log "Loading offline SOFTWARE hive for Edge policy" -Tag "Run"
    & reg.exe load $hiveRoot $softwareHive | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to load offline SOFTWARE hive for the Edge policy (exit $LASTEXITCODE)"
    }

    try {
        $edgeKey = "Registry::$hiveRoot\Policies\Microsoft\Edge"
        if (-not (Test-Path -Path $edgeKey)) {
            New-Item -Path $edgeKey -Force | Out-Null
        }

        foreach ($policy in $edgePolicies) {
            Write-Log "Edge policy: $($policy.Policy)" -Tag "Run"
            Set-ItemProperty -Path $edgeKey -Name $policy.Name -Value $policy.Value -Type $policy.Type -Force
        }

        Write-Log "Baked $(Format-Count -Count $edgePolicies.Count -Noun "Microsoft Edge policy value")" -Tag "Ok"
    }
    finally {
        Dismount-ImageHive -HiveRoot $hiveRoot
    }
}

function Set-OfflinePowerPolicy {
    # The gold only ever runs as a VM. Windows still arrives with the settings written for
    # a laptop: Balanced, console off after ten minutes, asleep after thirty. Neither helps
    # a machine nobody is sitting at, and a VM that has put itself to sleep is a VM that
    # stopped answering.
    #
    # Written as machine policy, into SOFTWARE\Policies, and not into the scheme itself.
    # Control\Power\User\PowerSchemes is ACL'd against Administrators - powercfg reaches
    # it through the power manager, a direct write does not, and those ACLs travel with the
    # hive when it is loaded offline, so every write there came back "Access is denied".
    # Taking ownership of a protected key in every gold to get around that is fighting the
    # OS. The policy keys are the same knobs a GPO would set (Administrative Templates >
    # System > Power Management), they live in a hive this script already writes, and a
    # real domain GPO later overrides them on its own.
    #
    # DISM has no power verb and powercfg has no offline mode, so the registry is the only
    # offline lever here; the choice was only which key.
    #
    # Cost: the deployed VM's Settings page says power is managed by the organization.
    param([string]$MountRoot)

    # Scheme and setting GUIDs are Windows' own, identical on every install.
    $highPerformance = "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c"
    $videoIdle       = "3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e"  # Turn off display after
    $standbyIdle     = "29f6c1db-86da-48c5-9fdb-f2b67b1f44da"  # Sleep after

    $softwareHive = Join-Path -Path $MountRoot -ChildPath "Windows\System32\config\SOFTWARE"
    $hiveRoot = "HKLM\OfflineImagePower"

    Write-Log "Loading offline SOFTWARE hive for the power plan" -Tag "Run"
    & reg.exe load $hiveRoot $softwareHive | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to load offline SOFTWARE hive for the power plan (exit $LASTEXITCODE)"
    }

    try {
        $policyRoot = "Registry::$hiveRoot\Policies\Microsoft\Power\PowerSettings"
        if (-not (Test-Path -Path $policyRoot)) {
            New-Item -Path $policyRoot -Force | Out-Null
        }

        Write-Log "Policy: active power scheme = High performance" -Tag "Run"
        Set-ItemProperty -Path $policyRoot -Name "ActivePowerScheme" -Value $highPerformance -Type String -Force

        # 0 means never. AC and DC both: a Gen 2 VM reports no battery and Windows still
        # keeps a DC column, so leaving it at the default is leaving half the setting.
        foreach ($setting in @(
            @{ Guid = $videoIdle;   Label = "turn off display after" },
            @{ Guid = $standbyIdle; Label = "sleep after" }
        )) {
            Write-Log "Policy: $($setting.Label) = 0 (never), AC and DC" -Tag "Run"
            $settingPath = "$policyRoot\$($setting.Guid)"
            if (-not (Test-Path -Path $settingPath)) {
                New-Item -Path $settingPath -Force | Out-Null
            }
            Set-ItemProperty -Path $settingPath -Name "ACSettingIndex" -Value 0 -Type DWord -Force
            Set-ItemProperty -Path $settingPath -Name "DCSettingIndex" -Value 0 -Type DWord -Force
        }
    }
    finally {
        Dismount-ImageHive -HiveRoot $hiveRoot
    }

    Set-OfflineHibernationPolicy -MountRoot $MountRoot
}

function Set-OfflineHibernationPolicy {
    # Hibernation has no policy equivalent - it is one value in the SYSTEM hive, and the
    # same ACLs that block the scheme tree may block this one too. So it is attempted on
    # its own and reported rather than assumed: a failure here costs a hiberfil.sys the VM
    # was probably never going to create anyway (a Gen 2 guest is not offered S4), and it
    # must not take a finished gold down with it.
    param([string]$MountRoot)

    $systemHive = Join-Path -Path $MountRoot -ChildPath "Windows\System32\config\SYSTEM"
    $hiveRoot = "HKLM\OfflineImagePowerSys"

    & reg.exe load $hiveRoot $systemHive | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Log "Could not load the offline SYSTEM hive for hibernation (exit $LASTEXITCODE) - hibernation left at the Windows default" -Tag "Warn"
        return
    }

    try {
        Write-Log "Disabling hibernation (no hiberfil.sys)" -Tag "Run"
        $powerKey = "Registry::$hiveRoot\ControlSet001\Control\Power"
        Set-ItemProperty -Path $powerKey -Name "HibernateEnabled" -Value 0 -Type DWord -Force -ErrorAction Stop
        Set-ItemProperty -Path $powerKey -Name "HibernateEnabledDefault" -Value 0 -Type DWord -Force -ErrorAction Stop
        Write-Log "Hibernation disabled in the image" -Tag "Ok"
    }
    catch {
        Write-Log "Hibernation left at the Windows default: $($_.Exception.Message)" -Tag "Warn"
    }
    finally {
        Dismount-ImageHive -HiveRoot $hiveRoot
    }
}

function Set-OfflineRdpAndFirewall {
    param(
        [string]$MountRoot,
        [bool]$EnableRdp = $true,
        [bool]$EnablePing = $true
    )

    if (-not $EnableRdp -and -not $EnablePing) {
        Write-Log "RDP and ping both disabled - no SYSTEM hive bake" -Tag "Debug"
        return
    }

    $systemHive = Join-Path -Path $MountRoot -ChildPath "Windows\System32\config\SYSTEM"
    $hiveRoot = "HKLM\OfflineImageSys"
    $controlSet = "$hiveRoot\ControlSet001"
    $fwKey = "$controlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules"

    Write-Log "Loading offline SYSTEM hive for RDP and firewall" -Tag "Debug"
    & reg.exe load $hiveRoot $systemHive | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to load offline SYSTEM hive (exit $LASTEXITCODE)"
    }

    try {
        if ($EnablePing) {
            Write-Log "Adding ICMP echo (ping) firewall rules" -Tag "Run"
            $icmpV4 = "v2.31|Action=Allow|Active=TRUE|Dir=In|Protocol=1|ICMP4=8:*|Name=Allow ICMPv4 Echo Request (ping)|Desc=Allow inbound ping IPv4|EmbedCtxt=Ping|"
            $icmpV6 = "v2.31|Action=Allow|Active=TRUE|Dir=In|Protocol=58|ICMP6=128:*|Name=Allow ICMPv6 Echo Request (ping)|Desc=Allow inbound ping IPv6|EmbedCtxt=Ping|"
            & reg.exe add "$fwKey" /v "Baked-ICMPv4-Echo-In" /t REG_SZ /d "$icmpV4" /f | Out-Null
            & reg.exe add "$fwKey" /v "Baked-ICMPv6-Echo-In" /t REG_SZ /d "$icmpV6" /f | Out-Null
        }
        else {
            Write-Log "Ping disabled - no ICMP echo rules" -Tag "Debug"
        }

        if ($EnableRdp) {
            Write-Log "Enabling Remote Desktop (fDenyTSConnections=0, NLA on)" -Tag "Run"
            & reg.exe add "$controlSet\Control\Terminal Server" /v fDenyTSConnections /t REG_DWORD /d 0 /f | Out-Null
            & reg.exe add "$controlSet\Control\Terminal Server\WinStations\RDP-Tcp" /v UserAuthentication /t REG_DWORD /d 1 /f | Out-Null

            Write-Log "Adding Remote Desktop firewall rules (TCP/UDP 3389)" -Tag "Run"
            $rdpTcp = "v2.31|Action=Allow|Active=TRUE|Dir=In|Protocol=6|LPort=3389|Name=Remote Desktop (TCP-In)|Desc=Allow inbound RDP over TCP|EmbedCtxt=Remote Desktop|"
            $rdpUdp = "v2.31|Action=Allow|Active=TRUE|Dir=In|Protocol=17|LPort=3389|Name=Remote Desktop (UDP-In)|Desc=Allow inbound RDP over UDP|EmbedCtxt=Remote Desktop|"
            & reg.exe add "$fwKey" /v "Baked-RDP-TCP-In" /t REG_SZ /d "$rdpTcp" /f | Out-Null
            & reg.exe add "$fwKey" /v "Baked-RDP-UDP-In" /t REG_SZ /d "$rdpUdp" /f | Out-Null
        }
        else {
            Write-Log "RDP disabled - Remote Desktop left off" -Tag "Debug"
        }
    }
    finally {
        Dismount-ImageHive -HiveRoot $hiveRoot
    }
}

function Set-OfflineServerManagerPolicy {
    param([string]$MountRoot)

    $softwareHive = Join-Path -Path $MountRoot -ChildPath "Windows\System32\config\SOFTWARE"
    $hiveRoot = "HKLM\OfflineImageSvrMgr"

    Write-Log "Suppressing Server Manager auto-launch at logon" -Tag "Run"
    & reg.exe load $hiveRoot $softwareHive | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to load offline SOFTWARE hive for Server Manager policy (exit $LASTEXITCODE)"
    }

    try {
        # Machine-wide Group Policy equivalent (Computer Configuration > Administrative
        # Templates > System > Server Manager > "Do not display Server Manager
        # automatically at logon"). Deliberately not an HKCU tweak - there is no real
        # user hive to target reliably on a generalized/offline image.
        $policyPath = "Registry::$hiveRoot\Policies\Microsoft\Windows\Server\ServerManager"
        if (-not (Test-Path -Path $policyPath)) {
            New-Item -Path $policyPath -Force | Out-Null
        }
        Set-ItemProperty -Path $policyPath -Name "DoNotOpenAtLogon" -Value 1 -Type DWord -Force
    }
    finally {
        Dismount-ImageHive -HiveRoot $hiveRoot
    }
}

function Set-OfflineHotpatchReady {
    # Hotpatch on Windows Server 2025 needs Virtualization-based Security running. The two
    # values are Microsoft's documented switch: VBS on, Secure Boot required. Written into
    # the gold they are there before the first boot, so a VM made from it starts VBS without
    # the extra restart a first-boot write costs. A VM with Secure Boot off just runs without.
    param([string]$MountRoot)

    $systemHive = Join-Path -Path $MountRoot -ChildPath "Windows\System32\config\SYSTEM"
    $hiveRoot = "HKLM\OfflineImageVbs"

    Write-Log "Hotpatch ready: turning Virtualization-based Security on" -Tag "Run"
    & reg.exe load $hiveRoot $systemHive | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to load offline SYSTEM hive for Hotpatch ready (exit $LASTEXITCODE)"
    }

    try {
        $deviceGuard = "$hiveRoot\ControlSet001\Control\DeviceGuard"
        foreach ($valueName in "EnableVirtualizationBasedSecurity", "RequirePlatformSecurityFeatures") {
            & reg.exe add $deviceGuard /v $valueName /t REG_DWORD /d 1 /f | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "reg.exe add $valueName failed (exit $LASTEXITCODE)" }
        }
    }
    finally {
        Dismount-ImageHive -HiveRoot $hiveRoot
    }
}

function Set-OfflineCloudContentUserPolicy {
    # CloudContent.admx lists these under User Configuration: Windows reads them from
    # HKCU only, and the same value under HKLM does nothing. So they go into the Default
    # user's NTUSER.DAT - every new profile is copied from it.
    param(
        [string]$MountRoot,
        # DisableWindowsSpotlightWindowsWelcomeExperience and/or DisableWindowsSpotlightFeatures.
        [string[]]$ValueNames
    )

    $userHive = Join-Path -Path $MountRoot -ChildPath "Users\Default\NTUSER.DAT"
    $hiveRoot = "HKLM\OfflineImageDefaultUser"

    Write-Log "Baking Cloud Content user policy into the Default user's profile: $($ValueNames -join ', ')" -Tag "Run"
    & reg.exe load $hiveRoot $userHive | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to load the offline Default user hive for the Cloud Content policy (exit $LASTEXITCODE)"
    }

    try {
        $policyPath = "Registry::$hiveRoot\Software\Policies\Microsoft\Windows\CloudContent"
        if (-not (Test-Path -Path $policyPath)) {
            New-Item -Path $policyPath -Force | Out-Null
        }
        foreach ($valueName in $ValueNames) {
            Set-ItemProperty -Path $policyPath -Name $valueName -Value 1 -Type DWord -Force
        }
    }
    finally {
        Dismount-ImageHive -HiveRoot $hiveRoot
    }
}

function Set-OfflineSearchBoxSuggestionsPolicy {
    param([string]$MountRoot)

    $softwareHive = Join-Path -Path $MountRoot -ChildPath "Windows\System32\config\SOFTWARE"
    $hiveRoot = "HKLM\OfflineImageSearchSuggest"

    Write-Log "Turning off web suggestions in the search box" -Tag "Run"
    & reg.exe load $hiveRoot $softwareHive | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to load offline SOFTWARE hive for the search box suggestions policy (exit $LASTEXITCODE)"
    }

    try {
        # Start menu search shows local results only. Explorer reads this one from HKLM
        # as well as HKCU, so the machine key covers every account.
        $policyPath = "Registry::$hiveRoot\Policies\Microsoft\Windows\Explorer"
        if (-not (Test-Path -Path $policyPath)) {
            New-Item -Path $policyPath -Force | Out-Null
        }
        Set-ItemProperty -Path $policyPath -Name "DisableSearchBoxSuggestions" -Value 1 -Type DWord -Force
    }
    finally {
        Dismount-ImageHive -HiveRoot $hiveRoot
    }
}

function Set-OfflineFirstSignInAnimationPolicy {
    param([string]$MountRoot)

    $softwareHive = Join-Path -Path $MountRoot -ChildPath "Windows\System32\config\SOFTWARE"
    $hiveRoot = "HKLM\OfflineImageSignInAnim"

    Write-Log "Disabling the first sign-in animation" -Tag "Run"
    & reg.exe load $hiveRoot $softwareHive | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to load offline SOFTWARE hive for first sign-in animation policy (exit $LASTEXITCODE)"
    }

    try {
        # Machine-wide Group Policy equivalent (Computer Configuration > Administrative
        # Templates > System > Logon > "Show first sign-in animation"), disabled. Kills
        # the "Hi / We're getting things ready" full-screen intro so the first logon
        # lands on the desktop. Note this lives under CurrentVersion\Policies\System,
        # not the Policies\Microsoft\Windows tree the other policies here use.
        $policyPath = "Registry::$hiveRoot\Microsoft\Windows\CurrentVersion\Policies\System"
        if (-not (Test-Path -Path $policyPath)) {
            New-Item -Path $policyPath -Force | Out-Null
        }
        Set-ItemProperty -Path $policyPath -Name "EnableFirstLogonAnimation" -Value 0 -Type DWord -Force
    }
    finally {
        Dismount-ImageHive -HiveRoot $hiveRoot
    }
}

function Set-OfflineSignInKeyboardPolicy {
    param([string]$MountRoot)

    $softwareHive = Join-Path -Path $MountRoot -ChildPath "Windows\System32\config\SOFTWARE"
    $hiveRoot = "HKLM\OfflineImageSoft"

    Write-Log "Setting BlockUserInputMethodsForSignIn policy" -Tag "Run"
    & reg.exe load $hiveRoot $softwareHive | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to load offline SOFTWARE hive (exit $LASTEXITCODE)"
    }

    try {
        $policyPath = "Registry::$hiveRoot\Policies\Microsoft\Control Panel\International"
        if (-not (Test-Path -Path $policyPath)) {
            New-Item -Path $policyPath -Force | Out-Null
        }
        Set-ItemProperty -Path $policyPath -Name "BlockUserInputMethodsForSignIn" -Value 1 -Type DWord -Force
    }
    finally {
        Dismount-ImageHive -HiveRoot $hiveRoot
    }
}

function Set-OfflinePreferIPv4Policy {
    # Microsoft's "Configure IPv6 in Windows": DisabledComponents bit 0x20 moves
    # ::ffff:0:0/96 above ::/0 in the prefix policy table, so Windows picks IPv4 when a name
    # has both - IPv6 itself stays on, which is what Microsoft recommends over turning it
    # off. Read at boot, so every VM's first boot already has it. Check on a VM with
    # netsh interface ipv6 show prefixpolicies.
    param([string]$MountRoot)

    $systemHive = Join-Path -Path $MountRoot -ChildPath "Windows\System32\config\SYSTEM"
    $hiveRoot = "HKLM\OfflineImageTcpip6"

    Write-Log "Loading offline SYSTEM hive for the IPv4 preference" -Tag "Debug"
    & reg.exe load $hiveRoot $systemHive | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to load offline SYSTEM hive (exit $LASTEXITCODE)"
    }

    try {
        Write-Log "Baking DisabledComponents=0x20 (prefer IPv4 over IPv6)" -Tag "Run"
        & reg.exe add "$hiveRoot\ControlSet001\Services\Tcpip6\Parameters" /v DisabledComponents /t REG_DWORD /d 32 /f | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to write DisabledComponents (exit $LASTEXITCODE)"
        }
    }
    finally {
        Dismount-ImageHive -HiveRoot $hiveRoot
    }
}

function Get-MountedOsRoot {
    param([string]$VhdPath)

    $mountedDisk = Mount-VHD -Path $VhdPath -Passthru | Get-Disk
    $osVolume = Get-Partition -DiskNumber $mountedDisk.Number |
        Get-Volume |
        Where-Object { $_.FileSystem -eq "NTFS" -and $_.DriveLetter } |
        Sort-Object -Property Size -Descending |
        Select-Object -First 1

    if ($null -eq $osVolume) {
        throw "Could not locate the OS volume in the mounted image"
    }

    return "$($osVolume.DriveLetter):\"
}

# ---------------------------[ Azure Local First-Boot Locale ]---------------------------
function Write-AzureLocalLocalePayload {
    <#
    .SYNOPSIS
        Bakes the first-boot locale payload into an Azure Local gold image.
    .DESCRIPTION
        Azure Local forbids a custom answer file in the image (sysprep /generalize
        /oobe /shutdown only) and provisions the guest from its own answer file,
        delivered on two DVDs at VM creation. That file carries International-Core
        settings, so anything DISM wrote offline is overwritten during specialize /
        oobeSystem, and az stack-hci-vm create exposes no locale or time zone knob.

        SetupComplete.cmd runs after Setup finishes, before the logon screen, as
        LOCAL SYSTEM - after every configuration pass - so it has the last word.
        Three entry points call one idempotent payload:
          Windows\Setup\Scripts\SetupComplete.cmd   the documented hook
          Windows\OEM\SetupComplete2.cmd            what a platform-owned
                                                    SetupComplete.cmd would call
          RunOnce                                   if neither ran
        A marker under ProgramData stops the second and third from repeating the work.

        The payload applies settings through control.exe intl.cpl,,/f:<answer file>,
        which copies them to the default user profile and the system account in one
        call - the reason it is not the International cmdlets, which would configure
        the SYSTEM account this runs as. intl.cpl and timedate.cpl are the two
        applets Server Core ships, so Core golds are covered.

        It must not reboot: Setup cannot resume a SetupComplete.cmd that restarts the
        machine. The system locale therefore takes effect at the guest's next restart;
        keyboard, formats, GeoID and time zone apply immediately.

        Logs land where GuestProvision.ps1's do - C:\ProgramData\VmDeployLogs, one
        'locale-<yyyyMMdd-HHmm>.log' per run, same timestamp and tag format - so a
        guest has one folder to look in whichever payload wrote the line.
    #>
    param(
        [string]$MountRoot,
        [string]$Locale,
        [string]$KeyboardLayout,
        [string]$TimeZone
    )

    $entry = Get-LocaleCatalogEntry -Locale $Locale
    $inputLocale = Get-InputLocaleId -KeyboardLayout $KeyboardLayout
    $geoId = [string]$entry.GeoNation

    $scriptsDir = Join-Path -Path $MountRoot -ChildPath "Windows\Setup\Scripts"
    $oemDir = Join-Path -Path $MountRoot -ChildPath "Windows\OEM"
    foreach ($dir in @($scriptsDir, $oemDir)) {
        if (-not (Test-Path -Path $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }

    # urn:longhornGlobalizationUnattend is the schema intl.cpl reads. UserID="Current"
    # is the account the payload runs as; the two Copy attributes push the same
    # settings to the default profile every later user is cloned from, and to the
    # system account behind the logon screen.
    $intlXml = @"
<gs:GlobalizationServices xmlns:gs="urn:longhornGlobalizationUnattend">
  <gs:UserList>
    <gs:User UserID="Current" CopySettingsToDefaultUserAcct="true" CopySettingsToSystemAcct="true"/>
  </gs:UserList>
  <gs:LocationPreferences>
    <gs:GeoID Value="$geoId"/>
  </gs:LocationPreferences>
  <gs:SystemLocale Name="$Locale"/>
  <gs:InputPreferences>
    <gs:InputLanguageID Action="add" ID="$inputLocale" Default="true"/>
  </gs:InputPreferences>
  <gs:UserLocale>
    <gs:Locale Name="$Locale" SetAsCurrent="true" ResetAllSettings="true"/>
  </gs:UserLocale>
</gs:GlobalizationServices>
"@

    $payload = @"
# Applies the locale this gold was built for, once, at the first boot of a deployed
# Azure Local VM. Runs as LOCAL SYSTEM from SetupComplete.cmd, before the logon
# screen, which is after the platform's own answer file has had its say.
`$ErrorActionPreference = "Stop"
`$logFileDirectory = Join-Path -Path `$env:ProgramData -ChildPath "VmDeployLogs"
`$logPath = Join-Path -Path `$logFileDirectory -ChildPath ("locale-" + (Get-Date -Format "yyyyMMdd-HHmm") + ".log")
`$marker = Join-Path -Path `$logFileDirectory -ChildPath "locale.applied"
`$scriptsDir = Join-Path -Path `$env:WINDIR -ChildPath "Setup\Scripts"
`$intlPath = Join-Path -Path `$scriptsDir -ChildPath "gold-locale.xml"

if (-not (Test-Path -Path `$logFileDirectory)) {
    New-Item -ItemType Directory -Path `$logFileDirectory -Force | Out-Null
}

# Same shape as GuestProvision.ps1's Write-Log: timestamp, five-wide lower-case tag,
# message. File only - nothing is watching a console at this point in Setup.
function Write-PayloadLog {
    param([string]`$Message, [string]`$Tag = "info")
    "`$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') [ `$(`$Tag.PadRight(5)) ] `$Message" | Out-File -FilePath `$logPath -Append -Encoding ascii
}

if (Test-Path -Path `$marker) { exit 0 }

Write-PayloadLog "==================== Start ====================" -Tag "start"
Write-PayloadLog "`$env:COMPUTERNAME | Set-GoldLocale" -Tag "info"

try {
    Write-PayloadLog "Applying $Locale / $inputLocale / $TimeZone (GeoID $geoId)" -Tag "run"

    if (Test-Path -Path `$intlPath) {
        `$control = Join-Path -Path `$env:WINDIR -ChildPath "System32\control.exe"
        Start-Process -FilePath `$control -ArgumentList "intl.cpl,,/f:```"`$intlPath```"" -Wait -WindowStyle Hidden
        Write-PayloadLog "intl.cpl applied '`$intlPath'" -Tag "o.k."
    }
    else {
        Write-PayloadLog "gold-locale.xml missing - locale not applied" -Tag "error"
    }

    # Machine-wide, and the one setting the guest has to restart to pick up. The
    # restart is deliberately not forced here: Setup cannot resume a SetupComplete.cmd
    # that reboots, and the guest gets one soon enough.
    Set-WinSystemLocale -SystemLocale "$Locale"
    Set-TimeZone -Id "$TimeZone"
    Write-PayloadLog "System locale $Locale (takes effect at next restart), time zone $TimeZone" -Tag "o.k."

    # Read the default profile back - intl.cpl reports nothing, and this is the hive
    # every later user is cloned from, so it is the setting worth proving.
    `$defaultHive = Join-Path -Path `$env:SystemDrive -ChildPath "Users\Default\NTUSER.DAT"
    if (Test-Path -Path `$defaultHive) {
        & reg.exe load "HKLM\GoldLocaleVerify" `$defaultHive | Out-Null
        if (`$LASTEXITCODE -eq 0) {
            try {
                `$applied = (Get-ItemProperty -Path "HKLM:\GoldLocaleVerify\Control Panel\International" -Name "LocaleName" -ErrorAction SilentlyContinue).LocaleName
                if (`$applied) { Write-PayloadLog "Default profile locale is `$applied" -Tag "get" }
                else { Write-PayloadLog "Default profile carries no LocaleName" -Tag "warn" }
            }
            finally {
                [gc]::Collect()
                [gc]::WaitForPendingFinalizers()
                & reg.exe unload "HKLM\GoldLocaleVerify" | Out-Null
            }
        }
    }

    "$Locale|$inputLocale|$TimeZone|`$(Get-Date -Format 'yyyy-MM-ddTHH:mm:ss')" | Out-File -FilePath `$marker -Encoding ascii
}
catch {
    Write-PayloadLog "Failed: `$(`$_.Exception.Message)" -Tag "error"
}
finally {
    # The gold carries no boot-time scripts once this has run.
    Remove-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce" -Name "NewVhdxGoldLocale" -ErrorAction SilentlyContinue
    Remove-Item -Path (Join-Path -Path `$env:WINDIR -ChildPath "OEM\SetupComplete2.cmd") -Force -ErrorAction SilentlyContinue
    Remove-Item -Path `$intlPath -Force -ErrorAction SilentlyContinue
    Remove-Item -Path (Join-Path -Path `$scriptsDir -ChildPath "SetupComplete.cmd") -Force -ErrorAction SilentlyContinue
    Remove-Item -Path (Join-Path -Path `$scriptsDir -ChildPath "Set-GoldLocale.ps1") -Force -ErrorAction SilentlyContinue
    Write-PayloadLog "==================== End ====================" -Tag "end"
}
"@

    $launcher = ("@echo off", "powershell.exe -NoProfile -ExecutionPolicy Bypass -File ""%WINDIR%\Setup\Scripts\Set-GoldLocale.ps1""", "exit /b 0", "") -join "`r`n"

    $ascii = New-Object System.Text.ASCIIEncoding
    [System.IO.File]::WriteAllText((Join-Path -Path $scriptsDir -ChildPath "gold-locale.xml"), $intlXml, $ascii)
    [System.IO.File]::WriteAllText((Join-Path -Path $scriptsDir -ChildPath "Set-GoldLocale.ps1"), $payload, $ascii)
    [System.IO.File]::WriteAllText((Join-Path -Path $scriptsDir -ChildPath "SetupComplete.cmd"), $launcher, $ascii)
    [System.IO.File]::WriteAllText((Join-Path -Path $oemDir -ChildPath "SetupComplete2.cmd"), $launcher, $ascii)

    # Third entry point, in case the platform lands its own SetupComplete.cmd on top
    # of ours and does not call SetupComplete2. RunOnce fires at the first
    # administrator logon; the marker keeps it from repeating work already done.
    $softwareHive = Join-Path -Path $MountRoot -ChildPath "Windows\System32\config\SOFTWARE"
    if (Test-Path -Path $softwareHive) {
        $hiveRoot = "HKLM\OfflineGoldLocale"
        & reg.exe load $hiveRoot $softwareHive | Out-Null
        if ($LASTEXITCODE -eq 0) {
            try {
                $runOnce = "$hiveRoot\Microsoft\Windows\CurrentVersion\RunOnce"
                $command = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%WINDIR%\Setup\Scripts\Set-GoldLocale.ps1"'
                & reg.exe add $runOnce /v "NewVhdxGoldLocale" /t REG_EXPAND_SZ /d $command /f | Out-Null
            }
            finally {
                [gc]::Collect()
                [gc]::WaitForPendingFinalizers()
                & reg.exe unload $hiveRoot | Out-Null
            }
        }
    }

    Write-Log "Locale payload: $Locale / $inputLocale / $TimeZone" -Tag "Run"
}

function Set-OfflineImageCustomization {
    param(
        [string]$VhdPath,
        [string]$Target,
        [string]$Locale,
        [string]$KeyboardLayout,
        [string]$TimeZone,
        [string]$AvmaKey,
        [bool]$RemovePantherUnattend,
        [bool]$IsClient = $false,
        [bool]$IsServerCore = $false,
        [bool]$EnableRdp = $true,
        [bool]$EnablePing = $true,
        [bool]$SuppressServerManagerAtLogon = $false,
        [bool]$HotpatchReady = $false,
        [bool]$SuppressWelcomeExperience = $false,
        [bool]$SuppressFirstSignInAnimation = $false,
        [bool]$DisableSpotlight = $false,
        [bool]$DisableSearchBoxSuggestions = $false,
        [bool]$BlockSignInInputMethods = $false,
        [bool]$PreferIPv4 = $false,
        [bool]$PreventDeviceEncryption = $false,
        [bool]$SetVmPowerPlan = $false,
        [bool]$ConfigureEdge = $false
    )

    Write-Log "Offline customization" -Tag "Run"

    $mounted = $false
    try {
        $mountRoot = Get-MountedOsRoot -VhdPath $VhdPath
        $mounted = $true

        if ($RemovePantherUnattend) {
            $leftoverUnattend = Join-Path -Path $mountRoot -ChildPath "Windows\Panther\unattend.xml"
            if (Test-Path -Path $leftoverUnattend) {
                Write-Log "Removing leftover Panther\unattend.xml" -Tag "Run"
                Remove-Item -Path $leftoverUnattend -Force -ErrorAction SilentlyContinue
            }

            # Also clear any Deploy answer file and UnattendFile registry pointer left
            # by older gold builds that used sysprep /unattend:C:\Windows\Deploy\...
            $deployUnattend = Join-Path -Path $mountRoot -ChildPath "Windows\Deploy\unattend.xml"
            if (Test-Path -Path $deployUnattend) {
                Write-Log "Removing leftover Deploy\unattend.xml" -Tag "Run"
                Remove-Item -Path $deployUnattend -Force -ErrorAction SilentlyContinue
            }

            $systemHive = Join-Path -Path $mountRoot -ChildPath "Windows\System32\config\SYSTEM"
            if (Test-Path -Path $systemHive) {
                $hiveRoot = "HKLM\OfflineClearUnattend"
                & reg.exe load $hiveRoot $systemHive | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    try {
                        # reg.exe returns non-zero when the value was not there, which is
                        # the normal case for a gold this script built. Saying "cleared"
                        # either way claims work that did not happen.
                        & reg.exe delete "$hiveRoot\Setup" /v UnattendFile /f 2>$null | Out-Null
                        if ($LASTEXITCODE -eq 0) {
                            Write-Log "Cleared offline UnattendFile registry pointer" -Tag "Run"
                        }
                        else {
                            Write-Log "No offline UnattendFile registry pointer to clear" -Tag "Debug"
                        }
                    }
                    finally {
                        [gc]::Collect()
                        [gc]::WaitForPendingFinalizers()
                        & reg.exe unload $hiveRoot | Out-Null
                    }
                }
            }
        }

        # DISM international servicing is Microsoft's supported path for offline
        # image locale configuration. /Set-UserLocale (standards & formats),
        # /Set-SysLocale (non-Unicode system locale) and /Set-InputLocale (keyboard)
        # write the same default-user and SYSTEM\Nls locations the previous manual
        # reg.exe hive edits targeted, but via the supported API. Display (UI)
        # language is intentionally left unchanged: the base image ships en-US and
        # no language-pack source is added, so /Set-UILang is omitted.
        #
        # Azure Local is the exception: its VM provisioning delivers its own answer
        # file on two DVDs at create time, and the International-Core settings in it
        # run during specialize / oobeSystem, after everything DISM wrote here. The
        # bake was being overwritten on every deployed VM, so on that target the
        # locale, keyboard and time zone are applied at first boot instead.
        $inputLocale = Get-InputLocaleId -KeyboardLayout $KeyboardLayout
        if ($Target -eq "AzureLocal") {
            Write-AzureLocalLocalePayload -MountRoot $mountRoot -Locale $Locale `
                -KeyboardLayout $KeyboardLayout -TimeZone $TimeZone
        }
        else {
            Write-Log "Baking locale via DISM ($Locale / $inputLocale)" -Tag "Run"
            Invoke-Dism -Arguments @(
                "/Image:$mountRoot",
                "/Set-UserLocale:$Locale",
                "/Set-SysLocale:$Locale",
                "/Set-InputLocale:$inputLocale"
            )
        }

        if ($BlockSignInInputMethods) {
            Set-OfflineSignInKeyboardPolicy -MountRoot $mountRoot
        }
        if ($PreferIPv4) {
            Set-OfflinePreferIPv4Policy -MountRoot $mountRoot
        }
        if ($ConfigureEdge) {
            # Server Core has no Edge to manage. The policy key would be inert rather than
            # harmful, but a gold that carries settings for a browser it cannot run is a
            # gold that lies about itself.
            if ($IsServerCore) {
                Write-Log "Server Core - no Edge to configure" -Tag "Debug"
            }
            else {
                Set-OfflineEdgePolicy -MountRoot $mountRoot
            }
        }
        Set-OfflineRdpAndFirewall -MountRoot $mountRoot -EnableRdp $EnableRdp -EnablePing $EnablePing

        if ($SuppressServerManagerAtLogon -and -not $IsClient) {
            Set-OfflineServerManagerPolicy -MountRoot $mountRoot
        }
        elseif ($IsClient) {
            Write-Log "Client image - Server Manager suppression not applicable" -Tag "Debug"
        }
        if ($HotpatchReady) {
            Set-OfflineHotpatchReady -MountRoot $mountRoot
        }

        if ($IsClient) {
            $cloudContentValues = @()
            if ($SuppressWelcomeExperience) { $cloudContentValues += "DisableWindowsSpotlightWindowsWelcomeExperience" }
            if ($DisableSpotlight) { $cloudContentValues += "DisableWindowsSpotlightFeatures" }
            if ($cloudContentValues.Count -gt 0) {
                Set-OfflineCloudContentUserPolicy -MountRoot $mountRoot -ValueNames $cloudContentValues
            }
            if ($DisableSearchBoxSuggestions) {
                Set-OfflineSearchBoxSuggestionsPolicy -MountRoot $mountRoot
            }
            if ($SuppressFirstSignInAnimation) {
                Set-OfflineFirstSignInAnimationPolicy -MountRoot $mountRoot
            }
            if ($PreventDeviceEncryption) {
                Set-OfflineDeviceEncryptionPolicy -MountRoot $mountRoot
            }
            if ($SetVmPowerPlan) {
                Set-OfflinePowerPolicy -MountRoot $mountRoot
            }
        }
        else {
            # Device encryption is a client feature; Server never turns BitLocker on by
            # itself, so the opt-out has nothing to opt out of here.
            # Server has its own power defaults - High performance already, display off at
            # ten minutes - so the client power tick has nothing to do here either.
            Write-Log "Server image - desktop tweaks not applicable" -Tag "Debug"
        }

        if ($Target -ne "AzureLocal") {
            Write-Log "Setting default time zone to '$TimeZone' via DISM" -Tag "Run"
            Invoke-Dism -Arguments @("/Image:$mountRoot", "/Set-TimeZone:$TimeZone")
        }

        if (-not [string]::IsNullOrWhiteSpace($AvmaKey)) {
            Write-Log "Baking AVMA product key into the image" -Tag "Run"
            Invoke-Dism -Arguments @("/Image:$mountRoot", "/Set-ProductKey:$AvmaKey")
        }
    }
    finally {
        if ($mounted) {
            Dismount-VHD -Path $VhdPath -ErrorAction SilentlyContinue
        }
    }
}

# ---------------------------[ Build One Image ]---------------------------
function New-WindowsVhdxImage {
    param(
        [string]$VhdPath,
        [int]$ImageIndex,
        [string]$WimPath,
        [string]$Target,
        [string]$Locale,
        [string]$KeyboardLayout,
        [string]$UiLanguage,
        [string]$TimeZone,
        [int]$VhdSizeGB,
        [string]$VhdType,
        [string]$ProductKey,
        [string]$TempBootUnattendContent,
        [string]$EditionUpgrade = ""
    )

    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = "Stop"
    $buildSucceeded = $false

    try {
        # -VhdSizeGB is C: itself or the whole disk (-VhdSizeIsVolume); either way the
        # layout says what the disk and its Windows partition come to.
        $diskLayout = Get-WindowsDiskLayout -SizeGB $VhdSizeGB -SizeIsVolume ([bool]$script:VhdSizeIsVolume)
        New-ImageVhdx -VhdPath $VhdPath -SizeBytes $diskLayout.Disk -VhdType $VhdType
        Initialize-VhdxLayout -VhdPath $VhdPath -WindowsBytes $(if ($script:VhdSizeIsVolume) { $diskLayout.Windows } else { 0 })
        Install-WindowsImageToVhdx -WimPath $WimPath -ImageIndex $ImageIndex
        Install-WindowsRecoveryEnvironment -VhdPath $VhdPath

        if (-not [string]::IsNullOrWhiteSpace($EditionUpgrade)) {
            # Asked here, while the image is already mounted and before the temporary VM
            # has cost twenty minutes. An image that cannot become the target edition
            # will not become it after a sysprep either, so there is nothing to gain by
            # finding out later.
            $editionInfo = $script:VirtualEditionCatalog[$EditionUpgrade]
            $osRoot = "$($script:ImageOsDrive)\"
            $script:EditionUpgradeTarget = Get-VirtualEditionTarget -OsRoot $osRoot -EditionUpgrade $EditionUpgrade
            $targetEdition = $script:EditionUpgradeTarget
            if ([string]::IsNullOrWhiteSpace($targetEdition)) {
                throw "Index $ImageIndex cannot be upgraded to $($editionInfo.DisplayName) - DISM lists no matching target for it (can become: $(Get-TargetEditionSummary -OsRoot $osRoot)). $($editionInfo.SourceHint)"
            }
            Write-Log "Index $ImageIndex can become '$targetEdition' - continuing" -Tag "Ok"
        }

        # HyperV gold images no longer bake a sysprep /unattend Deploy file.
        # Build-Vms.ps1 injects the per-VM Panther\unattend.xml at provision time.
        # Locales / RDP / firewall are applied offline after generalize.

        Set-TempBootUnattend -Content $TempBootUnattendContent
        if ($null -ne $script:CisBake) {
            Copy-CisBundleToImage -OsRoot "$($script:ImageOsDrive)\"
        }
        Set-BootFiles

        Dismount-VHD -Path $VhdPath
        $buildSucceeded = $true
    }
    catch {
        Write-Log "Build failed for '$VhdPath': $($_.Exception.Message)" -Tag "Error"
        try {
            Dismount-VHD -Path $VhdPath -ErrorAction SilentlyContinue
            Write-Log "Dismounted '$VhdPath' after failure" -Tag "Debug"
        }
        catch {
            Write-Log "Cleanup dismount failed: '$VhdPath'" -Tag "Debug"
        }
    }
    finally {
        $ErrorActionPreference = $previousErrorAction
    }

    return $buildSucceeded
}

# ---------------------------[ Sysprep Generalize ]---------------------------
function Wait-VmShutdown {
    param(
        [string]$VmName,
        [int]$TimeoutMinutes = 45
    )

    Write-Log "Waiting up to $TimeoutMinutes min for '$VmName' to stop" -Tag "Debug"
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)

    while ((Get-Date) -lt $deadline) {
        $virtualMachine = Get-VM -Name $VmName -ErrorAction SilentlyContinue
        if ($null -eq $virtualMachine) {
            Write-Log "VM '$VmName' no longer exists while waiting" -Tag "Error"
            return $false
        }

        if ($virtualMachine.State -eq "Off") {
            Write-Log "VM '$VmName' has shut down" -Tag "Debug"
            return $true
        }

        Start-Sleep -Seconds 15
    }

    Write-Log "Timed out waiting for '$VmName' to shut down" -Tag "Error"
    return $false
}

function Get-BakeVmRootPath {
    <#
      Temporary bake VMs - Windows sysprep and Linux cloud-init alike - get their own
      '<Hyper-V default VM path>\bake' folder instead of landing in the host default
      root next to real VMs.
      Falls back to the script folder when Get-VMHost is unavailable.
    #>
    $root = ""
    try {
        $root = [string](Get-VMHost -ErrorAction Stop).VirtualMachinePath
    }
    catch {
        Write-Log "Could not query Get-VMHost for the default VM path: $($_.Exception.Message)" -Tag "Warn"
    }
    if ([string]::IsNullOrWhiteSpace($root)) {
        $root = $PSScriptRoot
    }
    if ([string]::IsNullOrWhiteSpace($root)) {
        $root = (Get-Location).Path
    }

    # Concatenate rather than Join-Path: Join-Path throws "Cannot find drive" when
    # the host default VM path sits on a drive that is not currently present.
    return ($root.TrimEnd('\', '/') + "\bake")
}

function Remove-TemporaryVm {
    param(
        [string]$VmName,
        [string]$VmRoot
    )

    $virtualMachine = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if ($null -ne $virtualMachine) {
        if ($virtualMachine.State -ne "Off") {
            Write-Log "Stopping temporary VM '$VmName'" -Tag "Run"
            Stop-VM -Name $VmName -TurnOff -Force -ErrorAction SilentlyContinue
        }

        Write-Log "Removing temporary VM '$VmName'" -Tag "Debug"
        Remove-VM -Name $VmName -Force -ErrorAction SilentlyContinue
    }

    if ([string]::IsNullOrWhiteSpace($VmRoot)) {
        return
    }

    # Remove-VM deletes the configuration but leaves the folder tree behind.
    # The gold VHDX lives in -OutputDirectory and is only attached, never moved
    # here - but refuse to recurse anyway if a disk somehow sits under the folder.
    $vmFolder = Join-Path -Path $VmRoot -ChildPath $VmName
    if (Test-Path -LiteralPath $vmFolder) {
        $disks = @(Get-ChildItem -LiteralPath $vmFolder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -in @(".vhdx", ".vhd", ".vhds", ".avhdx") })
        if ($disks.Count -gt 0) {
            Write-Log "Keeping '$vmFolder' - $(Format-Count -Count $disks.Count -Noun "disk") left" -Tag "Info"
        }
        else {
            Remove-Item -LiteralPath $vmFolder -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # Drop the bake\ folder itself once the last temporary VM is gone.
    if (Test-Path -LiteralPath $VmRoot) {
        $left = @(Get-ChildItem -LiteralPath $VmRoot -Force -ErrorAction SilentlyContinue)
        if ($left.Count -eq 0) {
            Remove-Item -LiteralPath $VmRoot -Force -ErrorAction SilentlyContinue
        }
    }
}

function Convert-ToGeneralizedImage {
    param(
        [string]$VhdPath,
        [bool]$EnableTpm
    )

    # Named like its working disk (bake-hv-7c41e09a), so VM, disk and log are one name.
    $vmName = [System.IO.Path]::GetFileNameWithoutExtension($VhdPath)
    $vmRoot = Get-BakeVmRootPath
    # The VM gets two lines of its own - created (with what it is and where), started -
    # and the steps that set it up stay at Debug.
    $cpuCount = Get-BakeVmCpuCount

    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = "Stop"
    $generalizeSucceeded = $false

    try {
        Remove-TemporaryVm -VmName $vmName -VmRoot $vmRoot

        if (-not (Test-Path -LiteralPath $vmRoot)) {
            New-Item -ItemType Directory -Path $vmRoot -Force | Out-Null
        }

        # Name, CPUs, memory at Run; where it lives and the fixed parts at Debug.
        Write-Log "Creating '$vmName' ($cpuCount vCPU, $([math]::Round($script:BakeVmMemoryWindows / 1GB)) GB, offline)" -Tag "Run"
        Write-Log "Bake VM in '$vmRoot', Gen 2, Secure Boot$(if ($EnableTpm) { ', vTPM' })" -Tag "Debug"
        New-VM -Name $vmName -Generation 2 -MemoryStartupBytes $script:BakeVmMemoryWindows -VHDPath $VhdPath -Path $vmRoot | Out-Null
        Set-VM -Name $vmName -ProcessorCount $cpuCount

        # New-VM without -SwitchName already leaves the adapter disconnected, which is the
        # posture we want - but this VM must not reach Windows Update at all, because an
        # app updated in the background between boot and sysprep is the documented way to
        # make generalize fail. Removing the adapter means a later edit cannot connect one
        # by accident.
        $adapters = @(Get-VMNetworkAdapter -VMName $vmName -ErrorAction SilentlyContinue)
        if ($adapters.Count -gt 0) {
            Remove-VMNetworkAdapter -VMName $vmName -ErrorAction SilentlyContinue
            Write-Log "Removed $(Format-Count -Count $adapters.Count -Noun 'adapter') - VM stays offline" -Tag "Debug"
        }

        Write-Log "Enabling Secure Boot with the MicrosoftWindows template" -Tag "Debug"
        Set-VMFirmware -VMName $vmName -EnableSecureBoot On -SecureBootTemplate "MicrosoftWindows"

        if ($EnableTpm) {
            Write-Log "Enabling vTPM for client image sysprep VM" -Tag "Debug"
            try {
                Set-VMKeyProtector -VMName $vmName -NewLocalKeyProtector -ErrorAction Stop
                Enable-VMTPM -VMName $vmName -ErrorAction Stop
            }
            catch {
                Write-Log "Could not enable vTPM - continuing without it: $($_.Exception.Message)" -Tag "Warn"
            }
        }

        # CIS first applies and checks a few hundred settings, then sysprep runs as always.
        $sysprepMinutes = if ($null -ne $script:CisBake) { 60 } else { 45 }
        Write-Log "Starting '$vmName' - $(if ($null -ne $script:CisBake) { 'CIS, then ' })sysprep, up to $sysprepMinutes min" -Tag "Run"
        $sysprepClock = [System.Diagnostics.Stopwatch]::StartNew()
        Start-VM -Name $vmName | Out-Null

        if (-not (Wait-VmShutdown -VmName $vmName -TimeoutMinutes $sysprepMinutes)) {
            throw "Sysprep did not complete before the timeout"
        }

        $generalizeSucceeded = $true
        Write-Log "Sysprep complete ($(Format-Duration -Seconds $sysprepClock.Elapsed.TotalSeconds)) - removing '$vmName'" -Tag "Ok"
    }
    catch {
        Write-Log "Generalize failed for '$VhdPath': $($_.Exception.Message)" -Tag "Error"
    }
    finally {
        Remove-TemporaryVm -VmName $vmName -VmRoot $vmRoot
        $ErrorActionPreference = $previousErrorAction
    }

    return $generalizeSucceeded
}

# ---------------------------[ Validation ]---------------------------
function Test-RequiredCommand {
    $requiredCommands = @("New-VHD", "Mount-VHD", "Dismount-VHD", "New-VM", "Start-VM", "Set-VMFirmware")

    foreach ($requiredCommand in $requiredCommands) {
        if (-not (Get-Command -Name $requiredCommand -ErrorAction SilentlyContinue)) {
            return $false
        }
    }

    return $true
}

function Test-IsServerOperatingSystem {
    $operatingSystem = Get-CimInstance -ClassName Win32_OperatingSystem
    return ($operatingSystem.ProductType -ne 1)
}

function Install-HyperVRole {
    Write-Log "Hyper-V cmdlets missing - installing the Hyper-V role" -Tag "Run"

    if (Test-IsServerOperatingSystem) {
        Write-Log "Detected a server operating system" -Tag "Debug"
        $featureResult = Install-WindowsFeature -Name Hyper-V -IncludeManagementTools -ErrorAction Stop
        Write-Log "Installed Hyper-V role on server" -Tag "Ok"

        if ($featureResult.RestartNeeded -eq "Yes") {
            Write-Log "Hyper-V role installed - reboot, then run this script again" -Tag "Error"
            Complete-Script -ExitCode 2
        }
        return
    }

    Write-Log "Detected a client operating system" -Tag "Debug"
    $featureName = "Microsoft-Hyper-V-All"
    $featureResult = Enable-WindowsOptionalFeature -Online -FeatureName $featureName -All -NoRestart -ErrorAction Stop
    Write-Log "Enabled optional feature '$featureName'" -Tag "Ok"

    if ($featureResult.RestartNeeded) {
        Write-Log "Hyper-V feature enabled - reboot, then run this script again" -Tag "Error"
        Complete-Script -ExitCode 2
    }
}

function Confirm-HyperVCmdletAvailable {
    if (Test-RequiredCommand) {
        return $true
    }

    try {
        Install-HyperVRole
    }
    catch {
        Write-Log "Failed to install the Hyper-V role: $($_.Exception.Message)" -Tag "Error"
        return $false
    }

    Import-Module -Name Hyper-V -ErrorAction SilentlyContinue

    if (Test-RequiredCommand) {
        Write-Log "Hyper-V cmdlets are now available" -Tag "Ok"
        return $true
    }

    Write-Log "Hyper-V cmdlets still unavailable after install - reboot, then retry" -Tag "Error"
    return $false
}

# ---------------------------[ Bake VM Size ]---------------------------
# The temporary VM a gold is baked in. 4 vCPUs (fewer only on a host that has fewer
# logical processors); memory is static, so the host has to have it free when the VM
# starts - which preflight checks rather than finding out after the apply phase.
$script:BakeVmCpuCount = 4
$script:BakeVmMemoryWindows = 4GB
$script:BakeVmMemoryLinux = 2GB

function Get-BakeVmCpuCount {
    $logical = 0
    try { $logical = [int](Get-VMHost -ErrorAction Stop).LogicalProcessorCount } catch { $logical = [int]$env:NUMBER_OF_PROCESSORS }
    if ($logical -lt 1) { return $script:BakeVmCpuCount }
    return [math]::Min($script:BakeVmCpuCount, $logical)
}

function Test-BakeVmMemory {
    # True when the host has the bake VM's memory free, plus a 512 MB margin for the VM's
    # own overhead and whatever else starts in the next minutes. Read from the OS's free
    # physical memory - what Hyper-V can actually hand to a static-memory VM right now.
    param([int64]$Bytes)

    $freeBytes = $null
    try { $freeBytes = [int64](Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).FreePhysicalMemory * 1KB }
    catch {
        Write-Log "Free memory unreadable - bake VM memory not checked: $($_.Exception.Message)" -Tag "Warn"
        return $true
    }
    $needed = $Bytes + 512MB
    if ($freeBytes -lt $needed) {
        Write-Log ("Not enough free memory for the bake VM: {0} GB free, {1} GB needed ({2} GB VM + 0.5 GB margin)" -f `
                [math]::Round($freeBytes / 1GB, 1), [math]::Round($needed / 1GB, 1), [math]::Round($Bytes / 1GB, 1)) -Tag "Error"
        return $false
    }
    Write-Log ("Free memory {0} GB - bake VM needs {1} GB" -f [math]::Round($freeBytes / 1GB, 1), [math]::Round($Bytes / 1GB, 1)) -Tag "Debug"
    return $true
}

function Test-Prerequisite {
    <#
      Quiet preflight: one Success line when everything passes, otherwise only the
      failing check is printed.
    #>
    param([string]$WimPath)

    $currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $currentPrincipal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
    $adminRole = [Security.Principal.WindowsBuiltInRole]::Administrator
    if (-not $currentPrincipal.IsInRole($adminRole)) {
        Write-Log "This script must run in an elevated session (Administrator)" -Tag "Error"
        return $false
    }

    if (-not (Confirm-HyperVCmdletAvailable)) {
        return $false
    }

    if (-not (Get-Command -Name "Expand-WindowsImage" -ErrorAction SilentlyContinue)) {
        Write-Log "Required command 'Expand-WindowsImage' is not available (DISM module missing)" -Tag "Error"
        return $false
    }

    if (-not (Test-Path -Path $WimPath)) {
        Write-Log "Windows image not found at '$WimPath'" -Tag "Error"
        return $false
    }

    # Only when there is a bake VM to start: -SkipSysprep builds never boot one.
    if (-not $SkipSysprep.IsPresent) {
        if (-not (Test-BakeVmMemory -Bytes $script:BakeVmMemoryWindows)) { return $false }
        Write-Log "Preflight passed - elevation, Hyper-V, DISM, image, memory" -Tag "Ok"
        return $true
    }

    Write-Log "Preflight passed - elevation, Hyper-V, DISM, image" -Tag "Ok"
    return $true
}

# ---------------------------[ Image Path Resolver ]---------------------------
function Resolve-WindowsImagePath {
    param([string]$DriveLetter)

    $normalizedDrive = $DriveLetter.TrimEnd("\")
    $sourcesPath = Join-Path -Path $normalizedDrive -ChildPath "sources"

    $wimCandidate = Join-Path -Path $sourcesPath -ChildPath "install.wim"
    if (Test-Path -Path $wimCandidate) {
        Write-Log "Found install.wim" -Tag "Debug"
        return $wimCandidate
    }

    $esdCandidate = Join-Path -Path $sourcesPath -ChildPath "install.esd"
    if (Test-Path -Path $esdCandidate) {
        Write-Log "Found install.esd" -Tag "Debug"
        return $esdCandidate
    }

    Write-Log "Searching '$sourcesPath' for an install image" -Tag "Debug"
    $foundImage = Get-ChildItem -Path $sourcesPath -Include "install.wim", "install.esd" `
        -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1

    if ($null -ne $foundImage) {
        Write-Log "Found image at '$($foundImage.FullName)'" -Tag "Debug"
        return $foundImage.FullName
    }

    return ""
}

function Get-ImageLanguageTag {
    # Get-WindowsImage without -Index returns summary objects only (ImageIndex,
    # ImageName, ImageDescription, ImageSize) - no Languages. Only the per-index
    # call carries language metadata. Returns "" when DISM cannot say, so callers
    # report "unknown" instead of guessing en-US on a de-DE ISO.
    param(
        [string]$WimPath,
        [int]$ImageIndex
    )

    try {
        $detail = Get-WindowsImage -ImagePath $WimPath -Index $ImageIndex -ErrorAction Stop
    }
    catch {
        Write-Log "Index $ImageIndex language: $($_.Exception.Message)" -Tag "Debug"
        return ""
    }

    if ($detail.Languages -and $detail.Languages.Count -gt 0) {
        $defaultIndex = 0
        if ($null -ne $detail.DefaultLanguageIndex) {
            $candidate = [int]$detail.DefaultLanguageIndex
            if ($candidate -ge 0 -and $candidate -lt $detail.Languages.Count) {
                $defaultIndex = $candidate
            }
        }
        return [string]$detail.Languages[$defaultIndex]
    }

    if ($detail.Language) {
        return [string]$detail.Language
    }

    return ""
}

function Get-ImageBuildInfo {
    # Version and edition of one index, for the sidecar. Version is "10.0.26100.4061" -
    # major.minor.build.revision, the revision being the cumulative update the media was
    # refreshed with - and is what Build-Vms.ps1 sorts golds of one image by. DISM's
    # Version carries three parts on some media and four on others; SPBuild is the
    # revision either way. EditionId is DISM's own name for the SKU (ServerDatacenterCor,
    # ServerDatacenterEval, Professional), which is the reliable way to tell an
    # evaluation image from a licensed one. Empty strings when DISM cannot say.
    param(
        [string]$WimPath,
        [int]$ImageIndex
    )

    try {
        $detail = Get-WindowsImage -ImagePath $WimPath -Index $ImageIndex -ErrorAction Stop
    }
    catch {
        Write-Log "Index $ImageIndex build: $($_.Exception.Message)" -Tag "Debug"
        return [pscustomobject]@{ Version = ""; EditionId = "" }
    }

    $version = ([string]$detail.Version).Trim()
    if ($version -match "^\d+\.\d+\.\d+$" -and $null -ne $detail.SPBuild) {
        $version = "{0}.{1}" -f $version, [int]$detail.SPBuild
    }
    return [pscustomobject]@{ Version = $version; EditionId = ([string]$detail.EditionId).Trim() }
}

function Resolve-SelectedImageIndexes {
    param(
        [int[]]$ImageIndexes,
        [string]$Build,
        [int]$CoreImageIndex,
        [int]$GuiImageIndex
    )

    if ($ImageIndexes -and $ImageIndexes.Count -gt 0) {
        return @($ImageIndexes | Select-Object -Unique)
    }

    $resolved = @()
    $buildCore = ($Build -eq "Both") -or ($Build -eq "Core")
    $buildGui = ($Build -eq "Both") -or ($Build -eq "Gui")

    if ($buildCore) {
        if ($CoreImageIndex -lt 1) {
            throw "-Build '$Build' requires a valid -CoreImageIndex (1-99) or use -ImageIndexes"
        }
        $resolved += $CoreImageIndex
    }
    if ($buildGui) {
        if ($GuiImageIndex -lt 1) {
            throw "-Build '$Build' requires a valid -GuiImageIndex (1-99) or use -ImageIndexes"
        }
        $resolved += $GuiImageIndex
    }

    return @($resolved | Select-Object -Unique)
}

function Invoke-ImageBuildPipeline {
    param(
        [string]$VhdPath,
        [int]$ImageIndex,
        [string]$ImageName,
        [string]$WimPath,
        [string]$Target,
        [string]$Locale,
        [string]$KeyboardLayout,
        [string]$UiLanguage,
        [string]$TimeZone,
        [int]$VhdSizeGB,
        [string]$VhdType,
        [bool]$Generalize,
        [bool]$EnableRdp = $true,
        [bool]$EnablePing = $true,
        [bool]$SuppressServerManagerAtLogon = $false,
        [bool]$HotpatchReady = $false,
        [bool]$SuppressWelcomeExperience = $false,
        [bool]$SuppressFirstSignInAnimation = $false,
        [bool]$DisableSpotlight = $false,
        [bool]$DisableSearchBoxSuggestions = $false,
        [bool]$BlockSignInInputMethods = $false,
        [bool]$PreferIPv4 = $false,
        [bool]$PreventDeviceEncryption = $false,
        [bool]$SetVmPowerPlan = $false,
        [bool]$ConfigureEdge = $false,
        [string]$EditionUpgrade = ""
    )

    $isDatacenter = Test-IsServerDatacenterImage -ImageName $ImageName
    $isClient = Test-IsClientImage -ImageName $ImageName
    $isServerCore = Test-IsServerCoreImage -ImageName $ImageName
    $avmaKey = ""
    $productKey = ""

    $serverYear = ""
    if (([string]$ImageName) -match "(?i)windows\s+server\s+(\d{4})") {
        $serverYear = $Matches[1]
    }

    if ($EditionUpgrade -eq "AzureEdition") {
        # Keyed for the SKU the gold ships as, not the index it was applied from -
        # the key is baked by Set-OfflineImageCustomization, which runs after the
        # edition change, so it lands on an image that already is Azure Edition.
        $avmaKey = Get-AvmaKey -Year "2025" -Edition "AzureEdition"
        Write-Log "Activation: AVMA (2025 Azure Edition)" -Tag "Info"
    }
    elseif ($isDatacenter) {
        $avmaKey = Get-AvmaKey -Year $serverYear -Edition "Datacenter"
        if ($avmaKey -ne "") {
            if ($Target -eq "HyperV") {
                $productKey = $avmaKey
            }
            Write-Log "Activation: AVMA ($serverYear Datacenter)" -Tag "Info"
        }
        else {
            Write-Log "Activation: none - no AVMA key for Datacenter '$ImageName'" -Tag "Info"
        }
    }
    elseif (-not $isClient -and ([string]$ImageName) -match "(?i)\bstandard\b") {
        $avmaKey = Get-AvmaKey -Year $serverYear -Edition "Standard"
        if ($avmaKey -ne "") {
            Write-Log "Activation: AVMA ($serverYear Standard)" -Tag "Info"
        }
        else {
            Write-Log "Activation: none - no AVMA key for Standard '$ImageName'" -Tag "Info"
        }
    }
    elseif (-not $isClient) {
        # Covers Azure Local media and anything else server-shaped that is neither
        # Standard nor Datacenter - those activate through their own channels.
        Write-Log "Activation: none - no AVMA key for this server image" -Tag "Info"
    }
    else {
        # AVMA is a Windows Server Datacenter mechanism. Saying a client image "skipped"
        # it implies it was ever in the running.
        Write-Log "Client image - AVMA does not apply" -Tag "Debug"
    }

    # Read back by the build loop for the sidecar's activation field.
    $script:LastBakeAvma = -not [string]::IsNullOrWhiteSpace($avmaKey)

    $tempBootUnattend = Get-TempBootUnattendContent -Target $Target

    $phaseClock = [System.Diagnostics.Stopwatch]::StartNew()
    $built = New-WindowsVhdxImage -VhdPath $VhdPath -ImageIndex $ImageIndex -WimPath $WimPath `
        -Target $Target -Locale $Locale -KeyboardLayout $KeyboardLayout -UiLanguage $UiLanguage `
        -TimeZone $TimeZone -VhdSizeGB $VhdSizeGB -VhdType $VhdType -ProductKey $productKey `
        -TempBootUnattendContent $tempBootUnattend -EditionUpgrade $EditionUpgrade

    if (-not $built) {
        return $false
    }
    Write-Log "Apply phase done ($(Format-Duration -Seconds $phaseClock.Elapsed.TotalSeconds))" -Tag "Ok"

    if ($Generalize) {
        if (-not (Convert-ToGeneralizedImage -VhdPath $VhdPath -EnableTpm:$isClient)) {
            return $false
        }
        if ($null -ne $script:CisBake -and -not (Read-CisBakeResult -VhdPath $VhdPath)) {
            return $false
        }
    }
    else {
        Write-Log "SkipSysprep - not generalizing '$VhdPath'" -Tag "Info"
    }

    if (-not [string]::IsNullOrWhiteSpace($EditionUpgrade)) {
        if (-not (Convert-ToVirtualEdition -VhdPath $VhdPath -EditionUpgrade $EditionUpgrade)) {
            # The disk carries the upgraded edition's name and does not carry the edition. Leaving it
            # on disk would hand Build-Vms or Azure Local a gold that lies about itself,
            # so it goes.
            Write-Log "Deleting '$VhdPath' - a gold named for an edition it does not carry is worse than no gold" -Tag "Warn"
            Remove-Item -LiteralPath $VhdPath -Force -ErrorAction SilentlyContinue
            return $false
        }
    }

    $removePanther = $true
    $phaseClock = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        Set-OfflineImageCustomization -VhdPath $VhdPath -Target $Target -Locale $Locale `
            -KeyboardLayout $KeyboardLayout -TimeZone $TimeZone -AvmaKey $avmaKey `
            -RemovePantherUnattend:$removePanther -IsClient $isClient -IsServerCore $isServerCore `
            -EnableRdp $EnableRdp -EnablePing $EnablePing `
            -SuppressServerManagerAtLogon $SuppressServerManagerAtLogon `
            -HotpatchReady $HotpatchReady `
            -SuppressWelcomeExperience $SuppressWelcomeExperience `
            -SuppressFirstSignInAnimation $SuppressFirstSignInAnimation `
            -DisableSpotlight $DisableSpotlight `
            -DisableSearchBoxSuggestions $DisableSearchBoxSuggestions `
            -BlockSignInInputMethods $BlockSignInInputMethods `
            -PreferIPv4 $PreferIPv4 `
            -PreventDeviceEncryption $PreventDeviceEncryption `
            -SetVmPowerPlan $SetVmPowerPlan `
            -ConfigureEdge $ConfigureEdge
    }
    catch {
        Write-Log "Failed to apply offline customization to '$VhdPath': $($_.Exception.Message)" -Tag "Error"
        return $false
    }
    Write-Log "Offline customization done ($(Format-Duration -Seconds $phaseClock.Elapsed.TotalSeconds))" -Tag "Ok"

    return $true
}

# ---------------------------[ Script Start ]---------------------------
Write-Log "==================== Start ====================" -Tag "Start"
Write-Log "$env:COMPUTERNAME | $env:USERNAME | $scriptName" -Tag "Info"
Write-Log "Log file: $logFile" -Tag "Info"

# The locale catalog decides what -Locale/-KeyboardLayout may say, so it loads
# before either is looked at. Empty means "the catalog's default" - the parameter
# cannot name it earlier because the default itself comes from locales.json.
Import-LocaleCatalogFile
# Whether they were given, before the defaults fill them in: the Linux menus open on
# data\linux-region.json's defaults unless the command line said otherwise.
$script:LocaleGiven = -not [string]::IsNullOrWhiteSpace($Locale)
$script:KeyboardGiven = -not [string]::IsNullOrWhiteSpace($KeyboardLayout)
if ([string]::IsNullOrWhiteSpace($Locale)) { $Locale = $script:DefaultLocale }
if ([string]::IsNullOrWhiteSpace($KeyboardLayout)) { $KeyboardLayout = $script:DefaultLocale }
foreach ($localeArgument in @(@{ Name = "-Locale"; Value = $Locale }, @{ Name = "-KeyboardLayout"; Value = $KeyboardLayout })) {
    if (-not $script:LocaleCatalog.Contains($localeArgument.Value)) {
        Write-Log "$($localeArgument.Name) '$($localeArgument.Value)' is not in the locale catalog ($($script:LocaleCatalog.Count) locales loaded, default $($script:DefaultLocale))" -Tag "Error"
        Complete-Script -ExitCode 1
    }
}

$availableImages = @()
$wimPath = ""

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Join-Path -Path $PSScriptRoot -ChildPath "golds"
}

# An [int[]] parameter left unset is $null, and @($null) is a one-element array - so every
# @(...).Count test below read 1 for a run that never passed either switch: an empty
# "Multi-session after generalize: index" line in every log, an image selection that
# always looked present, and a "no indexes" check that could never fire. Settled once here.
$MultiSessionImageIndexes = @($MultiSessionImageIndexes | Where-Object { $null -ne $_ })
$AzureEditionImageIndexes = @($AzureEditionImageIndexes | Where-Object { $null -ne $_ })

$hasImageSelection = (
    ($ImageIndexes -and $ImageIndexes.Count -gt 0) -or
    ($CoreImageIndex -ge 1) -or
    ($GuiImageIndex -ge 1) -or
    (@($MultiSessionImageIndexes).Count -gt 0) -or
    (@($AzureEditionImageIndexes).Count -gt 0)
)

$needsInteractive = (
    ([string]::IsNullOrWhiteSpace($IsoDrive) -and [string]::IsNullOrWhiteSpace($IsoPath)) -or
    (-not $hasImageSelection)
)

if ($needsInteractive) {
    Write-Log "Starting interactive configuration menu" -Tag "Info"
    $config = Start-InteractiveConfiguration -CurrentTarget $Target -CurrentLocale $Locale `
        -CurrentKeyboard $KeyboardLayout -CurrentUiLanguage $UiLanguage -CurrentTimeZone $TimeZone `
        -CurrentVhdSizeGB $VhdSizeGB -CurrentVhdSizeIsVolume $VhdSizeIsVolume -CurrentVhdType $VhdType -CurrentOutputDirectory $OutputDirectory `
        -CurrentEnableRdp $EnableRdp -CurrentEnablePing $EnablePing `
        -CurrentSuppressServerManagerAtLogon $SuppressServerManagerAtLogon `
        -CurrentHotpatchReady $HotpatchReady `
        -CurrentSuppressWelcomeExperience $SuppressWelcomeExperience `
        -CurrentSuppressFirstSignInAnimation $SuppressFirstSignInAnimation `
        -CurrentDisableSpotlight $DisableSpotlight `
        -CurrentDisableSearchBoxSuggestions $DisableSearchBoxSuggestions `
        -CurrentBlockSignInInputMethods $BlockSignInInputMethods `
        -CurrentPreferIPv4 $PreferIPv4 `
        -CurrentCisLevel $CisLevel `
        -CurrentPreventDeviceEncryption $PreventDeviceEncryption `
        -CurrentSetVmPowerPlan $SetVmPowerPlan `
        -CurrentConfigureEdge $ConfigureEdge `
        -CurrentMultiSessionImageIndexes @($MultiSessionImageIndexes) `
        -CurrentAzureEditionImageIndexes @($AzureEditionImageIndexes)

    if ($null -eq $config) {
        Write-Log "Cancelled at the configuration menu - nothing was built" -Tag "Info"
        Complete-Script -ExitCode 1
    }

    # A Linux gold shares the output directory with the Windows path and nothing else -
    # no WIM, no image index, no unattend, no sysprep. It runs here and the script ends.
    if ($config.OsFamily -eq "Linux") {
        if (Invoke-LinuxGoldRun -Config $config) { Complete-Script -ExitCode 0 }
        Complete-Script -ExitCode 1
    }

    $IsoDrive = $config.IsoDrive
    if (-not [string]::IsNullOrWhiteSpace($config.IsoPath)) {
        $IsoPath = $config.IsoPath
    }
    $OutputDirectory = $config.OutputDirectory
    $Target = $config.Target
    $ImageIndexes = $config.ImageIndexes
    $Locale = $config.Locale
    $KeyboardLayout = $config.KeyboardLayout
    $UiLanguage = $config.UiLanguage
    $TimeZone = $config.TimeZone
    $VhdSizeGB = $config.VhdSizeGB
    $VhdSizeIsVolume = [bool]$config.VhdSizeIsVolume
    $VhdType = $config.VhdType
    $wimPath = $config.WimPath
    $availableImages = @($config.AvailableImages)
    $EnableRdp = $config.EnableRdp
    $EnablePing = $config.EnablePing
    $SuppressServerManagerAtLogon = $config.SuppressServerManagerAtLogon
    $HotpatchReady = $config.HotpatchReady
    $SuppressWelcomeExperience = $config.SuppressWelcomeExperience
    $SuppressFirstSignInAnimation = $config.SuppressFirstSignInAnimation
    $DisableSpotlight = $config.DisableSpotlight
    $DisableSearchBoxSuggestions = $config.DisableSearchBoxSuggestions
    $BlockSignInInputMethods = $config.BlockSignInInputMethods
    $PreferIPv4 = $config.PreferIPv4
    $CisLevel = [int]$config.CisLevel
    $PreventDeviceEncryption = $config.PreventDeviceEncryption
    $SetVmPowerPlan = $config.SetVmPowerPlan
    $ConfigureEdge = $config.ConfigureEdge
    $MultiSessionImageIndexes = @($config.MultiSessionImageIndexes | Where-Object { $null -ne $_ })
    $AzureEditionImageIndexes = @($config.AzureEditionImageIndexes | Where-Object { $null -ne $_ })
}

if ([string]::IsNullOrWhiteSpace($IsoDrive) -and -not [string]::IsNullOrWhiteSpace($IsoPath)) {
    try {
        $IsoDrive = Mount-WindowsIsoFile -IsoFilePath $IsoPath
    }
    catch {
        Write-Log "Failed to mount ISO '$IsoPath': $($_.Exception.Message)" -Tag "Error"
        Complete-Script -ExitCode 1
    }
}

if ($wimPath -eq "") {
    $wimPath = Resolve-WindowsImagePath -DriveLetter $IsoDrive
}
if ($wimPath -eq "") {
    Write-Log "No install.wim or install.esd found under '$($IsoDrive.TrimEnd('\'))\sources'" -Tag "Error"
    Write-Log "Verify the ISO is mounted and -IsoDrive points to its drive letter" -Tag "Error"
    Complete-Script -ExitCode 1
}

if (-not (Test-Prerequisite -WimPath $wimPath)) {
    Complete-Script -ExitCode 1
}

if (-not (Test-Path -Path $OutputDirectory)) {
    Write-Log "Creating output directory '$OutputDirectory'" -Tag "Run"
    New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
}

if ($availableImages.Count -eq 0) {
    $availableImages = @(Get-WindowsImage -ImagePath $wimPath)
}
Write-Log "$(Format-Count -Count $availableImages.Count -Noun 'image') in '$wimPath'" -Tag "Get"

# A run may carry only virtual edition builds. Resolve-SelectedImageIndexes falls back
# to -Build/-CoreImageIndex/-GuiImageIndex when -ImageIndexes is empty and would
# demand them, so it is only consulted when a plain selection was actually given.
$selectedIndexes = @()
$hasPlainSelection = (
    ($ImageIndexes -and $ImageIndexes.Count -gt 0) -or
    ($CoreImageIndex -ge 1) -or
    ($GuiImageIndex -ge 1)
)
if ($hasPlainSelection) {
    try {
        $selectedIndexes = Resolve-SelectedImageIndexes -ImageIndexes $ImageIndexes -Build $Build `
            -CoreImageIndex $CoreImageIndex -GuiImageIndex $GuiImageIndex
    }
    catch {
        Write-Log $_.Exception.Message -Tag "Error"
        Complete-Script -ExitCode 1
    }
}

if ($selectedIndexes.Count -eq 0 -and @($MultiSessionImageIndexes).Count -eq 0 -and @($AzureEditionImageIndexes).Count -eq 0) {
    Write-Log "No image indexes selected to build" -Tag "Error"
    Complete-Script -ExitCode 1
}

# One entry per gold that leaves this run. A plain index and a virtual edition
# upgrade of the same index are two entries on purpose: the gold names differ
# (w11-pro / w11-enterprise-ms, ws2025-standard-core / ws2025-datacenter-az-core),
# so one run can produce both from one index.
$buildSpecs = @()
foreach ($imageIndex in $selectedIndexes) {
    $buildSpecs += [PSCustomObject]@{ ImageIndex = [int]$imageIndex; EditionUpgrade = "" }
}
foreach ($imageIndex in @(@($MultiSessionImageIndexes) | Sort-Object -Unique)) {
    $buildSpecs += [PSCustomObject]@{ ImageIndex = [int]$imageIndex; EditionUpgrade = "MultiSession" }
}
foreach ($imageIndex in @(@($AzureEditionImageIndexes) | Sort-Object -Unique)) {
    $buildSpecs += [PSCustomObject]@{ ImageIndex = [int]$imageIndex; EditionUpgrade = "AzureEdition" }
}
$buildIndexes = @($buildSpecs | ForEach-Object { $_.ImageIndex } | Sort-Object -Unique)

# One DISM call per selected index, reused by the Azure Local guidance check and
# by the per-build log line below.
$imageLanguages = @{}
$imageBuilds = @{}
foreach ($imageIndex in $buildIndexes) {
    $imageLanguages[$imageIndex] = Get-ImageLanguageTag -WimPath $wimPath -ImageIndex $imageIndex
    $imageBuilds[$imageIndex] = Get-ImageBuildInfo -WimPath $wimPath -ImageIndex $imageIndex
}
# Named rather than left as "unchanged": the display language is whatever the selected
# image ships, and the run should say which that is instead of only that nothing touched
# it. More than one language here means the ISO carries indexes that disagree.
$uiLanguages = @($buildIndexes |
        ForEach-Object { [string]$imageLanguages[$_] } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Sort-Object -Unique)
$uiLanguageText = if ($uiLanguages.Count -gt 0) { $uiLanguages -join ", " } else { "unknown" }

# The run's settings, one fact per line. A bake option is logged at Info only when it
# was chosen; one left off goes to Debug, so the console lists what the gold gets rather
# than every switch there is. Options that cannot reach any image in this run - the
# client-only ones on a Server build, the Server one on a client build, Edge on Core -
# are not logged at all.
Write-Log "Target: $(if ($Target -eq 'AzureLocal') { 'Azure Local' } else { 'Hyper-V' })" -Tag "Info"
Write-Log "UI language: $uiLanguageText (image default)" -Tag "Info"
Write-Log "Locale: $Locale" -Tag "Info"
Write-Log "Keyboard: $KeyboardLayout" -Tag "Info"
Write-Log "Time zone: $TimeZone" -Tag "Info"
$runLayout = Get-WindowsDiskLayout -SizeGB $VhdSizeGB -SizeIsVolume $VhdSizeIsVolume
Write-Log ("Disk: {0:N2} GB {1} - C: {2:N2} GB, recovery partition {3:N0} GB" -f ($runLayout.Disk / 1GB), $VhdType, ($runLayout.Windows / 1GB), ($runLayout.Recovery / 1GB)) -Tag "Info"

$runHasClient = $false
$runHasServer = $false
$runHasEdge = $false
$runHasServer2025 = $false
foreach ($index in $buildIndexes) {
    $match = $availableImages | Where-Object { $_.ImageIndex -eq $index } | Select-Object -First 1
    if ($null -eq $match) { continue }
    if (Test-IsServer2025Image -ImageName $match.ImageName) { $runHasServer2025 = $true }
    if (Test-IsClientImage -ImageName $match.ImageName) { $runHasClient = $true } else { $runHasServer = $true }
    if (-not (Test-IsServerCoreImage -ImageName $match.ImageName)) { $runHasEdge = $true }
}

$bakeOptionLines = @(
    @{ Applies = $true;         On = $EnableRdp;                    Text = "Remote Desktop: enabled";                Off = "Remote Desktop: not enabled" }
    @{ Applies = $true;         On = $EnablePing;                   Text = "Ping: allowed";                          Off = "Ping: not allowed" }
    @{ Applies = $runHasServer; On = $SuppressServerManagerAtLogon; Text = "Server Manager at logon: suppressed";    Off = "Server Manager at logon: not suppressed" }
    @{ Applies = $runHasServer2025; On = $HotpatchReady;            Text = "Hotpatch ready: Virtualization-based Security on (Server 2025)"; Off = "Hotpatch ready: not baked" }
    @{ Applies = $runHasClient; On = $SuppressWelcomeExperience;    Text = "Welcome experience: suppressed";         Off = "Welcome experience: not suppressed" }
    @{ Applies = $runHasClient; On = $SuppressFirstSignInAnimation; Text = "First sign-in animation: suppressed";    Off = "First sign-in animation: not suppressed" }
    @{ Applies = $runHasClient; On = $DisableSpotlight;             Text = "Windows Spotlight: turned off";          Off = "Windows Spotlight: left to Windows" }
    @{ Applies = $runHasClient; On = $DisableSearchBoxSuggestions;  Text = "Search box suggestions: turned off";     Off = "Search box suggestions: left to Windows" }
    @{ Applies = $true;         On = $BlockSignInInputMethods;      Text = "Sign-in input methods: blocked";         Off = "Sign-in input methods: not blocked" }
    @{ Applies = $true;         On = $PreferIPv4;                   Text = "IPv4 preferred over IPv6 (IPv6 stays on)"; Off = "IPv4/IPv6 preference: Windows default" }
    @{ Applies = ($CisLevel -gt 0); On = $true;                       Text = "CIS Benchmark: Level $CisLevel, where the image has one"; Off = "" }
    @{ Applies = $runHasEdge;   On = $ConfigureEdge;                Text = "Edge policy baseline: baked (Google search, no first run, clean new tab, required-only diagnostics)"; Off = "Edge policy baseline: not baked" }
    @{ Applies = $runHasClient; On = $PreventDeviceEncryption;      Text = "BitLocker device encryption: prevented"; Off = "BitLocker device encryption: left to Windows" }
    @{ Applies = $runHasClient; On = $SetVmPowerPlan;               Text = "Power plan: High performance, display and sleep never, hibernation off"; Off = "Power plan: Windows default" }
)
foreach ($line in $bakeOptionLines) {
    if (-not $line.Applies) { continue }
    if ($line.On) { Write-Log $line.Text -Tag "Info" } else { Write-Log $line.Off -Tag "Debug" }
}
# What this run builds, as a header and one line per gold - the same shape as the
# "Built" summary at the end, so the two can be read against each other.
Write-Log "Building $(Format-Count -Count $buildSpecs.Count -Noun 'gold'):" -Tag "Info"
$indexWidth = (@($buildSpecs | ForEach-Object { ([string]$_.ImageIndex).Length }) | Measure-Object -Maximum).Maximum
foreach ($buildSpec in $buildSpecs) {
    $name = if (-not [string]::IsNullOrWhiteSpace($buildSpec.EditionUpgrade)) {
        [string]$script:VirtualEditionCatalog[$buildSpec.EditionUpgrade].DisplayName
    }
    else {
        $match = $availableImages | Where-Object { $_.ImageIndex -eq $buildSpec.ImageIndex } | Select-Object -First 1
        if ($match) { [string]$match.ImageName } else { "" }
    }
    Write-Log ("  index {0}  {1}" -f ([string]$buildSpec.ImageIndex).PadLeft($indexWidth), $name) -Tag "Info"
}

# What the sidecar names as the gold's source: the ISO when there was one, else the
# image file the run was pointed at - and its hash, once per run rather than per gold,
# so a gold proves which media it came from and not only what that media was called.
$sourceMediaPath = if (-not [string]::IsNullOrWhiteSpace($IsoPath)) { $IsoPath } else { $wimPath }
$sourceMedia = Split-Path -Leaf $sourceMediaPath
$sourceMediaSha256 = ""
try {
    Write-Log "Hashing '$sourceMedia' (SHA-256)" -Tag "Run"
    $mediaClock = [System.Diagnostics.Stopwatch]::StartNew()
    $sourceMediaSha256 = Get-GoldFileHash -Path $sourceMediaPath
    # In full: this is the line to hold against the checksum the media was published with.
    Write-Log "SHA-256 $sourceMediaSha256 ($(Format-Duration -Seconds $mediaClock.Elapsed.TotalSeconds))" -Tag "Ok"
}
catch {
    Write-Log "Could not hash '$sourceMediaPath': $($_.Exception.Message)" -Tag "Warn"
}

if ($Target -eq "AzureLocal") {
    foreach ($imageIndex in $buildIndexes) {
        $imageLanguage = [string]$imageLanguages[$imageIndex]
        if ([string]::IsNullOrWhiteSpace($imageLanguage)) {
            Write-Log "Index $imageIndex has no language metadata - en-US check skipped" -Tag "Warn"
        }
        elseif ($imageLanguage -notmatch "^en-US") {
            Write-Log "Index $imageIndex is '$imageLanguage' - Azure Local expects en-US" -Tag "Warn"
        }
    }
}

$generalize = -not $SkipSysprep.IsPresent
$allSucceeded = $true
# One row per gold for the summary at the end of the run.
$builtGolds = @()
$goldNumber = 0

foreach ($buildSpec in $buildSpecs) {
    # Each gold opens after a blank line, so a run of several reads as one block each.
    Write-LogBreak
    $goldClock = [System.Diagnostics.Stopwatch]::StartNew()
    $imageIndex = $buildSpec.ImageIndex
    $editionUpgrade = [string]$buildSpec.EditionUpgrade
    $imageInfo = $availableImages | Where-Object { $_.ImageIndex -eq $imageIndex } | Select-Object -First 1
    if ($null -eq $imageInfo) {
        Write-Log "Image index $imageIndex was not found in '$wimPath'" -Tag "Error"
        $allSucceeded = $false
        continue
    }

    $imageLanguage = [string]$imageLanguages[$imageIndex]
    $resolvedUi = Resolve-UiLanguage -UiLanguage $UiLanguage -ImageLanguage $imageLanguage
    $goldImageId = Get-GoldImageId -ImageName $imageInfo.ImageName -ImageIndex $imageIndex -EditionUpgrade $editionUpgrade
    $vhdPath = Join-Path -Path (Get-GoldTargetDirectory -OutputDirectory $OutputDirectory -Target $Target) -ChildPath (
        Get-GoldWorkingName -Target $Target -BuildId (New-GoldBuildId))

    # Named for what the gold IS when it leaves, not the index it came from - a
    # virtual edition build applies the base edition but ships the upgraded SKU.
    $buildDisplayName = if ($editionUpgrade) { [string]$script:VirtualEditionCatalog[$editionUpgrade].DisplayName } else { $imageInfo.ImageName }
    # Short on purpose: the full image name is in the "Building" block above, and the
    # folder is on the Gold line at the end. The counter says where a long run is.
    $goldNumber++
    Write-Log ("Gold {0} of {1}: {2} (index {3}) -> '{4}'" -f $goldNumber, $buildSpecs.Count, $goldImageId, $imageIndex, (Split-Path -Leaf $vhdPath)) -Tag "Info"

    # CIS, per gold: only where a benchmark covers the image. Level 2 brings two policies
    # along - Prefer IPv4, because the benchmark would turn IPv6 off and that rule is a
    # standing exception (IPv4 first, IPv6 kept), and the fixed sign-in keyboard, which the
    # benchmark sets itself - and on a client Spotlight and the welcome experience, which
    # it turns off as well.
    $script:CisBake = $null
    if ($CisLevel -gt 0) {
        if ($Target -ne "HyperV" -or -not $generalize) {
            Write-Log "CIS Level $CisLevel not applied: it needs the HyperV target and the sysprep VM" -Tag "Warn"
        }
        else {
            try { $script:CisBake = New-CisWindowsBake -ImageId $goldImageId -Level $CisLevel -EnableRdp $EnableRdp }
            catch {
                Write-Log "CIS: $($_.Exception.Message)" -Tag "Error"
                $allSucceeded = $false
                continue
            }
            if ($null -eq $script:CisBake) {
                Write-Log "No CIS benchmark for '$goldImageId' - this gold is baked without" -Tag "Warn"
            }
        }
    }
    $cisLevel2 = ($null -ne $script:CisBake -and $script:CisBake.Level -ge 2)
    $goldPreferIPv4 = $PreferIPv4 -or $cisLevel2
    $goldBlockSignIn = $BlockSignInInputMethods -or $cisLevel2
    $goldDisableSpotlight = $DisableSpotlight -or $cisLevel2
    $goldSuppressWelcome = $SuppressWelcomeExperience -or $cisLevel2
    $goldHotpatchReady = $HotpatchReady -and (Test-IsServer2025Image -ImageName $imageInfo.ImageName)

    $ok = Invoke-ImageBuildPipeline -VhdPath $vhdPath -ImageIndex $imageIndex `
        -ImageName $imageInfo.ImageName -WimPath $wimPath -Target $Target `
        -Locale $Locale -KeyboardLayout $KeyboardLayout -UiLanguage $resolvedUi `
        -TimeZone $TimeZone -VhdSizeGB $VhdSizeGB -VhdType $VhdType -Generalize $generalize `
        -EnableRdp $EnableRdp -EnablePing $EnablePing `
        -SuppressServerManagerAtLogon $SuppressServerManagerAtLogon `
        -HotpatchReady $goldHotpatchReady `
        -SuppressWelcomeExperience $goldSuppressWelcome `
        -SuppressFirstSignInAnimation $SuppressFirstSignInAnimation `
        -DisableSpotlight $goldDisableSpotlight `
        -DisableSearchBoxSuggestions $DisableSearchBoxSuggestions `
        -BlockSignInInputMethods $goldBlockSignIn `
        -PreferIPv4 $goldPreferIPv4 `
        -PreventDeviceEncryption $PreventDeviceEncryption `
        -SetVmPowerPlan $SetVmPowerPlan `
        -ConfigureEdge $ConfigureEdge `
        -EditionUpgrade $editionUpgrade

    if (-not $ok) {
        $allSucceeded = $false
        Write-Log "Failed after $(Format-Duration -Seconds $goldClock.Elapsed.TotalSeconds): '$buildDisplayName'" -Tag "Error"
        continue
    }

    # Only the options that reach this kind of image: the client-only ones mean nothing
    # on a Server gold and the Server one nothing on a client, so neither is recorded.
    $bakeOptions = [ordered]@{ rdp = [bool]$EnableRdp; ping = [bool]$EnablePing; blockSignInInputMethods = [bool]$goldBlockSignIn; preferIPv4 = [bool]$goldPreferIPv4; edgeBaseline = [bool]$ConfigureEdge }
    if (Test-IsClientImage -ImageName $imageInfo.ImageName) {
        $bakeOptions["suppressWelcomeExperience"] = [bool]$goldSuppressWelcome
        $bakeOptions["suppressFirstSignInAnimation"] = [bool]$SuppressFirstSignInAnimation
        $bakeOptions["disableSpotlight"] = [bool]$goldDisableSpotlight
        $bakeOptions["disableSearchBoxSuggestions"] = [bool]$DisableSearchBoxSuggestions
        $bakeOptions["preventDeviceEncryption"] = [bool]$PreventDeviceEncryption
        $bakeOptions["vmPowerPlan"] = [bool]$SetVmPowerPlan
    }
    else {
        $bakeOptions["suppressServerManagerAtLogon"] = [bool]$SuppressServerManagerAtLogon
        if (Test-IsServer2025Image -ImageName $imageInfo.ImageName) { $bakeOptions["hotpatchReady"] = [bool]$goldHotpatchReady }
    }
    $manifest = New-WindowsGoldManifest -ImageId $goldImageId -ImageName $imageInfo.ImageName `
        -ImageIndex $imageIndex -Build ([string]$imageBuilds[$imageIndex].Version) -SourceMedia $sourceMedia `
        -Locale $Locale -KeyboardLayout $KeyboardLayout -TimeZone $TimeZone `
        -ImageLanguage $imageLanguage -EditionUpgrade $editionUpgrade `
        -EditionId ([string]$imageBuilds[$imageIndex].EditionId) -SourceMediaSha256 $sourceMediaSha256 `
        -Generalized $generalize -Activation $(if ($script:LastBakeAvma) { "avma" } else { "none" }) `
        -BakeOptions $bakeOptions
    if ($Target -eq "AzureLocal") {
        # Not baked on this target: the SetupComplete payload applies the region at
        # the deployed VM's first boot, so that is what the sidecar says.
        $manifest["localeMode"] = "first-boot"
    }
    # C: as Explorer shows it; diskSizeGB beside it is the VHDX with the other partitions.
    $manifest["windowsVolumeGB"] = [math]::Round($runLayout.Windows / 1GB, 2)
    if ($null -ne $script:CisBake) {
        # Level 1 or 2 is what a reader wants to know; the rest is what Build-Vms.ps1 needs
        # to finish the job on each VM. The check's full report sits beside the sidecar.
        $manifest["cis"] = [ordered]@{
            benchmarkId = $script:CisBake.BenchmarkId
            level       = $script:CisBake.Level
            adminName   = $script:CisBake.Site.AdminName
            guestName   = $script:CisBake.Site.GuestName
        }
    }
    $goldPath = Complete-GoldImage -WorkingPath $vhdPath -Target $Target -Manifest $manifest
    $goldTime = Format-Duration -Seconds $goldClock.Elapsed.TotalSeconds
    if ([string]::IsNullOrWhiteSpace($goldPath)) {
        $allSucceeded = $false
        Write-Log "Failed after ${goldTime}: '$buildDisplayName'" -Tag "Error"
        continue
    }
    if ($null -ne $script:CisBake) {
        [System.IO.File]::WriteAllText("$goldPath.cis.json", $script:CisBake.Report, (New-Object System.Text.UTF8Encoding($false)))
    }
    $goldName = [System.IO.Path]::GetFileNameWithoutExtension($goldPath)
    Write-Log "Runtime ${goldName}: $goldTime" -Tag "Info"
    $builtGolds += [pscustomobject]@{
        Name    = $goldName
        ImageId = $goldImageId
        Build   = ([string]$imageBuilds[$imageIndex].Version -replace "^10\.0\.", "")
        Lang    = $imageLanguage
        Disk    = ("{0:N2} GB {1}" -f ($runLayout.Disk / 1GB), $VhdType)
        Time    = $goldTime
    }
}

# The run in one table: what was built, what it is, how long each took.
Write-LogBreak
if ($builtGolds.Count -gt 0) {
    Write-Log "Built $(Format-Count -Count $builtGolds.Count -Noun 'gold'):" -Tag "Ok"
    $widthImage = ($builtGolds | ForEach-Object { $_.ImageId.Length } | Measure-Object -Maximum).Maximum
    $widthBuild = ($builtGolds | ForEach-Object { $_.Build.Length } | Measure-Object -Maximum).Maximum
    foreach ($gold in $builtGolds) {
        Write-Log ("  {0}  {1}  {2}  {3}  {4}  ({5})" -f $gold.Name, $gold.ImageId.PadRight($widthImage), $gold.Build.PadRight($widthBuild),
            $gold.Lang, $gold.Disk, $gold.Time) -Tag "Ok"
    }
}

if ($allSucceeded) {
    Complete-Script -ExitCode 0
}

$failed = $buildSpecs.Count - $builtGolds.Count
Write-Log "$(Format-Count -Count $failed -Noun 'gold') failed - see above" -Tag "Error"
Complete-Script -ExitCode 1
