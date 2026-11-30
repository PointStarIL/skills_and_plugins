<#
  Automated test suite for the READ-ONLY accounting module (Invoke-MasTmdAcc.ps1) and the renderer (Acc-Render.ps1).
  - Runs ONLY against work\MasTmd-acc.mdb (a copy). The live MasTmd.mdb is never opened.
  - Independent checks use their own OleDb connection opened with Mode=Read (SELECT only).
  - Files under test are never modified. Exit code = number of failed tests.
  - Known (accepted) check mismatches live in tests\accounting-expected.json; any NEW mismatch fails.
  Usage: powershell -File tests\Test-Accounting.ps1 [-SkipRender] [-Verbose]
#>
param([switch]$SkipRender)

# Jet 4.0 needs 32-bit PowerShell
if ([Environment]::Is64BitProcess) {
  $ps32 = Join-Path $env:WINDIR 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'
  $a = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$PSCommandPath); if ($SkipRender) { $a += '-SkipRender' }
  & $ps32 @a
  exit $LASTEXITCODE
}
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$OutputEncoding = [Text.Encoding]::UTF8
$swAll = [Diagnostics.Stopwatch]::StartNew()

$Root     = Split-Path -Parent $PSScriptRoot
$Mod      = Join-Path $Root 'tools\Invoke-MasTmdAcc.ps1'
$Rend     = Join-Path $Root 'tools\Acc-Render.ps1'
$Db       = Join-Path $Root 'work\MasTmd-acc.mdb'
$Expected = Join-Path $PSScriptRoot 'accounting-expected.json'
$Samples  = Join-Path $Root 'templates\samples'
$RenderOut = Join-Path $Root 'work\render-test\suite'
$psExe    = Join-Path $env:WINDIR 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'
$Tol      = 0.01
$MaxSecs  = 20

# ---------------- assert helpers ----------------
$script:Pass = 0; $script:Fail = 0; $script:Failed = New-Object System.Collections.ArrayList
function Result([string]$name, [bool]$ok, [string]$detail = '') {
  if ($ok) { $script:Pass++; Write-Host ("[PASS] {0} - {1}" -f $name,$detail) }
  else { $script:Fail++; [void]$script:Failed.Add($name); Write-Host ("[FAIL] {0} - {1}" -f $name,$detail) }
}
function Assert-True([string]$name, $cond, [string]$detail = '') { Result $name ([bool]$cond) $detail }
function Assert-Equal([string]$name, $actual, $expected) { Result $name ("$actual" -eq "$expected") ("actual=$actual expected=$expected") }
function Assert-Near([string]$name, $actual, $expected, [double]$tol = $Tol) {
  $a = [double]$actual; $e = [double]$expected
  Result $name ([math]::Abs($a - $e) -le $tol) ("actual={0:N2} expected={1:N2} diff={2:N2}" -f $a,$e,($a - $e))
}
function Safe([string]$name, [scriptblock]$body) {
  try { & $body } catch { Result $name $false ("exception: " + $_.Exception.Message) }
}

# ---------------- independent DB access (own connection, Mode=Read) ----------------
$pwRx = [regex]::Match([IO.File]::ReadAllText($Mod, [Text.Encoding]::UTF8), "function Get-DbPassword \{ '([^']*)' \}")
if (-not $pwRx.Success) { Write-Host '[FAIL] cannot find the built-in default DB password in the module'; exit 1 }
$script:Conn = New-Object System.Data.OleDb.OleDbConnection(("Provider=Microsoft.Jet.OLEDB.4.0;Data Source={0};Mode=Read;Jet OLEDB:Database Password={1}" -f $Db,$pwRx.Groups[1].Value))
function Sql([string]$q) {
  if ($q -notmatch '(?i)^\s*select\s') { throw 'test helper: SELECT only' }
  $cmd = $script:Conn.CreateCommand(); $cmd.CommandText = $q
  $dt = New-Object System.Data.DataTable; $da = New-Object System.Data.OleDb.OleDbDataAdapter($cmd); [void]$da.Fill($dt); ,$dt
}
function Scalar([string]$q) { $t = Sql $q; if ($t.Rows.Count -eq 0 -or $t.Rows[0][0] -is [DBNull]) { return [decimal]0 }; [decimal]$t.Rows[0][0] }
function Jd([datetime]$d) { '#' + $d.ToString('yyyy-MM-dd') + '#' }
function Hash([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }

if (-not (Test-Path -LiteralPath $Db)) { Write-Host "[FAIL] DB copy not found: $Db"; exit 1 }
$hashBefore = Hash $Db
$script:invCount0 = 0
$script:Conn.Open()
$invCount0 = [int](Scalar 'SELECT COUNT(*) FROM tblBizInvoice')
Write-Host ("Suite start. DB copy: {0} ({1:N0} bytes)" -f (Split-Path $Db -Leaf),(Get-Item $Db).Length)

# ---------------- module runner ----------------
$script:Runs = [ordered]@{}
function Invoke-Acc([string]$Key, [string[]]$ArgList) {
  $ErrorActionPreference = 'Continue'
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $raw = & $psExe -NoProfile -ExecutionPolicy Bypass -File $Mod @ArgList -Format json -Db $Db 2>&1 | Out-String
  $sw.Stop()
  $j = $null; $err = ''
  $i = $raw.IndexOf('{')
  if ($i -ge 0) { try { $j = $raw.Substring($i) | ConvertFrom-Json } catch { $err = 'JSON parse: ' + $_.Exception.Message } } else { $err = 'no JSON in output: ' + $raw.Substring(0,[math]::Min(200,$raw.Length)) }
  $r = [pscustomobject]@{ Key = $Key; Args = ($ArgList -join ' '); Json = $j; Secs = $sw.Elapsed.TotalSeconds; Error = $err; Raw = $raw }
  $script:Runs[$Key] = $r
  $r
}
function Section($j, [string]$name) { @($j.sections | Where-Object { $_.name -eq $name })[0] }

# ================= discovery of sample ids (SQL only, nothing printed) =================
$custId   = [int](Scalar 'SELECT TOP 1 CustomerID FROM tblBizInvoice WHERE IsProduced=True AND CustomerID>0 GROUP BY CustomerID ORDER BY COUNT(*) DESC')
$caseId   = [int](Scalar 'SELECT TOP 1 CaseID FROM tblBizInvoice WHERE IsProduced=True AND CaseID>0 GROUP BY CaseID ORDER BY COUNT(*) DESC')
$cardId   = [int](Scalar 'SELECT TOP 1 HcardID FROM tblBizFinanceJournal WHERE RowTypeID=1 AND JournalIsDeleted=False AND HcardID>0')
$draftId  = [int](Scalar 'SELECT TOP 1 InvoiceID FROM tblBizInvoice WHERE IsProduced=False ORDER BY InvoiceID DESC')
$creditId = [int](Scalar 'SELECT TOP 1 InvoiceID FROM tblBizInvoice WHERE InvoiceTypeID=2 AND InvoiceParentID>0 AND IsProduced=True ORDER BY InvoiceID DESC')
$depId    = [int](Scalar 'SELECT TOP 1 InvoiceID FROM tblBizInvoice WHERE InvoiceTypeID=13 AND IsProduced=True AND IsDeleted=False AND InvoiceID IN (SELECT InvoiceID FROM tblBizPayments WHERE PayIsDeleted=False) ORDER BY InvoiceID DESC')
$taxDocId = [int](Scalar 'SELECT TOP 1 InvoiceID FROM tblBizInvoice WHERE InvoiceTypeID=3 AND IsProduced=True AND IsDeleted=False ORDER BY InvoiceID DESC')
$ids = @{ cust = $custId; case = $caseId; card = $cardId; draft = $draftId; credit = $creditId; deposit = $depId; taxdoc = $taxDocId }
Write-Host ("Sample ids found: " + (($ids.GetEnumerator() | Sort-Object Name | ForEach-Object { "{0}={1}" -f $_.Name,$(if ($_.Value -gt 0) { 'yes' } else { 'NO' }) }) -join ', '))

# ================= TEST 1: every action / report runs =================
Write-Host "`n=== 1. Every action and report: ok=true, parses, < $MaxSecs s ==="
$cmds = @(
  @{ k = 'AccCatalogs';   a = @('-Action','AccCatalogs') }
  @{ k = 'AccDocs';       a = @('-Action','AccDocs','-Max','200') }
  @{ k = 'AccDoc';        a = @('-Action','AccDoc','-Id',"$taxDocId") }
  @{ k = 'AccCustomer';   a = @('-Action','AccCustomer','-CustomerId',"$custId") }
  @{ k = 'AccCase';       a = @('-Action','AccCase','-Case',"$caseId") }
)
foreach ($rp in 'debtors','cashflow','income','vat','trust','payments-by-method','postdated-cheques','fees-by-case','journal','control') { $cmds += @{ k = "report:$rp"; a = @('-Action','AccReport','-Report',$rp) } }
$cmds += @{ k = 'report:card(customer)'; a = @('-Action','AccReport','-Report','card','-CustomerId',"$custId") }
$cmds += @{ k = 'report:card(cardId)';   a = @('-Action','AccReport','-Report','card','-CardId',"$cardId") }
foreach ($c in $cmds) {
  $r = Invoke-Acc $c.k $c.a
  $ok = ($null -ne $r.Json -and $r.Json.ok -eq $true -and $r.Secs -lt $MaxSecs)
  $why = if ($r.Error) { $r.Error } elseif ($null -ne $r.Json -and $r.Json.ok -ne $true) { 'ok=' + $r.Json.ok + ' error=' + $r.Json.error } else { '' }
  $has = ''
  if ($ok) { $has = ("sections={0} checks={1}" -f @($r.Json.sections).Count,@($r.Json.checks).Count) }
  Result ("run $($c.k)") $ok ("{0:N1}s {1}{2}" -f $r.Secs,$has,$why)
}

# ================= TEST 2: independent recomputation =================
Write-Host "`n=== 2. Independent SQL recomputation vs module totals (tol $Tol) ==="
Safe 'type-3 gross per year' {
  $inc = $script:Runs['report:income'].Json
  $by = Section $inc 'byYear'
  $sql = Sql 'SELECT Year(InvoiceDate) AS Y, SUM(TotalSub) AS G, COUNT(*) AS N FROM tblBizInvoice WHERE InvoiceTypeID=3 AND IsProduced=True AND IsDeleted=False GROUP BY Year(InvoiceDate)'
  Assert-True 'type-3 years found' ($sql.Rows.Count -gt 0) ("$($sql.Rows.Count) years")
  foreach ($row in ($sql.Rows | Sort-Object Y)) {
    $y = [int]$row.Y; $m = @($by.rows | Where-Object { $_.year -eq $y })[0]
    if (-not $m) { Result "type-3 gross $y" $false 'year missing in module byYear'; continue }
    Assert-Near "type-3 gross $y (produced, not cancelled)" $m.type3gross ([decimal]$row.G)
    Assert-Equal "type-3 doc count $y" $m.type3docs $row.N
  }
  $extra = @($by.rows | Where-Object { $y2 = $_.year; ($sql.Rows | Where-Object { [int]$_.Y -eq $y2 }).Count -eq 0 -and $_.type3docs -gt 0 })
  Assert-True 'module has no type-3 year absent from SQL' ($extra.Count -eq 0)
}
Safe 'deposits per year' {
  $years = @(Sql 'SELECT DISTINCT Year(InvoiceDate) AS Y FROM tblBizInvoice WHERE InvoiceTypeID=13 AND IsProduced=True AND IsDeleted=False' | ForEach-Object { $_.Rows } | ForEach-Object { [int]$_.Y } | Sort-Object)
  Assert-True 'deposit years found' ($years.Count -gt 0) ($years -join ',')
  foreach ($y in $years) {
    $r = Invoke-Acc "trust:$y" @('-Action','AccReport','-Report','trust','-Year',"$y")
    if (-not $r.Json -or $r.Json.ok -ne $true) { Result "deposits in $y" $false 'trust report failed'; continue }
    $tot = (Section $r.Json 'trust').totals.depositIn
    $exp = Scalar ("SELECT SUM(TotalSub) FROM tblBizInvoice WHERE InvoiceTypeID=13 AND IsProduced=True AND IsDeleted=False AND InvoiceDate>=$(Jd ([datetime]::new($y,1,1))) AND InvoiceDate<$(Jd ([datetime]::new($y + 1,1,1))) AND InvoiceDate<$(Jd ((Get-Date).Date.AddDays(1)))")
    Assert-Near "deposits in (type 13) $y" $tot $exp
  }
}
Safe 'money in/out' {
  $cf = $script:Runs['report:cashflow'].Json; $t = (Section $cf 'months').totals
  $base = "FROM tblBizPayments p LEFT JOIN tblBizInvoice i ON p.InvoiceID=i.InvoiceID WHERE p.PayIsDeleted=False AND p.CheckDate IS NOT NULL AND (i.InvoiceID IS NULL OR (i.IsProduced=True AND i.IsDeleted=False)) AND (p.TotalPay IS NULL OR Abs(p.TotalPay)<=10000000)"
  $in  = Scalar "SELECT SUM(p.TotalPay) $base AND p.InOutFlag=1"
  $out = Scalar "SELECT SUM(p.TotalPay) $base AND p.InOutFlag=-1"
  Assert-Near 'money in (tblBizPayments)'  ([decimal]$t.inActual + [decimal]$t.inFuture)  $in
  Assert-Near 'money out (tblBizPayments)' ([decimal]$t.outActual + [decimal]$t.outFuture) $out
  # the plain rule from the task (without the document-status filter) is reported for information
  $plainIn = Scalar 'SELECT SUM(TotalPay) FROM tblBizPayments WHERE PayIsDeleted=False AND InOutFlag=1 AND Abs(TotalPay)<=10000000'
  Write-Host ("[INFO] plain money-in (only PayIsDeleted=False, <=10M) = {0:N2}; module/SQL with draft+cancelled-doc exclusion = {1:N2}" -f $plainIn,$in)
}
Safe 'VAT per month 2026' {
  $r = Invoke-Acc 'vat:2026' @('-Action','AccReport','-Report','vat','-Year','2026')
  if (-not $r.Json -or $r.Json.ok -ne $true) { Result 'VAT 2026' $false 'vat report failed'; return }
  $rows = @((Section $r.Json 'vat').rows)
  $sql = Sql "SELECT Format(JournalDate,'yyyy-mm') AS M, SUM(AmountIVA) AS V FROM tblBizFinanceJournal WHERE RowTypeID=1 AND JournalIsDeleted=False AND JournalDate>=#2026-01-01# AND JournalDate<#2027-01-01# GROUP BY Format(JournalDate,'yyyy-mm')"
  $exp = @{}; foreach ($x in $sql.Rows) { $exp[[string]$x.M] = [decimal]$x.V }
  $got = @{}; foreach ($x in $rows) { $got[[string]$x.period] = [decimal]$x.vat }
  Assert-True 'VAT months present' ($exp.Count -gt 0) ("$($exp.Count) months in journal")
  foreach ($m in ($exp.Keys + $got.Keys | Sort-Object -Unique)) {
    $e = $(if ($exp.ContainsKey($m)) { $exp[$m] } else { [decimal]0 }); $g = $(if ($got.ContainsKey($m)) { $got[$m] } else { [decimal]0 })
    Assert-Near "VAT $m vs journal RowType 1 AmountIVA" $g $e
  }
  Assert-Near 'VAT 2026 total' (Section $r.Json 'vat').totals.vat (($exp.Values | Measure-Object -Sum).Sum)
}

# ================= TEST 3: cross-check entries =================
Write-Host "`n=== 3. Module cross-checks: every match=true except known anomalies ==="
$known = @()
if (Test-Path -LiteralPath $Expected) { $known = @((Get-Content -LiteralPath $Expected -Raw -Encoding UTF8 | ConvertFrom-Json).knownMismatches) }
else { Result 'expected-mismatch file exists' $false $Expected }
$seenKnown = @{}
$totalChecks = 0; $badChecks = 0
foreach ($run in $script:Runs.Values) {
  if (-not $run.Json) { continue }
  foreach ($c in @($run.Json.checks)) {
    $totalChecks++
    $isOk = ($c.match -eq $true)
    # recompute the match from the numbers as well (a check must not claim a match it does not have)
    $recalc = ([math]::Abs([double]$c.a - [double]$c.b) -le ([double]$c.tolerance + 1e-9))
    if ($isOk -ne $recalc) { Result "check self-consistency [$($run.Key)] $($c.name)" $false "match=$($c.match) but |a-b|=$([math]::Abs([double]$c.a-[double]$c.b)) tol=$($c.tolerance)"; $badChecks++; continue }
    if ($isOk) { continue }
    $kn = @($known | Where-Object { $c.name.StartsWith([string]$_.checkNamePrefix) })
    if ($kn.Count -gt 0) { $seenKnown[[string]$kn[0].id] = $true; Write-Host ("[KNOWN] [{0}] {1}: a={2} b={3} ({4})" -f $run.Key,$c.name,$c.a,$c.b,$kn[0].id); continue }
    $badChecks++
    Result "NEW check mismatch [$($run.Key)]" $false ("{0}: a={1} b={2} diff={3}" -f $c.name,$c.a,$c.b,$c.diff)
  }
}
Result 'all checks match (excluding known anomalies)' ($badChecks -eq 0) ("$totalChecks checks examined across $($script:Runs.Count) runs, $($seenKnown.Count) known anomaly kinds seen")
foreach ($k in $known) { if (-not $seenKnown.ContainsKey([string]$k.id)) { Write-Host ("[INFO] known anomaly '{0}' was not observed in this run (fixed? update accounting-expected.json)" -f $k.id) } }
foreach ($run in $script:Runs.Values) {
  if ($run.Json -and $run.Json.PSObject.Properties['allChecksMatch']) {
    $bad = @($run.Json.checks | Where-Object { $_.match -ne $true }).Count
    if (($run.Json.allChecksMatch -eq $true) -ne ($bad -eq 0)) { Result "allChecksMatch flag consistent [$($run.Key)]" $false "flag=$($run.Json.allChecksMatch) mismatching=$bad" }
  }
}

# ================= TEST 4: filters and linked rows =================
Write-Host "`n=== 4. Filters and AccDoc links ==="
Safe 'AccDocs type 3 year 2025' {
  $r = Invoke-Acc 'docs:t3y2025' @('-Action','AccDocs','-Type','3','-Year','2025')
  $exp = [int](Scalar 'SELECT COUNT(*) FROM tblBizInvoice WHERE InvoiceTypeID=3 AND InvoiceDate>=#2025-01-01# AND InvoiceDate<#2026-01-01#')
  $sec = Section $r.Json 'docs'
  Assert-Equal 'AccDocs -Type 3 -Year 2025 count = SQL' $sec.rowCount $exp
  Assert-Equal 'AccDocs -Type 3 -Year 2025 rows returned' @($sec.rows).Count $exp
  Assert-True 'AccDocs -Type 3 rows are all type 3 (id set matches SQL)' ((@($sec.rows | ForEach-Object { [int]$_.id } | Sort-Object) -join ',') -eq ((Sql 'SELECT InvoiceID FROM tblBizInvoice WHERE InvoiceTypeID=3 AND InvoiceDate>=#2025-01-01# AND InvoiceDate<#2026-01-01# ORDER BY InvoiceID').Rows | ForEach-Object { [int]$_.InvoiceID }) -join ',')
}
Safe 'AccDocs status draft' {
  $r = Invoke-Acc 'docs:draft' @('-Action','AccDocs','-Status','draft')
  $sec = Section $r.Json 'docs'
  $sqlIds = @((Sql 'SELECT InvoiceID FROM tblBizInvoice WHERE IsProduced=False ORDER BY InvoiceID').Rows | ForEach-Object { [int]$_.InvoiceID })
  Assert-True 'draft list non-empty' ($sqlIds.Count -gt 0) ("$($sqlIds.Count) drafts in SQL")
  Assert-Equal '-Status draft count = SQL IsProduced=False' $sec.rowCount $sqlIds.Count
  Assert-True '-Status draft: every returned id has IsProduced=False' ((@($sec.rows | ForEach-Object { [int]$_.id } | Sort-Object) -join ',') -eq ($sqlIds -join ','))
  Assert-True '-Status draft: every row status = draft' (@($sec.rows | Where-Object { $_.status -ne 'draft' }).Count -eq 0)
}
Safe 'AccDocs status produced' {
  $r = Invoke-Acc 'docs:produced' @('-Action','AccDocs','-Status','produced','-Type','2')
  $sec = Section $r.Json 'docs'
  $exp = [int](Scalar 'SELECT COUNT(*) FROM tblBizInvoice WHERE InvoiceTypeID=2 AND IsProduced=True AND IsDeleted=False')
  Assert-Equal '-Status produced -Type 2 count = SQL' $sec.rowCount $exp
}
Safe 'AccDoc draft' {
  Assert-True 'draft sample exists' ($draftId -gt 0)
  $r = Invoke-Acc 'doc:draft' @('-Action','AccDoc','-Id',"$draftId")
  Assert-True 'AccDoc draft ok' ($r.Json.ok -eq $true)
  Assert-Equal 'AccDoc draft status' $r.Json.summary.status 'draft'
  Assert-Equal 'AccDoc draft id echoes request' $r.Json.summary.id $draftId
  $pay = Section $r.Json 'payments'
  $expP = [int](Scalar "SELECT COUNT(*) FROM tblBizPayments WHERE InvoiceID=$draftId")
  Assert-Equal 'AccDoc draft payment rows = SQL' $pay.rowCount $expP
  $chk = @($r.Json.checks | Where-Object { $_.name -like 'net + VAT + exempt*' })
  Assert-True 'AccDoc draft net+VAT+exempt=gross check present and matching' ($chk.Count -eq 1 -and $chk[0].match -eq $true)
}
Safe 'AccDoc credit note' {
  Assert-True 'credit-note sample exists' ($creditId -gt 0)
  $parent = [int](Scalar "SELECT InvoiceParentID FROM tblBizInvoice WHERE InvoiceID=$creditId")
  $r = Invoke-Acc 'doc:credit' @('-Action','AccDoc','-Id',"$creditId")
  Assert-True 'AccDoc credit note ok' ($r.Json.ok -eq $true)
  $links = Section $r.Json 'links'
  Assert-True 'credit note: links section returns rows' ($links.rowCount -ge 1) ("$($links.rowCount) rows")
  Assert-True 'credit note: link row points at InvoiceParentID' (@($links.rows | Where-Object { [int]$_.id -eq $parent }).Count -ge 1)
  $jr = Section $r.Json 'journal'
  $expJ = [int](Scalar "SELECT COUNT(*) FROM tblBizFinanceJournal WHERE HeshbonitID=$creditId OR ((HeshbonitID IS NULL OR HeshbonitID<=0) AND RefInvoiceID=$creditId)")
  Assert-Equal 'credit note: journal rows = SQL' $jr.rowCount $expJ
}
Safe 'AccDoc deposit receipt' {
  Assert-True 'deposit-receipt sample exists' ($depId -gt 0)
  $r = Invoke-Acc 'doc:deposit' @('-Action','AccDoc','-Id',"$depId")
  Assert-True 'AccDoc deposit receipt ok' ($r.Json.ok -eq $true)
  $pay = Section $r.Json 'payments'; $jr = Section $r.Json 'journal'
  $expP = [int](Scalar "SELECT COUNT(*) FROM tblBizPayments WHERE InvoiceID=$depId")
  $expJ = [int](Scalar "SELECT COUNT(*) FROM tblBizFinanceJournal WHERE HeshbonitID=$depId OR ((HeshbonitID IS NULL OR HeshbonitID<=0) AND RefInvoiceID=$depId)")
  Assert-True 'deposit receipt: returns payment rows' ($pay.rowCount -ge 1) ("$($pay.rowCount) rows")
  Assert-Equal 'deposit receipt: payment rows = SQL' $pay.rowCount $expP
  Assert-Equal 'deposit receipt: journal rows = SQL' $jr.rowCount $expJ
  $live = Scalar "SELECT SUM(TotalPay) FROM tblBizPayments WHERE InvoiceID=$depId AND PayIsDeleted=False"
  Assert-Near 'deposit receipt: active payments total = SQL' $pay.totals.amount $live
}
Safe 'AccDoc by type+num' {
  $row = (Sql "SELECT InvoiceTypeID, InvoiceNum FROM tblBizInvoice WHERE InvoiceID=$taxDocId").Rows[0]
  $r = Invoke-Acc 'doc:bytypenum' @('-Action','AccDoc','-Type',"$($row.InvoiceTypeID)",'-Num',"$($row.InvoiceNum)")
  Assert-True 'AccDoc -Type -Num resolves a document of that type and number' ($r.Json.ok -eq $true -and [int]$r.Json.summary.num -eq [int]$row.InvoiceNum)
}
Safe 'AccDoc unknown id' {
  $r = Invoke-Acc 'doc:missing' @('-Action','AccDoc','-Id','2000000000')
  Assert-True 'AccDoc with an unknown id fails cleanly (ok=false, error text)' ($r.Json -and $r.Json.ok -eq $false -and $r.Json.error)
  $script:Runs.Remove('doc:missing')
}

# ================= TEST 5: safety =================
Write-Host "`n=== 5. Safety: read-only guarantees ==="
Safe 'static scan' {
  $src = [IO.File]::ReadAllText($Mod, [Text.Encoding]::UTF8)
  Assert-True 'connection string contains Mode=Read' ($src -match 'Provider=Microsoft\.Jet\.OLEDB\.4\.0;Data Source=\$Db;Mode=Read;')
  Assert-True 'no ReadWrite / Share Deny None in connection strings' ($src -notmatch '(?i)Mode\s*=\s*(ReadWrite|Share)')
  Assert-True 'no ExecuteNonQuery' ($src -notmatch '(?i)ExecuteNonQuery')
  $lit = [regex]::Matches($src,'(?i)\binsert\s+into\b|\bupdate\s+\w+\s+set\b|\bdelete\s+from\b|\bdrop\s+table\b|\balter\s+table\b|\bcreate\s+table\b').Count
  Assert-Equal 'no INSERT INTO / UPDATE..SET / DELETE FROM / DDL statements in the script' $lit 0
  Assert-True 'no file-writing cmdlets (Set-Content/Out-File/Add-Content/Remove-Item/Copy-Item/Move-Item)' ($src -notmatch '(?i)\b(Set-Content|Out-File|Add-Content|Remove-Item|Copy-Item|Move-Item|New-Item)\b')
  Assert-True 'every SQL goes through the guarded helper Q (no direct CommandText assignment elsewhere)' ((([regex]::Matches($src,'\.CommandText\s*=')).Count) -eq 1)
}
Safe 'SQL guard (function Q extracted from the module)' {
  $tokens = $null; $errs = $null
  $ast = [Management.Automation.Language.Parser]::ParseFile($Mod,[ref]$tokens,[ref]$errs)
  $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Q' },$true)
  Assert-True 'guard function Q found in module' ($null -ne $fn)
  Invoke-Expression $fn.Extent.Text
  $bad = @(
    "DELETE FROM tblBizInvoice", "INSERT INTO tblBizInvoice (InvoiceNum) VALUES (1)", "UPDATE tblBizInvoice SET TotalPay=0",
    "SELECT 1 FROM tblBizInvoice; DELETE FROM tblBizInvoice", "SELECT * INTO tmpx FROM tblBizInvoice", "DROP TABLE tblBizInvoice",
    "SELECT 1 FROM tblBizInvoice WHERE 1=1 UNION SELECT 1 FROM tblCase; UPDATE tblCase SET CaseNum='x'", "ALTER TABLE tblCase ADD COLUMN x TEXT",
    "  select InvoiceID from tblBizInvoice where InvoiceID in (select 1) ; update tblCase set CaseNum=1"
  )
  foreach ($b in $bad) {
    $threw = $false; $msg = ''
    try { [void](Q $b) } catch { $threw = $true; $msg = $_.Exception.Message }
    Assert-True ("guard refuses: " + $b.Substring(0,[math]::Min(38,$b.Length))) ($threw -and $msg -match 'only single SELECT')
  }
  $before = [int](Scalar 'SELECT COUNT(*) FROM tblBizInvoice')
  $t = Q 'SELECT COUNT(*) FROM tblBizInvoice'
  Assert-Equal 'guard allows a plain SELECT' $t.Rows[0][0] $before
  $t = Q "SELECT COUNT(*) FROM tblBizInvoice WHERE InvoiceTo='a;b update'"
  Assert-True 'guard ignores keywords/semicolons inside string literals' ($t.Rows.Count -eq 1)
}
Safe 'injection through parameters' {
  $ErrorActionPreference = 'Continue'   # native stderr must not throw
  foreach ($case in @(
      @('-Action','AccDocs','-Type','3; DELETE FROM tblBizInvoice'),
      @('-Action','AccDoc','-Id','1; DROP TABLE tblBizInvoice'),
      @('-Action','AccDocs','-From',"2025-01-01#; DELETE FROM tblBizInvoice; --"),
      @('-Action','AccCase','-Case','0 OR 1=1; UPDATE tblCase SET CaseNum=1'))) {
    $raw = & $psExe -NoProfile -ExecutionPolicy Bypass -File $Mod @case -Format json -Db $Db 2>&1 | Out-String
    $i = $raw.IndexOf('{'); $ok = $false
    if ($i -ge 0) { try { $j = $raw.Substring($i) | ConvertFrom-Json; $ok = ($j.ok -eq $false) } catch { $ok = $false } } else { $ok = ($raw -match '(?i)error|cannot|invalid') }
    Assert-True ("hostile parameter rejected: " + (($case[2..($case.Count-1)] -join ' ')).Substring(0,[math]::Min(30,(($case[2..($case.Count-1)] -join ' ')).Length))) $ok
  }
  Assert-Equal 'invoice count unchanged after injection attempts' ([int](Scalar 'SELECT COUNT(*) FROM tblBizInvoice')) $invCount0
}

# ================= TEST 6: renderer =================
Write-Host "`n=== 6. Renderer ==="
function Convert-ToRendererReport($acc, [string]$titleSuffix = '') {
  # adapter: module JSON (sections[0]) -> Acc-Render report schema. Returns @{ Report; Issues }
  $issues = New-Object System.Collections.ArrayList
  $sec = @($acc.sections)[0]
  $cols = @(); $rows = @($sec.rows)
  foreach ($c in @($sec.columns)) {
    $vals = @($rows | ForEach-Object { $_.($c.key) } | Where-Object { $null -ne $_ -and "$_" -ne '' })
    $type = 'text'
    if ($c.key -match '(?i)date|^dt$') { $type = 'date' }
    elseif ($vals.Count -gt 0 -and @($vals | Where-Object { $_ -isnot [int] -and $_ -isnot [long] -and $_ -isnot [double] -and $_ -isnot [decimal] }).Count -eq 0) {
      if (@($vals | Where-Object { $_ -ne [math]::Floor([double]$_) }).Count -eq 0 -and $c.key -match '(?i)^(docs|credits|count|days|num|id|.*id|.*count)$') { $type = 'int' } else { $type = 'money' }
    }
    $cols += [ordered]@{ key = $c.key; label = $c.label; type = $type }
    if ($c.label -ceq $c.key) { [void]$issues.Add("column '$($c.key)' has a raw key as its label (no human label)") }
  }
  $keys = @($cols | ForEach-Object { $_.key })
  foreach ($r in $rows) {
    foreach ($p in $r.PSObject.Properties) {
      if ($keys -notcontains $p.Name) { [void]$issues.Add("row property '$($p.Name)' has no column") }
      if ($p.Value -is [System.Management.Automation.PSCustomObject] -or ($p.Value -is [array])) { [void]$issues.Add("row property '$($p.Name)' is nested (not a scalar)") }
    }
  }
  $tot = [ordered]@{}
  if ($sec.totals) { foreach ($p in $sec.totals.PSObject.Properties) { if ($keys -contains $p.Name) { $tot[$p.Name] = $p.Value } else { [void]$issues.Add("totals key '$($p.Name)' has no column") } } }
  $period = ''; if ($acc.filters) { $period = (($acc.filters.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' ') }
  $rows2 = @($rows | ForEach-Object { $o = [ordered]@{}; foreach ($p in $_.PSObject.Properties) { $o[$p.Name] = $p.Value }; $o })
  $checks = @($acc.checks | ForEach-Object { ("{0}: {1} / {2} -> {3}" -f $_.name,$_.a,$_.b,$(if ($_.match) { 'OK' } else { 'MISMATCH' })) }) + @($acc.warnings | ForEach-Object { "$_" })
  $rep = [ordered]@{ title = [string]$acc.title; subtitle = ("generated " + $acc.generated + $titleSuffix); period = $period; columns = $cols; rows = $rows2; totals = $tot; checks = $checks }
  if ($rows.Count -ne $sec.rowCount) { [void]$issues.Add("rowCount $($sec.rowCount) != rows $($rows.Count)") }
  @{ Report = $rep; Issues = @($issues | Select-Object -Unique) }
}
function Run-Render([string]$action, [string]$in, [string]$out) {
  $ErrorActionPreference = 'Continue'
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $o = & $psExe -NoProfile -ExecutionPolicy Bypass -File $Rend -Action $action -In $in -Out $out 2>&1 | Out-String
  [pscustomobject]@{ Code = $LASTEXITCODE; Out = $o.Trim(); Secs = $sw.Elapsed.TotalSeconds }
}
if ($SkipRender) { Write-Host '[SKIP] renderer tests (-SkipRender)' } else {
  Safe 'renderer setup' {
    if (Test-Path -LiteralPath $RenderOut) { Get-ChildItem -LiteralPath $RenderOut -File | Remove-Item -Force }
    New-Item -ItemType Directory -Force $RenderOut | Out-Null
    $samples = @(Get-ChildItem -LiteralPath $Samples -Filter '*.json' | Sort-Object Name)
    Assert-True 'sample JSON files found' ($samples.Count -gt 0) ("$($samples.Count) files")
    foreach ($s in $samples) {
      $isReport = ($s.BaseName -like 'report*')
      $ext = $(if ($isReport) { 'xlsx' } else { 'pdf' })
      $out = Join-Path $RenderOut ($s.BaseName + '.' + $ext)
      $r = Run-Render $(if ($isReport) { 'Report' } else { 'Document' }) $s.FullName $out
      $len = $(if (Test-Path -LiteralPath $out) { (Get-Item -LiteralPath $out).Length } else { 0 })
      Assert-True ("render sample $($s.Name) -> $ext") ($r.Code -eq 0 -and $len -gt 10240) ("exit={0} size={1:N0} B {2:N1}s {3}" -f $r.Code,$len,$r.Secs,$(if ($r.Code -ne 0) { $r.Out.Substring(0,[math]::Min(200,$r.Out.Length)) } else { '' }))
    }
  }
  Safe 'module JSON -> renderer report' {
    $r = Invoke-Acc 'report:income' @('-Action','AccReport','-Report','income')
    $script:Runs.Remove('report:income') ; $script:Runs['report:income'] = $r   # keep a single copy
    Assert-True 'income JSON available for the adapter' ($r.Json.ok -eq $true)
    $ad = Convert-ToRendererReport $r.Json
    $inJson = Join-Path $RenderOut 'module-income.json'
    [IO.File]::WriteAllText($inJson, ($ad.Report | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
    $msg = $(if ($ad.Issues.Count -eq 0) { 'maps cleanly (no issues)' } else { 'maps with ' + $ad.Issues.Count + ' note(s): ' + ($ad.Issues -join '; ') })
    Write-Host ("[INFO] adapter: {0} columns, {1} rows, totals keys={2} -> {3}" -f @($ad.Report.columns).Count,@($ad.Report.rows).Count,@($ad.Report.totals.Keys).Count,$msg)
    $xlsx = Join-Path $RenderOut 'module-income.xlsx'
    $rr = Run-Render 'Report' $inJson $xlsx
    $len = $(if (Test-Path -LiteralPath $xlsx) { (Get-Item -LiteralPath $xlsx).Length } else { 0 })
    Assert-True 'module income report renders to xlsx' ($rr.Code -eq 0 -and $len -gt 5120) ("exit={0} size={1:N0} B {2:N1}s {3}" -f $rr.Code,$len,$rr.Secs,$(if ($rr.Code -ne 0) { $rr.Out.Substring(0,[math]::Min(200,$rr.Out.Length)) } else { '' }))
    Assert-True 'adapter structural mapping (columns/rows/totals) has no hard errors' (@($ad.Issues | Where-Object { $_ -match 'no column|nested|rowCount' }).Count -eq 0) $msg
    # xlsx is a zip: verify it opens and has a worksheet part
    if ($len -gt 0) {
      Add-Type -AssemblyName System.IO.Compression.FileSystem
      $z = [IO.Compression.ZipFile]::OpenRead($xlsx)
      try { Assert-True 'xlsx is a valid zip with a worksheet' (@($z.Entries | Where-Object { $_.FullName -like 'xl/worksheets/sheet*.xml' }).Count -ge 1) }
      finally { $z.Dispose() }
    }
  }
}

# ================= finish: DB untouched =================
Write-Host "`n=== Final: DB copy integrity ==="
$script:Conn.Close()
$hashAfter = Hash $Db
Result 'DB copy SHA-256 unchanged after the whole run' ($hashAfter -eq $hashBefore) ("before=" + $hashBefore.Substring(0,12) + " after=" + $hashAfter.Substring(0,12))

$swAll.Stop()
Write-Host ("`nSUMMARY: {0} passed, {1} failed, runtime {2:N0}s" -f $script:Pass,$script:Fail,$swAll.Elapsed.TotalSeconds)
if ($script:Fail -gt 0) { Write-Host ("Failed: " + ($script:Failed -join ' | ')) }
exit $script:Fail
