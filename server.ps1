<#
  HQR Metadata Mover - local server. House of Quintanilla-Reese LLC - MIT License
  Wraps the Salesforce CLI (sf) and serves the UI at http://localhost:<port>/ (this PC only).
  Start it from the HQR Metadata Mover shortcut, or:
    powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 [-Port 8770] [-NoBrowser] [-DataDir <folder>] [-IdleMinutes 10] [-Demo]
  It opens in its own Chrome or Edge app window, and stops by itself once no window has been open for -IdleMinutes.
  -Demo always opens the page's demo mode: sample orgs and data, and nothing is sent to Salesforce.
#>
param([int]$Port = 8770, [switch]$NoBrowser, [string]$DataDir = '', [int]$IdleMinutes = 10, [switch]$Demo)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$AppName = 'HQR Metadata Mover'
$Version = '1.1.0'
$Root = $PSScriptRoot
# Packages, templates and the log live in Documents\HQR Metadata Mover, outside the program folder, so they
# survive upgrades and uninstalling. A copy run from a folder that already has packages\ keeps using that folder.
# A different folder picked under Settings is remembered in $ConfigFile and used instead, unless -DataDir says otherwise.
# A copy that keeps its packages in its own folder remembers it there, so it and an installed copy don't redirect each other.
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$ConfigFile = Join-Path (Join-Path $env:LOCALAPPDATA $AppName) 'settings.json'
$OwnConfig = Join-Path $Root 'data-folder.json'
$DataDirFixed = [bool]$DataDir
$MissingDataDir = ''   # the picked folder, when it can't be used (an unplugged drive, say) and the usual one stands in
$MissingWhy = ''
$Stray = $null         # packages saved in the usual folder while the picked one was missing
function Test-CanWrite([string]$Dir) {
  $probe = Join-Path $Dir ('.write-test-' + [guid]::NewGuid().ToString('N'))
  try { [IO.File]::WriteAllText($probe, 'x'); [IO.File]::Delete($probe); $true } catch { $false }
}
function Save-Config($Config) {
  $null = [IO.Directory]::CreateDirectory((Split-Path $ConfigFile))
  [IO.File]::WriteAllText($ConfigFile, (ConvertTo-Json -Compress -InputObject $Config), $Utf8)
}
if (-not $DataDir) {
  $DataDir = Join-Path ([Environment]::GetFolderPath('MyDocuments')) $AppName
  if ((Test-Path (Join-Path $Root 'packages')) -or (Test-Path -LiteralPath $OwnConfig)) { $DataDir = $Root; $ConfigFile = $OwnConfig }
  $usual = $DataDir
  $config = $null
  if (Test-Path -LiteralPath $ConfigFile) { try { $config = [IO.File]::ReadAllText($ConfigFile, $Utf8) | ConvertFrom-Json } catch {} }
  $picked = [string]$config.dataDir
  if ($picked) {
    if (-not (Test-Path -LiteralPath $picked -PathType Container)) { $MissingDataDir = $picked; $MissingWhy = 'missing' }
    elseif (-not (Test-CanWrite $picked)) { $MissingDataDir = $picked; $MissingWhy = 'readonly' }
    else { $DataDir = $picked }
    $since = [string]$config.awaySince
    if ($MissingDataDir -and -not $since) {
      # Remembered, so packages saved in the usual folder from now on aren't forgotten when the picked one is back.
      try { Save-Config @{ dataDir = $picked; awaySince = (Get-Date).ToUniversalTime().Ticks.ToString() } } catch {}
    } elseif (-not $MissingDataDir -and $since -and $picked -ne $usual) {
      $n = @(Get-ChildItem -LiteralPath (Join-Path $usual 'packages') -Directory -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTimeUtc.Ticks -ge [long]$since }).Count
      if ($n) { $Stray = @{ dir = $usual; packages = $n } } else { try { Save-Config @{ dataDir = $picked } } catch {} }
    }
  }
}
function Set-DataPaths([string]$Dir) {
  $script:DataDir = $Dir
  $script:PkgRoot = Join-Path $Dir 'packages'
  $script:WorkDir = Join-Path $Dir '.sf-workspace'
  $script:LogFile = Join-Path $Dir 'server.log'
  $script:RunFile = Join-Path $Dir 'running.json'
}
Set-DataPaths $DataDir
# Random per-run token: the page gets it embedded, so other websites can't call this API.
$Token = [guid]::NewGuid().ToString('N')
$script:Sessions = @{}
$script:Running = $true
$script:StartedAt = Get-Date

$env:SF_AUTOUPDATE_DISABLE = 'true'
$env:SF_USE_PROGRESS_BAR = 'false'
$env:FORCE_COLOR = '0'

function Find-AppBrowser {
  # Chrome or Edge can show a page as its own app window (no tabs, no address bar).
  foreach ($exe in 'chrome.exe', 'msedge.exe') {
    foreach ($hive in 'HKCU:', 'HKLM:') {
      $p = (Get-ItemProperty "$hive\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\$exe" -ErrorAction SilentlyContinue).'(default)'
      if ($p -and (Test-Path $p)) { return $p }
    }
  }
  $null
}
# The private browser profile folder for the app window, created in $Parent. Chrome and Edge build the
# window's taskbar identity from this folder's name and the URL's host (not its port), so the name must
# differ from other apps' localhost windows: older versions used plain "browser-profile", as HQR NetDash
# does, and Windows grouped both apps under one taskbar button. An old folder is renamed so the page's
# saved settings carry over; if its window is still open, it's used this time and renamed next time.
function Get-BrowserProfileDir([string]$Parent) {
  $dir = Join-Path $Parent 'mm-browser-profile'
  $old = Join-Path $Parent 'browser-profile'
  if ((Test-Path $old) -and -not (Test-Path $dir)) {
    try { [IO.Directory]::Move($old, $dir) } catch { return $old }
  }
  [void][IO.Directory]::CreateDirectory($dir)
  $dir
}
function Open-AppWindow([string]$Url) {
  if ($NoBrowser) { return }
  try {
    $b = Find-AppBrowser
    if (-not $b) { Start-Process $Url; return }
    # A private browser profile just for this window: keeps it out of the person's tabs and keeps the
    # browser from stamping their profile picture on the taskbar icon.
    # It sits next to the program, except where the program folder is read-only (the Microsoft Store version).
    try { $profileDir = Get-BrowserProfileDir $Root }
    catch { $profileDir = Get-BrowserProfileDir (Join-Path $env:LOCALAPPDATA $AppName) }
    # Fit the window inside the main screen's usable area (above the taskbar), centered.
    $w = 1400; $h = 940; $x = 40; $y = 20
    try {
      Add-Type -AssemblyName System.Windows.Forms
      $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
      $w = [math]::Min(1400, $wa.Width - 40); $h = [math]::Min(940, $wa.Height - 20)
      $x = $wa.X + [int](($wa.Width - $w) / 2); $y = $wa.Y + [int](($wa.Height - $h) / 2)
    } catch {}
    Start-Process $b -ArgumentList @(
      "--app=$Url", "--window-size=$w,$h", "--window-position=$x,$y", "--user-data-dir=`"$profileDir`"",
      '--no-first-run', '--no-default-browser-check', '--disable-sync')
  } catch { Start-Process $Url }
}
# Brings an open HQR Metadata Mover window to the front. Returns $false when there isn't one.
function Show-ExistingWindow {
  if ($NoBrowser) { return $true }
  try {
    if (-not ('HQR.MMWin' -as [type])) {
      Add-Type -Namespace HQR -Name MMWin -MemberDefinition @'
public delegate bool EnumProc(System.IntPtr h, System.IntPtr l);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, System.IntPtr l);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern int GetWindowText(System.IntPtr h, System.Text.StringBuilder s, int n);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr h);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool ShowWindowAsync(System.IntPtr h, int cmd);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);
public static bool Focus(string title) {
    System.IntPtr found = System.IntPtr.Zero;
    EnumWindows(delegate (System.IntPtr h, System.IntPtr l) {
        if (!IsWindowVisible(h)) return true;
        var sb = new System.Text.StringBuilder(512);
        GetWindowText(h, sb, 512);
        if (sb.ToString() == title) { found = h; return false; }
        return true;
    }, System.IntPtr.Zero);
    if (found == System.IntPtr.Zero) return false;
    ShowWindowAsync(found, 9);   // 9 = SW_RESTORE
    SetForegroundWindow(found);
    return true;
}
'@
    }
    # A demo window's title ends in (Demo), so a demo and the real app never bring up each other's window.
    [HQR.MMWin]::Focus($(if ($Demo) { "$AppName (Demo)" } else { $AppName }))
  } catch { $false }
}

# Already running (e.g. the shortcut was clicked again)? Open that copy instead of starting a second one.
if (Test-Path $RunFile) {
  try {
    $run = [IO.File]::ReadAllText($RunFile) | ConvertFrom-Json
    $r = Invoke-WebRequest "http://localhost:$($run.port)/" -UseBasicParsing -TimeoutSec 3
    if ($r.StatusCode -eq 200 -and $r.Content -match [regex]::Escape($AppName)) {
      if (-not (Show-ExistingWindow)) { Open-AppWindow "http://localhost:$($run.port)/" }
      exit 0
    }
  } catch {}
}

# sf commands run from a minimal project folder so every command works regardless of version.
function Initialize-DataDir {
  $null = New-Item -ItemType Directory -Force -Path $PkgRoot, (Join-Path $WorkDir 'force-app')
  try { (Get-Item $WorkDir -Force).Attributes += 'Hidden' } catch {}
  if (Test-Path $LogFile) { try { Move-Item $LogFile (Join-Path $DataDir 'server-previous.log') -Force } catch {} }
  $projFile = Join-Path $WorkDir 'sfdx-project.json'
  if (-not (Test-Path $projFile)) {
    [IO.File]::WriteAllText($projFile, '{"packageDirectories":[{"path":"force-app","default":true}],"sourceApiVersion":"60.0"}', $Utf8)
  }
}
Initialize-DataDir

# Also written to server.log, since the installed app runs without a console window.
function Write-Log([string]$Msg, [string]$Color = 'Gray') {
  $line = "[{0:HH:mm:ss}] {1}" -f (Get-Date), $Msg
  Write-Host $line -ForegroundColor $Color
  try { [IO.File]::AppendAllText($LogFile, $line + "`r`n", $Utf8) } catch {}
}

function Find-Sf {
  $c = Get-Command sf.cmd -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($c) { return $c.Source }
  $candidates = @(
    "$env:ProgramFiles\sf\bin\sf.cmd",
    "${env:ProgramFiles(x86)}\sf\bin\sf.cmd",
    "$env:LOCALAPPDATA\sf\bin\sf.cmd",
    "$env:APPDATA\npm\sf.cmd"
  )
  foreach ($p in $candidates) { if ($p -and (Test-Path $p)) { return $p } }
  return $null
}
$SfPath = $null   # found by Connect-Sf

# ---------- process + http helpers ----------

function Quote-Arg([string]$a) {
  if ($a -eq '') { return '""' }
  if ($a -match '[\s"&|<>^()%!,;=]') { return '"' + ($a -replace '"', '\"') + '"' }
  return $a
}

function Invoke-Sf([string[]]$SfArgs, [int]$TimeoutSec = 1800) {
  if (-not $SfPath) { throw 'Salesforce CLI (sf) was not found. Install it, then restart Metadata Mover.' }
  $argText = ($SfArgs | ForEach-Object { Quote-Arg $_ }) -join ' '
  Write-Log "sf $argText" 'Cyan'
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  # cmd /s /c "..." keeps the quoting of a .cmd path with spaces intact.
  $psi.FileName = $env:ComSpec
  $psi.Arguments = '/d /s /c "' + '"' + $SfPath + '" ' + $argText + '"'
  $psi.UseShellExecute = $false
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = $Utf8
  $psi.StandardErrorEncoding = $Utf8
  $psi.CreateNoWindow = $true
  $psi.WorkingDirectory = $WorkDir
  $p = [System.Diagnostics.Process]::Start($psi)
  $out = $p.StandardOutput.ReadToEndAsync()
  $err = $p.StandardError.ReadToEndAsync()
  if (-not $p.WaitForExit($TimeoutSec * 1000)) {
    try { $p.Kill() } catch {}
    throw "sf did not finish within $TimeoutSec seconds."
  }
  $p.WaitForExit()
  [pscustomobject]@{ ExitCode = $p.ExitCode; Out = $out.Result; Err = $err.Result }
}

function ConvertFrom-SfJson([string]$Text) {
  $i = $Text.IndexOf('{')
  if ($i -lt 0) { throw "Unexpected output from sf: $Text" }
  $Text.Substring($i) | ConvertFrom-Json
}

function Invoke-Http([string]$Method, [string]$Url, [hashtable]$Headers, [string]$Body, [string]$ContentType) {
  $req = [System.Net.HttpWebRequest]::Create($Url)
  $req.Method = $Method
  $req.Timeout = 300000
  $req.ReadWriteTimeout = 300000
  $req.Accept = '*/*'
  if ($Headers) { foreach ($k in $Headers.Keys) { $req.Headers[$k] = $Headers[$k] } }
  if ($Body) {
    $bytes = $Utf8.GetBytes($Body)
    $req.ContentType = $ContentType
    $s = $req.GetRequestStream(); $s.Write($bytes, 0, $bytes.Length); $s.Close()
  }
  try { $resp = $req.GetResponse() }
  catch {
    $ex = $_.Exception
    while ($ex -and -not ($ex -is [System.Net.WebException])) { $ex = $ex.InnerException }
    if ($ex -and $ex.Response) { $resp = $ex.Response } else { throw }
  }
  $sr = New-Object IO.StreamReader($resp.GetResponseStream(), $Utf8)
  $text = $sr.ReadToEnd(); $sr.Close()
  $status = [int]$resp.StatusCode
  $resp.Close()
  @{ Status = $status; Body = $text }
}

function Get-OrgSession([string]$Org, [switch]$Refresh) {
  if (-not $Refresh -and $script:Sessions.ContainsKey($Org)) { return $script:Sessions[$Org] }
  $r = Invoke-Sf @('org', 'display', '--target-org', $Org, '--json') 120
  $j = ConvertFrom-SfJson $r.Out
  if (-not $j.result -or -not $j.result.instanceUrl) {
    throw ("Could not open a session for {0}: {1}. Try reconnecting the org." -f $Org, $j.message)
  }
  # Newer CLI versions redact the token in 'org display'; 'org auth show-access-token' returns it (and refreshes it first).
  $token = [string]$j.result.accessToken
  $t = Invoke-Sf @('org', 'auth', 'show-access-token', '--target-org', $Org, '--json') 120
  try { $tj = ConvertFrom-SfJson $t.Out; if ($tj.result -and $tj.result.accessToken) { $token = [string]$tj.result.accessToken } } catch {}
  if (-not $token -or $token -notmatch '!') {
    throw "Could not get an access token for $Org. Disconnect the org and connect it again, or update the Salesforce CLI (sf update)."
  }
  $s = @{ Token = $token; Url = ([string]$j.result.instanceUrl).TrimEnd('/'); Username = $j.result.username }
  $script:Sessions[$Org] = $s
  $s
}

# Calls the org's REST or SOAP API, refreshing the session once if it has expired.
function Invoke-OrgApi([string]$Org, [string]$Method, [string]$Path, [string]$Body, [string]$ContentType, [switch]$Soap) {
  $r = $null
  for ($i = 0; $i -lt 2; $i++) {
    $s = Get-OrgSession $Org -Refresh:($i -gt 0)
    if ($Soap) {
      $b = $Body.Replace('{{SESSION}}', [Security.SecurityElement]::Escape($s.Token))
      $h = @{ SOAPAction = '""' }
    } else {
      $b = $Body
      $h = @{ Authorization = "Bearer $($s.Token)" }
    }
    $r = Invoke-Http $Method ($s.Url + $Path) $h $b $ContentType
    if ($r.Status -eq 401 -or $r.Body -match 'INVALID_SESSION_ID') { continue }
    return $r
  }
  $r
}

# REST GET that returns parsed JSON, or throws Salesforce's own error message.
function Get-OrgJson([string]$Org, [string]$Path) {
  $r = Invoke-OrgApi $Org 'GET' $Path
  $j = $null
  try { $j = $r.Body | ConvertFrom-Json } catch {}
  if ($r.Status -ge 400 -or $null -eq $j) {
    $msg = $r.Body
    if ($j) { $msg = (@($j) | ForEach-Object { "$($_.errorCode): $($_.message)" }) -join '; ' }
    throw "Salesforce returned HTTP $($r.Status) for $Org. $msg"
  }
  $j
}

# ---------- input validation ----------

function Assert-Match($Value, [string]$Pattern, [string]$What) {
  $s = [string]$Value
  if ($s -notmatch $Pattern) { throw "Invalid $What" }
  $s
}
function Assert-Org($v) { Assert-Match $v '^[\w.@+\-]{1,150}$' 'org' }
function Assert-PkgName($v) { Assert-Match $v '^[\w\-]{1,80}$' 'package name' }
function Assert-JobId($v) { Assert-Match $v '^0Af[A-Za-z0-9]{12,15}$' 'deployment id' }
function Assert-Version($v) { Assert-Match $v '^\d{2,3}\.0$' 'API version' }

function Get-PackageZip([string]$Name) {
  $dir = Join-Path (Join-Path $PkgRoot $Name) 'retrieved'
  if (-not (Test-Path $dir)) { return $null }
  $zip = Get-ChildItem -Path $dir -Filter *.zip -Recurse | Select-Object -First 1
  if ($zip) { $zip.FullName } else { $null }
}

# A CustomSite's serverIsDown names a static resource (for Experience sites, a generated ..._sf_default_cdn_... copy).
# When the retrieved package doesn't carry it, the deploy fails on the CustomSite and on everything that depends on
# it (Network, branding, menus, site config). Emits the resources a site needs that the package lacks.
function Get-MissingSiteResources([string]$ContentsDir) {
  $files = @(Get-ChildItem -Path $ContentsDir -Recurse -File)
  $have = @($files | Where-Object { $_.Directory.Name -eq 'staticresources' } | ForEach-Object { $_.Name -replace '\.resource(-meta\.xml)?$', '' })
  foreach ($f in @($files | Where-Object { $_.Extension -eq '.site' -and $_.Directory.Name -eq 'sites' })) {
    $m = [regex]::Match([IO.File]::ReadAllText($f.FullName), '<serverIsDown>([^<]+)</serverIsDown>')
    if (-not $m.Success) { continue }
    $res = $m.Groups[1].Value.Trim()
    if ($res -and ($have -notcontains $res)) { @{ site = $f.BaseName; resource = $res } }
  }
}

# For the Choose Tests picker. A class is a test class when it has testMethod or two or more @isTest (the class and at
# least one method). A lone @isTest marks a test helper, such as a data factory, which has no tests to run.
function Test-IsTestClass([string]$Body) {
  ($Body -match '(?i)\btestmethod\b') -or ([regex]::Matches($Body, '(?i)@istest\b').Count -ge 2)
}
# Which of the package's other Apex classes and triggers a test's code mentions (Apex names ignore case).
function Get-TestMentions([string]$Body, [string[]]$Names, [string]$Self) {
  @($Names | Where-Object { $_ -ne $Self -and $Body -match ('(?i)\b' + $_ + '\b') })
}

# Returns what to deploy for a package: its zip, or a fixed-up copy when it has a CustomSite whose site admin or
# guest record owner is a username that doesn't exist in the target (sandbox usernames differ per org). Those are
# mapped to the same user in the target where one exists, otherwise to the target's connected user.
function Get-DeploySource([string]$Name, [string]$Org) {
  $zip = Get-PackageZip $Name
  if (-not $zip) { return $null }
  $out = @{ Path = $zip; Fixes = @() }
  $dir = Join-Path (Join-Path $PkgRoot $Name) 'deploy'
  if (Test-Path $dir) { Remove-Item -Recurse -Force $dir }
  $tmp = "$dir-tmp"
  if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
  Expand-Archive -Path $zip -DestinationPath $tmp -Force
  $sites = @(Get-ChildItem -Path $tmp -Filter *.site -Recurse | Where-Object { $_.Directory.Name -eq 'sites' })
  $rx = '<(siteAdmin|siteGuestRecordDefaultOwner)>([^<]+)</\1>'
  $users = @($sites | ForEach-Object { [regex]::Matches([IO.File]::ReadAllText($_.FullName), $rx) | ForEach-Object { $_.Groups[2].Value } } | Sort-Object -Unique)
  if (-not $users.Count) { Remove-Item -Recurse -Force $tmp; return $out }

  $ver = '60.0'
  try { $m = [IO.File]::ReadAllText((Join-Path (Join-Path $PkgRoot $Name) 'meta.json')) | ConvertFrom-Json; if ($m.apiVersion) { $ver = $m.apiVersion } } catch {}
  $me = (Get-OrgSession $Org).Username
  $oq = [uri]::EscapeDataString('SELECT IsSandbox FROM Organization')
  $isSandbox = [bool]@((Get-OrgJson $Org "/services/data/v$ver/query?q=$oq").records)[0].IsSandbox
  $tgtSuffix = ''
  if ($isSandbox -and $me -match '\.([^.@]+)$') { $tgtSuffix = $Matches[1] }

  # The same person in the target, best first: the username itself, then with the target's sandbox suffix
  # (sandbox usernames are the production username + .<sandbox name>), or without a suffix in production.
  $cands = @{}
  foreach ($u in $users) {
    $base = $u
    if ($u -match '^(.+@.+\..+)\.[^.@]+$') { $base = $Matches[1] }
    $c = @($u)
    if ($tgtSuffix) { $c += @("$base.$tgtSuffix", "$u.$tgtSuffix") } else { $c += $base }
    $cands[$u] = @($c | Select-Object -Unique)
  }
  $all = @($cands.Values | ForEach-Object { $_ } | Sort-Object -Unique)
  $in = ($all | ForEach-Object { "'" + ($_ -replace "'", "\'") + "'" }) -join ','
  $q = [uri]::EscapeDataString("SELECT Username FROM User WHERE IsActive = true AND Username IN ($in)")
  $found = @((Get-OrgJson $Org "/services/data/v$ver/query?q=$q").records | ForEach-Object { $_.Username.ToLower() })
  $map = @{}
  foreach ($u in $users) {
    $hit = @($cands[$u] | Where-Object { $found -contains $_.ToLower() } | Select-Object -First 1)
    if (-not $hit.Count) { $map[$u] = @{ To = $me; Fallback = $true } }
    elseif ($hit[0] -ne $u) { $map[$u] = @{ To = $hit[0]; Fallback = $false } }
  }
  if (-not $map.Count) { Remove-Item -Recurse -Force $tmp; return $out }

  foreach ($f in $sites) {
    $text = [IO.File]::ReadAllText($f.FullName)
    $new = [regex]::Replace($text, $rx, {
      param($mt)
      $field = $mt.Groups[1].Value; $u = $mt.Groups[2].Value
      if (-not $map.ContainsKey($u)) { return $mt.Value }
      $to = $map[$u].To
      $out.Fixes += "CustomSite $($f.BaseName) ${field}: $u -> $to" + $(if ($map[$u].Fallback) { ' (no matching user in the target, so your connected user is used; change it in the site''s Administration > Preferences if needed)' } else { '' })
      "<$field>$to</$field>"
    })
    if ($new -ne $text) { [IO.File]::WriteAllText($f.FullName, $new, $Utf8) }
  }
  $pk = Get-ChildItem -Path $tmp -Filter package.xml -Recurse | Sort-Object { $_.FullName.Length } | Select-Object -First 1
  Move-Item $pk.DirectoryName $dir
  if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
  $out.Path = $dir
  $out
}

function Assert-BackupId($v) { Assert-Match $v '^[\w\-]{1,160}$' 'backup id' }

# Builds the rollback folder from a backup: the target's previous versions, with package.xml limited to what existed,
# plus destructiveChangesPost.xml for components the deploy added. sf zips the folder itself when deploying it.
function New-RollbackDir([string]$BackupDir, [string]$PackageXml, [string]$DestructiveXml) {
  $rb = Join-Path $BackupDir 'rollback'
  $tmp = Join-Path $BackupDir 'rollback-tmp'
  foreach ($p in $rb, $tmp) { if (Test-Path $p) { Remove-Item -Recurse -Force $p } }
  $src = Get-ChildItem -Path (Join-Path $BackupDir 'retrieved') -Filter *.zip -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($src) {
    Expand-Archive -Path $src.FullName -DestinationPath $tmp -Force
    $pk = Get-ChildItem -Path $tmp -Filter package.xml -Recurse | Sort-Object { $_.FullName.Length } | Select-Object -First 1
    if ($pk) { Move-Item $pk.DirectoryName $rb } else { Move-Item $tmp $rb }
    if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
  } else {
    $null = New-Item -ItemType Directory -Force -Path $rb
  }
  [IO.File]::WriteAllText((Join-Path $rb 'package.xml'), $PackageXml, $Utf8)
  if ($DestructiveXml) { [IO.File]::WriteAllText((Join-Path $rb 'destructiveChangesPost.xml'), $DestructiveXml, $Utf8) }
  $rb
}

# When was this sandbox last refreshed? The org a sandbox is copied from (production) keeps a SandboxProcess record
# for every copy, read here through the Tooling API. The copy this login belongs to is matched by the sandbox's org
# id, or by the sandbox's name when the id finds nothing. Returns found = $false and a reason when it can't be read,
# so the page can ask for the date instead.
function Get-SandboxName($Session) {
  # https://acme--uat.sandbox.my.salesforce.com, or a username ending in .uat
  if ([string]$Session.Url -match '^https://[^./]+--([A-Za-z0-9]+)\.') { return $Matches[1] }
  if ([string]$Session.Username -match '\.([A-Za-z0-9]+)$') { return $Matches[1] }
  ''
}
# A Salesforce date as text, whichever PowerShell read the JSON (PowerShell 7 turns them into dates; 5.1 doesn't).
function ConvertTo-IsoText($Value) {
  if ($null -eq $Value) { return '' }
  if ($Value -is [datetime]) { return $Value.ToUniversalTime().ToString('o') }
  [string]$Value
}
function Get-SandboxRefresh([string]$Sandbox, [string]$Parent, [string]$Ver) {
  $s = Get-OrgSession $Sandbox
  $oq = [uri]::EscapeDataString('SELECT Id, IsSandbox FROM Organization')
  $o = @((Get-OrgJson $Sandbox "/services/data/v$Ver/query?q=$oq").records)[0]
  $name = Get-SandboxName $s
  if (-not $o.IsSandbox) { return @{ found = $false; sandboxName = $name; reason = 'The source org is not a sandbox.' } }
  $wheres = @("SandboxOrganization = '$(([string]$o.Id).Substring(0, 15))'")
  if ($name) { $wheres += "SandboxName = '$name'" }
  # ActivatedDate and StartDate are asked for first; an org that doesn't have them gets the shorter list.
  $fieldSets = @('SandboxName, Status, StartDate, EndDate, ActivatedDate, CreatedDate', 'SandboxName, Status, EndDate, CreatedDate')
  $reason = ''
  foreach ($fields in $fieldSets) {
    try {
      for ($i = 0; $i -lt $wheres.Count; $i++) {
        $q = [uri]::EscapeDataString("SELECT $fields FROM SandboxProcess WHERE $($wheres[$i]) ORDER BY CreatedDate DESC")
        $recs = @(@((Get-OrgJson $Parent "/services/data/v$Ver/tooling/query?q=$q").records) |
          Where-Object { $_ -and ([string]$_.Status) -notmatch '^(Del|Discard)' })
        # By name, only a finished copy counts: a newer one still being made isn't the sandbox that's connected.
        if ($i -eq 0) { $r = $recs | Select-Object -First 1 }
        else { $r = $recs | Where-Object { ([string]$_.Status) -match '^Completed$' } | Select-Object -First 1 }
        if (-not $r) { continue }
        $at = ''
        foreach ($f in 'ActivatedDate', 'EndDate', 'StartDate', 'CreatedDate') {
          $v = ConvertTo-IsoText $r.$f
          if ($v) { $at = $v; break }
        }
        if (-not $at) { continue }
        $start = ConvertTo-IsoText $r.StartDate
        if (-not $start) { $start = ConvertTo-IsoText $r.CreatedDate }
        $sbxName = $name
        if ($r.SandboxName) { $sbxName = [string]$r.SandboxName }
        $by = 'name'
        if ($i -eq 0) { $by = 'id' }
        return @{
          found = $true; by = $by; sandboxName = $sbxName; status = [string]$r.Status
          startDate = $start; endDate = (ConvertTo-IsoText $r.EndDate); activatedDate = (ConvertTo-IsoText $r.ActivatedDate); refreshedAt = $at
        }
      }
      return @{ found = $false; sandboxName = $name; reason = "No copy of this sandbox is recorded in $Parent. It may have been copied from a different org." }
    } catch { $reason = $_.Exception.Message }
  }
  @{ found = $false; sandboxName = $name; reason = $reason }
}

function Add-DeployLog([string]$Name, [string]$Line) {
  $f = Join-Path (Join-Path $PkgRoot $Name) 'deploys.jsonl'
  [IO.File]::AppendAllText($f, (($Line -replace "[\r\n]", ' ') + "`n"), $Utf8)
}

# ---------- where packages are saved ----------

function Get-PackageCount([string]$Dir) {
  $p = Join-Path $Dir 'packages'
  if (-not (Test-Path -LiteralPath $p)) { return 0 }
  @(Get-ChildItem -LiteralPath $p -Directory -Force).Count
}
$MovingName = '.packages-moving'   # what a copy is called until all of it has arrived
# The folder to really use for a picked one. A folder that's new, empty, or already this app's is used as it is;
# anything else (Documents, a whole drive) gets an "HQR Metadata Mover" folder inside it, so files don't get mixed up.
function Resolve-NewDataDir([string]$Picked) {
  $p = $Picked.Trim().Trim('"').Trim()
  if ($p -notmatch '^([A-Za-z]:\\|\\\\[^\\]+\\[^\\]+)') { throw 'Enter the full path of a folder, such as D:\Salesforce.' }
  if ($p.Substring(2) -match '[\[\]*?<>|":`]') { throw 'That folder path has a character that can''t be used here: [ ] * ? < > | : or a quote.' }
  $p = [IO.Path]::GetFullPath($p).TrimEnd('\')
  if ($p -match '^[A-Za-z]:$') { $p += '\' }
  if (Test-Path -LiteralPath $p -PathType Leaf) { throw 'That''s a file, not a folder.' }
  if (Test-Path -LiteralPath $p) {
    $ours = (Split-Path $p -Leaf) -eq $AppName -or
      ((Test-Path -LiteralPath (Join-Path $p 'packages')) -and (Test-Path -LiteralPath (Join-Path $p '.sf-workspace'))) -or
      (Test-Path -LiteralPath (Join-Path $p $MovingName))
    if (-not $ours -and @(Get-ChildItem -LiteralPath $p -Force | Select-Object -First 1).Count) { $p = Join-Path $p $AppName }
  }
  $old = [IO.Path]::GetFullPath($DataDir).TrimEnd('\')
  if ($p -eq $old -and $MissingDataDir) { return $p }   # keep the stand-in folder for good
  if ($p -eq $old) { throw 'Your packages are already saved in that folder.' }
  if ($p.StartsWith($old + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'That folder is inside the current one. Pick a folder somewhere else.' }
  $p
}
function Copy-Tree([string]$From, [string]$To) {
  # robocopy keeps the dates and copes with long paths. Exit codes below 8 are fine; the second pass only lists what's
  # still different, so finding nothing left to copy shows that every file arrived.
  $opts = '/E', '/COPY:DAT', '/DCOPY:T', '/FFT', '/XJ', '/R:1', '/W:1', '/NP', '/NFL', '/NDL', '/NJH', '/NJS'
  $null = & robocopy.exe $From $To @opts
  if ($LASTEXITCODE -ge 8) { throw 'Some files couldn''t be copied. Check that the new folder has enough free space.' }
  $null = & robocopy.exe $From $To @opts /L
  if ($LASTEXITCODE -ge 8 -or ($LASTEXITCODE -band 5)) { throw 'The copy didn''t match the original.' }
}
# Switches to another data folder, optionally moving the packages, rollback points and templates there first. Nothing
# in the old folder is removed until all of it is in the new one and the new location is saved. If anything fails
# before that, what was put in the new folder is taken out again and the old folder stays in use.
# Returns $true when some of the old files couldn't be removed afterwards.
function Move-DataDir([string]$New, [bool]$Move) {
  $old = $DataDir
  $oldPk = $PkgRoot
  $newPk = Join-Path $New 'packages'
  $moving = Join-Path $New $MovingName
  $files = 'templates.json', 'templates.json.bak'
  if ($Move) {
    if ((Get-PackageCount $New) -or (Test-Path -LiteralPath (Join-Path $New 'templates.json'))) {
      throw "$New already has packages or templates in it. Pick a different folder, or choose to use what's there."
    }
    $longest = (Get-ChildItem -LiteralPath $oldPk -Recurse -Force -File | ForEach-Object { $_.FullName.Length } | Measure-Object -Maximum).Maximum
    if ($New.Length -gt $old.Length -and $longest + $New.Length - $old.Length -ge 259) {
      throw 'That folder''s path is too long for some of the files in your packages. Pick one with a shorter path, such as D:\Salesforce.'
    }
  }
  $made = -not (Test-Path -LiteralPath $New)
  $renamed = $false; $copied = $false
  try {
    try { $null = [IO.Directory]::CreateDirectory($New) } catch {}
    if (-not (Test-CanWrite $New)) { throw "HQR Metadata Mover can't save files in $New. Pick a different folder." }
    if ($Move) {
      if (Test-Path -LiteralPath $newPk) { [IO.Directory]::Delete($newPk) }   # empty: checked above
      # On the same drive the whole folder can simply be renamed, unless something has a file in it open.
      if ([IO.Path]::GetPathRoot($old) -eq [IO.Path]::GetPathRoot($New)) {
        try { [IO.Directory]::Move($oldPk, $newPk); $renamed = $true } catch {}
      }
      if (-not $renamed) {
        # Copied under another name first, so a copy cut short by a shutdown never looks like the real thing.
        $copied = $true
        if (Test-Path -LiteralPath $moving) { Remove-Item -LiteralPath $moving -Recurse -Force }
        Copy-Tree $oldPk $moving
        $lost = @(Get-ChildItem -LiteralPath $oldPk -Directory -Force | Where-Object { -not (Test-Path -LiteralPath (Join-Path $moving $_.Name)) } | ForEach-Object { $_.Name })
        if ($lost.Count) { throw "These packages are links to other folders and can't be moved: $($lost -join ', ')." }
        [IO.Directory]::Move($moving, $newPk)
      }
      foreach ($f in $files) {
        $src = Join-Path $old $f
        if (Test-Path -LiteralPath $src) { [IO.File]::Copy($src, (Join-Path $New $f), $true) }
      }
    }
    Save-Config @{ dataDir = $New }
  } catch {
    $why = $_.Exception.Message
    if ($renamed) { try { [IO.Directory]::Move($newPk, $oldPk) } catch { throw "$why Your packages are now in $newPk; move that folder back to $old." } }
    if ($Move) {
      if ($copied) { foreach ($p in $newPk, $moving) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue } } }
      if ($renamed -or $copied) { foreach ($f in $files) { Remove-Item -LiteralPath (Join-Path $New $f) -Force -ErrorAction SilentlyContinue } }
    }
    if ($made) { try { [IO.Directory]::Delete($New) } catch {} }
    throw "Your packages are still in $old. $why"
  }

  # From here the new folder is the one in use, whatever happens to the leftovers.
  $oldRun = $RunFile; $oldWork = $WorkDir
  Write-Log "Packages are now saved in $New"
  Set-DataPaths $New
  $script:MissingDataDir = ''
  $script:Stray = $null
  try {
    Initialize-DataDir
    [IO.File]::WriteAllText($RunFile, (ConvertTo-Json -Compress -InputObject @{ pid = $PID; port = $Port }), $Utf8)
  } catch { Write-Log "Setting up ${New}: $($_.Exception.Message)" 'Yellow' }
  Remove-Item -LiteralPath $oldRun -Force -ErrorAction SilentlyContinue
  $left = $false
  if ($Move) {
    $gone = @($oldPk, $oldWork) + @($files + 'server.log', 'server-previous.log' | ForEach-Object { Join-Path $old $_ })
    foreach ($p in $gone) {
      if (Test-Path -LiteralPath $p) { try { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction Stop } catch { $left = $true; Write-Log "Could not remove ${p}: $($_.Exception.Message)" 'Yellow' } }
    }
    try { [IO.Directory]::Delete($old) } catch {}   # only when it's empty
  }
  $left
}
function Show-FolderPicker {
  if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { throw 'The folder picker isn''t available. Type the folder''s path instead.' }
  Add-Type -AssemblyName System.Windows.Forms
  # An invisible window that stays on top owns the picker, so it opens in front of the app window.
  $owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false; FormBorderStyle = 'None'; Opacity = 0; StartPosition = 'CenterScreen'; Width = 1; Height = 1 }
  $dlg = New-Object System.Windows.Forms.FolderBrowserDialog -Property @{ Description = 'Where should HQR Metadata Mover save your packages?'; ShowNewFolderButton = $true; SelectedPath = $DataDir }
  try {
    $owner.Show(); $owner.Activate()
    if ($dlg.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { return $dlg.SelectedPath }
    return ''
  } finally { $dlg.Dispose(); $owner.Close(); $owner.Dispose() }
}

# ---------- responses ----------

function Send-Response($Ctx, [int]$Code, [string]$Type, [string]$Text) {
  $bytes = $Utf8.GetBytes($Text)
  $Ctx.Response.StatusCode = $Code
  $Ctx.Response.ContentType = "$Type; charset=utf-8"
  $Ctx.Response.Headers['Cache-Control'] = 'no-store'
  $Ctx.Response.ContentLength64 = $bytes.Length
  # A HEAD request (a tool checking the server is up) gets the headers only: writing a body to it throws.
  if ($Ctx.Request.HttpMethod -ne 'HEAD') { $Ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length) }
  $Ctx.Response.OutputStream.Close()
}
function Send-Json($Ctx, $Obj, [int]$Code = 200) {
  Send-Response $Ctx $Code 'application/json' (ConvertTo-Json -InputObject $Obj -Depth 8 -Compress)
}

# ---------- routes ----------

# How long since any open window was last used, in milliseconds (leaving one out, if asked). Windows check in every
# 30 seconds, or every minute in the background; one not heard from for 3 minutes is closed.
$script:Windows = @{}
function Get-IdleMs([string]$Except) {
  $now = Get-Date; $least = 1e12
  foreach ($k in @($script:Windows.Keys)) {
    $w = $script:Windows[$k]
    if (($now - $w.seen).TotalMinutes -gt 3) { $script:Windows.Remove($k); continue }
    if ($k -ne $Except) { $least = [math]::Min($least, ($now - $w.used).TotalMilliseconds) }
  }
  [math]::Max([double]0, [math]::Round($least))
}

function Handle-Request($Ctx) {
  $req = $Ctx.Request
  $path = $req.Url.AbsolutePath
  $hostHeader = [string]$req.Headers['Host']
  if ($hostHeader -ne "localhost:$Port" -and $hostHeader -ne "127.0.0.1:$Port") {
    Send-Response $Ctx 403 'text/plain' 'Forbidden'; return
  }
  if ($path -eq '/' -or $path -eq '/index.html') {
    # -Demo: send the page to its demo mode, where it answers every API call itself.
    if ($Demo -and $req.Url.Query -notmatch '(^\?|&)demo(=|&|$)') {
      $Ctx.Response.Headers['Cache-Control'] = 'no-store'
      $Ctx.Response.Redirect('/?demo'); $Ctx.Response.Close(); return
    }
    $html =[IO.File]::ReadAllText((Join-Path $Root 'index.html'), $Utf8).Replace('{{TOKEN}}', $Token)
    Send-Response $Ctx 200 'text/html' $html; return
  }
  if (-not $path.StartsWith('/api/')) { Send-Response $Ctx 404 'text/plain' 'Not found'; return }
  if ($req.Headers['X-Token'] -ne $Token) { Send-Json $Ctx @{ error = 'Forbidden' } 403; return }

  $b = $null
  if ($req.HasEntityBody) {
    $sr = New-Object IO.StreamReader($req.InputStream, $Utf8)
    $text = $sr.ReadToEnd(); $sr.Close()
    if ($text) { $b = $text | ConvertFrom-Json }
  }

  switch ($path) {
    '/api/health' {
      # 'stale' tells the page that server.ps1 changed after this server started, so it needs a restart.
      $stale = (Get-Item (Join-Path $Root 'server.ps1')).LastWriteTime -gt $script:StartedAt
      # 'store' is true when this copy was installed from the Microsoft Store (Store apps live under WindowsApps).
      $store = $Root -like '*\WindowsApps\*'
      # Not there at the start? Look again, so installing the Salesforce CLI doesn't need a restart.
      if (-not $SfPath) { Connect-Sf }
      Send-Json $Ctx @{
        sf = [bool]$SfPath; sfPath = $SfPath; sfVersion = $script:SfVersion; packagesDir = $PkgRoot; dataDir = $DataDir; version = $Version; stale = $stale; store = $store
        dataDirFixed = $DataDirFixed; missingDataDir = $MissingDataDir; missingWhy = $MissingWhy; stray = $Stray; pickFolder = $true
      }
      return
    }
    '/api/orgs' {
      $r = Invoke-Sf @('org', 'list', '--json') 120
      Send-Json $Ctx @{ raw = $r.Out; err = $r.Err }
      return
    }
    '/api/login' {
      $alias = Assert-Match $b.alias '^[\w.\-]{1,60}$' 'alias'
      $url = Assert-Match $b.instanceUrl '^https://[\w.\-]+(:\d+)?/?$' 'login URL'
      $r = Invoke-Sf @('org', 'login', 'web', '--alias', $alias, '--instance-url', $url, '--json') 600
      Send-Json $Ctx @{ raw = $r.Out; err = $r.Err }
      return
    }
    '/api/alias' {
      # Renames a connected org's alias in the Salesforce CLI (an empty alias just removes the old one).
      $org = Assert-Org $b.org
      $alias = [string]$b.alias
      if ($alias) { $alias = Assert-Match $alias '^[\w.\-]{1,60}$' 'alias' }
      $old = [string]$b.old
      if ($old) { $old = Assert-Match $old '^[\w.\-]{1,60}$' 'alias' }
      $r = $null
      if ($alias) { $r = Invoke-Sf @('alias', 'set', "$alias=$org", '--json') 120 }
      if ($old -and $old -ne $alias) { $u = Invoke-Sf @('alias', 'unset', $old, '--json') 120; if (-not $r) { $r = $u } }
      Send-Json $Ctx @{ raw = $r.Out; err = $r.Err }
      return
    }
    '/api/logout' {
      $org = Assert-Org $b.org
      $r = Invoke-Sf @('org', 'logout', '--target-org', $org, '--no-prompt', '--json') 120
      $script:Sessions.Remove($org)
      Send-Json $Ctx @{ raw = $r.Out; err = $r.Err }
      return
    }
    '/api/orginfo' {
      $org = Assert-Org $b.org
      $s = Get-OrgSession $org -Refresh
      $versions = Get-OrgJson $org '/services/data/'
      $max = ($versions | ForEach-Object { [double]::Parse($_.version, [Globalization.CultureInfo]::InvariantCulture) } | Measure-Object -Maximum).Maximum
      $ver = $max.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture)
      $q = [uri]::EscapeDataString('SELECT Name, IsSandbox, OrganizationType FROM Organization')
      $o = @((Get-OrgJson $org "/services/data/v$ver/query?q=$q").records)[0]
      $uq = [uri]::EscapeDataString("SELECT Name FROM User WHERE Username = '" + ($s.Username -replace "'", "\'") + "'")
      $u = @((Get-OrgJson $org "/services/data/v$ver/query?q=$uq").records)
      Send-Json $Ctx @{
        org = $org; apiVersion = $ver; instanceUrl = $s.Url; username = $s.Username
        name = $o.Name; isSandbox = [bool]$o.IsSandbox; orgType = $o.OrganizationType
        userFullName = $(if ($u) { $u[0].Name } else { '' })
      }
      return
    }
    '/api/sandboxinfo' {
      $sandbox = Assert-Org $b.sandbox
      $parent = Assert-Org $b.parent
      $ver = Assert-Version $b.apiVersion
      Send-Json $Ctx (Get-SandboxRefresh $sandbox $parent $ver)
      return
    }
    '/api/listmetadata' {
      $org = Assert-Org $b.org
      $ver = Assert-Version $b.apiVersion
      $qs = foreach ($q in $b.queries) {
        $t = Assert-Match $q.type '^[A-Za-z][A-Za-z0-9]{1,79}$' 'metadata type'
        $folder = ''
        if ($q.folder) { $folder = '<met:folder>' + [Security.SecurityElement]::Escape([string]$q.folder) + '</met:folder>' }
        "<met:queries>$folder<met:type>$t</met:type></met:queries>"
      }
      $envelope = '<?xml version="1.0" encoding="UTF-8"?>' +
        '<soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/" xmlns:met="http://soap.sforce.com/2006/04/metadata">' +
        '<soapenv:Header><met:SessionHeader><met:sessionId>{{SESSION}}</met:sessionId></met:SessionHeader></soapenv:Header>' +
        '<soapenv:Body><met:listMetadata>' + ($qs -join '') + "<met:asOfVersion>$ver</met:asOfVersion></met:listMetadata></soapenv:Body></soapenv:Envelope>"
      $r = Invoke-OrgApi $org 'POST' "/services/Soap/m/$ver" $envelope 'text/xml; charset=utf-8' -Soap
      Send-Response $Ctx 200 'text/xml' $r.Body
      return
    }
    '/api/retrieve' {
      $org = Assert-Org $b.org
      $name = Assert-PkgName $b.name
      $dir = Join-Path $PkgRoot $name
      foreach ($sub in 'retrieved', 'contents') {
        $p = Join-Path $dir $sub
        if (Test-Path $p) { Remove-Item -Recurse -Force $p }
      }
      $null = New-Item -ItemType Directory -Force -Path $dir
      $manifest = Join-Path $dir 'package.xml'
      [IO.File]::WriteAllText($manifest, [string]$b.packageXml, $Utf8)
      $meta = @{
        name = $name; sourceOrg = $org; sourceLabel = [string]$b.sourceLabel; apiVersion = [string]$b.apiVersion
        components = [int]$b.count; note = [string]$b.note; created = (Get-Date).ToString('o')
      }
      [IO.File]::WriteAllText((Join-Path $dir 'meta.json'), (ConvertTo-Json -InputObject $meta -Compress), $Utf8)
      $r = Invoke-Sf @('project', 'retrieve', 'start', '--manifest', $manifest, '--target-metadata-dir', (Join-Path $dir 'retrieved'),
        '--zip-file-name', 'unpackaged.zip', '--target-org', $org, '--wait', '60', '--json') 3900
      $zip = Get-PackageZip $name
      $missingRes = @()
      if ($zip) {
        try { Expand-Archive -Path $zip -DestinationPath (Join-Path $dir 'contents') -Force } catch { Write-Log "Could not unzip for browsing: $($_.Exception.Message)" 'Yellow' }
        try { $missingRes = @(Get-MissingSiteResources (Join-Path $dir 'contents')) } catch { Write-Log "Could not check the site's static resources: $($_.Exception.Message)" 'Yellow' }
      }
      Send-Json $Ctx @{ ok = [bool]$zip; zip = $zip; dir = $dir; raw = $r.Out; err = $r.Err; missingResources = $missingRes }
      return
    }
    '/api/tests' {
      # The org's own test classes (managed-package tests can't be picked for RunSpecifiedTests), plus the package's
      # test classes, which may not be in the org yet. Only names and mentions go back to the page, not the code.
      $org = Assert-Org $b.org
      $ver = Assert-Version $b.apiVersion
      $names = @(@($b.names) | Where-Object { $_ } | Select-Object -First 500 | ForEach-Object { Assert-Match $_ '^\w{1,80}$' 'class name' })
      $tests = @{}
      $scanned = 0
      $q = [uri]::EscapeDataString("SELECT Name, Body FROM ApexClass WHERE NamespacePrefix = null AND Status = 'Active' ORDER BY Name")
      $next = "/services/data/v$ver/query?q=$q"
      while ($next) {
        $j = Get-OrgJson $org $next
        foreach ($c in @($j.records)) {
          $scanned++
          if (Test-IsTestClass $c.Body) {
            $tests[$c.Name.ToLower()] = @{ name = $c.Name; inOrg = $true; inPackage = $false; mentions = @(Get-TestMentions $c.Body $names $c.Name) }
          }
        }
        $next = if ($j.done) { $null } else { $j.nextRecordsUrl }
      }
      if ($b.pkg) {
        $dir = Join-Path (Join-Path $PkgRoot (Assert-PkgName $b.pkg)) 'contents'
        if (Test-Path $dir) {
          foreach ($f in @(Get-ChildItem -Path $dir -Recurse -File | Where-Object { $_.Extension -eq '.cls' -and $_.Directory.Name -eq 'classes' })) {
            $body = [IO.File]::ReadAllText($f.FullName, $Utf8)
            if (-not (Test-IsTestClass $body)) { continue }
            $k = $f.BaseName.ToLower()
            $tests[$k] = @{ name = $f.BaseName; inOrg = $tests.ContainsKey($k); inPackage = $true; mentions = @(Get-TestMentions $body $names $f.BaseName) }
          }
        }
      }
      Send-Json $Ctx @{ tests = @($tests.Values | Sort-Object { $_.name }); scanned = $scanned }
      return
    }
    '/api/deploy' {
      $org = Assert-Org $b.target
      $name = Assert-PkgName $b.pkg
      $mode = Assert-Match $b.mode '^(validate|deploy|quick|rollback)$' 'mode'
      $level = Assert-Match $b.testLevel '^(NoTestRun|RunSpecifiedTests|RunLocalTests|RunAllTestsInOrg)$' 'test level'
      $testArgs = @('--test-level', $level)
      if ($level -eq 'RunSpecifiedTests') {
        $tests = @($b.tests | Where-Object { $_ })
        if (-not $tests.Count) { throw 'List at least one test class for RunSpecifiedTests.' }
        foreach ($t in $tests) { $testArgs += @('--tests', (Assert-Match $t '^[\w.]{1,255}$' 'test name')) }
      }
      $backupId = ''
      if ($b.backupId) { $backupId = Assert-BackupId $b.backupId }
      $fixes = @()
      if ($mode -eq 'quick') {
        $a = @('project', 'deploy', 'quick', '--job-id', (Assert-JobId $b.jobId))
      } elseif ($mode -eq 'rollback') {
        $rb = Join-Path $PkgRoot "$name\backups\$backupId\rollback"
        if (-not $backupId -or -not (Test-Path (Join-Path $rb 'package.xml'))) { throw 'That rollback point has no rollback package.' }
        $a = @('project', 'deploy', 'start', '--metadata-dir', $rb) + $testArgs
      } else {
        $src = Get-DeploySource $name $org
        if (-not $src) { throw "Package '$name' has no retrieved zip. Build it first." }
        $zip = $src.Path
        $fixes = @($src.Fixes)
        foreach ($f in $fixes) { Write-Log $f 'Yellow' }
        if ($mode -eq 'deploy') { $a = @('project', 'deploy', 'start', '--metadata-dir', $zip) + $testArgs }
        elseif ($level -eq 'NoTestRun') { $a = @('project', 'deploy', 'start', '--dry-run', '--metadata-dir', $zip) + $testArgs }
        else { $a = @('project', 'deploy', 'validate', '--metadata-dir', $zip) + $testArgs }
      }
      $r = Invoke-Sf ($a + @('--target-org', $org, '--async', '--json')) 600
      $id = ''
      try { $id = (ConvertFrom-SfJson $r.Out).result.id } catch {}
      Add-DeployLog $name (ConvertTo-Json -Compress -InputObject @{ time = (Get-Date).ToString('o'); event = 'start'; mode = $mode; target = $org; testLevel = $level; jobId = $id; backupId = $backupId })
      Send-Json $Ctx @{ raw = $r.Out; err = $r.Err; fixes = $fixes }
      return
    }
    '/api/backup' {
      # Retrieves the package's components from the target as they are now, before a deploy changes them.
      $org = Assert-Org $b.target
      $name = Assert-PkgName $b.pkg
      $manifest = Join-Path (Join-Path $PkgRoot $name) 'package.xml'
      if (-not (Test-Path $manifest)) { throw "Package '$name' has no package.xml." }
      $id = ($org -replace '[^\w\-]', '_') + '-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
      $bdir = Join-Path $PkgRoot "$name\backups\$id"
      $null = New-Item -ItemType Directory -Force -Path $bdir
      $r = Invoke-Sf @('project', 'retrieve', 'start', '--manifest', $manifest, '--target-metadata-dir', (Join-Path $bdir 'retrieved'),
        '--zip-file-name', 'backup.zip', '--target-org', $org, '--wait', '60', '--json') 3900
      Send-Json $Ctx @{ id = $id; raw = $r.Out; err = $r.Err }
      return
    }
    '/api/rollback/prepare' {
      $name = Assert-PkgName $b.pkg
      $id = Assert-BackupId $b.id
      $bdir = Join-Path $PkgRoot "$name\backups\$id"
      if (-not (Test-Path $bdir)) { throw "Backup $id not found." }
      $null = ([string]$b.meta) | ConvertFrom-Json
      $rb = New-RollbackDir $bdir ([string]$b.packageXml) ([string]$b.destructiveXml)
      [IO.File]::WriteAllText((Join-Path $bdir 'backup.json'), [string]$b.meta, $Utf8)
      Send-Json $Ctx @{ ok = $true; dir = $rb }
      return
    }
    '/api/report' {
      $org = Assert-Org $b.target
      $id = Assert-JobId $b.jobId
      $r = Invoke-Sf @('project', 'deploy', 'report', '--job-id', $id, '--target-org', $org, '--json') 300
      Send-Json $Ctx @{ raw = $r.Out; err = $r.Err }
      return
    }
    '/api/cancel' {
      $org = Assert-Org $b.target
      $id = Assert-JobId $b.jobId
      $r = Invoke-Sf @('project', 'deploy', 'cancel', '--job-id', $id, '--target-org', $org, '--async', '--json') 300
      Send-Json $Ctx @{ raw = $r.Out; err = $r.Err }
      return
    }
    '/api/logdeploy' {
      $name = Assert-PkgName $b.pkg
      if (Test-Path (Join-Path $PkgRoot $name)) { Add-DeployLog $name ([string]$b.line) }
      Send-Json $Ctx @{ ok = $true }
      return
    }
    '/api/packages' {
      $list = @(Get-ChildItem -Path $PkgRoot -Directory | Sort-Object CreationTime -Descending | ForEach-Object {
        $d = $_.FullName
        $read = { param($f) $p = Join-Path $d $f; if (Test-Path $p) { [IO.File]::ReadAllText($p, $Utf8) } else { '' } }
        $backups = @(Get-ChildItem -Path (Join-Path $d 'backups') -Directory -ErrorAction SilentlyContinue |
          Where-Object { (Test-Path (Join-Path $_.FullName 'backup.json')) -and (Test-Path (Join-Path $_.FullName 'rollback\package.xml')) } |
          ForEach-Object { [IO.File]::ReadAllText((Join-Path $_.FullName 'backup.json'), $Utf8) })
        @{ name = $_.Name; meta = (& $read 'meta.json'); packageXml = (& $read 'package.xml'); deploys = (& $read 'deploys.jsonl'); hasZip = [bool](Get-PackageZip $_.Name); backups = $backups; archived = (Test-Path (Join-Path $d 'archived.flag')) }
      })
      Send-Json $Ctx @{ packages = $list }
      return
    }
    '/api/templates' {
      $f = Join-Path $DataDir 'templates.json'
      if ($b -and $null -ne $b.json) {
        $text = [string]$b.json
        $null = $text | ConvertFrom-Json  # refuse to save anything that isn't valid JSON
        if (Test-Path $f) { Copy-Item $f "$f.bak" -Force }
        [IO.File]::WriteAllText($f, $text, $Utf8)
      }
      $raw = '[]'
      if (Test-Path $f) { $raw = [IO.File]::ReadAllText($f, $Utf8) }
      Send-Json $Ctx @{ raw = $raw }
      return
    }
    '/api/package/archive' {
      $name = Assert-PkgName $b.pkg
      $dir = Join-Path $PkgRoot $name
      if (-not (Test-Path $dir)) { throw "Package '$name' not found." }
      $flag = Join-Path $dir 'archived.flag'
      if ($b.archived) { [IO.File]::WriteAllText($flag, (Get-Date).ToString('o'), $Utf8) }
      elseif (Test-Path $flag) { Remove-Item $flag -Force }
      Send-Json $Ctx @{ ok = $true }
      return
    }
    '/api/package/delete' {
      $name = Assert-PkgName $b.pkg
      $dir = Join-Path $PkgRoot $name
      if (-not (Test-Path $dir)) { throw "Package '$name' not found." }
      Remove-Item -Recurse -Force $dir
      Write-Log "Deleted package $name"
      Send-Json $Ctx @{ ok = $true }
      return
    }
    '/api/open' {
      $dir = $DataDir
      if ($b.pkg) { $dir = Join-Path $PkgRoot (Assert-PkgName $b.pkg) }
      if ($b.stray -and $Stray) { $dir = Join-Path $Stray.dir 'packages' }
      if (-not (Test-Path $dir)) { $dir = $PkgRoot }
      Start-Process explorer.exe $dir
      Send-Json $Ctx @{ ok = $true }
      return
    }
    '/api/pickfolder' {
      Send-Json $Ctx @{ path = [string](Show-FolderPicker) }
      return
    }
    '/api/datadir' {
      # check: what would happen, for the page to confirm. Otherwise switches to the folder, moving the packages if asked.
      if ($DataDirFixed) { throw 'This copy was started with a set folder (-DataDir), so it can''t be changed here.' }
      if ($b.strayDone) {
        if ($Stray) { Save-Config @{ dataDir = $DataDir }; $script:Stray = $null }
        Send-Json $Ctx @{ ok = $true }; return
      }
      $new = Resolve-NewDataDir ([string]$b.path)
      if ($new -eq [IO.Path]::GetFullPath($DataDir).TrimEnd('\')) {
        if (-not $b.check) { Save-Config @{ dataDir = $DataDir }; $script:MissingDataDir = '' }
        Send-Json $Ctx @{ ok = $true; same = $true; dir = $DataDir }; return
      }
      if ($b.check) {
        $there = (Get-PackageCount $new)
        Send-Json $Ctx @{ dir = $new; current = $DataDir; packages = (Get-PackageCount $DataDir); there = $there; taken = ([bool]$there -or (Test-Path -LiteralPath (Join-Path $new 'templates.json'))) }
        return
      }
      $left = Move-DataDir $new ([bool]$b.move)
      Send-Json $Ctx @{ ok = $true; dir = $DataDir; leftovers = [bool]$left }
      return
    }
    '/api/ping' {
      # Each open window says how long it's been unused, and hears how long the app has been, counting all of them.
      if ($b.gone) { $script:Windows.Remove([string]$b.id) }
      elseif ($b.id) { $script:Windows[[string]$b.id] = @{ seen = Get-Date; used = (Get-Date).AddMilliseconds(-[double]$b.idle) } }
      Send-Json $Ctx @{ ok = $true; idle = (Get-IdleMs '') }
      return
    }
    '/api/openurl' {
      # Links open in the person's normal browser, where they're signed in to Salesforce, not in the app window.
      $u = Assert-Match $b.url '^(https?://|mailto:)[^\s"]{1,4000}$' 'link'
      Start-Process $u
      Send-Json $Ctx @{ ok = $true }
      return
    }
    '/api/openstore' {
      # Opens this app's page in the Microsoft Store app, which shows Update when a newer version is out.
      Start-Process 'ms-windows-store://pdp/?ProductId=9NWW2QK6GMG1'
      Send-Json $Ctx @{ ok = $true }
      return
    }
    '/api/shutdown' {
      # idleLimit: a window that hasn't been used for that long asks to stop. Not if another one has been.
      if ($b.idleLimit) {
        $idle = Get-IdleMs ([string]$b.id)
        if ($idle -lt [double]$b.idleLimit) { Send-Json $Ctx @{ ok = $false; idle = $idle }; return }
      }
      Send-Json $Ctx @{ ok = $true }
      $script:Running = $false
      return
    }
    default { Send-Json $Ctx @{ error = "Unknown endpoint $path" } 404 }
  }
}

# ---------- start ----------

$script:SfVersion = ''
function Connect-Sf {
  $script:SfPath = Find-Sf
  if (-not $SfPath) { return }
  try { $script:SfVersion = ((Invoke-Sf @('--version') 120).Out).Trim() } catch {}
  Write-Log "Salesforce CLI: $($script:SfVersion)" 'Green'
}
Connect-Sf
if (-not $SfPath) {
  Write-Log 'Salesforce CLI (sf) not found. Install it from https://developer.salesforce.com/tools/salesforcecli' 'Yellow'
}

$listener = $null
for ($p = $Port; $p -lt $Port + 10; $p++) {
  $l = New-Object System.Net.HttpListener
  $l.Prefixes.Add("http://localhost:$p/")
  try { $l.Start(); $listener = $l; $Port = $p; break } catch { $l.Close() }
}
if (-not $listener) {
  $msg = "Could not open a local port between $Port and $($Port + 9)."
  Write-Log $msg 'Red'
  Add-Type -AssemblyName PresentationFramework
  [void][System.Windows.MessageBox]::Show("$AppName couldn't start.`n`n$msg`n`nDetails: $LogFile", $AppName)
  exit 1
}

$url = "http://localhost:$Port/"
[IO.File]::WriteAllText($RunFile, (ConvertTo-Json -Compress -InputObject @{ pid = $PID; port = $Port }), $Utf8)
Write-Log "$AppName $Version is running at $url  (Ctrl+C or the Stop Server button to quit)" 'Green'
Write-Log "Packages are saved in $PkgRoot"
if ($MissingDataDir) { Write-Log "The folder picked under Settings can't be found: $MissingDataDir" 'Yellow' }
Open-AppWindow $url

# The page checks in every minute. When nothing has called for this long (its window was closed), the server
# stops on its own instead of lingering in the background. Deployments already started carry on in Salesforce.
$IdleLimit = [TimeSpan]::FromMinutes($IdleMinutes)
$script:LastSeen = Get-Date
$tick = Get-Date
try {
  while ($script:Running) {
    $task = $listener.GetContextAsync()
    while (-not $task.AsyncWaitHandle.WaitOne(250)) {
      # A long gap between checks means the PC was asleep: give the window time to check in again after waking.
      if ((Get-Date) - $tick -gt [TimeSpan]::FromMinutes(1)) { $script:LastSeen = Get-Date }
      $tick = Get-Date
      if ((Get-Date) - $script:LastSeen -gt $IdleLimit) { Write-Log "No window open for $IdleMinutes min; stopping."; $script:Running = $false; break }
    }
    if (-not $script:Running) { break }
    $ctx = $task.Result
    try { Handle-Request $ctx }
    catch {
      Write-Log "Error: $($_.Exception.Message)" 'Red'
      try { Send-Json $ctx @{ error = $_.Exception.Message } 500 } catch {}
    }
    $script:LastSeen = Get-Date
  }
} finally {
  $listener.Stop(); $listener.Close()
  Remove-Item $RunFile -Force -ErrorAction SilentlyContinue
  Write-Log 'Stopped.'
}
