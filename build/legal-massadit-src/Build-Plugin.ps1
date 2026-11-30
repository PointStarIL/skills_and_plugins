<#
  Builds the customer package: a Claude plugin (inside a local marketplace folder) plus a zip.
  Sources: plugin-src\ (README, skill, hooks, command, reference docs) + the tools from this folder.
  Nothing from this installation's data, settings, backups, logs, tests or example scripts is included, and the build FAILS if a
  forbidden token (password, client names, local paths) is found in any packaged file.
      powershell -NoProfile -File "<...>\db-tools\Build-Plugin.ps1" [-Version 1.1.1] [-OutDir <folder>]
#>
param(
  [string]$Version = '1.2.0',
  [string]$OutDir = (Join-Path $PSScriptRoot 'dist')
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$src = Join-Path $here 'plugin-src'
$projectSkill = Join-Path (Split-Path $here -Parent) '.claude\skills\timin-db'
if (-not (Test-Path (Join-Path $projectSkill 'cards'))) { $projectSkill = $src }   # plugin-src cards (already neutral samples) when the project skill folder is not present
$mk = Join-Path $OutDir 'legal-massadit-marketplace'
$plug = Join-Path $mk 'plugins\legal-massadit'
$utf8bom = New-Object System.Text.UTF8Encoding($true); $utf8 = New-Object System.Text.UTF8Encoding($false)

if (Test-Path $mk) { Remove-Item $mk -Recurse -Force }
New-Item -ItemType Directory -Force "$plug\.claude-plugin", "$plug\skills\legal-db\cards", "$plug\commands", "$plug\hooks", "$plug\tools", "$plug\docs", "$mk\.claude-plugin" | Out-Null

# --- plugin sources
Copy-Item "$src\skills\legal-db\SKILL.md" "$plug\skills\legal-db\SKILL.md"
New-Item -ItemType Directory -Force "$plug\skills\legal-organize-client" | Out-Null
Copy-Item "$src\skills\legal-organize-client\SKILL.md" "$plug\skills\legal-organize-client\SKILL.md"
New-Item -ItemType Directory -Force "$plug\skills\legal-accounting" | Out-Null
Copy-Item "$src\skills\legal-accounting\SKILL.md" "$plug\skills\legal-accounting\SKILL.md"
# Claude rejects a skill whose description contains XML-like tags (angle brackets)
foreach ($sk in Get-ChildItem "$plug\skills" -Recurse -Filter SKILL.md) { if (Select-String -LiteralPath $sk.FullName -Pattern '^description:.*[<>]' -Quiet) { throw "skill description with angle brackets: $($sk.FullName)" } }
Copy-Item "$src\commands\legal-setup.md" "$plug\commands\legal-setup.md"
Copy-Item "$src\hooks\hooks.json" "$plug\hooks\hooks.json"
foreach ($h in 'check-setup.ps1', 'guard.ps1') { [IO.File]::WriteAllText("$plug\hooks\$h", (Get-Content "$src\hooks\$h" -Raw -Encoding UTF8), $utf8bom) }
Copy-Item "$src\docs\reference.md" "$plug\docs\reference.md"
Copy-Item "$src\README.md" "$plug\README.md"; Copy-Item "$src\README.md" "$mk\README.md"
Copy-Item "$src\LICENSE" "$plug\LICENSE"; Copy-Item "$src\LICENSE" "$mk\LICENSE"; Copy-Item "$src\icon.png" "$plug\.claude-plugin\icon.png"
# --- tools (the only scripts that ship)
foreach ($t in 'Invoke-MasTmdWrite.ps1', 'Invoke-MasTmd.ps1', 'Setup-MasTmd.ps1', 'Verify-Relations.ps1') { Copy-Item (Join-Path $here $t) "$plug\tools\$t" }
# --- approval-card templates, with this office's sample data replaced by neutral samples
foreach ($c in 'plan-card.html', 'batch-card.html') {
  $x = Get-Content (Join-Path $projectSkill "cards\$c") -Raw -Encoding UTF8
  $x = $x.Replace('לקוח בדיקה 181', 'שם הלקוח 123').Replace('תיק 192', 'תיק 123').Replace('תיקיית משנה א', 'תיקיית משנה').Replace('תיקיית משנה ב', 'תיקיית משנה')
  [IO.File]::WriteAllText("$plug\skills\legal-db\cards\$c", $x, $utf8)
}
# --- manifests
$desc = 'Work with the Legal (ליגל) law-office case-management software from Claude: clients and customer details, cases, calendar events, documents, document versions, sub-folders and statuses, with preview, approval, automatic backup and verification.'
$pj = [ordered]@{ name = 'legal-massadit'; displayName = 'Legal-Massadit'; version = $Version; license = 'MIT'; icon = './.claude-plugin/icon.png'; description = $desc; author = [ordered]@{ name = 'Legal-Massadit' }; keywords = @('legal', 'case-management', 'law-office', 'windows') }
[IO.File]::WriteAllText("$plug\.claude-plugin\plugin.json", ($pj | ConvertTo-Json -Depth 5), $utf8)
$mj = [ordered]@{ name = 'legal-massadit-marketplace'; description = 'Local marketplace with the Legal-Massadit plugin: work with the Legal (ליגל) case-management software from Claude.'; owner = [ordered]@{ name = 'Legal-Massadit' }; plugins = @([ordered]@{ name = 'legal-massadit'; source = './plugins/legal-massadit'; description = $desc; version = $Version }) }
[IO.File]::WriteAllText("$mk\.claude-plugin\marketplace.json", ($mj | ConvertTo-Json -Depth 6), $utf8)

# --- checks: syntax, JSON, forbidden tokens
$problems = New-Object System.Collections.ArrayList
foreach ($f in Get-ChildItem $plug -Recurse -Filter *.ps1) {
  $e = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$e); if ($e) { [void]$problems.Add("syntax error in $($f.Name): $($e[0].Message)") }
}
foreach ($f in Get-ChildItem $mk -Recurse -Filter *.json) { try { [void](Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { [void]$problems.Add("invalid JSON: $($f.Name)") } }
$deny = @('דרעי', 'איפרגן', 'כהן-בדיקה', 'בדיקתי', 'לקוח בדיקה', 'תיקיות אחסון', 'G:\', 'Users\User', 'TestCaseIds":')
foreach ($f in Get-ChildItem $mk -Recurse -File | Where-Object { $_.Extension -in '.md', '.json', '.ps1', '.html', '.txt' }) {
  $t = Get-Content $f.FullName -Raw -Encoding UTF8
  foreach ($d in $deny) { if ($t.Contains($d)) { [void]$problems.Add("forbidden token '$d' in $($f.FullName.Substring($mk.Length + 1))") } }
}
if ($problems.Count) { $problems | ForEach-Object { Write-Host "BUILD FAILED: $_" -ForegroundColor Red }; exit 1 }

# --- zip: the plugin itself, manifest at the zip root (.claude-plugin/plugin.json), forward-slash entry names
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
function New-Zip($sourceDir, $zipPath) {
  if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
  $fs = [IO.File]::Open($zipPath, 'Create'); $za = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create)
  $base = (Resolve-Path $sourceDir).Path.TrimEnd('\')
  foreach ($f in Get-ChildItem $sourceDir -Recurse -File) {
    $entry = $f.FullName.Substring($base.Length + 1).Replace('\', '/')
    [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($za, $f.FullName, $entry, [System.IO.Compression.CompressionLevel]::Optimal)
  }
  $za.Dispose(); $fs.Dispose()
}
$zip = Join-Path $OutDir "Legal-Massadit-$Version.zip"
New-Zip $plug $zip
$zipMk = Join-Path $OutDir "Legal-Massadit-marketplace-$Version.zip"
New-Zip $mk $zipMk
# verify the upload zip layout
$za = [System.IO.Compression.ZipFile]::OpenRead($zip); $names = @($za.Entries | ForEach-Object FullName); $za.Dispose()
if ($names -notcontains '.claude-plugin/plugin.json') { Write-Host 'BUILD FAILED: .claude-plugin/plugin.json is not at the zip root' -ForegroundColor Red; exit 1 }
if (@($names | Where-Object { $_ -match '\\' }).Count) { Write-Host 'BUILD FAILED: backslash entry names' -ForegroundColor Red; exit 1 }Write-Host "Package built: version $Version" -ForegroundColor Green
Write-Host "  UPLOAD THIS ZIP (plugin, manifest at the zip root): $zip ($([math]::Round((Get-Item $zip).Length / 1KB)) KB)"; Write-Host "  local marketplace folder: $mk"; Write-Host "  local marketplace zip   : $zipMk"
Write-Host "  contents:"; Get-ChildItem $mk -Recurse -File | ForEach-Object { '    ' + $_.FullName.Substring($mk.Length + 1) + '  (' + $_.Length + ' bytes)' }
