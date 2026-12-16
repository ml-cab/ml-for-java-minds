# test.ps1
# The one command for this example, on Windows 10 or 11. Run it from anywhere:
#
#   powershell -ExecutionPolicy Bypass -File scripts\windows\test.ps1
#
#   1. installs what isn't installed: Ollama, llama.cpp, Juno and the models   (setup\install-servers.ps1)
#   2. starts the servers that aren't running, and waits until each answers    (setup\install-servers.ps1)
#   3. runs the tests: the offline unit tests, then the comparison             (setup\run-tests.ps1)
#   4. shuts the servers down again, even when a test fails                    (setup\stop-servers.ps1)
#
# Usage:   test.ps1          all servers (about 5 GB of memory)
#          test.ps1 nomic    Ollama, llama.cpp and Juno serving nomic-embed-text
#          test.ps1 chat     Ollama with nomic, llama.cpp and Juno serving TinyLlama
# Already have llama-server.exe or Juno? Point at them and those installs are skipped:
#   $env:LLAMA_SERVER = 'C:\path\to\llama-server.exe'; $env:JUNO_HOME = 'C:\path\to\juno'

$ErrorActionPreference = 'Stop'
$Setup = Join-Path $PSScriptRoot 'setup'
$Group = if ($args.Count -gt 0) { $args[0] } else { 'all' }
if (@('all', 'nomic', 'chat') -notcontains $Group) { Write-Host "Usage: test.ps1 [all|nomic|chat]"; exit 1 }

$code = 1
try {
  & "$Setup\install-servers.ps1" $Group
  if ($LASTEXITCODE -eq 0) {
    & "$Setup\run-tests.ps1"
    $code = $LASTEXITCODE
  }
} finally {
  & "$Setup\stop-servers.ps1"
}
exit $code
