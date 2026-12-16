# stop-servers.ps1
# Stop the servers install-servers.ps1 started (called by scripts\windows\test.ps1 when it's done).
# Each server runs under a hidden cmd window; taskkill /T stops that window and everything it started.
# The Ollama app keeps running if it started the Ollama server itself.

. "$PSScriptRoot\common.ps1"

Write-Host ""
Write-Host "== Stopping the servers"
foreach ($pidFile in Get-ChildItem -Path $Logs -Filter '*.pid' -ErrorAction SilentlyContinue) {
  $name = $pidFile.BaseName
  $id = (Get-Content $pidFile.FullName -Raw).Trim()
  # Windows reuses process ids: only stop it if it's still the cmd window we started.
  $process = Get-Process -Id $id -ErrorAction SilentlyContinue
  if ($process -and $process.ProcessName -eq 'cmd') {
    cmd /c "taskkill /PID $id /T /F >nul 2>&1"
    Write-Host "${name}: stopped"
  } else {
    Write-Host "${name}: was not running"
  }
  Remove-Item $pidFile.FullName
}
exit 0
