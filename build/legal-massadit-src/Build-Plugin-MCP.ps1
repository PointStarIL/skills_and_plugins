<#
  Builds a SEPARATE variant of the plugin that ships its own MCP server (.mcp.json + mcp\legal-mcp.ps1), so no .mcpb extension is needed.
  It does not touch the standard packages (Build-Plugin.ps1 / Build-Mcpb.ps1). Output: dist\Legal-Massadit-MCP-<version>.zip
  Do NOT install it together with the Legal-Connector extension (the tools would be duplicated).
      powershell -NoProfile -File "<...>\db-tools\Build-Plugin-MCP.ps1" [-Version 1.1.1] [-OutDir <folder>]
#>
param([string]$Version = '1.1.1', [string]$OutDir = (Join-Path $PSScriptRoot 'dist'))
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot; $src = Join-Path $here 'plugin-src'
$stage = Join-Path $OutDir '_stage-mcp'; if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
$utf8 = New-Object System.Text.UTF8Encoding($false); $utf8bom = New-Object System.Text.UTF8Encoding($true)
$pname = 'legal-massadit-mcp'; $srv = 'legal'
$prefix = "mcp__plugin_${pname}_${srv}__"
# 1) build the standard plugin folder into a staging folder (its own zips there are discarded)
& (Join-Path $here 'Build-Plugin.ps1') -Version $Version -OutDir $stage | Out-Null
if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) { throw 'standard build failed' }
$plug = Join-Path $stage 'legal-massadit-marketplace\plugins\legal-massadit'
# 2) identity of the variant
$pj = Get-Content "$plug\.claude-plugin\plugin.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$pj.name = $pname; $pj.displayName = 'Legal-Massadit-MCP'; $pj.description = $pj.description + ' This variant includes its own MCP server (no separate extension needed).'
[IO.File]::WriteAllText("$plug\.claude-plugin\plugin.json", ($pj | ConvertTo-Json -Depth 5), $utf8)
# 3) the bundled MCP server
New-Item -ItemType Directory -Force "$plug\mcp" | Out-Null
Copy-Item "$src\mcp\legal-mcp.ps1" "$plug\mcp\legal-mcp.ps1"
$mcp = [ordered]@{ mcpServers = [ordered]@{ $srv = [ordered]@{ command = 'powershell'; args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', '${CLAUDE_PLUGIN_ROOT}/mcp/legal-mcp.ps1') } } }
[IO.File]::WriteAllText("$plug\.mcp.json", ($mcp | ConvertTo-Json -Depth 6), $utf8)
# 4) texts: tool names, command name, wording
$rep = @(
  @('mcp__Legal-Connector__', $prefix),
  @('/legal-massadit:legal-setup', "/${pname}:legal-setup"),
  @('the Legal-Connector extension tools', 'the Legal tools bundled with this plugin (MCP server "legal")'),
  @('Legal-Connector extension tools', 'bundled Legal MCP tools'),
  @('the Legal-Connector extension', 'the bundled Legal MCP server of this plugin'),
  @('Legal-Connector extension', 'bundled Legal MCP server'),
  @('install the Legal-Connector extension (.mcpb) in Claude Desktop, restart Claude Desktop completely and open a new chat', 'reinstall this plugin (Legal-Massadit-MCP) in Claude Desktop, restart Claude Desktop completely and open a new conversation that runs on this computer; do not install the Legal-Connector extension together with it')
)
foreach ($f in "$plug\skills\legal-db\SKILL.md", "$plug\commands\legal-setup.md", "$plug\hooks\check-setup.ps1", "$plug\hooks\guard.ps1") {
  $c = Get-Content $f -Raw -Encoding UTF8; foreach ($r in $rep) { $c = $c.Replace($r[0], $r[1]) }
  $enc = if ($f -like '*.ps1') { $utf8bom } else { $utf8 }; [IO.File]::WriteAllText($f, $c, $enc)
}
# 5) README banner for the variant
$banner = @"
> **גרסת MCP פנימי (ניסוי) – `Legal-Massadit-MCP` $Version.** זו גרסה נפרדת של הפלאגין: שרת ה-MCP (הכלים) כלול בתוכה דרך `.mcp.json`, ולכן **אין צורך בתוסף `Legal-Connector.mcpb`**. **אל תתקין אותה יחד עם התוסף או עם הפלאגין הרגיל `Legal-Massadit`** (ייווצרו כלים כפולים). הכלים נקראים כאן `$($prefix)legal_read`, `legal_preview`, `legal_apply`, `legal_setup_status`, `legal_list_users`, `legal_setup_apply`; הפקודה היא `/${pname}:legal-setup`. לפי התיעוד, שרת MCP של פלאגין נטען בשיחות שרצות על המחשב (לשונית Code עם סביבה Local, ו-Cowork מקומי), ולא בשיחות ענן. אם הוא לא נטען, ב-Claude Code אפשר לבדוק עם `/mcp`. בכל מקום בהמשך שכתוב "התוסף" או "Legal-Connector" – הכוונה לשרת הפנימי של הפלאגין הזה; סעיפי ההתקנה של ה-`.mcpb` לא רלוונטיים.

"@
foreach ($r in "$plug\README.md", "$stage\legal-massadit-marketplace\README.md") { $c = Get-Content $r -Raw -Encoding UTF8; $c = $c.Replace('# Legal-Massadit – פלאגין לעבודה עם ליגל מתוך Claude', "# Legal-Massadit-MCP – פלאגין לעבודה עם ליגל מתוך Claude`n`n$banner").Replace('/legal-massadit:legal-setup', "/${pname}:legal-setup"); [IO.File]::WriteAllText($r, $c, $utf8) }
# 6) checks: syntax, JSON, forbidden tokens, server layout
$problems = New-Object System.Collections.ArrayList
foreach ($f in Get-ChildItem $plug -Recurse -Filter *.ps1) { $e = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$e); if ($e) { [void]$problems.Add("syntax error in $($f.Name)") } }
foreach ($f in Get-ChildItem $plug -Recurse -Filter *.json) { try { [void](Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { [void]$problems.Add("invalid JSON: $($f.Name)") } }
$deny = @('דרעי', 'איפרגן', 'כהן-בדיקה', 'בדיקתי', 'לקוח בדיקה', 'תיקיות אחסון', 'G:\', 'Users\User', 'TestCaseIds":')
foreach ($f in Get-ChildItem $plug -Recurse -File | Where-Object { $_.Extension -in '.md', '.json', '.ps1', '.html', '.txt' }) { $c = Get-Content $f.FullName -Raw -Encoding UTF8; foreach ($d in $deny) { if ($c.Contains($d)) { [void]$problems.Add("forbidden token '$d' in $($f.Name)") } } }
if (-not (Test-Path "$plug\tools\Setup-MasTmd.ps1")) { [void]$problems.Add('tools missing next to mcp') }
if ($problems.Count) { $problems | ForEach-Object { Write-Host "BUILD FAILED: $_" -ForegroundColor Red }; exit 1 }
# 7) zip: plugin at the zip root, forward-slash entries
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$zip = Join-Path $OutDir "Legal-Massadit-MCP-$Version.zip"; if (Test-Path $zip) { Remove-Item $zip -Force }
$fs = [IO.File]::Open($zip, 'Create'); $za = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create)
$base = (Resolve-Path $plug).Path.TrimEnd('\')
foreach ($f in Get-ChildItem $plug -Recurse -File) { [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($za, $f.FullName, $f.FullName.Substring($base.Length + 1).Replace('\', '/'), [System.IO.Compression.CompressionLevel]::Optimal) }
$za.Dispose(); $fs.Dispose()
$z = [System.IO.Compression.ZipFile]::OpenRead($zip); $names = @($z.Entries | ForEach-Object FullName); $z.Dispose()
if ($names -notcontains '.claude-plugin/plugin.json' -or $names -notcontains '.mcp.json' -or $names -notcontains 'mcp/legal-mcp.ps1') { Write-Host 'BUILD FAILED: zip layout' -ForegroundColor Red; exit 1 }
Remove-Item $stage -Recurse -Force
Write-Host "Variant built: $zip ($([math]::Round((Get-Item $zip).Length / 1KB)) KB)" -ForegroundColor Green
Write-Host "  plugin: $pname v$Version; MCP tools: ${prefix}legal_read ..."