# ============================================================
# RAG AI TEACHING ASSISTANT - AZURE APP SERVICE DEPLOYMENT
# Run: .\deploy.ps1
# ============================================================

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

# ---------------- CONFIGURATION ----------------

$Location = "centralindia"
$ResourceGroup = "rg-rag-teaching-assistant"
$PlanName = "plan-rag-teaching"
$Runtime = "PYTHON:3.12"
$Sku = "B1"
$Port = "8000"

Write-Host "`n======================================" -ForegroundColor Cyan
Write-Host " RAG AI TEACHING ASSISTANT DEPLOYMENT"
Write-Host "======================================`n" -ForegroundColor Cyan

# ---------------- HELPER ----------------

function Run-Az {
    param([string[]]$Arguments)

    & az @Arguments

    if ($LASTEXITCODE -ne 0) {
        throw "Azure CLI command failed: az $($Arguments -join ' ')"
    }
}

# ---------------- PROJECT PATH ----------------

$ProjectPath = Read-Host "Enter full project folder path"

if (!(Test-Path $ProjectPath -PathType Container)) {
    throw "Project folder not found."
}

$ProjectPath = (Resolve-Path $ProjectPath).Path

if (!(Test-Path (Join-Path $ProjectPath "requirements.txt"))) {
    throw "requirements.txt not found in project root."
}

$Requirements = Get-Content (Join-Path $ProjectPath "requirements.txt") -Raw

# ---------------- DETECT APPLICATION ----------------

$Startup = $null

if ($Requirements -match "(?im)^\s*streamlit([<=>~!; ].*)?$") {

    if (Test-Path (Join-Path $ProjectPath "app.py")) {
        $Startup = "python -m streamlit run app.py --server.address 0.0.0.0 --server.port 8000 --server.headless true"
    }

}
elseif ($Requirements -match "(?im)^\s*fastapi([<=>~!; ].*)?$") {

    if ($Requirements -notmatch "(?im)^\s*uvicorn([<=>~!; ].*)?$") {
        throw "FastAPI detected. Add uvicorn[standard] to requirements.txt."
    }

    if (Test-Path (Join-Path $ProjectPath "backend/main.py")) {
        $Startup = "python -m uvicorn backend.main:app --host 0.0.0.0 --port 8000"
    }
    elseif (Test-Path (Join-Path $ProjectPath "main.py")) {
        $Startup = "python -m uvicorn main:app --host 0.0.0.0 --port 8000"
    }
    elseif (Test-Path (Join-Path $ProjectPath "app.py")) {
        $Startup = "python -m uvicorn app:app --host 0.0.0.0 --port 8000"
    }

}
elseif ($Requirements -match "(?im)^\s*flask([<=>~!; ].*)?$") {

    if ($Requirements -notmatch "(?im)^\s*gunicorn([<=>~!; ].*)?$") {
        throw "Flask detected. Add gunicorn to requirements.txt."
    }

    if (Test-Path (Join-Path $ProjectPath "app.py")) {
        $Startup = "gunicorn --bind=0.0.0.0:8000 --timeout 600 app:app"
    }

}

if (!$Startup) {
    throw "Could not detect the application. Check requirements.txt and entry-point file."
}

Write-Host "Detected startup command:" -ForegroundColor Green
Write-Host $Startup

# ---------------- AZURE CLI CHECK ----------------

if (!(Get-Command az -ErrorAction SilentlyContinue)) {
    throw "Azure CLI is missing. Install it from https://aka.ms/installazurecliwindows"
}

Write-Host "`nChecking Azure login..." -ForegroundColor Yellow

$Account = az account show --output json 2>$null

if ($LASTEXITCODE -ne 0) {
    az login

    if ($LASTEXITCODE -ne 0) {
        throw "Azure login failed."
    }
}

$Subscription = az account show --query id -o tsv

if ($LASTEXITCODE -ne 0 -or !$Subscription) {
    throw "Unable to read Azure subscription."
}

Write-Host "Connected subscription: $Subscription" -ForegroundColor Green

# ---------------- UNIQUE WEB APP NAME ----------------

$Suffix = Get-Random -Minimum 1000 -Maximum 9999
$AppName = "rag-teaching-$Suffix"

Write-Host "`nWeb App Name: $AppName" -ForegroundColor Cyan

# ---------------- CREATE RESOURCE GROUP ----------------

Write-Host "`nCreating Resource Group..." -ForegroundColor Yellow

Run-Az @(
    "group", "create",
    "--name", $ResourceGroup,
    "--location", $Location
)

# ---------------- CREATE APP SERVICE PLAN ----------------

Write-Host "`nCreating App Service Plan..." -ForegroundColor Yellow

Run-Az @(
    "appservice", "plan", "create",
    "--name", $PlanName,
    "--resource-group", $ResourceGroup,
    "--location", $Location,
    "--sku", $Sku,
    "--is-linux"
)

# ---------------- CREATE WEB APP ----------------

Write-Host "`nCreating Azure Web App..." -ForegroundColor Yellow

Run-Az @(
    "webapp", "create",
    "--name", $AppName,
    "--resource-group", $ResourceGroup,
    "--plan", $PlanName,
    "--runtime", $Runtime
)

# ---------------- APPLICATION SETTINGS ----------------

Write-Host "`nConfiguring App Service..." -ForegroundColor Yellow

Run-Az @(
    "webapp", "config", "appsettings", "set",
    "--resource-group", $ResourceGroup,
    "--name", $AppName,
    "--settings",
    "SCM_DO_BUILD_DURING_DEPLOYMENT=true",
    "PYTHONUNBUFFERED=1",
    "WEBSITES_PORT=$Port"
)

# Configure startup command

Run-Az @(
    "webapp", "config", "set",
    "--resource-group", $ResourceGroup,
    "--name", $AppName,
    "--startup-file", $Startup
)

# ---------------- OPTIONAL API KEYS ----------------

Write-Host "`nEnter API keys if your application needs them."
Write-Host "Press Enter to skip any key." -ForegroundColor DarkGray

$AppSettings = @()

$KeyNames = @(
    "GEMINI_API_KEY",
    "GROQ_API_KEY",
    "OPENAI_API_KEY",
    "HF_TOKEN"
)

foreach ($KeyName in $KeyNames) {

    $Secret = Read-Host "Enter $KeyName (optional)" -AsSecureString

    if ($Secret.Length -gt 0) {
        $Pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secret)

        try {
            $PlainSecret = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($Pointer)
            $AppSettings += "$KeyName=$PlainSecret"
        }
        finally {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($Pointer)
        }
    }
}

if ($AppSettings.Count -gt 0) {

    Run-Az @(
        "webapp", "config", "appsettings", "set",
        "--resource-group", $ResourceGroup,
        "--name", $AppName,
        "--settings"
    ) + $AppSettings

}

# ---------------- PREPARE DEPLOYMENT ZIP ----------------

Write-Host "`nPreparing project files..." -ForegroundColor Yellow

$TempFolder = Join-Path $env:TEMP "rag-azure-deploy"
$ZipPath = Join-Path $env:TEMP "rag-teaching-deploy.zip"

if (Test-Path $TempFolder) {
    Remove-Item $TempFolder -Recurse -Force
}

if (Test-Path $ZipPath) {
    Remove-Item $ZipPath -Force
}

New-Item -ItemType Directory -Path $TempFolder | Out-Null

# Exclude local environments, secrets and raw lecture media.
$ExcludeDirectories = @(
    ".git",
    ".venv",
    "venv",
    "__pycache__",
    ".idea",
    ".vscode",
    "node_modules",
    "videos",
    "audio",
    "whisper"
)

$ExcludeFiles = @(
    ".env",
    ".env.*",
    "*.mp4",
    "*.mp3",
    "*.wav",
    "*.pyc"
)

$RoboArgs = @(
    $ProjectPath,
    $TempFolder,
    "/E",
    "/R:2",
    "/W:2",
    "/NFL",
    "/NDL",
    "/NJH",
    "/NJS"
)

foreach ($Folder in $ExcludeDirectories) {
    $RoboArgs += @("/XD", (Join-Path $ProjectPath $Folder))
}

foreach ($File in $ExcludeFiles) {
    $RoboArgs += @("/XF", $File)
}

& robocopy @RoboArgs

if ($LASTEXITCODE -ge 8) {
    throw "Project packaging failed."
}

Compress-Archive `
    -Path (Join-Path $TempFolder "*") `
    -DestinationPath $ZipPath `
    -CompressionLevel Optimal

Write-Host "Deployment ZIP created." -ForegroundColor Green

# ---------------- DEPLOY TO AZURE ----------------

Write-Host "`nDeploying application to Azure..." -ForegroundColor Yellow

Run-Az @(
    "webapp", "deploy",
    "--resource-group", $ResourceGroup,
    "--name", $AppName,
    "--src-path", $ZipPath,
    "--type", "zip"
)

# ---------------- RESTART APP ----------------

Write-Host "`nRestarting application..." -ForegroundColor Yellow

Run-Az @(
    "webapp", "restart",
    "--resource-group", $ResourceGroup,
    "--name", $AppName
)

# ---------------- FINAL URL ----------------

$LiveURL = "https://$AppName.azurewebsites.net"

Write-Host "`n======================================" -ForegroundColor Green
Write-Host " AZURE DEPLOYMENT COMMANDS COMPLETED"
Write-Host "======================================" -ForegroundColor Green

Write-Host "`nApplication URL:" -ForegroundColor Cyan
Write-Host $LiveURL -ForegroundColor Green

Write-Host "`nResource Group: $ResourceGroup"
Write-Host "App Service: $AppName"
Write-Host "Region: $Location"

Write-Host "`nOpening application in browser..."

Start-Process $LiveURL

Write-Host "`nCheck deployment logs using:" -ForegroundColor Yellow

Write-Host "az webapp log tail --resource-group $ResourceGroup --name $AppName"

Write-Host "`nDeployment script finished."