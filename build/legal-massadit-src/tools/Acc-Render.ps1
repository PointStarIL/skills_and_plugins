<#
.SYNOPSIS
  Renders Hebrew (RTL) accounting documents (Word -> PDF/DOCX) and reports (Excel -> XLSX/PDF)
  from JSON input, using Word/Excel COM only. No external packages.

.EXAMPLE
  .\Acc-Render.ps1 -Action Document -In doc.json -Out doc.pdf [-Docx]
  .\Acc-Render.ps1 -Action Report   -In report.json -Out report.xlsx   (or report.pdf)

.NOTES
  Works in Windows PowerShell 5.1 and PowerShell 7. File is UTF-8 with BOM (Hebrew literals).
  Exit code 0 = ok, 1 = error (message on stderr, last stdout line "OK <path>" on success).

=== INPUT SCHEMA 1: DOCUMENT JSON (UTF-8) ===
{
  "docType": "deal" | "taxReceiptDraft" | "taxInvoiceDraft" | "receiptDraft" | "depositReceiptDraft",
  "office":   { "name", "address", "phone", "email", "vatId" },
  "customer": { "name", "idNum", "address" },
  "caseNum": "56708-12-22", "caseName": "...",
  "date": "2026-11-21"            (ISO yyyy-MM-dd or dd/MM/yyyy; shown as dd/MM/yyyy),
  "number": null | 123            (ignored/never printed for *Draft docTypes),
  "lines":    [ { "description", "qty", "unitPrice", "net", "vatExempt": true|false } ]
              (net optional = qty*unitPrice; vatExempt lines (court fee, deposit) are excluded from the VAT base
               and summed into totals.exempt),
  "vatRate":  0.18 (or 18),
  "totals":   { "net", "vat", "exempt", "gross" }   (optional; computed from lines if missing.
               net = VAT-able net only (exempt excluded); vat = net*vatRate; gross = net + exempt + vat.
               A "פטור ממע"מ" row is shown when exempt != 0),
  "payments": [ { "method", "date", "amount", "chequeNum", "bank" } ],  (table printed only if non-empty)
  "notes":    "free text"
}
  *Draft docTypes: diagonal watermark + red banner "טיוטה – אינו מסמך מס / הופק לתצוגה בלבד", no number.
  deal: title "חשבון עסקה" + line "זהו אינו חשבונית מס. חשבונית מס תופק עם התשלום."

=== INPUT SCHEMA 2: REPORT JSON (UTF-8) ===
{
  "title", "subtitle", "period",
  "columns": [ { "key", "label", "type": "text" | "money" | "date" | "int" } ],
  "rows":    [ { "<key>": value, ... } ],
  "totals":  { "<key>": value, ... }     (optional; one totals row; first column gets the label "סה""כ" if no value),
  "checks":  [ "free text warning/check", ... ]   (listed under the table)
}
  money = number (shown #,##0.00 ₪), date = ISO/dd/MM/yyyy string, int = integer, text = string.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Document', 'Report')][string]$Action,
    [Parameter(Mandatory)][string]$In,
    [Parameter(Mandatory)][string]$Out,
    [switch]$Docx,
    [int]$TimeoutSec = 120
)

$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture
$NIS = [string][char]0x20AA                       # ₪
$RLM = [string][char]0x200F

function Resolve-Full([string]$p) {
    if ([IO.Path]::IsPathRooted($p)) { return [IO.Path]::GetFullPath($p) }
    return [IO.Path]::GetFullPath((Join-Path $PWD.Path $p))
}
function Fmt-Money($v) {
    if ($null -eq $v -or "$v" -eq '') { return '' }
    return ([double]$v).ToString('#,##0.00', $inv) + ' ' + $NIS
}
function Fmt-Num($v) {
    if ($null -eq $v -or "$v" -eq '') { return '' }
    $d = [double]$v
    if ($d -eq [math]::Floor($d)) { return $d.ToString('#,##0', $inv) }
    return $d.ToString('#,##0.##', $inv)
}
function Parse-Date($v) {
    if ($null -eq $v -or "$v" -eq '') { return $null }
    if ($v -is [datetime]) { return $v }
    $dt = [datetime]::MinValue
    $fmts = [string[]]@('yyyy-MM-dd', 'yyyy-MM-ddTHH:mm:ss', 'dd/MM/yyyy', 'd/M/yyyy', 'yyyy-MM-ddTHH:mm:ss.fff', 'yyyy-MM-dd HH:mm:ss')
    if ([datetime]::TryParseExact("$v", $fmts, $inv, 'AllowWhiteSpaces', [ref]$dt)) { return $dt }
    if ([datetime]::TryParse("$v", $inv, 'None', [ref]$dt)) { return $dt }
    return $null
}
function Fmt-Date($v) {
    $d = Parse-Date $v
    if ($d) { return $d.ToString('dd/MM/yyyy') }
    return "$v"
}
function Get-Prop($o, [string]$n) {
    if ($null -eq $o) { return $null }
    $p = $o.PSObject.Properties[$n]
    if ($p) { return $p.Value }
    return $null
}
function Read-Json([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { throw "Input file not found: $path" }
    $raw = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    return $raw | ConvertFrom-Json
}
function Release-Com($o) {
    if ($null -ne $o) { try { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($o) } catch {} }
}
function Explain-ComError($e, [string]$app) {
    $m = $e.Exception.Message
    if ($m -match '0x80010001|0x8001010A|RPC_E_CALL_REJECTED|busy|sync') {
        return "$app is busy (a dialog is open or another operation is running). Close it and retry. Details: $m"
    }
    if ($m -match '0x80040154|Class not registered') { return "$app is not installed or not registered for COM. Details: $m" }
    return $m
}
# Watchdog: kills only the Office process instance WE started if it hangs past the timeout.
function Start-Watchdog([int[]]$pids, [int]$sec) {
    if (-not $pids -or $pids.Count -eq 0) { return $null }
    return Start-Job -ScriptBlock {
        param($p, $s) Start-Sleep -Seconds $s; foreach ($i in $p) { Stop-Process -Id $i -Force -ErrorAction SilentlyContinue }
    } -ArgumentList (, $pids), $sec
}
function Stop-Watchdog($j) { if ($j) { Stop-Job $j -ErrorAction SilentlyContinue; Remove-Job $j -Force -ErrorAction SilentlyContinue } }

function RGB([int]$r, [int]$g, [int]$b) { return $r + 256 * $g + 65536 * $b }

# ---------------------------------------------------------------- WORD ----
function Set-Font($f, [double]$size, [bool]$bold, [int]$color) {
    $f.Name = 'Arial'; $f.NameBi = 'Arial'
    $f.Size = $size; $f.SizeBi = $size
    $f.Bold = [int]$bold; $f.BoldBi = [int]$bold
    $f.Color = $color
}
# Appends one RTL paragraph at the end of the document.
function Add-Par($doc, [string]$text, [double]$size = 10.5, [bool]$bold = $false, [int]$align = 0, [int]$color = 0, [double]$after = 2) {
    $text = $RLM + $text                          # RLM forces RTL base direction even for one-word paragraphs
    $end = $doc.Content.End - 1
    $r = $doc.Range($end, $end)
    $r.InsertAfter($text)
    $r = $doc.Range($end, $end + $text.Length)
    $r.ParagraphFormat.ReadingOrder = 0         # wdReadingOrderRtl
    if ($align -eq 0) { $align = 2 }                # COM alignment is physical: 2 = right (start of RTL), 1 = center
    $r.ParagraphFormat.Alignment = $align
    $r.ParagraphFormat.SpaceAfter = $after
    $r.ParagraphFormat.SpaceBefore = 0
    Set-Font $r.Font $size $bold $color
    $doc.Content.InsertParagraphAfter()
    # reset trailing paragraph formatting
    $last = $doc.Paragraphs.Last.Range
    Set-Font $last.Font 10.5 $false 0
    Release-Com $r
}
# Builds a bordered RTL table. $data = array of string[] (row 0 = header). Column 1 is the rightmost.
function Add-Table($doc, $data, [double[]]$widthsPct, [bool]$header = $true, [int[]]$numCols = @(), [bool]$borders = $true) {
    $nr = $data.Count; $nc = $data[0].Count
    $end = $doc.Content.End - 1
    $r = $doc.Range($end, $end)
    $t = $doc.Tables.Add($r, $nr, $nc)
    $t.TableDirection = 0                       # wdTableDirectionRtl
    $t.AllowAutoFit = $false
    $t.PreferredWidthType = 2; $t.PreferredWidth = 100
    for ($i = 0; $i -lt $nr; $i++) {
        for ($j = 0; $j -lt $nc; $j++) {
            $c = $t.Cell($i + 1, $j + 1)
            $c.Range.Text = [string]$data[$i][$j]
        }
    }
    $t.Range.ParagraphFormat.ReadingOrder = 0
    Set-Font $t.Range.Font 10 $false 0
    $t.Range.ParagraphFormat.SpaceAfter = 1
    $t.Range.ParagraphFormat.SpaceBefore = 1
    $t.Range.ParagraphFormat.Alignment = 2
    foreach ($j in $numCols) {
        for ($i = 1; $i -le $nr; $i++) { $t.Cell($i, $j + 1).Range.ParagraphFormat.Alignment = 0 }
    }
    for ($j = 0; $j -lt $nc; $j++) {
        $t.Columns.Item($j + 1).PreferredWidthType = 2
        $t.Columns.Item($j + 1).PreferredWidth = $widthsPct[$j]
    }
    if ($borders) {
        $t.Borders.Enable = 1
        $t.Borders.InsideColor = (RGB 170 170 170); $t.Borders.OutsideColor = (RGB 120 120 120)
    }
    $t.TopPadding = 2; $t.BottomPadding = 2; $t.LeftPadding = 4; $t.RightPadding = 4
    if ($header) {
        $h = $t.Rows.Item(1)
        $h.Range.Font.Bold = 1; $h.Range.Font.BoldBi = 1
        $h.Shading.BackgroundPatternColor = (RGB 224 230 240)
        $h.HeadingFormat = -1
    }
    $t.Rows.AllowBreakAcrossPages = 0
    $doc.Content.InsertParagraphAfter()
    return $t
}

$DocTitles = @{
    deal            = 'חשבון עסקה'
    taxReceiptDraft = 'חשבונית מס / קבלה'
    taxInvoiceDraft = 'חשבונית מס'
    receiptDraft    = 'קבלה'
    depositReceiptDraft = 'קבלת פקדון'
}
$WatermarkText = 'טיוטה – אינו מסמך מס / הופק לתצוגה בלבד'

function Render-Document([string]$inPath, [string]$outPath, [bool]$alsoDocx) {
    $j = Read-Json $inPath
    $type = [string](Get-Prop $j 'docType')
    if (-not $DocTitles.ContainsKey($type)) { throw "Unknown docType '$type'. Expected: $($DocTitles.Keys -join ', ')" }
    $isDraft = $type -like '*Draft'
    $office = Get-Prop $j 'office'; $cust = Get-Prop $j 'customer'

    # ---- compute figures
    $vatRate = [double](Get-Prop $j 'vatRate'); if ($vatRate -gt 1) { $vatRate = $vatRate / 100 }
    $lines = @(Get-Prop $j 'lines')
    $sumNet = 0.0; $sumExempt = 0.0
    foreach ($l in $lines) {
        $n = Get-Prop $l 'net'
        if ($null -eq $n) { $n = ([double](Get-Prop $l 'qty')) * ([double](Get-Prop $l 'unitPrice')) }
        if ([bool](Get-Prop $l 'vatExempt')) { $sumExempt += [double]$n } else { $sumNet += [double]$n }
    }
    # totals.net = VAT-able net (exempt lines excluded); gross = net + exempt + vat
    $tot = Get-Prop $j 'totals'
    $tNet = Get-Prop $tot 'net';   if ($null -eq $tNet) { $tNet = $sumNet }
    $tExempt = Get-Prop $tot 'exempt'; if ($null -eq $tExempt) { $tExempt = $sumExempt }
    $tVat = Get-Prop $tot 'vat';   if ($null -eq $tVat) { $tVat = [math]::Round([double]$tNet * $vatRate, 2) }
    $tGross = Get-Prop $tot 'gross'; if ($null -eq $tGross) { $tGross = [double]$tNet + [double]$tExempt + [double]$tVat }

    $wordPids0 = @(Get-Process WINWORD -ErrorAction SilentlyContinue | ForEach-Object Id)
    $word = $null; $doc = $null; $wd = $null
    try {
        try { $word = New-Object -ComObject Word.Application }
        catch { throw (Explain-ComError $_ 'Word') }
        $newPids = @(Get-Process WINWORD -ErrorAction SilentlyContinue | ForEach-Object Id | Where-Object { $wordPids0 -notcontains $_ })
        $wd = Start-Watchdog $newPids $TimeoutSec
        $word.Visible = $false
        $word.DisplayAlerts = 0
        $doc = $word.Documents.Add()

        $ps = $doc.PageSetup
        $ps.PaperSize = 7
        $ps.TopMargin = 50; $ps.BottomMargin = 60; $ps.LeftMargin = 50; $ps.RightMargin = 50
        try { $ps.SectionDirection = 0 } catch {}
        $st = $doc.Styles.Item(-1)
        $st.Font.Name = 'Arial'; $st.Font.NameBi = 'Arial'; $st.Font.Size = 10.5; $st.Font.SizeBi = 10.5
        try { $st.ParagraphFormat.ReadingOrder = 0 } catch {}
        $doc.Content.ParagraphFormat.ReadingOrder = 0

        # ---- watermark (header shape) for drafts
        if ($isDraft) {
            try {
                $hdr = $doc.Sections.Item(1).Headers.Item(1)
                $shp = $hdr.Shapes.AddTextEffect(0, $WatermarkText, 'Arial', 1, 0, 0, 0, 0, $hdr.Range)
                $shp.Name = 'DraftWatermark'
                $shp.TextEffect.NormalizedHeight = 0
                $shp.Line.Visible = 0
                $shp.Fill.Visible = -1; $shp.Fill.Solid()
                $shp.Fill.ForeColor.RGB = (RGB 215 215 215)
                $shp.Fill.Transparency = 0.4
                $shp.LockAspectRatio = -1
                $shp.Width = 400; $shp.Height = 34
                $shp.Rotation = 315
                $shp.WrapFormat.AllowOverlap = -1; $shp.WrapFormat.Type = 3
                $shp.RelativeHorizontalPosition = 0; $shp.RelativeVerticalPosition = 0
                $shp.Left = -999995; $shp.Top = -999995      # wdShapeCenter
                $shp.ZOrder(5)                                  # msoSendBehindText
            } catch { Write-Warning "Watermark shape failed: $($_.Exception.Message)" }
        }

        # ---- footer
        $ft = $doc.Sections.Item(1).Footers.Item(1).Range
        $oname = [string](Get-Prop $office 'name')
        $fline = (@($oname, $(if (Get-Prop $office 'vatId') { 'עוסק מס'' ' + (Get-Prop $office 'vatId') }), (Get-Prop $office 'phone'), (Get-Prop $office 'email')) | Where-Object { $_ }) -join '  |  '
        if ($isDraft) { $fline = $fline + "`r" + $WatermarkText }
        $ft.Text = $fline + "`r" + 'עמוד '
        $ft.ParagraphFormat.ReadingOrder = 0; $ft.ParagraphFormat.Alignment = 1
        Set-Font $ft.Font 8 $false (RGB 90 90 90)
        $fr = $doc.Sections.Item(1).Footers.Item(1).Range
        $fr.SetRange($fr.End - 1, $fr.End - 1)
        [void]$doc.Fields.Add($fr, 33)                                   # PAGE
        $fr = $doc.Sections.Item(1).Footers.Item(1).Range
        $fr.SetRange($fr.End - 1, $fr.End - 1); $fr.InsertAfter(' מתוך ' + $RLM + ' ')
        $fr = $doc.Sections.Item(1).Footers.Item(1).Range
        $fr.SetRange($fr.End - 1, $fr.End - 1)
        [void]$doc.Fields.Add($fr, 26)                                   # NUMPAGES
        $ft = $doc.Sections.Item(1).Footers.Item(1).Range
        Set-Font $ft.Font 8 $false (RGB 90 90 90)
        $ft.ParagraphFormat.ReadingOrder = 0; $ft.ParagraphFormat.Alignment = 1     # whole footer RTL (incl. field paragraph)
        if ($isDraft) {
            $p = $ft.Paragraphs.Item(2).Range; Set-Font $p.Font 8 $true (RGB 190 0 0)
        }

        # ---- office block
        Add-Par $doc $oname 16 $true 0 (RGB 20 40 90) 0
        $addr = (@((Get-Prop $office 'address'), $(if (Get-Prop $office 'phone') { 'טלפון: ' + (Get-Prop $office 'phone') }), $(if (Get-Prop $office 'email') { 'דוא"ל: ' + (Get-Prop $office 'email') })) | Where-Object { $_ }) -join '  |  '
        if ($addr) { Add-Par $doc $addr 9.5 $false 0 (RGB 70 70 70) 0 }
        if (Get-Prop $office 'vatId') { Add-Par $doc ('עוסק מורשה / ח.פ.: ' + (Get-Prop $office 'vatId')) 9.5 $false 0 (RGB 70 70 70) 6 }

        # ---- draft banner
        if ($isDraft) {
            Add-Par $doc $WatermarkText 13 $true 1 (RGB 190 0 0) 6
        }

        # ---- title
        $title = $DocTitles[$type]
        if ($isDraft) { $title = $title + ' (טיוטה)' }
        Add-Par $doc $title 20 $true 1 0 2
        if ($type -eq 'deal') {
            Add-Par $doc 'זהו אינו חשבונית מס. חשבונית מס תופק עם התשלום.' 11 $true 1 (RGB 150 60 0) 6
        }

        # ---- meta table (number/date/case) and customer
        $meta = New-Object System.Collections.ArrayList
        $numVal = Get-Prop $j 'number'
        if (-not $isDraft -and $null -ne $numVal -and "$numVal" -ne '') { [void]$meta.Add(@('מספר מסמך:', "$numVal")) }
        [void]$meta.Add(@('תאריך:', (Fmt-Date (Get-Prop $j 'date'))))
        if (Get-Prop $j 'caseNum') {
            $cn = [string](Get-Prop $j 'caseNum'); if (Get-Prop $j 'caseName') { $cn = $cn + ' – ' + (Get-Prop $j 'caseName') }
            [void]$meta.Add(@('תיק:', $cn))
        }
        Add-Par $doc ' ' 4 $false 0 0 0
        Add-Par $doc 'לכבוד' 10 $true 0 (RGB 70 70 70) 0
        Add-Par $doc ([string](Get-Prop $cust 'name')) 13 $true 0 0 0
        if (Get-Prop $cust 'idNum') { Add-Par $doc ('ת.ז. / ח.פ.: ' + (Get-Prop $cust 'idNum')) 10 $false 0 0 0 }
        if (Get-Prop $cust 'address') { Add-Par $doc ([string](Get-Prop $cust 'address')) 10 $false 0 0 0 }
        Add-Par $doc ' ' 4 $false 0 0 0
        foreach ($m in $meta) { Add-Par $doc ($m[0] + ' ' + $m[1]) 10.5 $false 0 0 0 }
        Add-Par $doc ' ' 6 $false 0 0 0

        # ---- lines table. Logical order (rightmost first): #, description, qty, unit price, net
        $rows = New-Object System.Collections.ArrayList
        [void]$rows.Add(@('#', 'תיאור', 'כמות', 'מחיר ליחידה', 'סכום נטו'))
        $i = 0
        foreach ($l in $lines) {
            $i++
            $n = Get-Prop $l 'net'
            if ($null -eq $n) { $n = ([double](Get-Prop $l 'qty')) * ([double](Get-Prop $l 'unitPrice')) }
            [void]$rows.Add(@("$i", [string](Get-Prop $l 'description'), (Fmt-Num (Get-Prop $l 'qty')), (Fmt-Money (Get-Prop $l 'unitPrice')), (Fmt-Money $n)))
        }
        if ($lines.Count -eq 0) { [void]$rows.Add(@('', '', '', '', '')) }
        [void](Add-Table $doc $rows.ToArray() @(6, 46, 10, 19, 19) $true @(2, 3, 4))

        # ---- totals block (narrow table, 2 columns: label | amount)
        $trows = New-Object System.Collections.ArrayList
        [void]$trows.Add(@($(if ([double]$tExempt -ne 0) { 'סה"כ חייב במע"מ' } else { 'סה"כ לפני מע"מ' }), (Fmt-Money $tNet)))
        if ([double]$tExempt -ne 0) { [void]$trows.Add(@('פטור ממע"מ', (Fmt-Money $tExempt))) }
        [void]$trows.Add(@(('מע"מ (' + ($vatRate * 100).ToString('0.##', $inv) + '%)'), (Fmt-Money $tVat)))
        [void]$trows.Add(@('סה"כ לתשלום', (Fmt-Money $tGross)))
        Add-Par $doc ' ' 4 $false 0 0 0
        $tt = Add-Table $doc $trows.ToArray() @(55, 45) $false @(1) $true
        $tt.PreferredWidth = 45
        $tt.Rows.Alignment = 0
        $lr = $tt.Rows.Count
        $tt.Rows.Item($lr).Range.Font.Bold = 1; $tt.Rows.Item($lr).Range.Font.BoldBi = 1
        $tt.Rows.Item($lr).Range.Font.Size = 12; $tt.Rows.Item($lr).Range.Font.SizeBi = 12
        $tt.Rows.Item($lr).Shading.BackgroundPatternColor = (RGB 235 240 248)

        # ---- payments
        $pays = @(@(Get-Prop $j 'payments') | Where-Object { $_ })
        if ($pays.Count -gt 0) {
            Add-Par $doc 'פרטי תשלום' 12 $true 0 (RGB 20 40 90) 3
            $prow = New-Object System.Collections.ArrayList
            [void]$prow.Add(@('אמצעי תשלום', 'תאריך', 'סכום', 'מס'' שיק / אסמכתא', 'בנק'))
            foreach ($p in $pays) {
                [void]$prow.Add(@([string](Get-Prop $p 'method'), (Fmt-Date (Get-Prop $p 'date')), (Fmt-Money (Get-Prop $p 'amount')), [string](Get-Prop $p 'chequeNum'), [string](Get-Prop $p 'bank')))
            }
            [void](Add-Table $doc $prow.ToArray() @(22, 17, 20, 21, 20) $true @(2))
        }

        # ---- notes
        $notes = [string](Get-Prop $j 'notes')
        if ($notes) {
            Add-Par $doc ' ' 4 $false 0 0 0
            Add-Par $doc 'הערות' 11 $true 0 (RGB 20 40 90) 2
            Add-Par $doc $notes 10 $false 0 0 2
        }

        # ---- save
        $pdfPath = $outPath
        if ($outPath -match '\.docx$') { $pdfPath = $null }
        if ($alsoDocx -or -not $pdfPath) {
            $dx = if ($pdfPath) { [IO.Path]::ChangeExtension($outPath, '.docx') } else { $outPath }
            $doc.SaveAs2($dx, 12)
            Write-Host "DOCX $dx"
        }
        if ($pdfPath) {
            $doc.ExportAsFixedFormat($pdfPath, 17)       # wdExportFormatPDF
        }
    }
    catch {
        throw (Explain-ComError $_ 'Word')
    }
    finally {
        if ($doc) { try { $doc.Close(0) } catch {} }
        if ($word) { try { $word.Quit(0) } catch {} }
        Release-Com $doc; Release-Com $word
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
        Stop-Watchdog $wd
    }
}

# --------------------------------------------------------------- EXCEL ----
function Col-Letter([int]$n) {
    $s = ''
    while ($n -gt 0) { $m = ($n - 1) % 26; $s = [char](65 + $m) + $s; $n = [math]::Floor(($n - 1) / 26) }
    return $s
}
function Render-Report([string]$inPath, [string]$outPath) {
    $j = Read-Json $inPath
    $cols = @(Get-Prop $j 'columns')
    if ($cols.Count -eq 0) { throw 'Report has no columns.' }
    $rows = @(Get-Prop $j 'rows')
    $totals = Get-Prop $j 'totals'
    $checks = @(@(Get-Prop $j 'checks') | Where-Object { $_ })
    $nc = $cols.Count
    $isPdf = $outPath -match '\.pdf$'

    $pids0 = @(Get-Process EXCEL -ErrorAction SilentlyContinue | ForEach-Object Id)
    $xl = $null; $wb = $null; $ws = $null; $wd = $null
    try {
        try { $xl = New-Object -ComObject Excel.Application }
        catch { throw (Explain-ComError $_ 'Excel') }
        $newPids = @(Get-Process EXCEL -ErrorAction SilentlyContinue | ForEach-Object Id | Where-Object { $pids0 -notcontains $_ })
        $wd = Start-Watchdog $newPids $TimeoutSec
        $xl.Visible = $false
        $xl.DisplayAlerts = $false
        $wb = $xl.Workbooks.Add()
        $ws = $wb.Worksheets.Item(1)
        try { $ws.Name = ([string](Get-Prop $j 'title') -replace '[\\/\?\*\[\]:]', ' ').Substring(0, [math]::Min(30, ([string](Get-Prop $j 'title')).Length)) } catch {}
        try { $xl.ActiveWindow.DisplayRightToLeft = $true } catch {}
        try { $ws.DisplayRightToLeft = $true } catch {}
        $ws.Cells.Font.Name = 'Arial'; $ws.Cells.Font.Size = 10

        $r = 1
        $title = [string](Get-Prop $j 'title'); $sub = [string](Get-Prop $j 'subtitle'); $per = [string](Get-Prop $j 'period')
        if ($title) { $ws.Cells.Item($r, 1).Value2 = $title; $ws.Cells.Item($r, 1).Font.Size = 16; $ws.Cells.Item($r, 1).Font.Bold = $true; $r++ }
        if ($sub) { $ws.Cells.Item($r, 1).Value2 = $sub; $ws.Cells.Item($r, 1).Font.Size = 11; $r++ }
        if ($per) { $ws.Cells.Item($r, 1).Value2 = 'תקופה: ' + $per; $r++ }
        $r++
        $hdrRow = $r

        # data array (rows+totals) written in one shot
        $nRows = $rows.Count
        $arr = New-Object 'object[,]' ($nRows + 1), $nc
        for ($c = 0; $c -lt $nc; $c++) { $arr[0, $c] = [string](Get-Prop $cols[$c] 'label') }
        for ($i = 0; $i -lt $nRows; $i++) {
            for ($c = 0; $c -lt $nc; $c++) {
                $v = Get-Prop $rows[$i] ([string](Get-Prop $cols[$c] 'key'))
                $t = [string](Get-Prop $cols[$c] 'type')
                if ($null -eq $v -or "$v" -eq '') { $arr[($i + 1), $c] = $null; continue }
                switch ($t) {
                    'money' { $arr[($i + 1), $c] = [double]$v }
                    'int' { $arr[($i + 1), $c] = [double]$v }
                    'date' { $d = Parse-Date $v; if ($d) { $arr[($i + 1), $c] = $d.ToOADate() } else { $arr[($i + 1), $c] = [string]$v } }
                    default { $arr[($i + 1), $c] = [string]$v }
                }
            }
        }
        $rng = $ws.Range($ws.Cells.Item($hdrRow, 1), $ws.Cells.Item($hdrRow + $nRows, $nc))
        $rng.NumberFormat = '@'     # placeholder; formats set per column below (text first avoids auto-conversion of text cols)
        for ($c = 0; $c -lt $nc; $c++) {
            $t = [string](Get-Prop $cols[$c] 'type')
            $colRng = $ws.Range($ws.Cells.Item($hdrRow + 1, $c + 1), $ws.Cells.Item($hdrRow + [math]::Max($nRows, 1) + 1, $c + 1))
            switch ($t) {
                'money' { $colRng.NumberFormat = '#,##0.00 "' + $NIS + '"' }
                'int' { $colRng.NumberFormat = '#,##0' }
                'date' { $colRng.NumberFormat = 'dd/mm/yyyy' }
                default { $colRng.NumberFormat = '@' }
            }
        }
        $ws.Range($ws.Cells.Item($hdrRow, 1), $ws.Cells.Item($hdrRow, $nc)).NumberFormat = '@'
        # NOTE: whole-range Value2 array assignment and direct assignment of array elements raised 0x800A03EC
# under Windows PowerShell 5.1; an explicit [double] cast per cell works reliably.
        for ($a = 0; $a -le $nRows; $a++) {
            for ($b = 0; $b -lt $nc; $b++) {
                $val = $arr[$a, $b]
                if ($null -eq $val) { continue }
                $cell = $ws.Cells.Item($hdrRow + $a, $b + 1)
                if ($val -is [double]) { $cell.Value2 = [double]$val } else { $cell.Value2 = [string]$val }
            }
        }
        $lastData = $hdrRow + $nRows

        # header style
        $h = $ws.Range($ws.Cells.Item($hdrRow, 1), $ws.Cells.Item($hdrRow, $nc))
        $h.Font.Bold = $true
        $h.Interior.Color = (RGB 224 230 240)
        $h.HorizontalAlignment = -4108
        $h.Borders.LineStyle = 1

        # totals row
        $lastRow = $lastData
        if ($totals) {
            $lastRow = $lastData + 1
            for ($c = 0; $c -lt $nc; $c++) {
                $k = [string](Get-Prop $cols[$c] 'key'); $t = [string](Get-Prop $cols[$c] 'type')
                $v = Get-Prop $totals $k
                $cell = $ws.Cells.Item($lastRow, $c + 1)
                if ($null -ne $v -and "$v" -ne '') {
                    if ($t -eq 'money') { $cell.NumberFormat = '#,##0.00 "' + $NIS + '"'; $cell.Value2 = [double]$v }
                    elseif ($t -eq 'int') { $cell.NumberFormat = '#,##0'; $cell.Value2 = [double]$v }
                    else { $cell.NumberFormat = '@'; $cell.Value2 = [string]$v }
                }
                elseif ($c -eq 0) { $cell.NumberFormat = '@'; $cell.Value2 = 'סה"כ' }
            }
            $tr = $ws.Range($ws.Cells.Item($lastRow, 1), $ws.Cells.Item($lastRow, $nc))
            $tr.Font.Bold = $true
            $tr.Interior.Color = (RGB 240 240 240)
            $tr.Borders.Item(8).LineStyle = 1; $tr.Borders.Item(8).Weight = -4138
        }
        # data borders + alignment
        $all = $ws.Range($ws.Cells.Item($hdrRow, 1), $ws.Cells.Item($lastRow, $nc))
        $all.Borders.LineStyle = 1; $all.Borders.Color = (RGB 190 190 190)
        for ($c = 0; $c -lt $nc; $c++) {
            $t = [string](Get-Prop $cols[$c] 'type')
            $body = $ws.Range($ws.Cells.Item($hdrRow + 1, $c + 1), $ws.Cells.Item($lastRow, $c + 1))
            if ($t -eq 'money' -or $t -eq 'int') { $body.HorizontalAlignment = -4152 }       # right
            elseif ($t -eq 'date') { $body.HorizontalAlignment = -4108 }
            else { $body.HorizontalAlignment = -4152 }
        }

        # checks
        if ($checks.Count -gt 0) {
            $cr = $lastRow + 2
            $ws.Cells.Item($cr, 1).Value2 = 'בדיקות והערות'
            $ws.Cells.Item($cr, 1).Font.Bold = $true
            $ws.Cells.Item($cr, 1).Font.Color = (RGB 180 0 0)
            foreach ($ck in $checks) { $cr++; $ws.Cells.Item($cr, 1).NumberFormat = '@'; $ws.Cells.Item($cr, 1).Value2 = '• ' + [string]$ck }
        }

        # autofit table columns (only on table range so long title/check text does not widen col A)
        [void]$ws.Range($ws.Cells.Item($hdrRow, 1), $ws.Cells.Item($lastRow, $nc)).Columns.AutoFit()
        for ($c = 1; $c -le $nc; $c++) {
            $w = $ws.Columns.Item($c).ColumnWidth
            if ($w -lt 10) { $ws.Columns.Item($c).ColumnWidth = 10 } elseif ($w -gt 60) { $ws.Columns.Item($c).ColumnWidth = 60 }
            else { $ws.Columns.Item($c).ColumnWidth = $w + 2 }
        }

        # freeze header
        try {
            $ws.Activate()
            $xl.ActiveWindow.FreezePanes = $false
            $xl.ActiveWindow.SplitColumn = 0
            $xl.ActiveWindow.SplitRow = $hdrRow
            $xl.ActiveWindow.FreezePanes = $true
        } catch { Write-Warning "Freeze panes failed: $($_.Exception.Message)" }

        # page setup (for PDF/printing)
        try {
            $pg = $ws.PageSetup
            $pg.PaperSize = 9           # A4
            $pg.Orientation = $(if ($nc -gt 5) { 2 } else { 1 })
            $pg.Zoom = $false; $pg.FitToPagesWide = 1; $pg.FitToPagesTall = $false
            $pg.PrintTitleRows = '$' + $hdrRow + ':$' + $hdrRow
            $pg.LeftMargin = 36; $pg.RightMargin = 36; $pg.TopMargin = 40; $pg.BottomMargin = 40
            $pg.CenterFooter = 'עמוד &P מתוך &N'
            $pg.PrintArea = $ws.Range($ws.Cells.Item(1, 1), $ws.Cells.Item([math]::Max($lastRow, $hdrRow) + 2 + $checks.Count, $nc)).Address()
        } catch { Write-Warning "PageSetup: $($_.Exception.Message)" }

        if ($isPdf) { $ws.ExportAsFixedFormat(0, $outPath) }        # xlTypePDF
        else { $wb.SaveAs($outPath, 51) }                           # xlOpenXMLWorkbook
    }
    catch {
        throw (Explain-ComError $_ 'Excel')
    }
    finally {
        if ($wb) { try { $wb.Close($false) } catch {} }
        if ($xl) { try { $xl.Quit() } catch {} }
        Release-Com $ws; Release-Com $wb; Release-Com $xl
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
        Stop-Watchdog $wd
    }
}

# ---------------------------------------------------------------- main ----
try {
    $inFull = Resolve-Full $In
    $outFull = Resolve-Full $Out
    $dir = Split-Path $outFull -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    if (Test-Path -LiteralPath $outFull) { Remove-Item -LiteralPath $outFull -Force }
    switch ($Action) {
        'Document' { Render-Document $inFull $outFull ([bool]$Docx) }
        'Report' { Render-Report $inFull $outFull }
    }
    if (-not (Test-Path -LiteralPath $outFull) -or (Get-Item -LiteralPath $outFull).Length -eq 0) { throw "Output was not created: $outFull" }
    Write-Output "OK $outFull"
    exit 0
}
catch {
    [Console]::Error.WriteLine("Acc-Render ERROR: " + $_.Exception.Message)
    exit 1
}
