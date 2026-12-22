<#
    seacapture.ps1 - EventTracker helper (Windows PowerShell 5.1, Windows 10/11)

    Screenshots the FFXI game window and reads the visible text with the OCR engine
    built into Windows (Windows.Media.Ocr). It only looks at the screen. It does not
    read game memory or touch game network traffic.

    The addon starts it like this (hidden window):
        powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File seacapture.ps1 -ProcessId <pid> -OutDir <dir> -Hint <text>

    Files written to OutDir:
        captured.txt  - written right after the screenshot (the addon shows its window again)
        names.txt     - one candidate name per line (written last, means "done")
        error.txt     - one line describing the failure, if something went wrong
        lines.txt     - every OCR line, for troubleshooting
        words.txt     - every OCR word with its position, for troubleshooting
#>
param(
    [Parameter(Mandatory = $true)][int]    $ProcessId,
    [Parameter(Mandatory = $true)][string] $OutDir,
    [string] $Hint = ''   # what you typed in the addon (e.g. "matt"), used to pick between OCR guesses
)

$ErrorActionPreference = 'Stop'

function Write-Atomic([string] $Path, [string[]] $Lines) {
    $tmp = "$Path.tmp"
    [System.IO.File]::WriteAllLines($tmp, $Lines, (New-Object System.Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

try {
    if (-not (Test-Path -LiteralPath $OutDir)) {
        New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
    }
    foreach ($f in 'captured.txt', 'names.txt', 'error.txt', 'lines.txt', 'words.txt') {
        $p = Join-Path $OutDir $f
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
    }
    $bits = if ([Environment]::Is64BitProcess) { '64-bit' } else { '32-bit' }

    # ---------------------------------------------------------------- window position
    Add-Type -AssemblyName System.Drawing
    Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class EtWin {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
'@
    [EtWin]::SetProcessDPIAware() | Out-Null

    $proc = Get-Process -Id $ProcessId
    $hwnd = $proc.MainWindowHandle
    if ($hwnd -eq [IntPtr]::Zero) { throw 'Could not find the game window.' }
    if ([EtWin]::IsIconic($hwnd)) { throw 'The game window is minimized.' }

    $rect = New-Object EtWin+RECT
    [EtWin]::GetClientRect($hwnd, [ref] $rect) | Out-Null
    $origin = New-Object EtWin+POINT
    [EtWin]::ClientToScreen($hwnd, [ref] $origin) | Out-Null
    $w = $rect.Right - $rect.Left
    $h = $rect.Bottom - $rect.Top
    if ($w -le 0 -or $h -le 0) { throw 'The game window has no size.' }

    # ---------------------------------------------------------------- screenshot
    $shot = New-Object System.Drawing.Bitmap($w, $h)
    $g = [System.Drawing.Graphics]::FromImage($shot)
    $g.CopyFromScreen($origin.X, $origin.Y, 0, 0, (New-Object System.Drawing.Size($w, $h)))
    $g.Dispose()
    Write-Atomic (Join-Path $OutDir 'captured.txt') @('ok')

    # ---------------------------------------------------------------- OCR setup (WinRT)
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    })[0]
    $script:stage = 'start'
    function Await($op, [Type] $type) {
        $task = $asTaskGeneric.MakeGenericMethod($type).Invoke($null, @($op))
        try {
            $task.Wait(-1) | Out-Null
        } catch {
            # Show the real error instead of "One or more errors occurred."
            $e = $_.Exception
            while ($null -ne $e.InnerException) { $e = $e.InnerException }
            throw ('{0} failed: {1}' -f $script:stage, $e.Message)
        }
        $task.Result
    }
    [Windows.Storage.Streams.IRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime] | Out-Null
    [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType = WindowsRuntime] | Out-Null
    [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Graphics.Imaging, ContentType = WindowsRuntime] | Out-Null
    [Windows.Media.Ocr.OcrEngine, Windows.Media.Ocr, ContentType = WindowsRuntime] | Out-Null
    [Windows.Media.Ocr.OcrResult, Windows.Media.Ocr, ContentType = WindowsRuntime] | Out-Null

    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
    if ($null -eq $engine) {
        [Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime] | Out-Null
        $lang = New-Object Windows.Globalization.Language('en-US')
        $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang)
    }
    if ($null -eq $engine) { throw 'Windows OCR is not available. Add an English language pack in Windows Settings > Time & language.' }

    $maxDim = [Windows.Media.Ocr.OcrEngine]::MaxImageDimension
    $dump = New-Object System.Collections.Generic.List[string]
    $wordDump = New-Object System.Collections.Generic.List[string]

    # OCR one area of the screenshot. Returns every word with its box in screenshot pixels.
    #   $area   - System.Drawing.Rectangle inside the screenshot
    #   $want   - how much to enlarge (capped by the OCR engine's size limit)
    #   $invert - grayscale + invert (light game text on dark menus -> dark on light)
    $script:passNo = 0
    function Get-OcrWords([System.Drawing.Rectangle] $area, [double] $want, [bool] $invert) {
        $script:passNo++
        $scale = [Math]::Min($want, [double] $maxDim / [Math]::Max($area.Width, $area.Height))
        if ($scale -lt 1.0) { $scale = 1.0 }
        $sw = [int] ($area.Width * $scale)
        $sh = [int] ($area.Height * $scale)

        $big = New-Object System.Drawing.Bitmap($sw, $sh)
        $bg = [System.Drawing.Graphics]::FromImage($big)
        $bg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $attr = New-Object System.Drawing.Imaging.ImageAttributes
        if ($invert) {
            $m = New-Object System.Drawing.Imaging.ColorMatrix
            $m.Matrix00 = -0.299; $m.Matrix01 = -0.299; $m.Matrix02 = -0.299
            $m.Matrix10 = -0.587; $m.Matrix11 = -0.587; $m.Matrix12 = -0.587
            $m.Matrix20 = -0.114; $m.Matrix21 = -0.114; $m.Matrix22 = -0.114
            $m.Matrix33 = 1.0
            $m.Matrix40 = 1.0; $m.Matrix41 = 1.0; $m.Matrix42 = 1.0; $m.Matrix44 = 1.0
            $attr.SetColorMatrix($m)
        }
        $bg.DrawImage($shot, (New-Object System.Drawing.Rectangle(0, 0, $sw, $sh)), $area.X, $area.Y, $area.Width, $area.Height, [System.Drawing.GraphicsUnit]::Pixel, $attr)
        $bg.Dispose()

        # Hand the picture to WinRT through memory (no StorageFile needed).
        $ms = New-Object System.IO.MemoryStream
        $big.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        $big.Dispose()
        $ms.Position = 0
        $stream = [System.IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($ms)

        $script:stage = 'Decoding the screenshot'
        $decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $script:stage = 'Converting the screenshot'
        $bitmap = Await ($decoder.GetSoftwareBitmapAsync([Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8, [Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied)) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $script:stage = 'Windows OCR'
        $result = Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
        $bitmap.Dispose()
        $stream.Dispose()
        $ms.Dispose()

        $out = New-Object System.Collections.Generic.List[object]
        foreach ($line in $result.Lines) {
            $dump.Add($line.Text)
            foreach ($wd in $line.Words) {
                $r = $wd.BoundingRect
                $wordDump.Add(('{0}  x={1:0} y={2:0} w={3:0} h={4:0}  zoom={5:0.#} invert={6}' -f $wd.Text, ($area.X + $r.X / $scale), ($area.Y + $r.Y / $scale), ($r.Width / $scale), ($r.Height / $scale), $scale, $invert))
                $out.Add([pscustomobject]@{
                    Text = $wd.Text
                    X    = $area.X + $r.X / $scale
                    Y    = $area.Y + $r.Y / $scale
                    W    = $r.Width / $scale
                    H    = $r.Height / $scale
                    Pass = $script:passNo
                })
            }
        }
        return $out
    }

    # ---------------------------------------------------------------- find Search Results rows
    # A Search Results row looks like:
    #     [BST40/THF20]Elv   10  Mattssj    PhomiunaAq
    #     [job/subjob]race  rank  NAME       zone
    # Windows OCR often splits those columns into separate lines, so rows are matched by
    # position instead: find each [job/subjob] word, then take the first real word to its
    # right at the same height. Everything else on screen (chat, addons, menus) is ignored.
    $races = @('hum','elv','tar','mit','gal','hume','elvaan','tarutaru','mithra','galka')

    # The job column looks like "[BST40/THF20]Elv": letters and a level on both sides of a "/".
    # OCR can garble letters (C0R for COR), so only the shape is checked, not the job names.
    # This skips the XP bar ("BST59 / NIN28 ... TNL"), chat timestamps and "XP/hr".
    function Test-JobWord([string] $t) {
        if ($t.StartsWith('[') -and ($t -match '(?i)anon' -or $t.Contains('?'))) { return $true }
        $k = $t.IndexOf('/')
        if ($k -lt 1 -or $k -ge $t.Length - 1) { return $false }
        $a = $t.Substring(0, $k).TrimStart('[')
        $b = $t.Substring($k + 1)
        $aLetters = ($a -replace '[^A-Za-z]', '').Length
        $bLetters = ($b -replace '[^A-Za-z]', '').Length
        return ($aLetters -ge 2 -and $bLetters -ge 2 -and $a -match '\d' -and $b -match '\d')
    }

    # The game font is widely spaced, so OCR can split one name into pieces
    # ("Mage queen", "Makic hang"). Glue on the next words of the same row and same read
    # while the gap is small. The zone column is far to the right, so it is never glued on.
    function Join-NameParts($first, [string] $start, $words) {
        $name = $start
        $prev = $first
        $cy = $first.Y + $first.H / 2
        $next = $words | Where-Object {
            $_.Pass -eq $first.Pass -and $_.X -gt $first.X -and
            [Math]::Abs(($_.Y + $_.H / 2) - $cy) -lt ($first.H * 0.6)
        } | Sort-Object X
        foreach ($n in $next) {
            $gap = $n.X - ($prev.X + $prev.W)
            if ($gap -gt $first.H * 0.9) { break }
            $part = $n.Text -replace '[^A-Za-z]', ''
            if ($part.Length -eq 0 -or $n.Text -match '\d') { break }
            if (($name + $part).Length -gt 15) { break }
            $name += $part
            $prev = $n
        }
        return $name
    }

    function Get-RowNames($words) {
        $found = New-Object System.Collections.Generic.List[object]
        $anchors = @($words | Where-Object { Test-JobWord $_.Text })
        # The Search Results list shows the job in [brackets]. If any bracketed ones were
        # read, ignore the rest (for example the party list's "BST59/NIN28").
        $bracketed = @($anchors | Where-Object { $_.Text.StartsWith('[') -or $_.Text.Contains(']') })
        if ($bracketed.Count -gt 0) { $anchors = $bracketed }
        foreach ($job in $anchors) {
            $cy = $job.Y + $job.H / 2
            $right = $words | Where-Object {
                $_.X -gt ($job.X + $job.W * 0.6) -and
                $_.X -lt ($job.X + $job.W * 2.5) -and
                [Math]::Abs(($_.Y + $_.H / 2) - $cy) -lt ($job.H * 0.6)
            } | Sort-Object X
            foreach ($cand in $right) {
                # OCR sometimes glues the rank badge to the name ("10Mattyws") or the
                # race to it ("HumMattyws" is not handled, but "Hum" alone is skipped below).
                $t = $cand.Text -replace '^[\d\W_]+', ''
                if ($t.Length -eq 0) { continue }
                if ($t -match '\d') { continue }                       # rank number
                if ($t.Contains(']') -or $t.Contains('/')) { continue }
                $clean = $t -replace '[^A-Za-z]', ''
                if ($clean.Length -lt 3 -or $clean.Length -gt 15) { continue }
                if ($races -contains $clean.ToLower()) { continue }
                $clean = Join-NameParts $cand $clean $words
                $found.Add([pscustomobject]@{ Job = $job; Name = $clean; X = $cand.X; Y = $cy; H = $job.H })
                break
            }
        }
        return $found
    }

    # Pass 1: whole window, to locate the rows.
    $full = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
    $words = @()
    $words += Get-OcrWords $full 2.0 $false
    $words += Get-OcrWords $full 2.0 $true
    $rows = @(Get-RowNames $words)
    $allWords = @($words)

    # Pass 2: crop tightly around the rows and read them again much larger (more accurate names).
    if ($rows.Count -gt 0) {
        $jobsFound = @($rows | ForEach-Object { $_.Job })
        $left   = ($jobsFound | Measure-Object -Property X -Minimum).Minimum
        $top    = ($jobsFound | Measure-Object -Property Y -Minimum).Minimum
        $bottom = ($jobsFound | ForEach-Object { $_.Y + $_.H } | Measure-Object -Maximum).Maximum
        $jw     = ($jobsFound | Measure-Object -Property W -Maximum).Maximum
        $x0 = [Math]::Max(0, [int] ($left - 8))
        $y0 = [Math]::Max(0, [int] ($top - 8))
        $x1 = [Math]::Min($w, [int] ($left + $jw * 2.6))
        # Reach well below the last row found, in case the first read missed some rows.
        $jh = ($jobsFound | Measure-Object -Property H -Maximum).Maximum
        $y1 = [Math]::Min($h, [int] ($bottom + 8 + $jh * 2.2 * 20))
        if ($x1 -gt $x0 -and $y1 -gt $y0) {
            $crop = New-Object System.Drawing.Rectangle($x0, $y0, ($x1 - $x0), ($y1 - $y0))
            $words2 = @()
            $words2 += Get-OcrWords $crop 4.0 $false
            $words2 += Get-OcrWords $crop 4.0 $true
            $rows2 = @(Get-RowNames $words2)
            $rows = $rows2 + $rows
            $allWords += $words2
        }
    }
    $shot.Dispose()

    # Column pass: OCR often garbles the job column of some rows (seen: "tCOR63NIN311Bum"),
    # so those rows are never matched above. The names are left-aligned in one column, so
    # any word that starts at the same X as the names already found, in the rows right
    # below them, is a name too. It stops at the first big gap, so chat further down is skipped.
    if ($rows.Count -gt 0) {
        $nameX = ($rows | ForEach-Object { $_.X } | Sort-Object)[[int] [Math]::Floor($rows.Count / 2)]
        $rowH  = ($rows | ForEach-Object { $_.H } | Sort-Object)[[int] [Math]::Floor($rows.Count / 2)]
        $topY  = ($rows | Measure-Object -Property Y -Minimum).Minimum
        $cands = foreach ($wd in $allWords) {
            if ([Math]::Abs($wd.X - $nameX) -gt $rowH * 0.9) { continue }
            $cy = $wd.Y + $wd.H / 2
            if ($cy -lt $topY - $rowH * 0.6) { continue }
            $t = $wd.Text -replace '^[\d\W_]+', ''
            if ($t -match '\d' -or $t.Contains(']') -or $t.Contains('/')) { continue }
            $clean = $t -replace '[^A-Za-z]', ''
            if ($clean.Length -lt 3 -or $clean.Length -gt 15) { continue }
            if ($races -contains $clean.ToLower()) { continue }
            $clean = Join-NameParts $wd $clean $allWords
            [pscustomobject]@{ Name = $clean; X = $wd.X; Y = $cy; H = $rowH }
        }
        $lastY = $topY
        foreach ($c in ($cands | Sort-Object Y)) {
            if ($c.Y - $lastY -gt $rowH * 2.8) { break }
            $rows += $c
            $lastY = [Math]::Max($lastY, $c.Y)
        }
    }

    # Each row was read up to four times (normal/inverted, full/zoomed). Group the reads by
    # row height and pick one name per row: one starting with what you typed wins, then the
    # most common read, then the zoomed read.
    $hintLow = ($Hint -replace '[^A-Za-z]', '').ToLower()
    $groups = New-Object System.Collections.Generic.List[object]
    foreach ($r in ($rows | Sort-Object Y)) {
        $cy = $r.Y
        $g = $groups | Where-Object { [Math]::Abs($_.Y - $cy) -lt ($r.H * 0.6) } | Select-Object -First 1
        if ($null -eq $g) {
            $g = [pscustomobject]@{ Y = $cy; Names = (New-Object System.Collections.Generic.List[string]) }
            $groups.Add($g)
        }
        $g.Names.Add($r.Name.Substring(0, 1).ToUpper() + $r.Name.Substring(1).ToLower())
    }

    $names = New-Object System.Collections.Generic.List[string]
    foreach ($g in $groups) {
        $pool = @($g.Names)
        if ($hintLow.Length -gt 0) {
            $hinted = @($pool | Where-Object { $_.ToLower().StartsWith($hintLow) })
            if ($hinted.Count -gt 0) { $pool = $hinted }
        }
        # Most common read wins; on a tie the longest (a cut-off read is shorter).
        $pick = ($pool | Group-Object | Sort-Object @{ Expression = 'Count'; Descending = $true }, @{ Expression = { $_.Name.Length }; Descending = $true } | Select-Object -First 1).Name
        if (-not $names.Contains($pick)) { $names.Add($pick) }
    }

    Write-Atomic (Join-Path $OutDir 'lines.txt') $dump.ToArray()
    Write-Atomic (Join-Path $OutDir 'words.txt') $wordDump.ToArray()
    Write-Atomic (Join-Path $OutDir 'names.txt') $names.ToArray()
}
catch {
    try {
        if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
        $e = $_.Exception
        while ($null -ne $e.InnerException) { $e = $e.InnerException }
        Write-Atomic (Join-Path $OutDir 'error.txt') @(('{0} (PowerShell {1})' -f $e.Message, $bits))
    } catch { }
    exit 1
}
