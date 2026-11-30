<#
  Tests for customer actions (FindCustomer, GetCustomer, SetCustomer, NewCustomer).
  Runs ONLY on an isolated sandbox: a copy of the tool + a copy of MasTmd.mdb in a temp folder, selected with -LegalRoot.
#>
param([string]$Sandbox = (Join-Path $env:TEMP 'mastmd-sandbox-cust'))
$ErrorActionPreference = 'Stop'; [Console]::OutputEncoding = [Text.Encoding]::UTF8
$tools = Split-Path $PSScriptRoot -Parent; $root = Split-Path $tools -Parent
if (Test-Path $Sandbox) { Remove-Item $Sandbox -Recurse -Force }
New-Item -ItemType Directory -Force "$Sandbox\db-tools","$Sandbox\tmpDocs","$Sandbox\DeletedFiles" | Out-Null
Copy-Item "$tools\Invoke-MasTmdWrite.ps1" "$Sandbox\db-tools\"; Copy-Item "$root\MasTmd.mdb" "$Sandbox\MasTmd.mdb"
$tool = "$Sandbox\db-tools\Invoke-MasTmdWrite.ps1"
function Run([hashtable]$h) { $h['LegalRoot'] = $Sandbox; $o = (& $tool @h 2>&1 | Out-String); [pscustomobject]@{ Out = $o; Code = $LASTEXITCODE } }
$res = @(); function Check($n, $c, $d = '') { $script:res += [pscustomobject]@{ n = $n; ok = [bool]$c }; Write-Host ("{0} {1}" -f $(if ($c) { 'PASS' } else { 'FAIL' }), $n); if (-not $c -and $d) { Write-Host "     $d" } }
function Val($sql) { $r = Run @{ Action = 'Query'; Sql = $sql }; $l = @($r.Out -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^\[(MODE|ROWS|CONFIG)\]' }); if ($l.Count -ge 2) { $l[1] } else { '' } }
function B64($obj) { [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($obj | ConvertTo-Json -Compress))) }
function W([hashtable]$h) { $h['Apply'] = $true; $h['AllowRealData'] = $true; Run $h }
function Cust($id) { Val "SELECT COUNT(*) FROM tblCustomer WHERE CustomerID=$id" }
$total0 = Val 'SELECT COUNT(*) FROM tblCustomer'

# read
$r = Run @{ Action = 'FindCustomer'; Name = 'עזריה' }; Check 'FindCustomer finds a customer by name' ($r.Code -eq 0 -and $r.Out -match 'customer 95 ')
$r = Run @{ Action = 'GetCustomer'; Case = 11 }; Check 'GetCustomer by case lists fields, empty fields and cases' ($r.Code -eq 0 -and $r.Out -match 'Customer 95' -and $r.Out -match 'Empty fields' -and $r.Out -match 'case 11 ')
# create
$f1 = @{ Pname = 'בדיקת-ביטוח'; Lname = 'חברה'; CkindID = 4; City = 'חיפה'; email = 'office@example.com' }
$r = Run @{ Action = 'NewCustomer'; FieldsB64 = (B64 $f1); AllowRealData = $true }; Check 'NewCustomer dry-run writes nothing' ($r.Code -eq 0 -and $r.Out -match 'PLAN' -and (Val 'SELECT COUNT(*) FROM tblCustomer') -eq $total0)
$r = Run @{ Action = 'NewCustomer'; FieldsB64 = (B64 $f1) }; Check 'NewCustomer refused without -AllowRealData' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
$r = W @{ Action = 'NewCustomer'; FieldsB64 = (B64 $f1) }; $N = [int](Val "SELECT MAX(CustomerID) FROM tblCustomer WHERE Pname='בדיקת-ביטוח'")
Check 'NewCustomer applied (insurer kind 4, alias email -> ManEmail)' ($r.Code -eq 0 -and $N -gt 0 -and (Val "SELECT CkindID & '|' & City & '|' & ManEmail FROM tblCustomer WHERE CustomerID=$N") -eq '4|חיפה|office@example.com') $r.Out
Check 'NewCustomer set InputUsr/InputDate/ChangeDate' ((Val "SELECT IIF(InputUsr<>'' AND InputDate IS NOT NULL AND ChangeDate IS NOT NULL,'y','n') FROM tblCustomer WHERE CustomerID=$N") -eq 'y')
Check 'NewCustomer printed a [VERIFY] line' ($r.Out -match '\[VERIFY\] customer')
$r = W @{ Action = 'NewCustomer'; FieldsB64 = (B64 $f1) }; Check 'NewCustomer refuses a duplicate name+kind' ($r.Code -ne 0 -and $r.Out -match 'already exists')
foreach ($bad in @(@{ n = 'no name'; f = @{ City = 'x' } }, @{ n = 'bad email'; f = @{ Pname = 'א'; ManEmail = 'not-an-email' } }, @{ n = 'too long'; f = @{ Pname = 'א'; City = ('x' * 40) } }, @{ n = 'unknown field'; f = @{ Pname = 'א'; Foo = 1 } }, @{ n = 'system field'; f = @{ Pname = 'א'; DelFlag = 1 } }, @{ n = 'bad kind'; f = @{ Pname = 'א'; CkindID = 999 } }, @{ n = 'bad date'; f = @{ Pname = 'א'; BirthDate = 'yesterday' } })) {
  $r = W @{ Action = 'NewCustomer'; FieldsB64 = (B64 $bad.f) }; Check "NewCustomer refuses: $($bad.n)" ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]') }
Check 'refused creations added no customer' ((Val 'SELECT COUNT(*) FROM tblCustomer') -eq "$([int]$total0 + 1)")
# edit
$snap = Val "SELECT Pname & '|' & Lname & '|' & CkindID & '|' & ManEmail & '|' & InputDate FROM tblCustomer WHERE CustomerID=$N"
$cd0 = Val "SELECT FORMAT(ChangeDate,'yyyy-mm-dd hh:nn:ss') FROM tblCustomer WHERE CustomerID=$N"; Start-Sleep 2
$r = Run @{ Action = 'SetCustomer'; CustomerId = $N; FieldsB64 = (B64 @{ City = 'עכו' }); AllowRealData = $true }; Check 'SetCustomer dry-run shows old -> new and writes nothing' ($r.Code -eq 0 -and $r.Out -match "\[CHANGE\] City: 'חיפה' -> 'עכו'" -and (Val "SELECT City FROM tblCustomer WHERE CustomerID=$N") -eq 'חיפה')
$r = W @{ Action = 'SetCustomer'; CustomerId = $N; FieldsB64 = (B64 @{ City = 'עכו'; Phone1 = '04-1234567'; mobile = '050-7654321'; BirthDate = '1980-02-03'; Msex = 2; Notes = 'הערה' }) }
Check 'SetCustomer applied (add + change, incl. alias, date, int)' ($r.Code -eq 0 -and (Val "SELECT City & '|' & Phone1 & '|' & CellPhone & '|' & Notes FROM tblCustomer WHERE CustomerID=$N") -eq 'עכו|04-1234567|050-7654321|הערה' -and (Val "SELECT FORMAT(BirthDate,'yyyy-mm-dd') & '|' & Msex FROM tblCustomer WHERE CustomerID=$N") -eq '1980-02-03|2') $r.Out
Check 'SetCustomer left the other fields untouched' ((Val "SELECT Pname & '|' & Lname & '|' & CkindID & '|' & ManEmail & '|' & InputDate FROM tblCustomer WHERE CustomerID=$N") -eq $snap)
Check 'SetCustomer updated ChangeDate' ((Val "SELECT FORMAT(ChangeDate,'yyyy-mm-dd hh:nn:ss') FROM tblCustomer WHERE CustomerID=$N") -ne $cd0)
$r = W @{ Action = 'SetCustomer'; CustomerId = $N; FieldsB64 = (B64 @{ City = 'עכו' }) }; Check 'SetCustomer refuses when nothing changes' ($r.Code -ne 0 -and $r.Out -match 'Nothing to change')
$r = W @{ Action = 'SetCustomer'; CustomerId = $N; FieldsB64 = (B64 @{ Phone1 = $null }) }; Check 'SetCustomer clears a field with null' ($r.Code -eq 0 -and (Val "SELECT IIF(Phone1 IS NULL OR Phone1='','empty','set') FROM tblCustomer WHERE CustomerID=$N") -eq 'empty')
$r = W @{ Action = 'SetCustomer'; CustomerId = $N; FieldsB64 = (B64 @{ ManEmail = 'bad' }) }; Check 'SetCustomer refuses a bad e-mail' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
$r = W @{ Action = 'SetCustomer'; CustomerId = $N; FieldsB64 = (B64 @{ CkindID = $null }) }; Check 'SetCustomer refuses clearing the kind' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
$r = W @{ Action = 'SetCustomer'; CustomerId = $N; FieldsB64 = (B64 @{ ChangeDate = '2000-01-01' }) }; Check 'SetCustomer refuses system fields' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
$r = W @{ Action = 'SetCustomer'; CustomerId = $N; FieldsB64 = (B64 @{ IDnum = '123456782' }) }; Check 'SetCustomer sets an ID number' ($r.Code -eq 0 -and (Val "SELECT IDnum FROM tblCustomer WHERE CustomerID=$N") -eq '123456782')
$r = W @{ Action = 'NewCustomer'; FieldsB64 = (B64 @{ Pname = 'כפול'; IDnum = '123456782' }) }; Check 'NewCustomer refuses a duplicate ID number' ($r.Code -ne 0 -and $r.Out -match 'ID number')
# real (existing) customer: guards and rename
$r = Run @{ Action = 'SetCustomer'; CustomerId = 95; FieldsB64 = (B64 @{ City = 'x' }) }; Check 'SetCustomer on a real customer is refused without -AllowRealData' ($r.Code -ne 0 -and $r.Out -match '\[ERROR\]')
$cn0 = Val 'SELECT CaseCustName FROM tblCase WHERE CaseID=11'
$r = W @{ Action = 'SetCustomer'; CustomerId = 95; FieldsB64 = (B64 @{ Pname = 'שם-חדש' }) }; Check 'name change refused without -AllowRename' ($r.Code -ne 0 -and $r.Out -match 'AllowRename')
$r = W @{ Action = 'SetCustomer'; CustomerId = 95; FieldsB64 = (B64 @{ Pname = 'שם-חדש' }); AllowRename = $true }; Check 'name change with -AllowRename warns and does NOT touch the case name' ($r.Code -eq 0 -and $r.Out -match 'keep the old name' -and (Val 'SELECT CaseCustName FROM tblCase WHERE CaseID=11') -eq $cn0)
$n = $res.Count; $p = @($res | Where-Object ok).Count; Write-Host "`n$p / $n passed"
if ($p -ne $n) { exit 1 }