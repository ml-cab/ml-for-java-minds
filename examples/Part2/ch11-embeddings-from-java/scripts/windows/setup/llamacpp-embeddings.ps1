# llamacpp-embeddings.ps1
# Serve embeddings from a GGUF file with llama.cpp's llama-server: POST /v1/embeddings on PORT.
# If llama-server.exe is not found, the official prebuilt Windows CPU build is downloaded first (into
# build\deps\llama.cpp), so no compiler is needed. A second run reuses it.
#
# Usage:   llamacpp-embeddings.ps1 --install                only find or download llama-server; print its path
#          llamacpp-embeddings.ps1 C:\path\to\model.gguf    serve the file, in the foreground
# Env:     LLAMA_SERVER  your llama-server.exe (default: build\deps\env.ps1, PATH, build\deps\, else downloaded)
#          PORT          API port (default: 8090)
#          POOLING       mean | cls | last (default: mean); for an embedding model, what its file declares

. "$PSScriptRoot\common.ps1"

if ($args.Count -ne 1) { Die "usage: llamacpp-embeddings.ps1 --install | C:\path\to\model.gguf" }
$Port    = if ($env:PORT) { $env:PORT } else { '8090' }
$Pooling = if ($env:POOLING) { $env:POOLING } else { 'mean' }
$Home_   = Join-Path $Deps 'llama.cpp'

# --- 1. llama-server.exe: find it, or download the prebuilt release --------------
function Find-LlamaServer {
  if ($env:LLAMA_SERVER) { return $env:LLAMA_SERVER }
  $onPath = Get-Command llama-server -ErrorAction SilentlyContinue
  if ($onPath) { return $onPath.Source }
  if (Test-Path $Home_) {
    $found = Get-ChildItem -Path $Home_ -Recurse -Filter 'llama-server.exe' | Select-Object -First 1
    if ($found) { return $found.FullName }
  }
  return $null
}

function Install-LlamaServer {
  $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }
  # Not /releases/latest: that can point at a tag without binaries. Take the newest release that has them.
  $releases = Invoke-RestMethod -Uri 'https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=10' -UseBasicParsing
  $asset = $null
  foreach ($release in $releases) {
    $asset = $release.assets | Where-Object { $_.name -like "*-bin-win-cpu-$arch.zip" } | Select-Object -First 1
    if ($asset) { break }
  }
  if (-not $asset) { Die "no prebuilt Windows CPU build ($arch) found in the latest llama.cpp releases" }
  $zip = Join-Path $Deps $asset.name
  Get-File $asset.browser_download_url $zip
  Log "Unpacking $($asset.name) into $Home_ ..."
  Expand-Archive -Path $zip -DestinationPath $Home_ -Force
  Remove-Item $zip
}

$Bin = Find-LlamaServer
if (-not $Bin) {
  Log "llama-server not found, downloading the prebuilt Windows CPU build of llama.cpp..."
  Install-LlamaServer
  $Bin = Find-LlamaServer
}
if (-not $Bin -or -not (Test-Path $Bin)) { Die "llama-server.exe not found: $Bin" }

if ($args[0] -eq '--install') {
  Log "llama-server: $Bin"
  Write-Output $Bin
  exit 0
}

# --- 2. Serve the model -----------------------------------------------------------
if (-not (Test-Path $args[0] -PathType Leaf)) { Die "model file not found: $($args[0])" }
$Model = (Resolve-Path $args[0]).Path
Log "Serving $(Split-Path $Model -Leaf) on http://127.0.0.1:$Port/v1/embeddings ($Pooling pooling)"
& $Bin -m $Model --embeddings --pooling $Pooling --host 127.0.0.1 --port $Port
exit $LASTEXITCODE
