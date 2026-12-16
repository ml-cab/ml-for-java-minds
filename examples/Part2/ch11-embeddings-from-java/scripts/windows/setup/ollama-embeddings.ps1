# ollama-embeddings.ps1
# Serve embeddings with Ollama: POST /v1/embeddings on port 11434.
# If Ollama is not found, it is installed first with winget, then its server is started and the model is
# pulled. A second run reuses all of it.
#
# Ollama is a daemon: one server serves every model it has, chosen per request by name. So once the
# server is up and the model is pulled, this script is done and exits.
#
# Usage:   ollama-embeddings.ps1 --install              only install Ollama and start its server; print its path
#          ollama-embeddings.ps1 nomic-embed-text       pull the model, then exit: the daemon serves it

. "$PSScriptRoot\common.ps1"

if ($args.Count -ne 1) { Die "usage: ollama-embeddings.ps1 --install | <model-name>" }

function Test-ServerUp { cmd /c "ollama list >nul 2>&1"; return $LASTEXITCODE -eq 0 }

# --- 1. Install Ollama if missing ---------------------------------------------
if (-not (Have ollama)) {
  Log "Ollama not found, installing it..."
  Install-Winget 'Ollama.Ollama'
  if (-not (Have ollama)) { Die "Ollama is installed but not on PATH yet. Open a new terminal and run this again." }
}

# --- 2. Make sure the server is running ---------------------------------------
# The Ollama app usually starts the server at login. If it isn't up, start one in a hidden window.
if (-not (Test-ServerUp)) {
  Log "Starting the Ollama server..."
  New-Item -ItemType Directory -Force -Path $Logs | Out-Null
  $log = Join-Path $Logs 'ollama-serve.log'
  $server = Start-Process -FilePath 'cmd.exe' -ArgumentList "/c `"ollama serve > `"$log`" 2>&1`"" -WindowStyle Hidden -PassThru
  Set-Content -Path (Join-Path $Logs 'ollama-serve.pid') -Value $server.Id   # so stop-servers.ps1 can stop it
  for ($i = 0; $i -lt 30 -and -not (Test-ServerUp); $i++) { Start-Sleep -Seconds 1 }
  if (-not (Test-ServerUp)) {
    if (Test-Path $log) { Get-Content $log -Tail 20 | Out-Host }
    Die "the Ollama server did not start (see the output above)"
  }
}

if ($args[0] -eq '--install') {
  Log "Ollama: serving on http://127.0.0.1:11434"
  Write-Output (Get-Command ollama).Source
  exit 0
}

# --- 3. Serve the model: pull it unless it's already there ----------------------
$Model = $args[0]
$want = $Model
if (($want -split '/')[-1] -notmatch ':') { $want = "${want}:latest" }   # "ollama list" shows names with a tag
$pulled = (cmd /c "ollama list 2>nul") | Select-Object -Skip 1 | ForEach-Object { ($_ -split '\s+')[0] }
if ($pulled -contains $want) {
  Log "Model '$Model' is already pulled."
} else {
  Log "Pulling '$Model' from the Ollama registry..."
  & ollama pull $Model | Out-Host
  if ($LASTEXITCODE -ne 0) { Die "could not pull '$Model'. Check the name at https://ollama.com/library" }
}
Log "Serving '$Model' on http://127.0.0.1:11434/v1/embeddings"
exit 0
