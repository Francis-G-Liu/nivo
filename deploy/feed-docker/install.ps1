# Nivo Feed & Connector Server - Automated Windows PowerShell Installer
# Usage (PowerShell):
#   irm https://raw.githubusercontent.com/Francis-G-Liu/nivo/dev/0.5.3-web-search/deploy/feed-docker/install.ps1 | iex
# Optional env overrides (for unattended runs):
#   $env:NIVO_DIR, $env:NIVO_REF, $env:LLM_BASE_URL, $env:LLM_API_KEY, $env:LLM_MODEL,
#   $env:HTTP_PROXY, $env:BARK_DEVICE_KEY, $env:BARK_MINIMAL_PRIVACY, $env:NIVO_SKIP_UP="1", $env:NIVO_NONINTERACTIVE="1"

$ErrorActionPreference = "Stop"

$RepoOwner  = "Francis-G-Liu"
$RepoName   = "nivo"
$Ref        = if ($env:NIVO_REF) { $env:NIVO_REF } else { "dev/0.5.3-web-search" }
$InstallDir = if ($env:NIVO_DIR) { $env:NIVO_DIR } else { Join-Path $HOME "nivo-feed" }
$RawBase    = "https://raw.githubusercontent.com/$RepoOwner/$RepoName/$Ref/deploy/feed-docker"

$Files = @(
    "docker-compose.yml",
    ".env.example",
    "README.md",
    "searxng/settings.yml",
    "server/Dockerfile",
    "server/package.json",
    "server/src/security.mjs",
    "server/src/db.mjs",
    "server/src/notifier.mjs",
    "server/src/feed-worker.mjs",
    "server/src/connectors.mjs",
    "server/src/server.mjs",
    "server/test/server.test.mjs",
    "install.sh",
    "install.ps1"
)

function Write-Info($msg) { Write-Host "[nivo-feed] $msg" -ForegroundColor Cyan }
function Write-Warn($msg) { Write-Host "[nivo-feed] $msg" -ForegroundColor Yellow }

function New-Hex32 {
    $bytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return (-join ($bytes | ForEach-Object { $_.ToString("x2") }))
}

function Get-PromptValue($envName, $label, $defaultVal = "", $isSecret = $false) {
    $existing = [Environment]::GetEnvironmentVariable($envName)
    if ($existing) { return $existing }
    if ($env:NIVO_NONINTERACTIVE -eq "1") { return $defaultVal }
    $suffix = if ($defaultVal) { " [$defaultVal]" } else { "" }
    if ($isSecret) {
        $sec = Read-Host -Prompt "$label$suffix" -AsSecureString
        if ($sec.Length -eq 0) { return $defaultVal }
        $ptr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        try { return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
        finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
    } else {
        $val = Read-Host -Prompt "$label$suffix"
        if ([string]::IsNullOrWhiteSpace($val)) { return $defaultVal }
        return $val.Trim()
    }
}

function Get-LanIP {
    try {
        $ips = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
            Where-Object {
                $_.IPAddress -notlike "127.*" -and
                $_.IPAddress -notlike "169.254.*" -and
                $_.IPAddress -notlike "172.17.*" -and
                $_.IPAddress -notlike "172.18.*" -and
                $_.InterfaceAlias -notmatch "WSL|vEthernet|Docker|Loopback"
            } |
            Sort-Object InterfaceMetric
        if ($ips) { return $ips[0].IPAddress }
    } catch {}
    return "<YOUR-WINDOWS-LAN-IP>"
}

# 1. Verify Docker Desktop / Compose
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    throw "Docker is not installed. Please install Docker Desktop for Windows first: https://www.docker.com/products/docker-desktop/"
}
docker compose version | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw "'docker compose' is unavailable. Please update Docker Desktop."
}
if ($env:NIVO_SKIP_UP -ne "1") {
    docker info | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Docker daemon is not running. Please start Docker Desktop and retry."
    }
}

# 2. Download only deploy/feed-docker files (~40 KB) from GitHub (no git or huge zip required)
Write-Info "Downloading deploy/feed-docker files from $RepoOwner/$RepoName ($Ref)..."
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $InstallDir "data\nivo") -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $InstallDir "data\bark") -Force | Out-Null
foreach ($rel in $Files) {
    $dest = Join-Path $InstallDir ($rel -replace "/", "\")
    $parent = Split-Path -Parent $dest
    if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $url = "$RawBase/$rel"
    $proxy = if ($env:HTTPS_PROXY) { $env:HTTPS_PROXY } elseif ($env:HTTP_PROXY) { $env:HTTP_PROXY } else { "" }
    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        if ($proxy) {
            curl.exe -x $proxy -fsSL $url -o $dest
        } else {
            curl.exe -fsSL $url -o $dest
        }
        if ($LASTEXITCODE -ne 0) { throw "Failed to download $url" }
    } elseif ($proxy) {
        Invoke-WebRequest -Uri $url -OutFile $dest -UseBasicParsing -Proxy $proxy
    } else {
        Invoke-WebRequest -Uri $url -OutFile $dest -UseBasicParsing
    }
}

# 3. Generate .env on first install
$EnvFile = Join-Path $InstallDir ".env"
if (Test-Path $EnvFile) {
    Write-Info "Existing .env found at $EnvFile - keeping your secrets and settings."
} else {
    Write-Info "Creating new .env configuration..."
    $ApiToken      = if ($env:NIVO_API_TOKEN) { $env:NIVO_API_TOKEN } else { New-Hex32 }
    $EncKey        = if ($env:NIVO_ENCRYPTION_KEY) { $env:NIVO_ENCRYPTION_KEY } else { New-Hex32 }
    $LlmBaseUrl    = Get-PromptValue "LLM_BASE_URL" "LLM Base URL (OpenAI-compatible)" "https://api.openai.com/v1"
    $LlmApiKey     = Get-PromptValue "LLM_API_KEY" "LLM API Key (leave empty to edit .env later)" "" $true
    $LlmModel      = Get-PromptValue "LLM_MODEL" "LLM Model" "gpt-4o-mini"
    $HttpProxy     = Get-PromptValue "HTTP_PROXY" "Optional proxy (e.g. http://host.docker.internal:7890)" ""
    $BarkDeviceKey = Get-PromptValue "BARK_DEVICE_KEY" "Optional Bark Device Key (leave empty to set later)" ""
    $BarkPrivacy   = if ($env:BARK_MINIMAL_PRIVACY) { $env:BARK_MINIMAL_PRIVACY } else { "false" }

    $EnvContent = @"
NIVO_API_TOKEN=$ApiToken
NIVO_ENCRYPTION_KEY=$EncKey

NIVO_BIND=0.0.0.0
NIVO_PORT=8787
BARK_BIND=0.0.0.0
BARK_PORT=8085

HTTP_PROXY=$HttpProxy
HTTPS_PROXY=$HttpProxy
NO_PROXY=localhost,127.0.0.1,searxng,bark-server,nivo-feed-server,host.docker.internal

LLM_BASE_URL=$LlmBaseUrl
LLM_API_KEY=$LlmApiKey
LLM_MODEL=$LlmModel
LLM_TIMEOUT_MS=90000

FEED_HIGH_WATER=500
FEED_PULL_BATCH=25
FEED_REFILL_CHUNK=10
FEED_MAX_DAILY_ITEMS=1000
FEED_DEDUP_DAYS=7
FEED_EXPIRE_HOURS=72
FEED_REFILL_INTERVAL_SEC=900
FEED_LANGUAGE=zh-Hans

CONNECTOR_DEFAULT_MODE=read_only
CONNECTOR_PATROL_INTERVAL_SEC=600
CONNECTOR_APPROVAL_TTL_SEC=600

BARK_DEVICE_KEY=$BarkDeviceKey
BARK_MINIMAL_PRIVACY=$BarkPrivacy
NTFY_URL=
TELEGRAM_BOT_TOKEN=
TELEGRAM_CHAT_ID=

CLOUDFLARE_TUNNEL_TOKEN=
"@
    [System.IO.File]::WriteAllText($EnvFile, $EnvContent + "`n", (New-Object System.Text.UTF8Encoding($false)))
    Write-Info "Generated .env at $EnvFile"
    if (-not $LlmApiKey) {
        Write-Warn "LLM_API_KEY is empty. Edit $EnvFile and run 'docker compose up -d nivo-feed-server' when ready."
    }
}

if ($env:NIVO_SKIP_UP -eq "1") {
    Write-Info "NIVO_SKIP_UP=1 set; files installed to $InstallDir without starting Docker."
    return
}

# 4. Ensure firewall rule when running elevated
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if ($isAdmin) {
    $ruleName = "Nivo Feed Server"
    if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
        Write-Info "Adding Windows Firewall inbound rule for TCP 8787 and 8085..."
        New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Protocol TCP -LocalPort 8787,8085 -Action Allow | Out-Null
    }
} else {
    Write-Warn "Not running as Administrator. If your iPhone cannot connect over Wi-Fi, run in Admin PowerShell:"
    Write-Host '  New-NetFirewallRule -DisplayName "Nivo Feed Server" -Direction Inbound -Protocol TCP -LocalPort 8787,8085 -Action Allow'
}

# 5. Start Docker Compose stack
Write-Info "Starting Docker Compose stack in $InstallDir..."
Push-Location $InstallDir
try {
    docker compose up -d --build
    if ($LASTEXITCODE -ne 0) { throw "docker compose up failed." }
} finally {
    Pop-Location
}

# 6. Wait for health check
Write-Info "Waiting for health check at http://127.0.0.1:8787/health ..."
$Healthy = $false
for ($i = 0; $i -lt 20; $i++) {
    try {
        $resp = Invoke-RestMethod -Uri "http://127.0.0.1:8787/health" -TimeoutSec 3
        if ($resp.ok -eq $true) { $Healthy = $true; break }
    } catch {}
    Start-Sleep -Seconds 2
}

$LanIP = Get-LanIP
$SavedToken = (Get-Content $EnvFile | Where-Object { $_ -like "NIVO_API_TOKEN=*" } | Select-Object -First 1) -replace "^NIVO_API_TOKEN=", ""

Write-Host ""
if ($Healthy) {
    Write-Info "SUCCESS! Nivo Feed & Connector Server is up and healthy."
} else {
    Write-Warn "Containers started, but /health did not respond yet. Run: cd `"$InstallDir`"; docker compose logs -f nivo-feed-server"
}
Write-Host ""
Write-Host "  Install dir   : $InstallDir"
Write-Host "  Nivo App URL  : http://${LanIP}:8787"
Write-Host "  Bark Server   : http://${LanIP}:8085"
Write-Host "  Bearer Token  : $SavedToken"
Write-Host ""
Write-Host "  Next step on iPhone:"
Write-Host "    Nivo -> Settings -> Cloud Server -> enable 'Use Cloud Feed & Connectors'"
Write-Host "    Enter URL and Bearer Token above, then tap 'Test Connection'."
Write-Host "    (Outside home Wi-Fi, install Tailscale or set CLOUDFLARE_TUNNEL_TOKEN.)"
Write-Host ""
