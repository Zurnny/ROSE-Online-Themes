<# :
@echo off
cls
rem  ---------------------------------------------------------------------------
rem   UPDATE ROSE THEMES
rem
rem   Opens a small window that puts themes for ROSE Online in your game folder
rem   and keeps them up to date:
rem     - Steampunk and ROSE + Extras, the two full themes
rem     - ROSE Add-ons, the game's normal look with only the add-ons you tick
rem   They come from  https://github.com/Zurnny/ROSE-Online-Themes
rem
rem   How to use it: put this file in your ROSE Online folder (usually
rem   C:\Program Files\ROSE Online) or in a folder inside it, close the game,
rem   and double-click it.
rem   Start it again any time to update, or to add and remove add-ons.
rem
rem   What it changes: only these folders, nothing else of the game.
rem       Data\ui\themes\steampunk
rem       Data\ui\themes\rose_extras
rem       Data\ui\themes\rose_addons
rem   They are replaced as a whole, so changes you made to their files yourself
rem   are gone afterwards. Your settings in the game stay.
rem
rem   It asks for no names or passwords, and it only runs when you start it.
rem   This is plain text: right-click it and choose Edit to read all of it.
rem  ---------------------------------------------------------------------------
title Update ROSE themes
echo.
echo   The window opens in a moment.
echo   This black one belongs to it and closes by itself.
set "SELF=%~f0"
set "ASKED=%~1"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -WindowStyle Minimized -Command "Invoke-Expression (Get-Content -Raw -LiteralPath $env:SELF)"
if errorlevel 1 pause
exit /b
#>

$ErrorActionPreference = 'Stop'
$Page      = 'https://github.com/Zurnny/ROSE-Online-Themes'
$ThemesZip = 'https://raw.githubusercontent.com/Zurnny/ROSE-Online-Themes/main/ROSE%20themes%20-%20Steampunk%20and%20Extras.zip'
$AddonsZip = 'https://raw.githubusercontent.com/Zurnny/ROSE-Online-Themes/main/updater/ROSE%20add-ons.zip'
$AddonsTxt = 'https://raw.githubusercontent.com/Zurnny/ROSE-Online-Themes/main/updater/add-ons.txt'
$Full      = 'steampunk', 'rose_extras'
$Mark      = 'updater.txt'      # in each theme's folder: which version this is
$archive   = $null              # the zip that is open
$client    = $null              # the download that is running
$busy      = $false
$taken     = $false             # "ROSE Add-ons" was taken out on purpose
$list      = @()                # the add-ons there are
$stop      = $false             # the window was closed while something ran
$part      = 0.0                # how full the bar is: 0 to 1
$files     = 0                  # unpacked so far
$filesAll  = 0                  # to unpack

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072   # TLS 1.2
[Windows.Forms.Application]::EnableVisualStyles()

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Path-Of { return [IO.Path]::Combine([string[]]$args) }
function Has($path) { return (Test-Path -LiteralPath $path) }
function Folder($path) { [void][IO.Directory]::CreateDirectory($path) }
function Box($text, $buttons, $icon) {
    if (-not $buttons) { $buttons = 'OK' }
    if (-not $icon) { $icon = 'Information' }
    $over = New-Object Windows.Forms.Form -Property @{ TopMost = $true }   # so it can't open behind another window
    return [string][Windows.Forms.MessageBox]::Show($over, $text, 'ROSE themes', $buttons, $icon)
}
function Nice($text) { throw (New-Object InvalidOperationException ("SAY:$text")) }   # stop, and tell why in plain words
function Color($r, $g, $b) { return [Drawing.Color]::FromArgb($r, $g, $b) }
function Tell($text, $kind) {   # the line at the bottom of the window
    $color = Color 225 225 220
    if ($kind -eq 'good') { $color = Color 130 215 120 }
    if ($kind -eq 'warn') { $color = Color 250 200 90 }
    if ($kind -eq 'bad')  { $color = Color 255 130 120 }
    $status.ForeColor = $color
    $status.Text = $text
    [Windows.Forms.Application]::DoEvents()
}

# The bar beside "Update all": how much is done, of how much
function Fill($done, $all) {
    $now = 0.0
    if ($all -gt 0) { $now = [Math]::Min(1.0, [double]$done / $all) }
    if ($now -ne $script:part) { $script:part = $now; $bar.Invalidate() }
}
function MB($bytes) { return [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:0.00}', $bytes / 1000000.0) }

function Is-Rose($folder) {
    if (-not $folder) { return $false }
    foreach ($part in 'trose.exe', 'rose-updater.exe', 'Data/ui/themes') {
        if (Has (Path-Of $folder $part)) { return $true }
    }
    return $false
}

# GitHub gives each version of a file a tag. This asks for the tag and the size only.
function Ask-GitHub($url) {
    $request = [Net.WebRequest]::Create($url)
    $request.Method = 'HEAD'
    $request.Timeout = 20000
    $answer = $request.GetResponse()
    try { return @{ Tag = (([string]$answer.Headers['ETag']) -replace '^W/', '' -replace '"', ''); Size = $answer.ContentLength } }
    finally { $answer.Close() }
}
# Which version of a theme is here: its tag, '?' if it was put there by hand, '' if it isn't there.
function Here($theme) {
    if (-not (Has (Path-Of $place $theme 'theme.toml'))) { return '' }
    $file = Path-Of $place $theme $Mark
    if (Has $file) { return [IO.File]::ReadAllText($file).Trim() }
    return '?'
}
# Each add-on is a folder in "addons". One that isn't installed says so in its addon.html.
function Installed-Addons {
    $found = @{}
    $folder = Path-Of $place 'rose_addons' 'addons'
    if (Has $folder) {
        foreach ($d in [IO.Directory]::GetDirectories($folder)) {
            $file = Path-Of $d 'addon.html'
            if ((Has $file) -and -not [IO.File]::ReadAllText($file).Contains('is not installed')) { $found[[IO.Path]::GetFileName($d)] = $true }
        }
    }
    return $found
}

# The theme has a folder for every add-on there was when it was made. No folder: that add-on is newer.
function Is-New($id) {
    $folder = Path-Of $place 'rose_addons' 'addons'
    return ((Has $folder) -and -not (Has (Path-Of $folder $id)))
}

function Download($url, $file, $what, $size) {
    Fill 0 1
    Tell "Downloading $what"
    $seen = -1
    if ($script:stop) { Nice 'Stopped. Nothing was changed.' }
    $script:client = New-Object Net.WebClient
    try {
        $task = $client.DownloadFileTaskAsync($url, $file)
        while (-not $task.IsCompleted) {
            if ($size -gt 0 -and (Has $file)) {
                $have = (New-Object IO.FileInfo $file).Length
                if ($have -ne $seen) { $seen = $have; Fill $have $size; Tell "Downloading $what - $(MB $have) / $(MB $size) MB" }
            }
            [Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 40
        }
        if ($task.IsCanceled) { Nice 'Stopped. Nothing was changed.' }
        if ($task.IsFaulted) {
            $why = $task.Exception.GetBaseException()
            if ($why -is [Net.WebException] -and $why.Status -eq 'RequestCanceled') { Nice 'Stopped. Nothing was changed.' }
            Nice "The download didn't work, so nothing was changed. Try again later. ($($why.Message))"
        }
        Fill 1 1
        if ($size -gt 0) { Tell "Downloading $what - $(MB $size) / $(MB $size) MB" }
    } finally { $client.Dispose(); $script:client = $null }
}
function Open-Zip($file) {
    try { $script:archive = [IO.Compression.ZipFile]::OpenRead($file) }
    catch { Nice 'The download is damaged, so nothing was changed. Try again in a few minutes.' }
}
function Close-Zip { if ($script:archive) { $script:archive.Dispose(); $script:archive = $null } }
# How many files Unpack will find under these folders, for the bar
function Count-Files($folders) {
    $script:files = 0
    $script:filesAll = 0
    foreach ($entry in $archive.Entries) {
        $name = $entry.FullName.Replace('\', '/')
        if ($name.EndsWith('/')) { continue }
        foreach ($under in $folders) { if ($name.StartsWith($under)) { $script:filesAll++ } }
    }
    Fill 0 1
}
# Unpacks what is under one folder of the zip. Nothing that leads out of the folder, and nothing Windows could run.
function Unpack($under, $to, $what) {
    $count = 0
    foreach ($entry in $archive.Entries) {
        $name = $entry.FullName.Replace('\', '/')
        if (-not $name.StartsWith($under) -or $name.EndsWith('/')) { continue }
        $rest = $name.Substring($under.Length)
        if ($rest -match '(^|/)\.\.(/|$)|:|^/' -or $rest -match '\.(exe|dll|com|scr|msi|bat|cmd|ps1|vbs|js|hta|lnk|reg)$') {
            Nice "There is a file in the zip that doesn't belong in a theme ($rest), so nothing was changed."
        }
        $file = Path-Of $to $rest
        Folder ([IO.Path]::GetDirectoryName($file))
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $file, $true)
        $count++
        $script:files++
        if ($files % 4 -eq 0 -or $files -eq $filesAll) { Fill $files $filesAll; Tell "Installing $what - $files / $filesAll" }
    }
    return $count
}
# The new folder takes the old one's place. The old one goes aside first, and comes back if anything goes wrong.
function Swap($theme) {
    $there = Path-Of $place $theme
    $old   = Path-Of $work 'old' $theme
    Folder (Path-Of $work 'old')
    $had = Has $there
    if ($had) { [IO.Directory]::Move($there, $old) }
    try { [IO.Directory]::Move((Path-Of $work 'new' $theme), $there) }
    catch {
        if ($had) { [IO.Directory]::Move($old, $there) }
        throw
    }
}
function Wait-For-Game {
    while (Get-Process -Name 'trose' -ErrorAction SilentlyContinue) {
        if ((Box 'ROSE Online is running. Close the game, then click Retry.' 'RetryCancel' 'Warning') -ne 'Retry') { Nice 'Stopped. Nothing was changed.' }
    }
}
# Takes the temporary folder away. Not while an old theme in it is the only copy.
function Clean-Up {
    Close-Zip
    if (-not (Has $work)) { return }
    foreach ($theme in ($Full + 'rose_addons')) {
        if ((Has (Path-Of $work 'old' $theme)) -and -not (Has (Path-Of $place $theme)) -and -not $script:taken) { return }
    }
    Remove-Item -LiteralPath $work -Recurse -Force
    $script:taken = $false
}

# ---------------------------------------------------------------------------
#  What the buttons do
# ---------------------------------------------------------------------------
function Put-Full {
    $file = Path-Of $work 'themes.zip'
    Download $ThemesZip $file 'Steampunk and ROSE + Extras' $newFull.Size
    Open-Zip $file
    Count-Files @($Full | ForEach-Object { "Data/ui/themes/$_/" })
    foreach ($theme in $Full) {
        $count = Unpack "Data/ui/themes/$theme/" (Path-Of $work 'new' $theme) 'Steampunk and ROSE + Extras'
        if ($count -lt 50 -or -not (Has (Path-Of $work 'new' $theme 'theme.toml'))) { Nice 'The zip on the page isn''t complete, so nothing was changed. Try again later.' }
        [IO.File]::WriteAllText((Path-Of $work 'new' $theme $Mark), $newFull.Tag)
    }
    Close-Zip
    Wait-For-Game
    foreach ($theme in $Full) { Swap $theme }
    Tell 'Done. Pick Steampunk or ROSE + Extras in the game: Options > Interface > Theme.' 'good'
}
function Put-Addons {
    $picked = @($boxes | Where-Object { $_.Checked })
    if ($picked.Count -eq 0) { Nice 'Tick at least one add-on first.' }
    $file = Path-Of $work 'add-ons.zip'
    Download $AddonsZip $file 'the add-ons' $newAddons.Size
    Open-Zip $file
    Count-Files (@('Data/ui/themes/rose_addons/') + @($picked | ForEach-Object { "add-ons/$($_.Tag.Id)/" }))
    $new = Path-Of $work 'new' 'rose_addons'
    $count = Unpack 'Data/ui/themes/rose_addons/' $new 'the add-ons'
    if ($count -lt 50 -or -not (Has (Path-Of $new 'theme.toml'))) { Nice 'The zip on the page isn''t complete, so nothing was changed. Try again later.' }
    foreach ($b in $picked) { [void](Unpack "add-ons/$($b.Tag.Id)/" (Path-Of $new 'addons' $b.Tag.Id) 'the add-ons') }
    [IO.File]::WriteAllText((Path-Of $new $Mark), $newAddons.Tag)
    Close-Zip
    Wait-For-Game
    Swap 'rose_addons'
    $word = 'add-ons'
    if ($picked.Count -eq 1) { $word = 'add-on' }
    Tell "Done, with $($picked.Count) $word. Pick ROSE Add-ons in the game: Options > Interface > Theme." 'good'
}
function Take-Out {
    $text = "This takes the theme ""ROSE Add-ons"" out of your game folder. Your settings in the game stay.`n`nPick another theme in the game first, under Options > Interface > Theme.`n`nTake it out?"
    if ((Box $text 'YesNo' 'Question') -ne 'Yes') { Nice 'Nothing was changed.' }
    Wait-For-Game
    Folder (Path-Of $work 'old')
    [IO.Directory]::Move((Path-Of $place 'rose_addons'), (Path-Of $work 'old' 'rose_addons'))
    $script:taken = $true
    Tell 'ROSE Add-ons is out of your game folder.' 'good'
}
# Which of the two are here and not the newest
function Old-Ones {
    $old = @()
    if (-not ($newFull -and $newAddons)) { return $old }
    foreach ($theme in $Full) { if ((Here $theme) -ne '' -and (Here $theme) -ne $newFull.Tag -and $old -notcontains 'full') { $old += 'full' } }
    if ((Here 'rose_addons') -ne '' -and (Here 'rose_addons') -ne $newAddons.Tag) { $old += 'addons' }
    return $old
}
function Update-All {
    $old = @(Old-Ones)
    if ($old -contains 'addons' -and @($boxes | Where-Object { $_.Checked }).Count -eq 0) { Nice 'Tick at least one add-on, or take ROSE Add-ons out with the button.' }
    if ($old -contains 'full') { Put-Full }
    if ($old -contains 'addons') { Put-Addons }
    Tell 'Done. Everything is the newest version now.' 'good'
}
# Runs one of them: the buttons wait, and what goes wrong is told in the window.
function Run($action) {
    if ($script:busy) { return }
    $script:busy = $true
    $script:stop = $false
    Show-State
    Fill 0 1
    $status.Height = 24        # makes room for the bar
    $bar.Visible = $true
    try {
        Folder $work
        & $action
    } catch {
        $why = $_.Exception.GetBaseException().Message
        if ($why.StartsWith('SAY:')) { Tell $why.Substring(4) 'warn' }
        else { Tell "That didn't work: $why Close the game and any window that shows the theme folders, then try again." 'bad' }
    }
    try { Clean-Up } catch { }   # (what can't be removed now goes at the next start)
    $bar.Visible = $false
    $status.Height = 64
    $script:busy = $false
    Show-State
}

# ---------------------------------------------------------------------------
#  The window
# ---------------------------------------------------------------------------
$form = New-Object Windows.Forms.Form
$form.Text = 'ROSE themes and add-ons'
$form.AutoScaleMode = 'None'
$form.ClientSize = New-Object Drawing.Size(790, 628)
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'
$form.BackColor = Color 26 26 24
$form.ForeColor = Color 240 240 235
$form.Font = New-Object Drawing.Font('Segoe UI', 9)
$bold = New-Object Drawing.Font('Segoe UI', 11, [Drawing.FontStyle]::Bold)

function Put($control, $parent, $x, $y, $w, $h, $text) {
    $control.SetBounds($x, $y, $w, $h)
    if ($text) { $control.Text = $text }
    $parent.Controls.Add($control)
    return $control
}
function Line($parent, $x, $y, $w, $h, $text) {
    $l = New-Object Windows.Forms.Label
    $l.UseMnemonic = $false
    return (Put $l $parent $x $y $w $h $text)
}
function Button($parent, $x, $y, $w, $h, $text, $main) {
    $b = New-Object Windows.Forms.Button
    $b.UseMnemonic = $false
    $b.FlatStyle = 'Flat'
    $b.FlatAppearance.BorderColor = Color 150 145 130
    $b.BackColor = Color 58 56 50
    if ($main) { $b.BackColor = Color 130 45 35 }
    $b.Cursor = 'Hand'
    return (Put $b $parent $x $y $w $h $text)
}
function Area($y, $h) {
    $p = New-Object Windows.Forms.Panel
    $p.BackColor = Color 38 38 35
    $p.BorderStyle = 'FixedSingle'
    return (Put $p $form 14 $y 762 $h '')
}

$where = Line $form 14 10 762 20 ''
$where.ForeColor = Color 180 180 172
$where.AutoEllipsis = $true

$a = Area 36 92
$t = Line $a 12 8 540 24 'Steampunk and ROSE + Extras'
$t.Font = $bold; $t.ForeColor = Color 243 156 18
[void](Line $a 12 34 560 20 'Both full themes. Every add-on is in them, and you can switch each on or off in the game.')
$stateFull = Line $a 12 58 560 20 ''
$goFull = Button $a 600 26 146 36 'Install' $true

$b2 = Area 138 408
$t = Line $b2 12 8 540 24 'ROSE Add-ons'
$t.Font = $bold; $t.ForeColor = Color 243 156 18
[void](Line $b2 12 34 560 20 'The game''s normal look, with only the add-ons you tick.')
$stateAddons = Line $b2 12 58 560 20 ''
$goAddons = Button $b2 600 26 146 36 'Install' $true
$about = Line $b2 12 326 734 38 ''
$about.ForeColor = Color 205 205 196
$all  = Button $b2 12 368 90 28 'Tick all'
$none = Button $b2 108 368 90 28 'Untick all'
$out  = Button $b2 560 368 186 28 'Remove ROSE Add-ons'

$status = Line $form 14 553 500 64 ''
$bar = New-Object Windows.Forms.PictureBox      # (a picture box doesn't flicker)
$bar = Put $bar $form 14 580 500 34 ''
$bar.Visible = $false
$bar.Add_Paint({
    param($from, $on)
    $g = $on.Graphics
    $w = $bar.Width; $h = $bar.Height
    $long = [int]($w * $script:part)
    $g.Clear((Color 14 14 13))
    if ($long -gt 0) {
        $blue = New-Object Drawing.SolidBrush (Color 40 105 215)
        $g.FillRectangle($blue, 0, 0, $long, $h)
        $blue.Dispose()
    }
    $edge = New-Object Drawing.Pen (Color 90 88 80)
    $g.DrawRectangle($edge, 0, 0, $w - 1, $h - 1)
    $edge.Dispose()
    # The number sits at the end of the blue, or beside it while that is too short
    $text = "$([int][Math]::Floor(100 * $script:part))%"
    $size = $g.MeasureString($text, $bold)
    $x = $long - $size.Width - 6
    if ($x -lt 6) { $x = $long + 6 }
    $g.DrawString($text, $bold, [Drawing.Brushes]::White, [single]$x, [single](($h - $size.Height) / 2))
})
$goAll = Button $form 522 580 146 34 'Update all' $true
$close = Button $form 676 580 100 34 'Close'
$boxes = @()

# Red when there is something to do
function Paint-Button($b) {
    $b.BackColor = Color 58 56 50
    if ($b.Enabled -and $b.Text -ne 'Install again') { $b.BackColor = Color 130 45 35 }
}
# Texts and buttons, from what is in the folder and what is ticked
function Show-State {
    $free = -not $script:busy
    $close.Enabled = $true
    $ready = $newFull -and $newAddons
    $have = Here $Full[0]
    if ((Here $Full[1]) -ne $have) { $have = '?' }
    $goFull.Text = 'Install'
    if ($have -eq '') { $stateFull.Text = 'Not installed'; $stateFull.ForeColor = Color 180 180 172 }
    elseif (-not $ready) { $stateFull.Text = 'Installed'; $stateFull.ForeColor = Color 180 180 172 }
    elseif ($have -eq $newFull.Tag) { $stateFull.Text = 'Installed, and the newest version'; $stateFull.ForeColor = Color 130 215 120; $goFull.Text = 'Install again' }
    elseif ($have -eq '?') { $stateFull.Text = 'Put in by hand, so I can''t tell how new it is'; $stateFull.ForeColor = Color 250 200 90; $goFull.Text = 'Update' }
    else { $stateFull.Text = 'There is a newer version'; $stateFull.ForeColor = Color 250 200 90; $goFull.Text = 'Update' }
    $goFull.Enabled = $free -and $ready
    Paint-Button $goFull

    $have = Here 'rose_addons'
    $in = Installed-Addons
    $ticked = 0; $other = $false
    foreach ($box in $boxes) {
        $box.Enabled = $free
        $box.Text = $box.Tag.Name; $box.ForeColor = Color 240 240 235
        if ($have -ne '' -and (Is-New $box.Tag.Id)) { $box.Text += '  (new)'; $box.ForeColor = Color 250 200 90 }
        if ($box.Checked) { $ticked++ }
        if ($box.Checked -ne [bool]$in[$box.Tag.Id]) { $other = $true }
    }
    $goAddons.Text = 'Install'
    $n = "$($in.Count) add-ons"
    if ($in.Count -eq 1) { $n = '1 add-on' }
    if ($have -eq '') { $stateAddons.Text = 'Not installed'; $stateAddons.ForeColor = Color 180 180 172 }
    elseif (-not $ready) { $stateAddons.Text = "Installed, with $n"; $stateAddons.ForeColor = Color 180 180 172 }
    elseif ($have -eq $newAddons.Tag) { $stateAddons.Text = "Installed with $n, and the newest version"; $stateAddons.ForeColor = Color 130 215 120; $goAddons.Text = 'Install again' }
    else { $stateAddons.Text = "Installed with $n, and there is a newer version"; $stateAddons.ForeColor = Color 250 200 90; $goAddons.Text = 'Update' }
    if ($have -ne '' -and $other -and $goAddons.Text -ne 'Update') { $goAddons.Text = 'Save my choice' }
    $goAddons.Enabled = $free -and $ready -and $ticked -gt 0
    Paint-Button $goAddons
    $old = @(Old-Ones)
    $goAll.Visible = (Here $Full[0]) -ne '' -or (Here $Full[1]) -ne '' -or $have -ne ''
    $goAll.Text = 'Update all'
    if ($ready -and $old.Count -eq 0) { $goAll.Text = 'All up to date' }
    $goAll.Enabled = $free -and $old.Count -gt 0
    Paint-Button $goAll
    $all.Enabled = $free -and $boxes.Count -gt 0
    $none.Enabled = $all.Enabled
    $out.Visible = $have -ne ''
    $out.Enabled = $free
}
function Tick-All($yes) {
    $script:busy = $true
    foreach ($box in $boxes) { $box.Checked = $yes }
    $script:busy = $false
    Show-State
}
$tell = 'Point at an add-on to read about it. Untick one and click Save my choice to take it out again.'

# Asks GitHub what is new, and fills in the list
function Look-Up {
    Tell 'Looking for newer versions ...'
    try {
        $script:newFull = Ask-GitHub $ThemesZip
        $script:newAddons = Ask-GitHub $AddonsZip
        $web = New-Object Net.WebClient
        try { $text = $web.DownloadString($AddonsTxt) } finally { $web.Dispose() }
    } catch {
        $script:newFull = $null
        Show-State
        Tell "I can't reach the themes on GitHub. Check your internet connection and start this again. ($($_.Exception.GetBaseException().Message))" 'warn'
        return
    }
    foreach ($line in ($text -split "`r?`n")) {
        $p = $line.Split('|')
        if ($p.Count -ge 3 -and $p[0] -match '^[a-z0-9_]+$') { $script:list += New-Object PSObject -Property @{ Id = $p[0]; Name = $p[1]; About = $p[2] } }
    }
    $in = Installed-Addons
    $rows = [int][Math]::Ceiling($list.Count / 3.0)
    $step = [Math]::Min(21, [int][Math]::Floor(240 / [Math]::Max(1, $rows)))   # a longer list: the rows move closer together
    $script:busy = $true
    for ($i = 0; $i -lt $list.Count; $i++) {
        $box = New-Object Windows.Forms.CheckBox
        $box.UseMnemonic = $false
        $box.Tag = $list[$i]
        $box.Checked = [bool]$in[$list[$i].Id]
        $box.Add_CheckedChanged({ if (-not $script:busy) { Show-State } })
        $box.Add_MouseEnter({ $about.Text = "$($this.Tag.Name): $($this.Tag.About)" })
        $box.Add_Enter({ $about.Text = "$($this.Tag.Name): $($this.Tag.About)" })
        $script:boxes += (Put $box $b2 (14 + 246 * [Math]::Floor($i / $rows)) (84 + $step * ($i % $rows)) 240 $step $list[$i].Name)
    }
    $script:busy = $false
    $about.Text = $tell
    Show-State
    $new = @($boxes | Where-Object { $_.Text.EndsWith('(new)') } | ForEach-Object { $_.Tag.Name })
    if ($new.Count -eq 1) { Tell "New add-on: $($new[0]). Tick it if you want it. Then close the game and click Update all." 'warn' }
    elseif ($new.Count -gt 1) { Tell "There are $($new.Count) new add-ons. Tick the ones you want. Then close the game and click Update all." 'warn' }
    elseif (@(Old-Ones).Count -gt 0) { Tell 'There is a newer version. Close the game, then click Update all.' 'warn' }
    else { Tell 'Close the game before you install or change something.' }
}

$goFull.Add_Click({ Run { Put-Full } })
$goAddons.Add_Click({ Run { Put-Addons } })
$goAll.Add_Click({ Run { Update-All } })
$out.Add_Click({ Run { Take-Out }; if ((Here 'rose_addons') -eq '') { Tick-All $false } })
$all.Add_Click({ Tick-All $true })
$none.Add_Click({ Tick-All $false })
$close.Add_Click({ $form.Close() })
$form.Add_FormClosing({
    if ($script:busy) {   # a download is stopped; the short part after it is finished first
        $_.Cancel = $true
        $script:stop = $true
        if ($script:client) { $script:client.CancelAsync() }
    }
})

# ---------------------------------------------------------------------------
#  Start: find the ROSE Online folder. Where this file is, above it, or a usual place.
# ---------------------------------------------------------------------------
try {
    $here = [IO.Path]::GetDirectoryName($env:SELF)
    $game = $null
    # (a download from GitHub is often unzipped into a folder of its own: so the folders above this one count too)
    $folder = $here
    for ($i = 0; $i -lt 5 -and $folder -and -not $game; $i++) {
        if (Is-Rose $folder) { $game = $folder }
        $folder = [IO.Path]::GetDirectoryName($folder)
    }
    if (-not $game) {
        $usual = @()
        if ($env:ProgramFiles) { $usual += (Path-Of $env:ProgramFiles 'ROSE Online') }
        if (${env:ProgramFiles(x86)}) { $usual += (Path-Of ${env:ProgramFiles(x86)} 'ROSE Online') }
        if ($env:LOCALAPPDATA) { $usual += (Path-Of $env:LOCALAPPDATA 'Programs' 'ROSE Online') }
        foreach ($folder in $usual) { if (-not $game -and (Is-Rose $folder)) { $game = $folder } }
    }
    if (-not $game) {
        [void](Box 'I can''t find ROSE Online. Put this file in your ROSE Online folder and start it again there.' 'OK' 'Warning')
        exit 0
    }
    if (Has (Path-Of $game 'updater' 'themes.json')) {
        [void](Box "A launcher already keeps the themes in this folder up to date, so nothing was changed.`n`n$game`n`nIs your ROSE Online in another folder? Put this file in that one and start it there.")
        exit 0
    }
    $place = Path-Of $game 'Data' 'ui' 'themes'
    $work  = Path-Of $game 'Data' 'ui' 'theme update'   # only while this runs

    # May I write there? If not, Windows asks for administrator permission.
    try {
        Folder $place
        $try = Path-Of $place 'updater-test.tmp'
        [IO.File]::WriteAllText($try, 'test')
        [IO.File]::Delete($try)
    } catch {
        if ($env:ASKED -eq 'admin') { [void](Box "Windows doesn't let me write in this folder:`n`n$place" 'OK' 'Error'); exit 0 }
        if ((Box "Your game is in a folder that Windows protects:`n`n$game`n`nWindows will ask for permission to change it. Go on?" 'OKCancel') -ne 'OK') { exit 0 }
        try { Start-Process -FilePath $env:ComSpec -ArgumentList ('/c ""' + $env:SELF + '" admin"') -Verb RunAs }
        catch { [void](Box 'Without permission I can''t put the themes there. Nothing was changed.' 'OK' 'Warning') }
        exit 0
    }
    # An update that was cut off last time: a theme that is missing comes back first
    foreach ($theme in ($Full + 'rose_addons')) {
        $old = Path-Of $work 'old' $theme
        if ((Has $old) -and -not (Has (Path-Of $place $theme))) { [IO.Directory]::Move($old, (Path-Of $place $theme)) }
    }
    try { Clean-Up } catch { }

    $where.Text = "Your ROSE Online folder: $game"
    $newFull = $null; $newAddons = $null
    Show-State
    $form.Add_Shown({ $form.TopMost = $true; $form.Activate(); $form.TopMost = $false; Look-Up })
    [void]$form.ShowDialog()
} catch {
    [void](Box "That didn't work: $($_.Exception.GetBaseException().Message)`n`nYou can also do it by hand, the zip is on $Page" 'OK' 'Error')
}
exit 0
