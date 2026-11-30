<#
  Acc-Snapshot.ps1 - READ-ONLY snapshot / diff tool for the Legal MasTmd.mdb (Jet 4.0, 32-bit PowerShell 5.1).
  Never writes to any .mdb (connection Mode=Read). Writes only the JSON snapshot / markdown report you name.

  Snapshot: -Action Snapshot -Db <mdb> -Out <file.json> [-Tables <regex>] [-WatchDirs <dir>[,<dir>...]]
  Diff:     -Action Diff -Before <a.json> -After <b.json> [-Out report.md]
  Default tables regex: ^(tblBiz|tblBankBill|tblBankInvoice|tblBankZn|tblCaseAct|tblCaseActVer|tblCase$|tblCaseDetail|tblCustomer|tblBankDeletes|tblCaseHistory)
  Default WatchDirs: C:\Timin\Signed Files, C:\Timin\Hdocs, C:\Timin\tmpdocs (those that exist). Pass -WatchDirs '' to disable.
  Columns matching pass|pwd|secret|token|cert are skipped (listed in the snapshot as skippedColumns).
  DB password: the built-in Legal default (same for every installation); override with env var ACC_DB_PASS. Never printed.
#>
param(
  [ValidateSet('Snapshot','Diff')][string]$Action,
  [string]$Db, [string]$Out, [string]$Tables,
  [string]$Before, [string]$After,
  [string[]]$WatchDirs
)
if ([Environment]::Is64BitProcess) {
  $ps32 = Join-Path $env:WINDIR 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'
  $a = @('-NoProfile','-File',$PSCommandPath)
  foreach ($k in $PSBoundParameters.Keys) {
    $v = $PSBoundParameters[$k]
    if ($k -eq 'WatchDirs') { $a += "-$k"; $a += (($v | ForEach-Object { "$_" }) -join ';') }
    else { $a += "-$k"; $a += "$v" }
  }
  & $ps32 @a
  exit $LASTEXITCODE
}
$ErrorActionPreference = 'Stop'
$script:WatchGiven = $PSBoundParameters.ContainsKey('WatchDirs')
if (-not $Action) { throw 'Specify -Action Snapshot or -Action Diff' }
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Add-Type -AssemblyName System.Web.Extensions
Add-Type -AssemblyName System.Data
$DefaultTables = '^(tblBiz|tblBankBill|tblBankInvoice|tblBankZn|tblCaseAct|tblCaseActVer|tblCase$|tblCaseDetail|tblCustomer|tblBankDeletes|tblCaseHistory)'
$SkipCols = 'pass|pwd|secret|token|cert'
$DefaultWatch = @('C:\Timin\Signed Files','C:\Timin\Hdocs','C:\Timin\tmpdocs')

function New-Json { $s = New-Object System.Web.Script.Serialization.JavaScriptSerializer; $s.MaxJsonLength = [int]::MaxValue; $s.RecursionLimit = 100; $s }
function Write-JsonNode($o, [Text.StringBuilder]$sb, $js) {
  if ($null -eq $o) { [void]$sb.Append('null'); return }
  if ($o -is [string]) { [void]$sb.Append($js.Serialize($o)); return }
  if ($o -is [System.Collections.IDictionary]) {
    [void]$sb.Append('{'); $first = $true
    foreach ($k in @($o.Keys)) {
      if (-not $first) { [void]$sb.Append(',') }; $first = $false
      [void]$sb.Append($js.Serialize("$k")); [void]$sb.Append(':'); Write-JsonNode $o[$k] $sb $js
    }
    [void]$sb.Append('}'); return
  }
  if ($o -is [System.Collections.IEnumerable]) {
    [void]$sb.Append('['); $first = $true
    foreach ($i in $o) { if (-not $first) { [void]$sb.Append(',') }; $first = $false; Write-JsonNode $i $sb $js }
    [void]$sb.Append(']'); return
  }
  [void]$sb.Append($js.Serialize($o))
}
function ConvertTo-JsonText($o) { $sb = New-Object Text.StringBuilder; Write-JsonNode $o $sb (New-Json); $sb.ToString() }
function Save-Text($path, $text) {
  $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($path)
  $dir = Split-Path -Parent $path; if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
  [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($false)))
}
function Get-Sha256($bytes) { $h = [Security.Cryptography.SHA256]::Create(); ([BitConverter]::ToString($h.ComputeHash($bytes))).Replace('-','').ToLower() }

function ConvertTo-Str($v) {
  if ($v -is [DBNull] -or $null -eq $v) { return $null }
  if ($v -is [datetime]) { return $v.ToString('yyyy-MM-ddTHH:mm:ss') }
  if ($v -is [byte[]]) { return "bin:len=$($v.Length) sha256=$(Get-Sha256 $v)" }
  if ($v -is [bool]) { return $(if ($v) { 'True' } else { 'False' }) }
  if ($v -is [string]) {
    if ($v.Length -gt 2000) { return "memo:len=$($v.Length) sha256=$(Get-Sha256 ([Text.Encoding]::UTF8.GetBytes($v)))" }
    return $v
  }
  if ($v -is [IFormattable]) { return $v.ToString($null, [Globalization.CultureInfo]::InvariantCulture) }
  return "$v"
}

function Get-DbPassword { if ($env:ACC_DB_PASS) { $env:ACC_DB_PASS } else { 'laroche' } }

function Get-FileList($dirs) {
  $list = New-Object System.Collections.Specialized.OrderedDictionary
  foreach ($d in $dirs) {
    if (-not $d -or -not (Test-Path -LiteralPath $d)) { continue }
    foreach ($f in (Get-ChildItem -LiteralPath $d -Recurse -File -Force -ErrorAction SilentlyContinue)) {
      $list[$f.FullName] = [ordered]@{ size = $f.Length; mtime = $f.LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss.fff') }
    }
  }
  $list
}

function Invoke-Snapshot {
  if (-not $Db -or -not $Out) { throw 'Snapshot needs -Db and -Out' }
  if (-not (Test-Path -LiteralPath $Db)) { throw "DB not found: $Db" }
  $rx = $(if ($Tables) { $Tables } else { $DefaultTables })
  $conn = New-Object System.Data.OleDb.OleDbConnection("Provider=Microsoft.Jet.OLEDB.4.0;Data Source=$Db;Jet OLEDB:Database Password=$(Get-DbPassword);Mode=Read")
  $conn.Open()
  $snap = [ordered]@{ created = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss'); db = $Db; tablesRegex = $rx; skipColumnsRegex = $SkipCols; tables = [ordered]@{}; files = $null; watchDirs = @() }
  try {
    $G = [System.Data.OleDb.OleDbSchemaGuid]
    $tbls = @($conn.GetOleDbSchemaTable($G::Tables, $null).Rows | Where-Object { $_.TABLE_TYPE -eq 'TABLE' } | ForEach-Object { $_.TABLE_NAME } | Where-Object { $_ -match $rx } | Sort-Object)
    $idx = $conn.GetOleDbSchemaTable($G::Indexes, $null)
    $skipped = @()
    foreach ($t in $tbls) {
      $pkCols = @($idx.Rows | Where-Object { $_.TABLE_NAME -eq $t -and $_.PRIMARY_KEY -eq $true } | Sort-Object { [int]$_.ORDINAL_POSITION } | ForEach-Object { $_.COLUMN_NAME })
      $cmd = $conn.CreateCommand(); $cmd.CommandText = "SELECT * FROM [$t]"
      $rd = $cmd.ExecuteReader()
      $names = @(); for ($i = 0; $i -lt $rd.FieldCount; $i++) { $names += $rd.GetName($i) }
      $use = @(); $tskip = @()
      for ($i = 0; $i -lt $names.Count; $i++) { if ($names[$i] -match $SkipCols) { $tskip += $names[$i] } else { $use += $i } }
      foreach ($s in $tskip) { $skipped += "$t.$s" }
      $pkNote = 'primary'
      if ($pkCols.Count -eq 0) { $pkCols = @($names[0]); $pkNote = 'fallback-first-column' }
      $rows = [ordered]@{}; $n = 0
      while ($rd.Read()) {
        $n++
        $row = [ordered]@{}
        foreach ($i in $use) { $s = ConvertTo-Str $rd.GetValue($i); if ($null -ne $s) { $row[$names[$i]] = $s } }
        $keyParts = foreach ($pc in $pkCols) { $x = $null; if ($row.Contains($pc)) { $x = $row[$pc] }; if ($null -eq $x) { $ix = [array]::IndexOf($names, $pc); $x = ConvertTo-Str $rd.GetValue($ix) }; "$x" }
        $key = $keyParts -join '|'
        if ($rows.Contains($key)) { $k2 = 2; while ($rows.Contains("$key#$k2")) { $k2++ }; $key = "$key#$k2" }
        $rows[$key] = $row
      }
      $rd.Close()
      $snap.tables[$t] = [ordered]@{ rowCount = $n; primaryKey = @($pkCols); pkSource = $pkNote; columns = @($use | ForEach-Object { $names[$_] }); skippedColumns = @($tskip); rows = $rows }
      Write-Host ("  {0}: {1} rows, pk={2} ({3})" -f $t, $n, ($pkCols -join ','), $pkNote)
    }
    if ($skipped.Count) { Write-Host "Skipped columns (name matches $SkipCols): $($skipped -join ', ')" } else { Write-Host 'Skipped columns: none' }
  } finally { $conn.Close() }
  $dirs = @(); if ($script:WatchGiven) { $dirs = @($WatchDirs | ForEach-Object { $_ -split ';' } | Where-Object { $_ }) } else { $dirs = $DefaultWatch }
  $snap.watchDirs = @($dirs)
  $snap.files = Get-FileList $dirs
  Write-Host "Files recorded: $($snap.files.Count) in $(@($dirs).Count) watch dir(s)"
  Save-Text $Out (ConvertTo-JsonText $snap)
  Write-Host "Snapshot written: $Out"
}

function Format-Val($v) { $s = "$v" -replace '\r?\n',' \n '; if ($s.Length -gt 300) { $s = $s.Substring(0,300) + '...' }; $s }

function Invoke-Diff {
  if (-not $Before -or -not $After) { throw 'Diff needs -Before and -After' }
  $js = New-Json
  $rp = { param($f) $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($f) }
  $b = $js.DeserializeObject([IO.File]::ReadAllText((& $rp $Before), [Text.Encoding]::UTF8))
  $a = $js.DeserializeObject([IO.File]::ReadAllText((& $rp $After), [Text.Encoding]::UTF8))
  $body = New-Object Text.StringBuilder
  $sum = @(); $totI = 0; $totD = 0; $totU = 0
  $allT = @(@($b['tables'].Keys) + @($a['tables'].Keys) | Sort-Object -Unique)
  foreach ($t in $allT) {
    $tb = $b['tables'][$t]; $ta = $a['tables'][$t]
    if (-not $tb -or -not $ta) { [void]$body.AppendLine("## $t`n`nTable present only in $(if ($tb) {'BEFORE'} else {'AFTER'}) snapshot.`n"); $sum += "| $t | n/a | n/a | n/a | n/a |"; continue }
    $ins = @(); $del = @(); $upd = @()
    foreach ($k in $ta['rows'].Keys) { if (-not $tb['rows'].ContainsKey($k)) { $ins += $k } }
    foreach ($k in $tb['rows'].Keys) { if (-not $ta['rows'].ContainsKey($k)) { $del += $k } }
    foreach ($k in $ta['rows'].Keys) {
      if (-not $tb['rows'].ContainsKey($k)) { continue }
      $ra = $ta['rows'][$k]; $rb = $tb['rows'][$k]; $ch = @()
      foreach ($c in @(@($ra.Keys) + @($rb.Keys) | Select-Object -Unique)) {
        $va = $null; $vb = $null
        if ($ra.ContainsKey($c)) { $va = $ra[$c] }; if ($rb.ContainsKey($c)) { $vb = $rb[$c] }
        if ("$va" -cne "$vb" -or ($null -eq $va) -ne ($null -eq $vb)) { $ch += [pscustomobject]@{ c = $c; o = $vb; n = $va } }
      }
      if ($ch.Count) { $upd += [pscustomobject]@{ k = $k; ch = $ch } }
    }
    $totI += $ins.Count; $totD += $del.Count; $totU += $upd.Count
    $sum += "| $t | $($tb['rowCount']) -> $($ta['rowCount']) | $($ins.Count) | $($del.Count) | $($upd.Count) |"
    if (-not ($ins.Count + $del.Count + $upd.Count)) { continue }
    $pk = ($ta['primaryKey'] -join ',')
    [void]$body.AppendLine("## $t  (pk: $pk)`n")
    if ($ins.Count) {
      [void]$body.AppendLine("### INSERTED ($($ins.Count))`n")
      foreach ($k in $ins) {
        [void]$body.AppendLine("- **[$k]**")
        foreach ($c in $ta['rows'][$k].Keys) { $v = $ta['rows'][$k][$c]; if ("$v" -ne '') { [void]$body.AppendLine("  - $c = $(Format-Val $v)") } }
      }
      [void]$body.AppendLine()
    }
    if ($del.Count) {
      [void]$body.AppendLine("### DELETED ($($del.Count))`n")
      foreach ($k in $del) {
        [void]$body.AppendLine("- **[$k]**")
        foreach ($c in $tb['rows'][$k].Keys) { $v = $tb['rows'][$k][$c]; if ("$v" -ne '') { [void]$body.AppendLine("  - $c = $(Format-Val $v)") } }
      }
      [void]$body.AppendLine()
    }
    if ($upd.Count) {
      [void]$body.AppendLine("### UPDATED ($($upd.Count))`n")
      foreach ($u in $upd) {
        [void]$body.AppendLine("- **[$($u.k)]**")
        foreach ($x in $u.ch) { [void]$body.AppendLine("  - $($x.c): $(if ($null -eq $x.o) {'(empty)'} else {Format-Val $x.o}) -> $(if ($null -eq $x.n) {'(empty)'} else {Format-Val $x.n})") }
      }
      [void]$body.AppendLine()
    }
  }
  $fb = $b['files']; $fa = $a['files']; $fNew = @(); $fChg = @(); $fGone = @()
  if ($fb -and $fa) {
    foreach ($p in $fa.Keys) {
      if (-not $fb.ContainsKey($p)) { $fNew += $p }
      elseif ($fb[$p]['size'] -ne $fa[$p]['size'] -or $fb[$p]['mtime'] -ne $fa[$p]['mtime']) { $fChg += $p }
    }
    foreach ($p in $fb.Keys) { if (-not $fa.ContainsKey($p)) { $fGone += $p } }
  }
  $r = New-Object Text.StringBuilder
  [void]$r.AppendLine("# Legal DB snapshot diff`n")
  [void]$r.AppendLine("- Before: $Before ($($b['created']))`n- After: $After ($($a['created']))`n")
  [void]$r.AppendLine("## Summary`n`nTotals: inserted $totI, deleted $totD, updated $totU; files new $($fNew.Count), changed $($fChg.Count), removed $($fGone.Count)`n")
  [void]$r.AppendLine("| Table | Rows | Inserted | Deleted | Updated |`n|---|---|---|---|---|")
  foreach ($s in $sum) { [void]$r.AppendLine($s) }
  [void]$r.AppendLine()
  [void]$r.Append($body.ToString())
  [void]$r.AppendLine("## Files`n")
  if (-not ($fNew.Count + $fChg.Count + $fGone.Count)) { [void]$r.AppendLine('No file differences.') }
  foreach ($p in $fNew) { [void]$r.AppendLine("- NEW: $p ($($fa[$p]['size']) bytes, $($fa[$p]['mtime']))") }
  foreach ($p in $fChg) { [void]$r.AppendLine("- CHANGED: $p ($($fb[$p]['size']) -> $($fa[$p]['size']) bytes, mtime $($fb[$p]['mtime']) -> $($fa[$p]['mtime']))") }
  foreach ($p in $fGone) { [void]$r.AppendLine("- REMOVED: $p") }
  $text = $r.ToString()
  if ($Out) { Save-Text $Out $text; Write-Host "Report written: $Out"; Write-Host "Totals: inserted $totI, deleted $totD, updated $totU; files new $($fNew.Count), changed $($fChg.Count), removed $($fGone.Count)" }
  else { Write-Output $text }
}

switch ($Action) { 'Snapshot' { Invoke-Snapshot } 'Diff' { Invoke-Diff } }
