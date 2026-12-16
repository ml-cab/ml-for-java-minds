# common.ps1
# Helpers shared by the setup scripts: dot-source it with  . "$PSScriptRoot\common.ps1"
# Written for Windows PowerShell 5.1, which every Windows 10 and 11 has, so: ASCII only, no PowerShell 7 syntax.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is very slow with its progress bar on
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$Root   = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path   # the example folder
$Deps   = Join-Path $Root 'build\deps'
$Models = Join-Path $Root 'build\models'
$Logs   = Join-Path $Root 'build\logs'

function Log([string]$Message) { [Console]::Error.WriteLine(">> $Message") }
function Die([string]$Message) { [Console]::Error.WriteLine("Error: $Message"); exit 1 }
function Have([string]$Command) { [bool](Get-Command $Command -ErrorAction SilentlyContinue) }

# After an installer changes PATH, pick the new PATH up in this session too.
function Update-Path {
  $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
}

# Install a package with winget, or say what to install by hand.
function Install-Winget([string]$Id) {
  if (-not (Have winget)) { Die "winget is missing. Install '$Id' yourself and run this again." }
  Log "Installing $Id with winget (Windows may ask for permission)..."
  winget install --id $Id --exact --silent --accept-source-agreements --accept-package-agreements | Out-Host
  Update-Path
}

# Download a file, through a .part file so a broken download never looks finished.
function Get-File([string]$Url, [string]$Destination) {
  Log "Downloading $Url ..."
  New-Item -ItemType Directory -Force -Path (Split-Path $Destination) | Out-Null
  Invoke-WebRequest -Uri $Url -OutFile "$Destination.part" -UseBasicParsing
  Move-Item -Force "$Destination.part" $Destination
}

# The major version of a java.exe, or 0. Through cmd, because Windows PowerShell turns a native
# program's stderr into errors, and "java -version" writes to stderr.
function Get-JavaMajor([string]$Java) {
  $out = cmd /c "`"$Java`" -XshowSettings:properties -version 2>&1"
  foreach ($line in $out) {
    if ($line -match 'java\.specification\.version\s*=\s*(\d+)') { return [int]$Matches[1] }
  }
  return 0
}

# Paths that install-servers.ps1 recorded. A path set in the environment wins.
$EnvFile = Join-Path $Deps 'env.ps1'
if (Test-Path $EnvFile) { . $EnvFile }
