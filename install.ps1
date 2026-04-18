#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Write-Host ""
Write-Host "  +======================================+" -ForegroundColor Cyan
Write-Host "  |   Sales Pipeline Copilot Installer   |" -ForegroundColor Cyan
Write-Host "  +======================================+" -ForegroundColor Cyan
Write-Host ""

# -- Check Node.js --
$nodePath = $null
try { $nodePath = (Get-Command node -ErrorAction Stop).Source } catch {}

if (-not $nodePath) {
    # Check common nvm-windows location
    $nvmNode = Get-ChildItem "$env:APPDATA\nvm\v*\node.exe" -ErrorAction SilentlyContinue | Sort-Object | Select-Object -Last 1
    if ($nvmNode) { $nodePath = $nvmNode.FullName }
}

if (-not $nodePath) {
    Write-Host "X Node.js is required. Install from https://nodejs.org" -ForegroundColor Red
    exit 1
}

$nodeVersion = & $nodePath -p "process.versions.node.split('.')[0]"
if ([int]$nodeVersion -lt 18) {
    $fullVer = & $nodePath -p "process.versions.node"
    Write-Host "X Node.js 18+ required (found v$fullVer)" -ForegroundColor Red
    exit 1
}
$fullVer = & $nodePath -p "process.versions.node"
Write-Host "OK Node.js v$fullVer" -ForegroundColor Green

$npmPath = Join-Path (Split-Path $nodePath) "npm.cmd"
$installDir = Join-Path $env:USERPROFILE "dev\spc"
$githubRepo = if ($env:SPC_GITHUB_REPO) { $env:SPC_GITHUB_REPO } else { "gbnpltd/spc" }

Write-Host ""
Write-Host "Install directory: $installDir"

# -- GitHub PAT --
Write-Host ""
Write-Host "A GitHub Personal Access Token is needed to access the private repo."
Write-Host "Create one at: https://github.com/settings/tokens"
Write-Host "Required: Fine-grained token > Repository access: spc > Contents: Read-only"
Write-Host ""
$githubPat = Read-Host "GitHub PAT"

if (-not $githubPat) {
    Write-Host "X GitHub PAT is required" -ForegroundColor Red
    exit 1
}

# -- Get latest release --
Write-Host ""
Write-Host "Checking latest version..."
$headers = @{ Authorization = "token $githubPat"; "User-Agent" = "spc-installer" }
try {
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$githubRepo/releases/latest" -Headers $headers
} catch {
    Write-Host "X Failed to reach GitHub API. Check your PAT and try again." -ForegroundColor Red
    exit 1
}

$latest = $release.tag_name -replace '^v', ''
$asset = $release.assets | Where-Object { $_.name -like "*.tar.gz" } | Select-Object -First 1
Write-Host "OK Latest version: v$latest" -ForegroundColor Green

# -- Download and extract --
Write-Host "Downloading..."
New-Item -ItemType Directory -Path $installDir -Force | Out-Null
$tmpFile = Join-Path $env:TEMP "spc-install.tar.gz"

$downloadHeaders = @{
    Authorization = "token $githubPat"
    Accept = "application/octet-stream"
    "User-Agent" = "spc-installer"
}
Invoke-WebRequest -Uri $asset.url -Headers $downloadHeaders -OutFile $tmpFile

# Extract using tar (available on Windows 10+)
tar xzf $tmpFile -C $installDir --strip-components=1
Remove-Item $tmpFile -Force
Write-Host "OK Extracted to $installDir" -ForegroundColor Green

Set-Location $installDir

# -- Install dependencies --
Write-Host "Installing dependencies..."
& $npmPath install --omit=dev 2>&1 | Select-Object -Last 1
Write-Host "OK Dependencies installed" -ForegroundColor Green

# -- Credentials --
Write-Host ""
Write-Host "-- API Credentials --" -ForegroundColor Cyan
Write-Host ""
$gleanToken = Read-Host "Glean API Token"
$anthropicKey = Read-Host "Anthropic API Key (optional, Enter to skip)"

$envContent = @"
GLEAN_API_TOKEN=$gleanToken
GITHUB_PAT=$githubPat
SPC_GITHUB_REPO=$githubRepo
"@

if ($anthropicKey) {
    $envContent += "`nANTHROPIC_API_KEY=$anthropicKey"
}

Set-Content -Path ".env" -Value $envContent
Write-Host "OK Credentials saved" -ForegroundColor Green

# -- Salesforce config --
Write-Host ""
Write-Host "-- Salesforce Setup --" -ForegroundColor Cyan
Write-Host ""
$sfOwnerId = Read-Host "Your Salesforce OwnerId (ask Nic if unsure)"

New-Item -ItemType Directory -Path "config" -Force | Out-Null
New-Item -ItemType Directory -Path "data" -Force | Out-Null

$configContent = @"
salesforce:
  owner_id: "$sfOwnerId"

dashboard:
  enabled: true
  port: 3456

glean:
  base_url: "https://mews-be.glean.com"
  account_context:
    enabled: true
    lookback_days: 7
    max_accounts: 7
  competitor_intel:
    enabled: true
  call_assist:
    reasoning_model: claude-sonnet-4-6
"@

Set-Content -Path "config\config.yaml" -Value $configContent
Write-Host "OK Config saved" -ForegroundColor Green

# -- Windows Task Scheduler (auto-start on login) --
Write-Host ""
Write-Host "Setting up auto-start..."
$taskName = "SPC Dashboard"
$action = New-ScheduledTaskAction -Execute $nodePath -Argument "server.js" -WorkingDirectory $installDir
$trigger = New-ScheduledTaskTrigger -AtLogon
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Force | Out-Null
Write-Host "OK Auto-start configured via Task Scheduler" -ForegroundColor Green

# -- Start --
Write-Host ""
Write-Host "Starting SPC dashboard..."
Start-Process -FilePath $nodePath -ArgumentList "server.js" -WorkingDirectory $installDir -WindowStyle Hidden
Start-Sleep -Seconds 3

try {
    $null = Invoke-WebRequest -Uri "http://localhost:3456/" -UseBasicParsing -TimeoutSec 5
    Write-Host "OK Dashboard running at http://localhost:3456" -ForegroundColor Green
    Start-Process "http://localhost:3456"
} catch {
    Write-Host "  Server starting... open http://localhost:3456 in a moment"
}

Write-Host ""
Write-Host "Triggering initial Salesforce sync..."
try { Invoke-WebRequest -Uri "http://localhost:3456/api/sync" -Method Post -UseBasicParsing -TimeoutSec 10 | Out-Null } catch {}

Write-Host ""
Write-Host "  +======================================+" -ForegroundColor Cyan
Write-Host "  |       Installation complete!         |" -ForegroundColor Cyan
Write-Host "  |                                      |" -ForegroundColor Cyan
Write-Host "  |  Dashboard: http://localhost:3456    |" -ForegroundColor Cyan
Write-Host "  |  Install:   ~\dev\spc               |" -ForegroundColor Cyan
Write-Host "  |  Auto-starts on login                |" -ForegroundColor Cyan
Write-Host "  +======================================+" -ForegroundColor Cyan
Write-Host ""
