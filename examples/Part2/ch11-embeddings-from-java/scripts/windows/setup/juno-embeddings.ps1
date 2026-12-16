# juno-embeddings.ps1
# Serve embeddings with Juno's OpenAI-compatible server: POST /v1/embeddings on PORT.
# If Juno is not found, its source is downloaded and built first (into build\deps\juno). The build needs
# JDK 25 (installed with winget if missing) and Maven (downloaded into build\deps\maven if missing).
# A second run reuses the build.
#
# An embedding model has embeddings on by itself and uses the pooling its file declares. A chat model
# pools its hidden state: mean by default, or x_juno_pooling per request.
#
# Usage:   juno-embeddings.ps1 --install                                  only find or build Juno; print its folder
#          juno-embeddings.ps1 C:\path\to\model.gguf                      serve a local file, in the foreground
#          juno-embeddings.ps1 nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0   serve a Hugging Face reference
# Env:     JUNO_HOME  your Juno checkout (default: build\deps\env.ps1, build\deps\juno, else downloaded and built)
#          JAVA_HOME  a JDK 25 or newer (default: found on the machine, else installed)
#          PORT       API port (default: 8080)

. "$PSScriptRoot\common.ps1"

if ($args.Count -ne 1) { Die "usage: juno-embeddings.ps1 --install | C:\path\to\model.gguf | <hf-repo>:<quant>" }
$Port = if ($env:PORT) { $env:PORT } else { '8080' }
$MavenVersion = '3.9.9'

# --- 1. A JDK 25 or newer: Juno is built and run with it ------------------------
function Test-Jdk25([string]$JdkHome) {
  if (-not $JdkHome -or -not (Test-Path (Join-Path $JdkHome 'bin\javac.exe'))) { return $false }
  return (Get-JavaMajor (Join-Path $JdkHome 'bin\java.exe')) -ge 25
}

function Find-Jdk25 {
  if (Test-Jdk25 $env:JAVA_HOME) { return $env:JAVA_HOME }
  $javac = Get-Command javac -ErrorAction SilentlyContinue
  if ($javac) {
    $jdkHome = Split-Path (Split-Path $javac.Source)
    if (Test-Jdk25 $jdkHome) { return $jdkHome }
  }
  foreach ($vendor in 'Eclipse Adoptium', 'Java', 'Microsoft', 'Amazon Corretto', 'Zulu') {
    $dir = Join-Path $env:ProgramFiles $vendor
    if (Test-Path $dir) {
      foreach ($jdk in Get-ChildItem -Path $dir -Directory) {
        if (Test-Jdk25 $jdk.FullName) { return $jdk.FullName }
      }
    }
  }
  return $null
}

$Jdk = Find-Jdk25
if (-not $Jdk) {
  Log "No JDK 25 or newer found."
  Install-Winget 'EclipseAdoptium.Temurin.25.JDK'
  $Jdk = Find-Jdk25
  if (-not $Jdk) { Die "JDK 25 still not found. Install one from https://adoptium.net and set JAVA_HOME." }
}
$env:JAVA_HOME = $Jdk
$env:Path = "$Jdk\bin;$env:Path"

# --- 2. Juno: find a checkout, or download the source; build it if it isn't built --
if ($env:JUNO_HOME) {
  if (-not (Test-Path (Join-Path $env:JUNO_HOME 'juno.bat'))) { Die "no Juno launcher at $env:JUNO_HOME\juno.bat. Set JUNO_HOME to your Juno checkout." }
  $JunoHome = $env:JUNO_HOME
} elseif (Test-Path (Join-Path $Deps 'juno\juno.bat')) {
  $JunoHome = Join-Path $Deps 'juno'
} else {
  Log "Juno not found, downloading its source into $Deps\juno ..."
  $zip = Join-Path $Deps 'juno.zip'
  Get-File 'https://github.com/ml-cab/juno/archive/HEAD.zip' $zip   # the default branch, like git clone
  $unpacked = Join-Path $Deps 'juno-src'
  Expand-Archive -Path $zip -DestinationPath $unpacked -Force
  Move-Item -Path (Get-ChildItem -Path $unpacked -Directory | Select-Object -First 1).FullName -Destination (Join-Path $Deps 'juno')
  Remove-Item -Recurse -Force $zip, $unpacked
  $JunoHome = Join-Path $Deps 'juno'
}

if (-not (Get-ChildItem -Path (Join-Path $JunoHome 'juno-player\target') -Filter 'juno-player*.jar' -ErrorAction SilentlyContinue)) {
  $mvn = Get-Command mvn -ErrorAction SilentlyContinue
  if ($mvn) { $mvn = $mvn.Source } else {
    $mvn = Join-Path $Deps "maven\apache-maven-$MavenVersion\bin\mvn.cmd"
    if (-not (Test-Path $mvn)) {
      $zip = Join-Path $Deps 'maven.zip'
      Get-File "https://archive.apache.org/dist/maven/maven-3/$MavenVersion/binaries/apache-maven-$MavenVersion-bin.zip" $zip
      Expand-Archive -Path $zip -DestinationPath (Join-Path $Deps 'maven') -Force
      Remove-Item $zip
    }
  }
  Log "Building Juno in $JunoHome with Maven (a few minutes)..."
  Push-Location $JunoHome
  & $mvn -q clean package -DskipTests | Out-Host
  $built = $LASTEXITCODE
  Pop-Location
  if ($built -ne 0) { Die "the Juno build failed (Maven exit code $built)" }
}

if ($args[0] -eq '--install') {
  Log "Juno: $JunoHome (JDK: $Jdk)"
  Write-Output $JunoHome
  exit 0
}

# --- 3. Serve the model: a local file, or a Hugging Face reference -----------------
$model = $args[0]
if (Test-Path $model -PathType Leaf) {
  $ModelArgs = @('--model-path', (Resolve-Path $model).Path)
} elseif ($model -match '^[^\\:.][^\\:]*/[^\\]+$') {
  $ModelArgs = @('--hf', $model)
} else {
  Die "model file not found: $model"
}

Log "Serving on http://127.0.0.1:$Port/v1/embeddings"
Push-Location $JunoHome
& .\juno.bat local @ModelArgs --api-port $Port --embeddings
$code = $LASTEXITCODE
Pop-Location
exit $code
