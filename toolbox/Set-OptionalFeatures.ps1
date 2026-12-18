<#
.SYNOPSIS
    Applies the "Recommended & optional features" of New-Vhdx.ps1 to a running Windows.
.DESCRIPTION
    Standalone: copy this one file to the machine and run it INSIDE it, elevated. It
    detects whether the machine is a client, a server, Server Core or Server 2025, and
    offers the same ticks New-Vhdx.ps1 offers for that kind of image, in the same menu.

    What New-Vhdx.ps1 bakes into an offline gold, this writes into the live registry -
    the same keys and values. A ticked row is applied; an unticked row is left as it is,
    never undone. The CIS Benchmark is not offered: that is a bake plus Build-Vms.ps1.

    Two differences from the bake, both because the machine is running:
      - Ping and Remote Desktop firewall rules are created through the firewall cmdlets,
        with the names the bake gives them, so they are live at once.
      - The two per-user rows (Welcome Experience, Spotlight) go to the Default profile,
        for accounts created from now on, and to the account running this script.
        Other profiles that already exist are not touched.

    One row is not from New-Vhdx.ps1: "Remove built-in apps", client only, takes the
    preinstalled Store apps listed in $builtInApps off the machine for every user. It is
    the one row that removes something, and it is not undone by unticking it later.

    Restart afterwards: Prefer IPv4, Hotpatch ready and the power policy are read at boot.
.EXAMPLE
    .\Set-OptionalFeatures.ps1
#>
#Requires -RunAsAdministrator
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$scriptName = "Set-OptionalFeatures"

# ===========================================================================
# Menu - copied verbatim from New-Vhdx.ps1 so this file stands alone.
# ===========================================================================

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
    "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"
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


# ===========================================================================
# This script
# ===========================================================================

function Write-Log {
    param([string]$Message, [string]$Tag = "Info")
    $colors = @{ Info = "Gray"; Run = "Cyan"; Ok = "Green"; Warn = "Yellow"; Error = "Red" }
    $shown = if ($Tag -eq "Ok") { "o.k." } else { $Tag.ToLowerInvariant() }
    Write-Host (" {0} [ {1,-5} ] {2}" -f (Get-Date -Format "HH:mm:ss"), $shown, $Message) -ForegroundColor $colors[$Tag]
}

function Set-RegistryValue {
    param([string]$Path, [string]$Name, $Value, [string]$Type = "DWord")
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    Set-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -Type $Type -Force
}

function Add-InboundAllowRule {
    # Names, groups and descriptions are the ones New-Vhdx.ps1 bakes.
    param([string]$Name, [string]$DisplayName, [string]$Description, [string]$Group, [hashtable]$Match)
    if (Get-NetFirewallRule -Name $Name -ErrorAction SilentlyContinue) {
        Set-NetFirewallRule -Name $Name -Enabled True -Action Allow
        return
    }
    New-NetFirewallRule -Name $Name -DisplayName $DisplayName -Description $Description -Group $Group `
        -Direction Inbound -Action Allow @Match | Out-Null
}

function Set-CloudContentUserPolicy {
    # CloudContent.admx is User Configuration: Windows reads these from HKCU only.
    param([string[]]$ValueNames)

    foreach ($valueName in $ValueNames) {
        Set-RegistryValue -Path "HKCU:\Software\Policies\Microsoft\Windows\CloudContent" -Name $valueName -Value 1
    }

    # reg.exe, not the registry provider: the provider keeps handles open and the unload fails.
    $hiveRoot = "HKLM\OptionalFeaturesDefaultUser"
    & reg.exe load $hiveRoot (Join-Path -Path $env:SystemDrive -ChildPath "Users\Default\NTUSER.DAT") | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not load the Default user's hive (exit $LASTEXITCODE)" }
    try {
        foreach ($valueName in $ValueNames) {
            & reg.exe add "$hiveRoot\Software\Policies\Microsoft\Windows\CloudContent" /v $valueName /t REG_DWORD /d 1 /f | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "reg.exe add $valueName failed (exit $LASTEXITCODE)" }
        }
    }
    finally {
        & reg.exe unload $hiveRoot | Out-Null
    }
}

# Preinstalled Store apps the "Remove built-in apps" row takes off. Edit to taste.
$builtInApps = @(
    "Microsoft.Microsoft3DViewer",
    "Microsoft.WindowsAlarms",
    "Microsoft.Copilot",
    "Microsoft.549981C3F5F10",                  # Cortana
    "Microsoft.WindowsFeedbackHub",
    "Microsoft.ZuneVideo",
    "Microsoft.ZuneMusic",
    "Microsoft.GetHelp",
    "Microsoft.YourPhone",
    "microsoft.windowscommunicationsapps",      # Mail and Calendar
    "Microsoft.WindowsCamera",
    "Microsoft.WindowsMaps",
    "Microsoft.People",
    "Microsoft.MicrosoftSolitaireCollection",
    "Microsoft.MixedReality.Portal",
    "Microsoft.MicrosoftOfficeHub",
    "Microsoft.Office.OneNote",
    "Microsoft.OutlookForWindows",
    "Microsoft.MSPaint",
    "Microsoft.SkypeApp",
    "Microsoft.WindowsSoundRecorder",
    "Microsoft.MicrosoftStickyNotes",
    "Microsoft.BingWeather",
    "Microsoft.Getstarted",
    "Microsoft.Windows.DevHome",
    "Clipchamp.Clipchamp",
    "Microsoft.Todos",
    "Microsoft.BingNews",
    "MicrosoftCorporationII.QuickAssist",
    "Microsoft.PowerAutomateDesktop",
    "Microsoft.Whiteboard",
    "MicrosoftCorporationII.MicrosoftFamily",
    "Microsoft.MicrosoftJournal",
    "MicrosoftTeams",
    "Microsoft.BingSearch",
    "Microsoft.XboxApp",
    "Microsoft.GamingApp",
    "Microsoft.XboxGamingOverlay",
    "Microsoft.XboxGameOverlay",
    "Microsoft.XboxIdentityProvider",
    "Microsoft.XboxSpeechToTextOverlay",
    "Microsoft.Xbox.TCUI"
)

function Remove-BuiltInApps {
    # Windows 11: one removal per package covers every user, and the provisioned copy is
    # left alone. Windows 10 has no -AllUsers removal, so it goes user by user and the
    # provisioned copy goes too, or the app comes back with the next new profile.
    param([string[]]$AppNames, [bool]$IsWindows11)

    $removed = 0
    $failed = 0
    foreach ($appName in $AppNames) {
        foreach ($package in @(Get-AppxPackage -Name $appName -AllUsers -ErrorAction SilentlyContinue)) {
            try {
                if ($IsWindows11) {
                    Remove-AppxPackage -Package $package.PackageFullName -AllUsers -ErrorAction Stop
                }
                else {
                    foreach ($userInfo in $package.PackageUserInformation) {
                        if ("$userInfo" -match "^(S-1-5-\d+-\d+-\d+-\d+-\d+)") {
                            $userSid = $Matches[1]
                            Get-AppxPackage -User $userSid -Name $appName | Remove-AppxPackage -User $userSid -ErrorAction Stop
                        }
                    }
                }
                $removed++
                Write-Log "Removed $appName" -Tag "Ok"
            }
            catch {
                $failed++
                Write-Log "Could not remove ${appName}: $($_.Exception.Message)" -Tag "Warn"
            }
        }

        if (-not $IsWindows11) {
            foreach ($provisioned in @(Get-AppxProvisionedPackage -Online | Where-Object { $_.DisplayName -eq $appName })) {
                try {
                    Remove-AppxProvisionedPackage -Online -PackageName $provisioned.PackageName -ErrorAction Stop | Out-Null
                    Write-Log "Removed provisioned $appName" -Tag "Ok"
                }
                catch {
                    $failed++
                    Write-Log "Could not remove provisioned ${appName}: $($_.Exception.Message)" -Tag "Warn"
                }
            }
        }
    }

    Write-Log "$removed app package(s) removed" -Tag "Info"
    if ($failed -gt 0) { throw "$failed removal(s) failed" }
}

# ---- what is this machine ----
$os = Get-CimInstance -ClassName Win32_OperatingSystem
$isClient = ([int]$os.ProductType -eq 1)
$installationType = [string](Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion").InstallationType
$isServerCore = ($installationType -eq "Server Core")
$isServer2025 = (-not $isClient) -and ([int]$os.BuildNumber -ge 26100)
$isWindows11 = ([string]$os.Version -like "10.0.2*")
$kind = if ($isClient) { "Client" } elseif ($isServerCore) { "Server Core" } else { "Server" }

# ---- the features: what each tick does ----
$googleSearchUrl  = "https://www.google.com/search?q={searchTerms}"
$googleSuggestUrl = "https://www.google.com/complete/search?output=chrome&q={searchTerms}"
$policies = "HKLM:\SOFTWARE\Policies\Microsoft"
$control  = "HKLM:\SYSTEM\CurrentControlSet\Control"

$actions = @{
    rdp = {
        Set-RegistryValue -Path "$control\Terminal Server" -Name fDenyTSConnections -Value 0
        Set-RegistryValue -Path "$control\Terminal Server\WinStations\RDP-Tcp" -Name UserAuthentication -Value 1
        Add-InboundAllowRule -Name "Baked-RDP-TCP-In" -DisplayName "Remote Desktop (TCP-In)" -Description "Allow inbound RDP over TCP" -Group "Remote Desktop" -Match @{ Protocol = "TCP"; LocalPort = 3389 }
        Add-InboundAllowRule -Name "Baked-RDP-UDP-In" -DisplayName "Remote Desktop (UDP-In)" -Description "Allow inbound RDP over UDP" -Group "Remote Desktop" -Match @{ Protocol = "UDP"; LocalPort = 3389 }
    }
    ping = {
        Add-InboundAllowRule -Name "Baked-ICMPv4-Echo-In" -DisplayName "Allow ICMPv4 Echo Request (ping)" -Description "Allow inbound ping IPv4" -Group "Ping" -Match @{ Protocol = "ICMPv4"; IcmpType = 8 }
        Add-InboundAllowRule -Name "Baked-ICMPv6-Echo-In" -DisplayName "Allow ICMPv6 Echo Request (ping)" -Description "Allow inbound ping IPv6" -Group "Ping" -Match @{ Protocol = "ICMPv6"; IcmpType = 128 }
    }
    autode = {
        # Stops Windows from starting device encryption. A volume that is already encrypted stays so.
        Set-RegistryValue -Path "$control\BitLocker" -Name PreventDeviceEncryption -Value 1
    }
    power = {
        # Scheme and setting GUIDs are Windows' own, identical on every install.
        $powerSettings = "$policies\Power\PowerSettings"
        Set-RegistryValue -Path $powerSettings -Name ActivePowerScheme -Value "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c" -Type String   # High performance
        foreach ($settingGuid in "3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e", "29f6c1db-86da-48c5-9fdb-f2b67b1f44da") {                 # display off after, sleep after
            Set-RegistryValue -Path "$powerSettings\$settingGuid" -Name ACSettingIndex -Value 0
            Set-RegistryValue -Path "$powerSettings\$settingGuid" -Name DCSettingIndex -Value 0
        }
        & powercfg.exe /hibernate off
        if ($LASTEXITCODE -ne 0) { Write-Log "powercfg could not turn hibernation off (exit $LASTEXITCODE) - left as it was" -Tag "Warn" }
    }
    signin = {
        Set-RegistryValue -Path "$policies\Control Panel\International" -Name BlockUserInputMethodsForSignIn -Value 1
    }
    preferipv4 = {
        # DisabledComponents 0x20: IPv4 ahead of IPv6 in the prefix policies, IPv6 stays on.
        Set-RegistryValue -Path "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters" -Name DisabledComponents -Value 32
    }
    edge = {
        $edge = "$policies\Edge"
        $managedSearchEngines = '[{"suggest_url": "' + $googleSuggestUrl + '", "image_search_url": "", "name": "Google", "keyword": "google", "is_default": true, "search_url": "' + $googleSearchUrl + '"}]'
        Set-RegistryValue -Path $edge -Name ManagedSearchEngines            -Value $managedSearchEngines -Type String
        Set-RegistryValue -Path $edge -Name DefaultSearchProviderEnabled    -Value 1
        Set-RegistryValue -Path $edge -Name DefaultSearchProviderName       -Value "Google"          -Type String
        Set-RegistryValue -Path $edge -Name DefaultSearchProviderSearchURL  -Value $googleSearchUrl  -Type String
        Set-RegistryValue -Path $edge -Name DefaultSearchProviderSuggestURL -Value $googleSuggestUrl -Type String
        Set-RegistryValue -Path $edge -Name QuickSearchShowMiniMenu          -Value 0
        Set-RegistryValue -Path $edge -Name HideFirstRunExperience           -Value 1
        Set-RegistryValue -Path $edge -Name NewTabPageSearchBox              -Value "redirect"        -Type String
        Set-RegistryValue -Path $edge -Name NewTabPageContentEnabled         -Value 0
        Set-RegistryValue -Path $edge -Name NewTabPageAllowedBackgroundTypes -Value 3
        Set-RegistryValue -Path $edge -Name NewTabPageHideDefaultTopSites    -Value 1
        Set-RegistryValue -Path $edge -Name DiagnosticData                   -Value 1
    }
    svrmgr = {
        Set-RegistryValue -Path "$policies\Windows\Server\ServerManager" -Name DoNotOpenAtLogon -Value 1
    }
    hotpatch = {
        $secureBoot = $false
        try { $secureBoot = [bool](Confirm-SecureBootUEFI -ErrorAction Stop) } catch { }   # throws on BIOS / Generation 1
        if (-not $secureBoot) { Write-Log "Secure Boot is off - VBS is configured but will not run until it is on" -Tag "Warn" }
        Set-RegistryValue -Path "$control\DeviceGuard" -Name EnableVirtualizationBasedSecurity -Value 1
        Set-RegistryValue -Path "$control\DeviceGuard" -Name RequirePlatformSecurityFeatures -Value 1
    }
    welcome       = { Set-CloudContentUserPolicy -ValueNames "DisableWindowsSpotlightWindowsWelcomeExperience" }
    spotlight     = { Set-CloudContentUserPolicy -ValueNames "DisableWindowsSpotlightFeatures" }
    searchsuggest = { Set-RegistryValue -Path "$policies\Windows\Explorer" -Name DisableSearchBoxSuggestions -Value 1 }
    apps          = { Remove-BuiltInApps -AppNames $builtInApps -IsWindows11 $isWindows11 }
    signinanim    = { Set-RegistryValue -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" -Name EnableFirstLogonAnimation -Value 0 }
}

# ---- the menu: rows, sections and defaults as New-Vhdx.ps1 has them ----
$featureItems = @(
    [PSCustomObject]@{ Id = "rdp";  Label = "Remote Desktop (RDP)"; Selected = $true; Section = "Recommended" }
    [PSCustomObject]@{ Id = "ping"; Label = "ICMP echo (ping)";     Selected = $true; Section = "Recommended" }
)
if ($isClient) {
    $featureItems += [PSCustomObject]@{ Id = "autode"; Label = "Prevent automatic BitLocker device encryption"; Selected = $true; Section = "Recommended (Client)" }
    $featureItems += [PSCustomObject]@{ Id = "power"; Label = "VM power plan (High performance, display/sleep never, no hibernation)"; Selected = $true; Section = "Recommended (Client)" }
}
$featureItems += [PSCustomObject]@{ Id = "signin"; Label = "Block per-user input methods on sign-in screen (STIG)"; Selected = $false; Section = "Optional" }
$featureItems += [PSCustomObject]@{ Id = "preferipv4"; Label = "Prefer IPv4 over IPv6 (IPv6 stays on)"; Selected = $false; Section = "Optional" }
if (-not $isServerCore) {
    $featureItems += [PSCustomObject]@{ Id = "edge"; Label = "Microsoft Edge Config (Google search, no first run, clean new tab)"; Selected = $false; Section = "Optional" }
}
if (-not $isClient) {
    $featureItems += [PSCustomObject]@{ Id = "svrmgr"; Label = "Suppress Server Manager at logon"; Selected = $false; Section = "Optional (Server)" }
}
if ($isServer2025) {
    $featureItems += [PSCustomObject]@{ Id = "hotpatch"; Label = "Hotpatch ready (Virtualization-based Security on, Server 2025)"; Selected = $false; Section = "Optional (Server)" }
}
if ($isClient) {
    $featureItems += [PSCustomObject]@{ Id = "welcome"; Label = "Suppress Getting Started / Welcome Experience"; Selected = $false; Section = "Optional (Client)" }
    $featureItems += [PSCustomObject]@{ Id = "signinanim"; Label = "Suppress first sign-in animation"; Selected = $false; Section = "Optional (Client)" }
    $featureItems += [PSCustomObject]@{ Id = "spotlight"; Label = "Turn off Windows Spotlight (Enterprise / Education)"; Selected = $false; Section = "Optional (Client)" }
    $featureItems += [PSCustomObject]@{ Id = "searchsuggest"; Label = "No web suggestions in the search box"; Selected = $false; Section = "Optional (Client)" }
    $featureItems += [PSCustomObject]@{ Id = "apps"; Label = "Remove built-in apps (Copilot, Teams, Outlook, Xbox, ... $($builtInApps.Count) in all, for every user)"; Selected = $false; Section = "Optional (Client)" }
}

$answer = Show-MultiSelectMenu -Title "Recommended & optional features" -Items $featureItems -AllowEmpty `
    -Heading "Features" -HeadingHint "Ticked rows are applied to this machine, unticked rows are left as they are" `
    -StatusLines ([ordered]@{ os = [string]$os.Caption; build = [string]$os.BuildNumber; type = $kind })

if ($null -eq $answer) {
    Write-Log "Cancelled - nothing changed" -Tag "Warn"
    exit 0
}
if (@($answer).Count -eq 0) {
    Write-Log "Nothing ticked - nothing changed" -Tag "Info"
    exit 0
}

# ---- apply: one failing row does not stop the others ----
$failed = 0
foreach ($item in $featureItems) {
    if (@($answer) -notcontains $item.Id) { continue }
    Write-Log $item.Label -Tag "Run"
    try {
        & $actions[$item.Id]
        Write-Log "$($item.Label) - done" -Tag "Ok"
    }
    catch {
        $failed++
        Write-Log "$($item.Label) - failed: $($_.Exception.Message)" -Tag "Error"
    }
}

if ($failed -gt 0) {
    Write-Log "$failed of $(@($answer).Count) failed - see above" -Tag "Error"
    exit 1
}
Write-Log "All applied. Restart ${env:COMPUTERNAME}: some of these are only read at boot" -Tag "Ok"
