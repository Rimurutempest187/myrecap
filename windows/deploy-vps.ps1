<#
.SYNOPSIS
  RecapAI - deploy to a VPS from Windows PowerShell (one command).

.DESCRIPTION
  Server : 85.93.9.195        (Frankfurt, Germany - the Gemini API works from there)
  Domain : myrecap.pinlonmail.com  (Cloudflare proxied, SSL mode "Full (strict)")

  First run  : sets up password-free SSH login, Cloudflare DNS + SSL mode + Origin
               Certificate, clones GitHub, installs Docker, builds and starts everything.
  Next runs  : pulls the latest code from GitHub and rebuilds (the database is backed
               up before anything is touched).

  Needs only tools that ship with Windows 10/11: ssh.exe, scp.exe, ssh-keygen.exe.

.EXAMPLE
  .\windows\deploy-vps.ps1 -Email you@gmail.com
  .\windows\deploy-vps.ps1 -Email you@gmail.com -CloudflareToken CF_TOKEN   # fully automatic
  .\windows\deploy-vps.ps1 -KeyFile C:\Users\me\Downloads\vps-key.pem       # use your own key
  .\windows\deploy-vps.ps1 -Doctor        # health report of the server
  .\windows\deploy-vps.ps1 -Status        # container status
  .\windows\deploy-vps.ps1 -Logs          # live logs (Ctrl+C to stop)
  .\windows\deploy-vps.ps1 -Restart       # restart the app and wait until it is healthy
  .\windows\deploy-vps.ps1 -Admin         # show the admin login
  .\windows\deploy-vps.ps1 -CloudflareOnly  # only repair DNS / SSL / certificate
#>
[CmdletBinding()]
param(
  [string]$Server = "85.93.9.195",
  [string]$User = "root",
  [int]$Port = 22,
  [string]$Domain = "myrecap.pinlonmail.com",
  [string]$Email = "",
  [string]$Repo = "https://github.com/Rimurutempest187/myrecap.git",
  [string]$Branch = "main",
  [string]$RemoteDir = "/opt/recapai",
  [string]$KeyFile = "",
  [string]$CertDir = "",
  [string]$CloudflareToken = "",
  [switch]$NoCloudflare,
  [switch]$CloudflareOnly,
  [switch]$Status,
  [switch]$Logs,
  [switch]$Doctor,
  [switch]$Restart,
  [switch]$Admin,
  [switch]$SetAdminPassword,
  [string]$NewAdminPassword = "",
  [switch]$ResetToken,
  [switch]$SkipBuild,
  [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
$script:DryRun = $DryRun.IsPresent

# ---------------------------------------------------------------- output helpers
function Step($m) { Write-Host ""; Write-Host "==> $m" -ForegroundColor Magenta }
function Ok($m)   { Write-Host "  [OK] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  [!]  $m" -ForegroundColor Yellow }
function Info($m) { Write-Host "       $m" -ForegroundColor Gray }
function Fail($m) { Write-Host ""; Write-Host "  [X]  $m" -ForegroundColor Red; exit 1 }

# ---------------------------------------------------------------- paths / args
$RepoRoot = Split-Path $PSScriptRoot -Parent
Set-Location $RepoRoot
if (-not $CertDir) { $CertDir = Join-Path $PSScriptRoot "certs" }
$LocalAppData = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { $HOME }
$TokenFile = Join-Path $LocalAppData "RecapAI/cloudflare-token.txt"
$KeyPath = Join-Path $HOME ".ssh\recapai_deploy"
$target = "$User@$Server"
$Compose = "docker compose -f docker-compose.yml -f deploy/docker-compose.cloudflare.yml"

foreach ($exe in @("ssh", "scp", "ssh-keygen")) {
  if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) {
    Fail "$exe not found. In an Administrator PowerShell run:  Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0"
  }
}

# Windows PowerShell 5.1 turns redirected native stderr into a terminating error when
# $ErrorActionPreference is Stop, so every external call that captures output goes here.
function Invoke-Native {
  param([scriptblock]$Block)
  $old = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  try { $out = & $Block 2>&1 | Out-String; $code = $LASTEXITCODE }
  finally { $ErrorActionPreference = $old }
  return @{ Output = $out; Code = $code }
}

function Get-BaseArgs {
  $a = @("-p", "$Port", "-o", "StrictHostKeyChecking=accept-new", "-o", "ServerAliveInterval=20", "-o", "ServerAliveCountMax=6", "-o", "ConnectTimeout=20")
  if ($KeyFile) {
    if (-not (Test-Path $KeyFile)) { Fail "Key file not found: $KeyFile" }
    $a += @("-i", (Resolve-Path $KeyFile).Path)
  } elseif (Test-Path $KeyPath) { $a += @("-i", $KeyPath) }
  return $a
}

function Get-ScpArgs {
  $a = @("-P", "$Port", "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=20")
  if ($KeyFile) { $a += @("-i", (Resolve-Path $KeyFile).Path) }
  elseif (Test-Path $KeyPath) { $a += @("-i", $KeyPath) }
  return $a
}

$script:LastSshError = ""
function Test-Login {
  if ($script:DryRun) { return $true }
  $a = @(Get-BaseArgs) + @("-o", "BatchMode=yes", $target, "echo READY")
  $r = Invoke-Native { & ssh @a }
  if ($r.Code -eq 0 -and $r.Output -match "READY") { return $true }
  $script:LastSshError = $r.Output.Trim()
  return $false
}

function Show-SshHelp {
  Write-Host ""
  if ($script:LastSshError -match "IDENTIFICATION HAS CHANGED") {
    Warn "The server's SSH fingerprint changed (a new machine on the same IP)."
    Warn "Fix:  ssh-keygen -R $Server      then run this script again."
  } elseif ($script:LastSshError -match "Permission denied") {
    Warn "The server refused the login."
    Warn "  - If your provider gave you a private key file (.pem/.ppk): rerun with -KeyFile C:\path\to\key"
    Warn "  - If you only have the root password: make sure port $Port is open and the password is right"
    Warn "  - Some providers disable root password login: use the provider console or your key"
  } elseif ($script:LastSshError -match "timed out|refused|unreachable|No route") {
    Warn "Cannot reach $Server port $Port."
    Warn "  - Is the VPS running? Check the provider panel."
    Warn "  - Is port $Port open in the provider firewall / security group?"
  } else {
    Warn "SSH failed: $($script:LastSshError)"
  }
}

function Remote([string]$Command) {
  if ($script:DryRun) { Write-Host "  [dry-run] ssh: $Command" -ForegroundColor DarkGray; return }
  $a = @(Get-BaseArgs) + @("-o", "BatchMode=yes", $target, $Command)
  $r = Invoke-Native { & ssh @a }
  if ($r.Output.Trim()) { Write-Host $r.Output.TrimEnd() }
  if ($r.Code -ne 0) { Fail "Remote command failed (exit $($r.Code))" }
}

function RemoteText([string]$Command) {
  if ($script:DryRun) { return "" }
  $a = @(Get-BaseArgs) + @("-o", "BatchMode=yes", $target, $Command)
  $r = Invoke-Native { & ssh @a }
  return $r.Output.Trim()
}

function RemoteTty([string]$Command) {
  if ($script:DryRun) { Write-Host "  [dry-run] ssh -t: $Command" -ForegroundColor DarkGray; return 0 }
  $a = @(Get-BaseArgs) + @("-t", $target, $Command)
  & ssh @a
  return $LASTEXITCODE
}

# ---------------------------------------------------------------- SSH key bootstrap
function Install-DeployKey {
  Step "Setting up password-free SSH login (you type the root password ONE time)"
  if (-not (Test-Path $KeyPath)) {
    New-Item -ItemType Directory -Force (Split-Path $KeyPath) | Out-Null
    & ssh-keygen -q -t ed25519 -f $KeyPath -N '""' -C "recapai-deploy" | Out-Null
    if (-not (Test-Path $KeyPath)) { Fail "ssh-keygen failed to create $KeyPath" }
    Ok "Created a local deploy key: $KeyPath"
  }
  $pub = (Get-Content "$KeyPath.pub" -Raw).Trim()
  if (-not $pub) { Fail "Could not read $KeyPath.pub" }

  Info "The next line asks for '$User@$Server' password - type it and press Enter."
  $cmd = "umask 077; mkdir -p ~/.ssh; touch ~/.ssh/authorized_keys; grep -qF '$pub' ~/.ssh/authorized_keys || echo '$pub' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys; echo KEY_OK"
  $a = @(Get-BaseArgs) + @($target, $cmd)
  $r = Invoke-Native { & ssh @a }
  if ($r.Output -notmatch "KEY_OK") {
    $script:LastSshError = $r.Output
    Show-SshHelp
    Fail "Could not install the SSH key. If your provider gave you a key file, rerun with -KeyFile C:\path\to\key"
  }
  Ok "Key installed - no more password prompts"
}

Step "Connecting to $target"
if (Test-Login) {
  Ok "SSH login works"
} elseif ($KeyFile) {
  Show-SshHelp; Fail "Cannot log in with the key file $KeyFile"
} else {
  Install-DeployKey
  if (-not (Test-Login)) { Show-SshHelp; Fail "Still cannot log in after installing the key." }
  Ok "SSH login works"
}

# ---------------------------------------------------------------- dry-run guard for read-only modes
if ($script:DryRun) {
  $mode = @()
  if ($Status) { $mode += "-Status" }
  if ($Logs) { $mode += "-Logs" }
  if ($Doctor) { $mode += "-Doctor" }
  if ($Restart) { $mode += "-Restart" }
  if ($Admin) { $mode += "-Admin" }
  if ($SetAdminPassword) { $mode += "-SetAdminPassword" }
  if ($CloudflareOnly) { $mode += "-CloudflareOnly" }
  if ($mode.Count -gt 0) {
    Write-Host ""
    Ok "Dry run: ($($mode -join ', ')) would run against $target - nothing was changed."
    exit
  }
}

# ---------------------------------------------------------------- Cloudflare API
$script:CfHeaders = $null

function Get-CfToken {
  if ($CloudflareToken) { return $CloudflareToken }
  if ($ResetToken -and (Test-Path $TokenFile)) { Remove-Item $TokenFile -Force }
  if (Test-Path $TokenFile) {
    try { return (New-Object System.Net.NetworkCredential("", (Get-Content $TokenFile | ConvertTo-SecureString))).Password }
    catch { Remove-Item $TokenFile -Force }
  }
  Write-Host ""
  Write-Host "  Cloudflare API token  (dash.cloudflare.com -> My Profile -> API Tokens -> Create Token -> Custom)" -ForegroundColor Cyan
  Write-Host "    Account | Cloudflare Tunnel        | Edit   (only needed to clean up the old tunnel)" -ForegroundColor Gray
  Write-Host "    Zone    | DNS                      | Edit" -ForegroundColor Gray
  Write-Host "    Zone    | Zone Settings            | Edit   (SSL mode / Rocket Loader)" -ForegroundColor Gray
  Write-Host "    Zone    | SSL and Certificates     | Edit   (creates the Origin Certificate)" -ForegroundColor Gray
  Write-Host "    Zone    | Zone                     | Read" -ForegroundColor Gray
  Write-Host "  Zone Resources -> Include -> Specific zone -> pinlonmail.com   (or All zones)" -ForegroundColor Gray
  $sec = Read-Host "  Paste the token (or press Enter to skip Cloudflare setup)"
  $plain = (New-Object System.Net.NetworkCredential("", $sec)).Password
  if (-not $plain) { return "" }
  New-Item -ItemType Directory -Force (Split-Path $TokenFile) | Out-Null
  $sec | ConvertFrom-SecureString | Set-Content $TokenFile
  Ok "Token saved for next time (%LOCALAPPDATA%\RecapAI)"
  return $plain
}

function Cf([string]$Method, [string]$Path, $Body = $null, [switch]$Soft) {
  $p = @{ Method = $Method; Uri = "https://api.cloudflare.com/client/v4$Path"; Headers = $script:CfHeaders; ContentType = "application/json" }
  if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Depth 10 -Compress) }
  try { $r = Invoke-RestMethod @p } catch {
    $msg = $_.ErrorDetails.Message; if (-not $msg) { $msg = $_.Exception.Message }
    if ($Soft) { Warn "Cloudflare $Method $Path -> $msg"; return $null }
    Fail "Cloudflare API $Method $Path failed: $msg"
  }
  if (-not $r.success) {
    $e = ($r.errors | ConvertTo-Json -Compress)
    if ($Soft) { Warn "Cloudflare $Method $Path -> $e"; return $null }
    Fail "Cloudflare API error: $e"
  }
  return $r.result
}

function Get-Zone {
  $parts = $Domain.Split(".")
  for ($i = 0; $i -lt $parts.Length - 1; $i++) {
    $name = ($parts[$i..($parts.Length - 1)] -join ".")
    $z = Cf GET "/zones?name=$name"
    if ($z) { return @($z)[0] }
  }
  $all = Cf GET "/zones?per_page=50"
  foreach ($cand in @($all)) {
    if ($cand -and ($Domain -eq $cand.name -or $Domain.EndsWith("." + $cand.name))) { return $cand }
  }
  return $null
}

function Set-Dns {
  param($Zone)
  Step "Cloudflare DNS: $Domain -> $Server (proxied)"
  $existing = Cf GET "/zones/$($Zone.id)/dns_records?name=$Domain"
  $good = $false
  foreach ($r in @($existing)) {
    if (-not $r) { continue }
    if ($r.type -eq "A" -and $r.content -eq $Server -and $r.proxied) { $good = $true; continue }
    if ($r.type -eq "A" -or $r.type -eq "AAAA" -or $r.type -eq "CNAME") {
      Warn "Removing old $($r.type) record $($r.name) -> $($r.content)"
      Cf DELETE "/zones/$($Zone.id)/dns_records/$($r.id)" | Out-Null
    }
  }
  if ($good) { Ok "A record already points to $Server" }
  else {
    Cf POST "/zones/$($Zone.id)/dns_records" @{ type = "A"; name = $Domain; content = $Server; proxied = $true; ttl = 1; comment = "RecapAI VPS" } | Out-Null
    Ok "A record created ($Domain -> $Server, orange cloud ON)"
  }
}

function Set-ZoneSettings {
  param($Zone)
  Step "Cloudflare SSL/TLS settings"
  $r = Cf PATCH "/zones/$($Zone.id)/settings/ssl" @{ value = "strict" } -Soft
  if ($r) { Ok "SSL mode = Full (strict)" } else { Warn "Set it by hand: SSL/TLS -> Overview -> Full (strict)" }
  $r = Cf PATCH "/zones/$($Zone.id)/settings/always_use_https" @{ value = "on" } -Soft
  if ($r) { Ok "Always Use HTTPS = on" } else { Warn "Set it by hand: SSL/TLS -> Edge Certificates -> Always Use HTTPS" }
  $r = Cf PATCH "/zones/$($Zone.id)/settings/min_tls_version" @{ value = "1.2" } -Soft
  if ($r) { Ok "Minimum TLS = 1.2" } else { Warn "Set it by hand: Minimum TLS Version = TLS 1.2" }
  $r = Cf PATCH "/zones/$($Zone.id)/settings/rocket_loader" @{ value = "off" } -Soft
  if ($r) { Ok "Rocket Loader = off (it breaks the app)" } else { Warn "Turn Rocket Loader off by hand: Speed -> Optimization" }
}

function Get-OriginCert {
  param($Zone)
  $pem = Join-Path $CertDir "origin.pem"
  $key = Join-Path $CertDir "origin.key"
  $have = (Test-Path $pem) -and (Test-Path $key) -and ((Get-Content $pem -Raw) -match "BEGIN CERTIFICATE") -and ((Get-Content $key -Raw) -match "PRIVATE KEY")
  if ($have) {
    $text = (Get-Content $pem -Raw)
    if ($text -match [regex]::Escape($Domain)) { Ok "Origin certificate in $CertDir already covers $Domain"; return }
    Warn "The saved certificate does not cover $Domain - creating a new one (old files are kept as a backup)"
    Backup-OldCerts
  }

  if ($script:CfHeaders -and $Zone) {
    Step "Creating a Cloudflare Origin Certificate (15 years)"
    $body = @{ hostnames = @($Domain); requested_validity = 5475; request_type = "origin-rsa" }
    $paths = @("/zones/$($Zone.id)/certificates", "/certificates")
    foreach ($p in $paths) {
      $r = Cf POST $p $body -Soft
      if ($r -and $r.certificate -and $r.private_key) {
        New-Item -ItemType Directory -Force $CertDir | Out-Null
        Set-Content -Path $pem -Value ($r.certificate.Trim() + "`n") -Encoding ascii
        Set-Content -Path $key -Value ($r.private_key.Trim() + "`n") -Encoding ascii
        Ok "Origin certificate created and saved to $CertDir"
        return
      }
    }
    Warn "The token cannot create certificates (needs: Zone | SSL and Certificates | Edit)."
  }

  Step "Create the Origin Certificate by hand (2 minutes)"
  Write-Host @"

  1. Open: https://dash.cloudflare.com/?to=/:account/$Domain/ssl-tls/origin
  2. SSL/TLS -> Origin Server -> Create Certificate
     - Private key type: RSA (2048)   - Hostnames: $Domain   - Validity: 15 years
  3. Click Create. Two boxes appear (the key is shown only once).
  4. Save box 1 as  $pem   and box 2 as  $key
     (Notepad opens now: paste, then File > Save, then close the window.)
"@ -ForegroundColor Yellow
  New-Item -ItemType Directory -Force $CertDir | Out-Null
  if (-not (Test-Path $pem)) { Set-Content -Path $pem -Value "" -Encoding ascii }
  if (-not (Test-Path $key)) { Set-Content -Path $key -Value "" -Encoding ascii }
  notepad $pem | Out-Null
  notepad $key | Out-Null
  Read-Host "  Press Enter after saving both files"
  if ((Get-Content $pem -Raw) -notmatch "BEGIN CERTIFICATE") { Fail "origin.pem does not contain a certificate" }
  if ((Get-Content $key -Raw) -notmatch "PRIVATE KEY") { Fail "origin.key does not contain a private key" }
  Ok "Certificate files look valid"
}

function Backup-OldCerts {
  $pem = Join-Path $CertDir "origin.pem"
  $key = Join-Path $CertDir "origin.key"
  if (-not ((Test-Path $pem) -and (Test-Path $key))) { return }
  $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
  Copy-Item $pem (Join-Path $CertDir "origin-$stamp.pem") -Force
  Copy-Item $key (Join-Path $CertDir "origin-$stamp.key") -Force
}

function Setup-Cloudflare {
  # -Phase pre  : token + zone + SSL settings + Origin Certificate (needed BEFORE the build)
  # -Phase post : the DNS switch itself, done AFTER the app is healthy (no downtime window)
  param([ValidateSet("pre", "post", "all")][string]$Phase = "all")

  $token = Get-CfToken
  if (-not $token) { Warn "Skipping Cloudflare setup - make sure DNS is: $Domain A $Server (proxied)"; return }
  $script:CfHeaders = @{ Authorization = "Bearer $token" }
  $v = Cf GET "/user/tokens/verify" -Soft
  if (-not $v -or $v.status -ne "active") { Remove-Item $TokenFile -Force -ErrorAction SilentlyContinue; Warn "The Cloudflare token is not active - skipping Cloudflare setup"; $script:CfHeaders = $null; return }
  Ok "Cloudflare token valid"
  $zone = Get-Zone
  if (-not $zone) {
    Warn "This token cannot see the zone for $Domain."
    Warn "Check: Zone | Zone | Read and Zone Resources -> pinlonmail.com, then run -ResetToken."
    $script:CfHeaders = $null
    return
  }
  Ok "Zone $($zone.name) (account $($zone.account.name))"
  if ($Phase -in @("pre", "all")) {
    Set-ZoneSettings $zone
    Get-OriginCert $zone
  }
  if ($Phase -in @("post", "all")) {
    Set-Dns $zone
  }
}

# ---------------------------------------------------------------- Cloudflare-only mode
if ($CloudflareOnly) {
  Setup-Cloudflare -Phase all
  Write-Host ""
  Info "Next:  .\windows\deploy-vps.ps1 -Email you@gmail.com   (installs / updates the server)"
  exit
}

# ---------------------------------------------------------------- read-only helpers
function Get-EnvValue([string]$Name) {
  $raw = RemoteText "grep -m1 '^$Name=' $RemoteDir/.env 2>/dev/null | cut -d= -f2-"
  return $raw
}

# ---------------------------------------------------------------- -Status
if ($Status) {
  Step "Container status on $Server"
  $out = RemoteText "cd $RemoteDir 2>/dev/null && $Compose ps || echo NO_INSTALL"
  if ($out -match "NO_INSTALL") { Warn "RecapAI is not installed on this server yet."; exit }
  Write-Host $out
  Write-Host ""
  $health = RemoteText "docker ps --filter label=com.docker.compose.service=api --format '{{.Status}}'"
  if ($health -match 'healthy') { Ok "API container: $health" }
  elseif ($health -match 'Up') { Warn "API container is up but has not passed its health check yet: $health" }
  else { Warn "The API container is not running. Check: .\windows\deploy-vps.ps1 -Logs" }
  Write-Host ""
  Write-Host "  Public URL: https://$Domain" -ForegroundColor Cyan
  exit
}

# ---------------------------------------------------------------- -Logs
if ($Logs) {
  Step "Live logs (Ctrl+C to stop)"
  RemoteTty "cd $RemoteDir && $Compose logs -f --tail=120 api worker caddy web" | Out-Null
  exit
}

# ---------------------------------------------------------------- -Admin
if ($Admin) {
  Step "Admin login for https://$Domain"
  $pw = Get-EnvValue "ADMIN_PASSWORD"
  $em = Get-EnvValue "ADMIN_EMAIL"
  if (-not $em) { $em = "admin@example.com" }
  $saved = RemoteText "cat /root/recapai-admin-password.txt 2>/dev/null"
  if ($saved -and -not $pw) { $pw = $saved }
  Write-Host ""
  Write-Host "  Website : https://$Domain" -ForegroundColor Cyan
  Write-Host "  Email   : $em" -ForegroundColor Cyan
  Write-Host "  Password: $pw" -ForegroundColor Cyan
  if (-not $pw) { Warn "No password stored. Set one with: .\windows\deploy-vps.ps1 -SetAdminPassword" }
  Write-Host ""
  exit
}

# ---------------------------------------------------------------- -Restart
if ($Restart) {
  Step "Restarting the app and waiting for it to become healthy"
  Remote "cd $RemoteDir && $Compose up -d --no-build --force-recreate api worker web caddy"
  $ready = $false
  for ($i = 1; $i -le 40; $i++) {
    $h = RemoteText "docker ps --filter label=com.docker.compose.service=api --format '{{.Status}}'"
    if ($h -match 'healthy') { $ready = $true; break }
    Write-Host "." -NoNewline
    Start-Sleep -Seconds 3
  }
  Write-Host ""
  if ($ready) { Ok "Healthy - https://$Domain" } else { Warn "Still starting. Check: .\windows\deploy-vps.ps1 -Logs" }
  exit
}

# ---------------------------------------------------------------- -Doctor
if ($Doctor) {
  Step "Health report for $Server"
  $report = RemoteText @"
cd $RemoteDir 2>/dev/null || { echo 'NO_INSTALL'; exit 0; }
echo '--- system'
. /etc/os-release 2>/dev/null && echo "OS: `$PRETTY_NAME"
echo "CPU: `$(nproc) vCPU"
awk '/MemTotal/ {printf "RAM: %.1f GB\n", `$2/1024/1024}' /proc/meminfo
awk '/SwapTotal/ {printf "Swap: %.1f GB\n", `$2/1024/1024}' /proc/meminfo
df -h / | awk 'NR==2 {print "Disk /: `$3 used of `$2 (`$5)"}'
echo "Docker: `$(docker --version 2>/dev/null || echo MISSING)"
echo '--- containers'
$Compose ps --format 'table {{.Service}}\t{{.Status}}' 2>/dev/null
echo '--- local health'
docker ps --filter label=com.docker.compose.service=api --format '{{.Status}}' 2>/dev/null || echo 'API_CONTAINER_MISSING'
echo
echo '--- public health'
curl -fsS -m 12 https://$Domain/api/health 2>/dev/null || echo 'PUBLIC_HEALTH=FAIL'
echo
echo '--- gemini reachability from this server'
curl -s -o /dev/null -w 'generativelanguage.googleapis.com HTTP %{http_code} in %{time_total}s\n' -m 15 https://generativelanguage.googleapis.com/v1beta/models 2>/dev/null || echo 'GEMINI=UNREACHABLE'
echo '--- certificate'
echo | openssl s_client -connect 127.0.0.1:443 -servername $Domain 2>/dev/null | openssl x509 -noout -subject -enddate 2>/dev/null || echo 'TLS=FAIL'
echo '--- disk hungry images'
docker system df 2>/dev/null | head -4
echo '--- errors in the last 200 log lines'
$Compose logs --tail=200 2>/dev/null | grep -iE 'error|fatal|ECONNREFUSED|OutOfMemory' | tail -12 || echo 'none'
"@
  if ($report -match "NO_INSTALL") { Warn "RecapAI is not installed yet - run: .\windows\deploy-vps.ps1 -Email you@gmail.com"; exit }
  Write-Host $report
  if ($report -match "PUBLIC_HEALTH=FAIL") {
    Write-Host ""
    Warn "The public site is not answering yet."
    Info "1033/530 -> the app on this VPS is not running (check the containers above)."
    Info "521/522 -> port 443 is closed in the provider firewall, or Caddy is down."
    Info "525/526 -> Cloudflare SSL mode must be Full (strict) and the origin cert must match the domain."
    Info "Fix DNS/cert automatically:  .\windows\deploy-vps.ps1 -CloudflareOnly"
  }
  exit
}

# ---------------------------------------------------------------- -SetAdminPassword
if ($SetAdminPassword) {
  Step "Setting a new admin password"
  $em = $Email; if (-not $em) { $em = Get-EnvValue "ADMIN_EMAIL" }
  if (-not $em) { $em = Read-Host "Admin email" }
  $pw = $NewAdminPassword
  if (-not $pw) { $pw = -join ((1..14) | ForEach-Object { "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789!@#"[ (Get-Random -Maximum 60) ] }) }
  $js = Get-Content (Join-Path $PSScriptRoot "reset-admin.mjs") -Raw
  $tmpJs = Join-Path $env:TEMP "recapai-reset.mjs"
  Set-Content -Path $tmpJs -Value $js.Replace("`r`n", "`n") -Encoding ascii -NoNewline
  $scpArgs = @(Get-ScpArgs)
  if (-not $script:DryRun) {
    $sr = Invoke-Native { & scp @scpArgs $tmpJs "${target}:/tmp/recapai-reset.mjs" }
    if ($sr.Code -ne 0) { Write-Host $sr.Output; Fail "scp failed - could not upload the reset script" }
  }
  $qem = $em.Replace("'", "'\''")
  $qpw = $pw.Replace("'", "'\''")
  $code = RemoteTty "cd $RemoteDir && cat /tmp/recapai-reset.mjs | $Compose exec -T -e RESET_EMAIL='$qem' -e RESET_PASSWORD='$qpw' api node --input-type=module - ; rm -f /tmp/recapai-reset.mjs"
  if ($code -ne 0) { Fail "Password reset failed - see the messages above." }
  Write-Host ""
  Write-Host "  Website : https://$Domain" -ForegroundColor Cyan
  Write-Host "  Email   : $em" -ForegroundColor Cyan
  Write-Host "  Password: $pw" -ForegroundColor Cyan
  Write-Host ""
  exit
}

# ---------------------------------------------------------------- server prep
function Prepare-Server {
  Step "Checking the server (OS, resources, Docker)"
  if ($script:DryRun) { Info "Dry run: server checks skipped"; return }
  $info = RemoteText @"
. /etc/os-release 2>/dev/null && echo "OS=`$PRETTY_NAME"
echo "CPU=`$(nproc)"
awk '/MemTotal/ {printf "RAM_MB=%d\n", `$2/1024}' /proc/meminfo
awk '/SwapTotal/ {printf "SWAP_MB=%d\n", `$2/1024}' /proc/meminfo
df -Pm / | awk 'NR==2 {printf "DISK_FREE_MB=%d\n", `$4}'
echo "ARCH=`$(uname -m)"
echo "DOCKER=`$(command -v docker >/dev/null 2>&1 && echo yes || echo no)"
"@
  Write-Host $info
  if ($info -match "ARCH=(aarch64|arm64)") { Ok "ARM64 server - builds take longer but work" }
  $ram = 0; if ($info -match "RAM_MB=(\d+)") { $ram = [int]$Matches[1] }
  if ($ram -gt 0 -and $ram -lt 3000) {
    Warn "Only $([math]::Round($ram/1024,1)) GB RAM. The installer adds swap, but 4 GB+ is recommended for video rendering."
    Warn "Set WORKER_MEMORY=2g (the installer picks this automatically) and keep WORKER_CONCURRENCY=1."
  }
  $disk = 0; if ($info -match "DISK_FREE_MB=(\d+)") { $disk = [int]$Matches[1] }
  if ($disk -gt 0 -and $disk -lt 15000) {
    Fail "Only $([math]::Round($disk/1024,1)) GB free on /. Renders and uploads need space - expand the disk first."
  }
  if ($info -notmatch "OS=(Ubuntu|Debian)") {
    Warn "This installer is written for Ubuntu 22.04/24.04 or Debian 12 (detected: $($info -split "`n" | Select-Object -First 1))."
    $go = Read-Host "Continue anyway? (y/N)"
    if ($go -notmatch "^[yY]") { Fail "Install the server with Ubuntu 24.04 and run this again." }
  }
  Ok "Server looks usable"
}

function Ensure-SshPortOpen {
  Step "Provider firewall: SSH"
  Ok "Port $Port answered, so it is open"
}

# ---------------------------------------------------------------- port 80 check
function Test-PortsOnServer {
  Step "Checking ports 80/443 on the server"
  $out = RemoteText "ss -tlnp 2>/dev/null | awk '{print `$4}' | grep -oE ':(80|443)$' | sort -u | tr '\n' ' '"
  if ($out -match ":80") { Warn "Something already listens on port 80: $out" }
  if ($out -match ":443") { Warn "Something already listens on port 443: $out" }
  if ($out.Trim()) {
    Info "If it is an old web server (apache2/nginx), the installer stops it for you."
  } else { Ok "Ports 80/443 are free" }
}

# ---------------------------------------------------------------- main: first install / update
$installedOut = RemoteText "test -f $RemoteDir/.env && echo INSTALLED || echo FRESH"
$isInstalled = $installedOut -match "INSTALLED"

if (-not $isInstalled) {
  # -------------------------------------------------- FIRST INSTALL
  Prepare-Server
  Ensure-SshPortOpen
  Test-PortsOnServer

  if (-not $Email -and $script:DryRun) { $Email = "admin@example.com" }
  if (-not $Email) {
    $Email = Read-Host "Admin email for the website (used to log in)"
    if (-not $Email -or $Email -notmatch "@") { Fail "A valid admin email is required." }
  }

  if ($script:DryRun) {
    Info "Dry run: Cloudflare DNS / SSL / origin-certificate steps are only printed"
    if (-not ((Test-Path (Join-Path $CertDir "origin.pem")) -and (Test-Path (Join-Path $CertDir "origin.key")))) {
      Info "Dry run: windows\certs\origin.pem + origin.key do not exist yet (the real run creates them)"
    }
  } elseif (-not $NoCloudflare) {
    # Certificate + SSL mode now; the DNS switch waits until the app is healthy (see -Phase post below)
    Setup-Cloudflare -Phase pre
  } else {
    Warn "Cloudflare setup skipped (-NoCloudflare). DNS must already be: $Domain A $Server (proxied)"
    Get-OriginCert $null
  }

  Step "Installing git and cloning $Repo"
  Remote "(command -v git >/dev/null || (export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq git ca-certificates curl)) && if [ -d $RemoteDir/.git ]; then cd $RemoteDir && git fetch origin $Branch && git reset --hard origin/$Branch; else mkdir -p `$(dirname $RemoteDir) && git clone --branch $Branch $Repo $RemoteDir; fi"
  Ok "Code is on the server ($(RemoteText "cd $RemoteDir && git rev-parse --short HEAD"))"

  # If the token was skipped or could not create a certificate, fall back to the manual wizard
  # (the installer refuses to start without a valid certificate, so catch it here, not there).
  $pemPath = Join-Path $CertDir "origin.pem"
  $keyPath = Join-Path $CertDir "origin.key"
  if (-not $script:DryRun -and -not ((Test-Path $pemPath) -and (Test-Path $keyPath))) {
    Get-OriginCert $null
  }

  Step "Uploading the Cloudflare Origin Certificate"
  Remote "mkdir -p $RemoteDir/deploy/certs && chmod 700 $RemoteDir/deploy/certs"
  $pem = $pemPath
  $key = $keyPath
  $scpArgs = @(Get-ScpArgs)
  if ($script:DryRun) { Write-Host "  [dry-run] scp: $pem + $key -> ${target}:$RemoteDir/deploy/certs/" -ForegroundColor DarkGray }
  else {
    $sr = Invoke-Native { & scp @scpArgs $pem $key "${target}:$RemoteDir/deploy/certs/" }
    if ($sr.Code -ne 0) { Write-Host $sr.Output; Fail "scp failed - could not upload the certificate" }
  }
  Remote "sed -i 's/\r$//' $RemoteDir/deploy/certs/origin.pem $RemoteDir/deploy/certs/origin.key && head -1 $RemoteDir/deploy/certs/origin.pem"
  Ok "Certificate uploaded"

  Step "Running the installer (first build: 5-15 minutes, be patient)"
  $code = RemoteTty "cd $RemoteDir && bash deploy/install.sh '$Domain' '$Email'"
  if ($code -ne 0) {
    Write-Host ""
    Warn "The installer stopped with an error. Copy the red lines above."
    Info "Most common cause: the provider's firewall blocks the Docker download, or the origin certificate is wrong."
    Info "Re-run safely after fixing:  .\windows\deploy-vps.ps1 -Email $Email"
    exit 1
  }

} else {
  # -------------------------------------------------- UPDATE
  Step "RecapAI is already on the server - updating"
  Remote "cd $RemoteDir && mkdir -p /var/backups/recapai && ls -1t /var/backups/recapai 2>/dev/null | head -3"
  Step "Fetching the latest code from GitHub"
  Remote "cd $RemoteDir && git fetch origin $Branch && git reset --hard origin/$Branch && git log --oneline -1"
  Ok "Code updated"

  if (-not $NoCloudflare -and -not $script:CfHeaders) {
    # Keep it silent: only repair Cloudflare when the user asks (-CloudflareOnly)
    Info "Cloudflare DNS/cert untouched (use -CloudflareOnly to repair)"
  }

  Step "Rebuilding and restarting (database backup first, migrations run automatically)"
  if ($SkipBuild) {
    Remote "cd $RemoteDir && $Compose up -d"
  } else {
    $code = RemoteTty "cd $RemoteDir && bash deploy/update.sh"
    if ($code -ne 0) {
      Warn "Update failed. Roll back with:  .\windows\deploy-vps.ps1 -Logs"
      Fail "Update stopped (see the messages above)."
    }
  }
}

# ---------------------------------------------------------------- verify
if ($script:DryRun) {
  Write-Host ""
  Ok "Dry run finished - nothing was changed. Remove -DryRun to deploy for real."
  exit
}

Step "Verifying the deployment"
$ready = $false
for ($i = 1; $i -le 40; $i++) {
  $h = RemoteText "docker ps --filter label=com.docker.compose.service=api --format '{{.Status}}'"
  if ($h -match 'healthy') { $ready = $true; break }
  Write-Host "." -NoNewline
  Start-Sleep -Seconds 4
}
Write-Host ""
if ($ready) { Ok "API is healthy on the server" } else { Warn "API is not healthy yet - run: .\windows\deploy-vps.ps1 -Doctor" }

# The app is up, so it is now safe to point the domain at this server (short, near-zero downtime).
if ($ready -and -not $isInstalled -and -not $NoCloudflare -and $script:CfHeaders) {
  Setup-Cloudflare -Phase post
} elseif ($ready -and -not $isInstalled -and -not $NoCloudflare -and -not $script:CfHeaders) {
  Warn "DNS was not changed (no Cloudflare token). Point an A record at $Server by hand:"
  Info "Cloudflare -> DNS -> A  myrecap  $Server  Proxied  (delete the old tunnel CNAME)"
}

$pub = RemoteText "curl -fsS -m 15 -o /dev/null -w '%{http_code}' https://$Domain/api/health 2>/dev/null || echo 000"
if ($pub -match "^(200|204)$") { Ok "Public site answers: https://$Domain" }
else {
  Warn "Public check returned '$pub' (Cloudflare needs a minute after a DNS change)"
  Info "Wait 2-3 minutes and run:  .\windows\deploy-vps.ps1 -Doctor"
}

# ---------------------------------------------------------------- summary
$admEmail = RemoteText "grep -m1 '^ADMIN_EMAIL=' $RemoteDir/.env 2>/dev/null | cut -d= -f2-"
$admPass  = RemoteText "cat /root/recapai-admin-password.txt 2>/dev/null || grep -m1 '^ADMIN_PASSWORD=' $RemoteDir/.env 2>/dev/null | cut -d= -f2-"

Write-Host ""
Write-Host "  ============================================================" -ForegroundColor Green
Write-Host "   RecapAI is running on $Server" -ForegroundColor Green
Write-Host "   Website : https://$Domain" -ForegroundColor Cyan
if ($admEmail) { Write-Host "   Email   : $admEmail" -ForegroundColor Cyan }
if ($admPass)  { Write-Host "   Password: $admPass" -ForegroundColor Cyan }
Write-Host "  ============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Next steps" -ForegroundColor Magenta
Write-Host "   1. Open https://$Domain and log in (Account -> change the password)"
Write-Host "   2. Admin -> AI Models & Keys -> Add provider key -> Google Gemini -> Save & test"
Write-Host "   3. On the Gemini card click 'Recommended' (adds chat models, 8 Burmese voices, transcription)"
Write-Host "   4. Task routing: vision/script = Gemini 3 Flash, voice = Gemini Kore -> Save routing"
Write-Host "   5. New Recap -> upload a short video -> Auto-Pilot ON -> watch the progress bar"
Write-Host ""
Write-Host "  Useful commands" -ForegroundColor Magenta
Write-Host "   .\windows\deploy-vps.ps1 -Doctor     health report (RAM, disk, health, Gemini, TLS)"
Write-Host "   .\windows\deploy-vps.ps1 -Status     container status"
Write-Host "   .\windows\deploy-vps.ps1 -Logs       live logs (Ctrl+C)"
Write-Host "   .\windows\deploy-vps.ps1 -Restart    restart the app"
Write-Host "   .\windows\deploy-vps.ps1 -Admin      show the admin login"
Write-Host "   .\windows\deploy-vps.ps1            deploy the latest GitHub code"
Write-Host ""

if ($script:DryRun) {
  Write-Host ""
  Ok "Dry run finished - nothing was changed. Remove -DryRun to deploy for real."
} elseif ($isInstalled -eq $false) { Start-Process "https://$Domain" }
