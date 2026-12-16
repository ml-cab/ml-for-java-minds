# run-tests.ps1
# Run the example's tests (called by scripts\windows\test.ps1):
#
#   1. unit tests: the client against a stub server, offline (mvn test; Maven from PATH, or the copy
#      juno-embeddings.ps1 downloaded into build\deps\maven; skipped if there is neither)
#   2. the comparison: Embeddings101.java against every server install-servers.ps1 started.
#      A server that isn't running prints "not running".

. "$PSScriptRoot\common.ps1"
Set-Location $Root

function Step([string]$Title) { Write-Host ""; Write-Host "== $Title" }

Step "Unit tests (offline, no server needed)"
$mvn = Get-Command mvn -ErrorAction SilentlyContinue
if ($mvn) { $mvn = $mvn.Source } else {
  $mvn = Get-ChildItem -Path (Join-Path $Deps 'maven') -Recurse -Filter 'mvn.cmd' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($mvn) { $mvn = $mvn.FullName }
}
if ($mvn) {
  & $mvn -q test | Out-Host
  if ($LASTEXITCODE -ne 0) { Die "unit tests failed" }
  Write-Host "ok: unit tests passed"
} else {
  Write-Host "skipped: Maven is not installed"
}

Step "Comparison: one request, several engines"
& java src\main\java\Embeddings101.java
exit $LASTEXITCODE
