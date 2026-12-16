# install-servers.ps1
# Install the three engines the example compares, fetch the models, start the servers in hidden windows
# and wait until each answers (called by scripts\windows\test.ps1). Safe to run again: finished steps are
# skipped, servers already up are left alone.
#
#   1. checks the tools: JDK 25+
#   2. the engines, each with its own script and the same "--install" flag:
#        Ollama     installed with winget, server started        ollama-embeddings.ps1 --install
#        llama.cpp  the prebuilt Windows CPU build, downloaded   llamacpp-embeddings.ps1 --install
#        Juno       source downloaded, built with JDK 25         juno-embeddings.ps1 --install
#   3. the models: nomic-embed-text pulled by Ollama, TinyLlama 1.1B Chat (Q4_K_M) from Hugging Face
#   4. the servers (logs in build\logs\, stopped by stop-servers.ps1)
#
# Usage:   install-servers.ps1 [all|nomic|chat]   (see scripts\windows\test.ps1)

. "$PSScriptRoot\common.ps1"

$Group = if ($args.Count -gt 0) { $args[0] } else { 'all' }
if (@('all', 'nomic', 'chat') -notcontains $Group) { Die "usage: install-servers.ps1 [all|nomic|chat]" }
Set-Location $Root
New-Item -ItemType Directory -Force -Path $Deps, $Models, $Logs | Out-Null

function Step([string]$Title) { Write-Host ""; Write-Host "== $Title" }

Step "1/4 Tools: JDK 25+"
if (-not (Have java)) { Die "no java on PATH. Install JDK 25: winget install EclipseAdoptium.Temurin.25.JDK" }
$major = Get-JavaMajor (Get-Command java).Source
if ($major -lt 25) { Die "JDK 25 or newer needed (Juno is built with it), found $major. Install it: winget install EclipseAdoptium.Temurin.25.JDK" }
Write-Host "ok: JDK $major"

Step "2/4 Engines: Ollama, llama.cpp, Juno"
$Ollama = & "$PSScriptRoot\ollama-embeddings.ps1" --install
if ($LASTEXITCODE -ne 0) { exit 1 }
Write-Host "ok: Ollama $Ollama"
$LlamaServer = & "$PSScriptRoot\llamacpp-embeddings.ps1" --install
if ($LASTEXITCODE -ne 0) { exit 1 }
Write-Host "ok: llama.cpp $LlamaServer"
$JunoHome = & "$PSScriptRoot\juno-embeddings.ps1" --install
if ($LASTEXITCODE -ne 0) { exit 1 }
Write-Host "ok: Juno $JunoHome"

# The paths settled on, for the engine scripts run on their own later.
# A path set in the environment stays ahead of the recorded one.
Set-Content -Path $EnvFile -Value @(
  "if (-not `$env:LLAMA_SERVER) { `$env:LLAMA_SERVER = '$LlamaServer' }",
  "if (-not `$env:JUNO_HOME) { `$env:JUNO_HOME = '$JunoHome' }"
)
$env:LLAMA_SERVER = $LlamaServer
$env:JUNO_HOME = $JunoHome

Step "3/4 Models"
& "$PSScriptRoot\ollama-embeddings.ps1" nomic-embed-text
if ($LASTEXITCODE -ne 0) { exit 1 }
$from = (cmd /c "ollama show nomic-embed-text --modelfile 2>nul") | Where-Object { $_ -match '^FROM ' } | Select-Object -First 1
$nomicBlob = ($from -replace '^FROM\s+', '').Trim()
if (-not (Test-Path $nomicBlob)) { Die "cannot read Ollama's nomic file: $nomicBlob" }
$nomic = Join-Path $Models 'nomic-embed-text-v1.5.f16.gguf'
if (-not (Test-Path $nomic)) {
  # A hard link needs no admin rights; across drives, fall back to a copy.
  try { New-Item -ItemType HardLink -Path $nomic -Target $nomicBlob | Out-Null } catch { Copy-Item $nomicBlob $nomic }
}
Write-Host "ok: $nomic -> Ollama's own copy (the same bytes for every engine)"
$tiny = Join-Path $Models 'tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf'
if (-not (Test-Path $tiny)) {
  Get-File 'https://huggingface.co/TheBloke/TinyLlama-1.1B-Chat-v1.0-GGUF/resolve/main/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf' $tiny
}
Write-Host "ok: $tiny"

Step "4/4 Servers ($Group)"
$Shell = (Get-Process -Id $PID).Path   # powershell.exe or pwsh.exe, whichever runs this
$script:Failed = $false

function Test-Port([string]$Port) {
  try { (Invoke-WebRequest -Uri "http://127.0.0.1:$Port/v1/models" -UseBasicParsing -TimeoutSec 2).StatusCode -eq 200 } catch { $false }
}

# Start-Server NAME PORT SCRIPT MODEL [POOLING]: in a hidden window, its output in build\logs\NAME.log
function Start-Server([string]$Name, [string]$Port, [string]$Script, [string]$Model, [string]$Pooling) {
  if (Test-Port $Port) { Write-Host "${Name}: already up on port $Port"; return }
  $log = Join-Path $Logs "$Name.log"
  $env:PORT = $Port
  $env:POOLING = $Pooling
  $command = "/c `"`"$Shell`" -NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\$Script`" `"$Model`" > `"$log`" 2>&1`""
  $server = Start-Process -FilePath 'cmd.exe' -ArgumentList $command -WindowStyle Hidden -PassThru
  Remove-Item Env:\PORT, Env:\POOLING -ErrorAction SilentlyContinue
  Set-Content -Path (Join-Path $Logs "$Name.pid") -Value $server.Id
  Write-Host -NoNewline "${Name}: starting on port $Port "
  for ($i = 0; $i -lt 120; $i++) {
    if (Test-Port $Port) { Write-Host "up"; return }
    Write-Host -NoNewline '.'
    Start-Sleep -Seconds 2
  }
  Write-Host "no answer after 4 minutes, see $log"
  $script:Failed = $true
}

Start-Server 'ollama' '11434' 'ollama-embeddings.ps1' 'nomic-embed-text'
if ($Group -ne 'chat') {
  Start-Server 'llamacpp-nomic' '8091' 'llamacpp-embeddings.ps1' $nomic 'mean'
  Start-Server 'juno-nomic' '8081' 'juno-embeddings.ps1' 'nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0'
}
if ($Group -ne 'nomic') {
  Start-Server 'llamacpp-tinyllama' '8090' 'llamacpp-embeddings.ps1' $tiny 'mean'
  Start-Server 'juno-tinyllama' '8080' 'juno-embeddings.ps1' $tiny
}

if ($script:Failed) { Die "a server did not start, see build\logs\" }
Step "Servers up"
exit 0
