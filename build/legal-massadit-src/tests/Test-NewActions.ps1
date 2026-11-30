<#
  Tests for the actions added in 1.0.4 (Query, ListAllKinds, SetKind, AddDocument with other document kinds).
  Runs ONLY on an isolated sandbox: a copy of the tool + a copy of MasTmd.mdb in a temp folder, selected with -LegalRoot.
  The live database and documents are never written; the settings are only read (like any normal run).
#>
param([string]$Sandbox = (Join-Path $env:TEMP 'mastmd-sandbox-new'))
$ErrorActionPreference = 'Stop'; [Console]::OutputEncoding = [Text.Encoding]::UTF8
$tools = Split-Path $PSScriptRoot -Parent; $root = Split-Path $tools -Parent
if (Test-Path $Sandbox) { Remove-Item $Sandbox -Recurse -Force }
New-Item -ItemType Directory -Force "$Sandbox\db-tools","$Sandbox\tmpDocs","$Sandbox\DeletedFiles","$Sandbox\src" | Out-Null
Copy-Item "$tools\Invoke-MasTmdWrite.ps1" "$Sandbox\db-tools\"; Copy-Item "$root\MasTmd.mdb" "$Sandbox\MasTmd.mdb"
$tool = "$Sandbox\db-tools\Invoke-MasTmdWrite.ps1"
function Run([hashtable]$h) { $h['LegalRoot'] = $Sandbox; $o = (& $tool @h 2>&1 | Out-String); [pscustomobject]@{ Out = $o; Code = $LASTEXITCODE } }
$res = @(); function Check($n, $c, $d = '') { $script:res += [pscustomobject]@{ n = $n; ok = [bool]$c }; Write-Host ("{0} {1}" -f $(if ($c) { 'PASS' } else { 'FAIL' }), $n); if (-not $c -and $d) { Write-Host "     $d" } }
function Val($sql) { $r = Run @{ Action = 'Query'; Sql = $sql }; $lines = @($r.Out -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^\[(MODE|ROWS|CONFIG)\]' }); if ($lines.Count -ge 2) { $lines[1] } else { '' } }
function Pdf($n) { $p = Join-Path "$Sandbox\src" $n; [IO.File]::WriteAllText($p, '%PDF-1.4 test'); $p }
function W([hashtable]$h) { $h['Apply'] = $true; $h['AllowRealData'] = $true; Run $h }
function Kind($a) { Val "SELECT ActKindID FROM tblCaseAct WHERE ActID=$a" }

$r = Run @{ Action = 'Query'; Sql = 'SELECT TOP 2 ActID, ActKindID FROM tblCaseAct ORDER BY ActID DESC' }; Check 'Query returns rows' ($r.Code -eq 0 -and $r.Out -match '\[ROWS\] 2 of 2')
foreach ($bad in @("INSERT INTO tblCase (CaseNum) VALUES ('x')", "SELECT 1 FROM tblCase; DELETE FROM tblCase", "SELECT * INTO tmpx FROM tblCase", "SELECT Shell('calc') FROM tblCase", "SELECT OwnerPass FROM tblBankOwner", "SELECT * FROM tblBankOwner")) {
  $r = Run @{ Action = 'Query'; Sql = $bad }; Check "Query refuses: $($bad.Substring(0,[Math]::Min(40,$bad.Length)))" ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]') }
$r = Run @{ Action = 'ListAllKinds' }; Check 'ListAllKinds lists 54 and 1' ($r.Code -eq 0 -and $r.Out -match '\b54\b' -and $r.Out -match '\n\s+1\s+\|')

$null = W @{ Action = 'AddDocument'; Case = 6; File = (Pdf 'a.pdf'); Kind = '1'; Text = 'בדיקת סוג' }
$act = [int](Val "SELECT MAX(ActID) FROM tblCaseAct WHERE ActTeur='בדיקת סוג'")
Check 'AddDocument kind 1 created' ($act -gt 0 -and (Kind $act) -eq '1')
$before = Val "SELECT ActTeur & '|' & CaseID & '|' & DocPath FROM tblCaseAct WHERE ActID=$act"
$r = Run @{ Action = 'SetKind'; Act = $act; Kind = '2'; AllowRealData = $true }; Check 'SetKind dry-run writes nothing' ($r.Code -eq 0 -and $r.Out -match 'PLAN' -and (Kind $act) -eq '1')
$r = W @{ Action = 'SetKind'; Act = $act; Kind = '2' }; Check 'SetKind 1 -> 2 applied' ($r.Code -eq 0 -and (Kind $act) -eq '2')
Check 'SetKind changed only the kind' ((Val "SELECT ActTeur & '|' & CaseID & '|' & DocPath FROM tblCaseAct WHERE ActID=$act") -eq $before)
$r = W @{ Action = 'SetKind'; Act = $act; Kind = '57' }; Check 'SetKind to another document kind (57)' ($r.Code -eq 0 -and (Kind $act) -eq '57')
$r = W @{ Action = 'SetKind'; Act = $act; Kind = '14' }; Check 'SetKind refuses a calendar kind' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]' -and (Kind $act) -eq '57')
$r = W @{ Action = 'SetKind'; Act = $act; Kind = '54' }; Check 'SetKind refuses version kind 54' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
$r = W @{ Action = 'SetKind'; Act = $act; Kind = '99999' }; Check 'SetKind refuses unknown kind' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
$ev = [int](Val "SELECT TOP 1 ActID FROM tblCaseAct WHERE ActKindID=14 ORDER BY ActID DESC")
if ($ev -gt 0) { $r = W @{ Action = 'SetKind'; Act = $ev; Kind = '1' }; Check 'SetKind refuses changing a calendar event' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]' -and (Kind $ev) -eq '14') }
$null = W @{ Action = 'AddDocument'; Case = 6; File = (Pdf 'b.pdf'); Kind = '57'; Text = 'מסמך סוג נט' }
$a2 = [int](Val "SELECT MAX(ActID) FROM tblCaseAct WHERE ActTeur='מסמך סוג נט'")
Check 'AddDocument with another document kind (57)' ($a2 -gt 0 -and (Kind $a2) -eq '57')
$r = W @{ Action = 'AddDocument'; Case = 6; File = (Pdf 'c.pdf'); Kind = '14'; Text = 'x' }; Check 'AddDocument refuses a calendar kind' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
$r = W @{ Action = 'AddDocument'; Case = 6; File = (Pdf 'd.pdf'); Kind = '54'; Text = 'x' }; Check 'AddDocument refuses version kind 54' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
# ---------- versions ----------
function ActRow($a) { Val "SELECT ActKindID & '|' & ActTeur & '|' & ActDocNum & '|' & DocPath FROM tblCaseAct WHERE ActID=$a" }
function VerRow($a) { Val "SELECT ActIDChild & '|' & DocPathVer FROM tblCaseActVer WHERE ActID=$a" }
$null = W @{ Action = 'AddDocument'; Case = 11; File = (Pdf 'v1.pdf'); Kind = '1'; Text = 'מסמך לגרסה' }
$A = [int](Val "SELECT MAX(ActID) FROM tblCaseAct WHERE ActTeur='מסמך לגרסה'")
Check 'version test document created' ($A -gt 0)
$vc0 = Val "SELECT COUNT(*) FROM tblCaseActVer"
$r = Run @{ Action = 'NewVersion'; Act = $A; AllowRealData = $true }; Check 'NewVersion dry-run writes nothing' ($r.Code -eq 0 -and $r.Out -match 'PLAN' -and (Kind $A) -eq '1' -and (Val "SELECT COUNT(*) FROM tblCaseActVer") -eq $vc0)
$r = W @{ Action = 'NewVersion'; Act = $A }; Check 'NewVersion applied' ($r.Code -eq 0 -and $r.Out -notmatch '\[ERROR\]') $r.Out
$B = [int](Val "SELECT MAX(ActID) FROM tblCaseAct WHERE ActTeur='מסמך לגרסה'")
Check 'new act is a different act, kind 1, same title' ($B -gt $A -and (Kind $B) -eq '1')
Check 'old act became kind 54' ((Kind $A) -eq '54')
$vr = (VerRow $A) -split '\|'; Check 'tblCaseActVer links old -> new' ($vr[0] -eq "$B")
Check 'old file copied to VerFiles with the old file name' ((Test-Path -LiteralPath $vr[1]) -and $vr[1] -like "*VerFiles\${A}מסמך לגרסה.pdf")
$rb = (ActRow $B) -split '\|'; $ra = (ActRow $A) -split '\|'
Check 'new act has its own file; old file still in place' ((Test-Path -LiteralPath $rb[3]) -and $rb[3] -like "*${B}מסמך לגרסה.pdf" -and (Test-Path -LiteralPath $ra[3]))
Check 'new act got a document number <caseNum>-<n>' ($rb[2] -match '^7-\d+$') $rb[2]
$r = W @{ Action = 'NewVersion'; Act = $A }; Check 'NewVersion refuses an old version (kind 54)' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
$newer = Pdf 'v3.pdf'; [IO.File]::WriteAllText($newer, '%PDF-1.4 newer content')
$r = W @{ Action = 'NewVersion'; Act = $B; File = $newer }; $C = [int](Val "SELECT MAX(ActID) FROM tblCaseAct WHERE ActTeur='מסמך לגרסה'")
$rc = (ActRow $C) -split '\|'
Check 'second version: chain B -> C, B kind 54, same document number, new content' ($C -gt $B -and (Kind $B) -eq '54' -and (VerRow $B).StartsWith("$C|") -and $rc[2] -eq $rb[2] -and ([IO.File]::ReadAllText($rc[3]) -eq '%PDF-1.4 newer content'))
$r = W @{ Action = 'Delete'; Act = $B }; Check 'Delete refuses an act inside a version chain' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]' -and (Val "SELECT COUNT(*) FROM tblCaseAct WHERE ActID=$B") -eq '1')
$r = Run @{ Action = 'Info'; Case = 11 }; Check 'Info shows the chain' ($r.Out -match "old version -> newer act $B" -and $r.Out -match "newer version of act $A")
# LinkVersion: merge two existing documents
$null = W @{ Action = 'AddDocument'; Case = 11; File = (Pdf 'dup.docx'); Kind = '1'; Text = 'כפילות' }; $D = [int](Val "SELECT MAX(ActID) FROM tblCaseAct WHERE ActTeur='כפילות'")
$null = W @{ Action = 'AddDocument'; Case = 11; File = (Pdf 'dup.pdf'); Kind = '1'; Text = 'כפילות' }; $E = [int](Val "SELECT MAX(ActID) FROM tblCaseAct WHERE ActTeur='כפילות'")
$null = W @{ Action = 'AddDocument'; Case = 6; File = (Pdf 'other.pdf'); Kind = '1'; Text = 'תיק אחר' }; $F = [int](Val "SELECT MAX(ActID) FROM tblCaseAct WHERE ActTeur='תיק אחר'")
$r = W @{ Action = 'LinkVersion'; Act = $E; Child = $F }; Check 'LinkVersion refuses documents of different cases' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]' -and (Kind $E) -eq '1')
$r = W @{ Action = 'LinkVersion'; Act = $D; Child = $D }; Check 'LinkVersion refuses self-link' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
$r = W @{ Action = 'LinkVersion'; Act = $D; Child = $E }; Check 'LinkVersion applied (docx -> pdf)' ($r.Code -eq 0 -and (Kind $D) -eq '54' -and (Kind $E) -eq '1' -and (VerRow $D).StartsWith("$E|"))
Check 'LinkVersion deleted nothing (both files still exist)' ((Test-Path -LiteralPath ((ActRow $D) -split '\|')[3]) -and (Test-Path -LiteralPath ((ActRow $E) -split '\|')[3]))
$r = W @{ Action = 'LinkVersion'; Act = $D; Child = $E }; Check 'LinkVersion refuses a second link of the same old act' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
$r = W @{ Action = 'SetKind'; Act = $E; Kind = '54' }; Check 'SetKind still refuses kind 54' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
$n = $res.Count; $p = @($res | Where-Object ok).Count; Write-Host "`n$p / $n passed"
if ($p -ne $n) { exit 1 }