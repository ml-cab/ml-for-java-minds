# Chapter 11 example: one embeddings client, several engines

This is the example for [Chapter 11: Embeddings from Java](https://github.com/ml-cab/ml-for-java-minds/blob/master/part2/11-embeddings-from-java.md).
One file, `Embeddings101.java`, nothing but the JDK. It embeds 8 support tickets and 6 queries that share no keyword
with their answer, on 9 server configurations, and scores each one:
**top-1** (right ticket ranked first) and **mean margin** (right ticket's score minus the best wrong one's).

## 1. Get the code

```bash
git clone --depth 1 https://github.com/ml-cab/ml-for-java-minds
cd ml-for-java-minds/examples/Part2/ch11-embeddings-from-java
```

No git on Windows? Download [the repository as a zip](https://github.com/ml-cab/ml-for-java-minds/archive/HEAD.zip),
unpack it, and in PowerShell `cd` into its `examples\Part2\ch11-embeddings-from-java` folder.

## 2. Run it: one command

From the example folder, on Debian or Ubuntu:

```bash
scripts/debian/test.sh          # all servers, about 5 GB of memory
scripts/debian/test.sh nomic    # or one group at a time on a small machine
scripts/debian/test.sh chat
```

On Windows 10 or 11, in PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\windows\test.ps1          # all servers
powershell -ExecutionPolicy Bypass -File scripts\windows\test.ps1 nomic    # or one group at a time
powershell -ExecutionPolicy Bypass -File scripts\windows\test.ps1 chat
```

That's the only script you need. It also works from any other folder, by its full path. It does four things:

1. **Installs** what isn't installed yet: Ollama, llama.cpp, Juno and the models.
2. **Starts** the servers that aren't running, and waits until each one answers.
3. **Tests**: first the offline unit tests (the client against a stub server), then the comparison of all engines.
4. **Shuts down** the servers again, even when a test fails.

The first run builds Juno (and on Linux, llama.cpp too), so it takes a few minutes. Run it again, and it skips
what's done.

## 3. HOWTO: the environment

### What you need

- **Debian or Ubuntu**, or **Windows 10 or 11** with winget (it comes with Windows). The Linux scripts were written
  and run on Linux Mint 22. On other Linux distributions they still work, but install the build tools below yourself.
- **JDK 25+.** Juno is built with JDK 25, so that's the one JDK for everything here. On Linux, also curl.
- **About 5 GB of free memory** for all servers at once. Less than that? Run one group at a time.
- **About 1 GB of disk for the models** (TinyLlama 637 MB, nomic 262 MB), plus the llama.cpp and Juno builds.

Everything else gets installed for you. On Linux, missing build tools (git, cmake, a C++ compiler, Maven) come
from `apt-get`, so expect a sudo prompt. On Windows, Ollama comes from winget, and everything else is downloaded
into `build\`, so expect a permission prompt for Ollama only.

### What gets installed, step by step

`test.sh` and `test.ps1` hand the work to the scripts in `scripts/debian/setup/` and `scripts\windows\setup\`.
Three engines, three scripts, and they all work the same way: `<engine>-embeddings --install` installs the engine
if it's missing, and `<engine>-embeddings <model>` serves a model.

On Debian or Ubuntu:

| Step | What happens | By hand |
|---|---|---|
| 1 | Checks the tools: JDK 25+ and curl | `sudo apt-get install -y openjdk-25-jdk curl` |
| 2 | Installs Ollama with its official script and starts its server (`ollama-embeddings.sh --install`) | `curl -fsSL https://ollama.com/install.sh \| sh` |
| 2 | Clones and builds llama.cpp's `llama-server` for the CPU into `build/deps/` (`llamacpp-embeddings.sh --install`) | `git clone --depth 1 https://github.com/ggml-org/llama.cpp` then `cmake -B build -DLLAMA_CURL=OFF -DLLAMA_OPENSSL=OFF && cmake --build build --target llama-server -j` |
| 2 | Clones and builds Juno with JDK 25 into `build/deps/` (`juno-embeddings.sh --install`) | `git clone https://github.com/ml-cab/juno` then `mvn clean package -DskipTests` |
| 3 | Fetches the models: Ollama pulls nomic, and `build/models/` gets TinyLlama plus a link to Ollama's nomic file | `ollama pull nomic-embed-text`; TinyLlama: [`tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf`](https://huggingface.co/TheBloke/TinyLlama-1.1B-Chat-v1.0-GGUF); nomic's file: `ollama show nomic-embed-text --modelfile` |
| 4 | Starts the servers below and waits until each answers; logs go to `build/logs/` | each engine script on its own, one terminal per server |

On Windows, the same steps with Windows tools. No compiler and no git needed:

| Step | What happens | By hand |
|---|---|---|
| 1 | Checks the tools: JDK 25+ | `winget install EclipseAdoptium.Temurin.25.JDK` |
| 2 | Installs Ollama with winget and starts its server (`ollama-embeddings.ps1 --install`) | `winget install Ollama.Ollama` |
| 2 | Downloads llama.cpp's prebuilt Windows CPU build into `build\deps\` (`llamacpp-embeddings.ps1 --install`) | `llama-bNNNN-bin-win-cpu-x64.zip` from [the llama.cpp releases](https://github.com/ggml-org/llama.cpp/releases), unpacked |
| 2 | Downloads Juno's source and builds it with JDK 25 into `build\deps\`; Maven 3.9.9 comes along if you have none (`juno-embeddings.ps1 --install`) | [Juno's source zip](https://github.com/ml-cab/juno/archive/HEAD.zip), unpacked, then `mvn clean package -DskipTests` |
| 3 | Fetches the models, like on Linux; nomic's file is hard-linked into `build\models\` | `ollama pull nomic-embed-text`, and TinyLlama as above |
| 4 | Starts the servers in hidden windows and waits until each answers; logs go to `build\logs\` | each engine script on its own, one PowerShell window per server |

These are the servers the tests talk to, on both systems:

| Port | Engine | Model |
|---|---|---|
| 11434 | Ollama | `nomic-embed-text`, F16 |
| 8091 | llama.cpp | the same F16 file |
| 8081 | Juno | `nomic-embed-text` Q8_0, fetched from the Hugging Face Hub |
| 8090 | llama.cpp | TinyLlama 1.1B Chat, Q4_K_M, mean pooling |
| 8080 | Juno | the same TinyLlama file, pooling chosen per request |

### Where things go

Everything goes to `build/`, and git ignores it:

- `build/deps/`: the llama.cpp and Juno builds, plus `env.sh` (or `env.ps1` on Windows), which remembers where
  they are.
- `build/models/`: the TinyLlama file, and a link to Ollama's nomic file (the same bytes for every engine).
- `build/logs/`: one log per server, and the process ids used to shut the servers down.

Maven's `target/` is only for the compiled client and the test reports. So `mvn clean` leaves the engines and
the models alone, and you don't download or build them again.

Ollama is the exception: its installer puts it on the system, and it runs as a daemon. One Ollama server serves
every model, chosen per request by name. So `ollama-embeddings` starts the daemon if it's down, pulls the model
and exits, while the llama.cpp and Juno scripts keep their server in the foreground. And when the tests are done,
the Ollama daemon keeps running if the system started it (a service on Linux, the Ollama app on Windows).

### Already have llama.cpp or Juno?

Point at your builds, and their installs in step 2 are skipped:

```bash
LLAMA_SERVER=/path/to/llama-server JUNO_HOME=/path/to/juno scripts/debian/test.sh
```

```powershell
$env:LLAMA_SERVER = 'C:\path\to\llama-server.exe'; $env:JUNO_HOME = 'C:\path\to\juno'
powershell -ExecutionPolicy Bypass -File scripts\windows\test.ps1
```

### Want to play with one server yourself?

Each engine script also works on its own. On the first run it installs its engine, then it serves the model.
Run `test.sh` (or `test.ps1`) once first, though: it's what puts the model files into `build/models/`. Then give
llama.cpp and Juno a terminal each, since they stay in the foreground. From the example folder, on Linux:

```bash
scripts/debian/setup/ollama-embeddings.sh nomic-embed-text
PORT=8091 POOLING=mean scripts/debian/setup/llamacpp-embeddings.sh build/models/nomic-embed-text-v1.5.f16.gguf
PORT=8081 scripts/debian/setup/juno-embeddings.sh nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0
PORT=8090 scripts/debian/setup/llamacpp-embeddings.sh build/models/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf
PORT=8080 scripts/debian/setup/juno-embeddings.sh build/models/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf
```

Want Juno on the very same F16 file as llama.cpp, like the chapter's engine table? Serve the link instead of the
Hugging Face reference: `PORT=8081 scripts/debian/setup/juno-embeddings.sh build/models/nomic-embed-text-v1.5.f16.gguf`.

On Windows, the same with `$env:PORT` and the `.ps1` scripts, for example:

```powershell
$env:PORT = '8091'; $env:POOLING = 'mean'
powershell -ExecutionPolicy Bypass -File scripts\windows\setup\llamacpp-embeddings.ps1 build\models\nomic-embed-text-v1.5.f16.gguf
```

`$env:PORT` and `$env:POOLING` stay set in that PowerShell window, so set them again before the next server.

Juno opens its console in the same terminal, so leave that terminal running. Each server answers
`GET /v1/models`, so a quick loop over the ports tells you who is there:

```bash
for port in 11434 8091 8081 8090 8080; do
  curl -s -m 2 -o /dev/null "http://127.0.0.1:$port/v1/models" && echo "$port: up" || echo "$port: down"
done
```

Then run `java src/main/java/Embeddings101.java`. A server that isn't running just prints `not running`, and the
comparison goes on with whatever is up.

### When something goes wrong

- **A server didn't start.** Look at its log in `build/logs/`, for example `build/logs/juno-nomic.log`.
- **Out of memory.** Run one group at a time: `nomic` first, then `chat`.
- **A port is busy.** Something else is listening there. Stop it, or start that server by hand on another port
  and change its URL in `SERVERS` in `Embeddings101.java`.
- **Linux, but not Debian or Ubuntu.** There is no `apt-get` to install the build tools, so the scripts stop and
  name what's missing. Install those with your package manager and run `test.sh` again.
- **Windows says running scripts is disabled.** That's PowerShell's execution policy. Start the script exactly as
  above, with `-ExecutionPolicy Bypass`: it applies to that one run only.
- **Windows: llama-server says `VCRUNTIME140.dll` is missing.** The prebuilt llama.cpp needs the Visual C++
  runtime: `winget install Microsoft.VCRedist.2015+.x64`, then run `test.ps1` again.
- **Windows: "Ollama is installed but not on PATH yet".** The installer changed PATH for new windows only. Open a
  new PowerShell window and run `test.ps1` again.

## Results

Here's one run on an Intel Core i5-1240P, CPU only, Ollama 0.19.0.

```mermaid
%%{init: {"themeVariables": {"xyChart": {"plotColorPalette": "#2563eb"}}}}%%
xychart-beta horizontal
    title "Top-1: right ticket ranked first, of 6 queries"
    x-axis ["Ollama · nomic", "llama.cpp · nomic", "Juno · nomic", "Juno · nomic, no prefix", "Juno · nomic, 256 dims", "Juno · TinyLlama mean", "llama.cpp · TinyLlama mean", "Juno · TinyLlama last", "Juno · TinyLlama cls"]
    y-axis "queries ranked first" 0 --> 6
    bar [5, 6, 6, 6, 5, 3, 3, 3, 1]
```

| Server | Top-1 | Mean margin |
|---|---|---|
| Ollama, nomic (F16, Ollama's own engine) | 5 / 6 | +0.044 |
| llama.cpp, nomic (the same F16 file) | 6 / 6 | +0.064 |
| Juno, nomic (Q8_0) | 6 / 6 | +0.061 |
| Juno, nomic, no prefixes | 6 / 6 | +0.103 |
| Juno, nomic, 256 dimensions | 5 / 6 | +0.047 |
| Juno, TinyLlama, `mean` | 3 / 6 | -0.035 |
| llama.cpp, TinyLlama, `mean` | 3 / 6 | -0.039 |
| Juno, TinyLlama, `last` | 3 / 6 | +0.017 |
| Juno, TinyLlama, `cls` | 1 / 6 | 0.000 |

What we see:

- **Same file, different engine, different ranking.** llama.cpp and Juno agree to the third decimal on Ollama's
  F16 file. Ollama 0.19.0 runs it on its own engine (`--ollama-engine` in its log) and misses one answer.
- **A dedicated embedding model beats a chat model**, however we pool the chat model. And `cls` gives every text
  the same vector!
- **Prefixes and 256 dimensions.** Dropping the prefixes didn't hurt here. Cutting to 256 cost one answer.
- **Your numbers will differ in the third decimal** (Juno Q8_0 moves by up to 0.002 between runs), and close calls
  can flip on another machine. That's fine: the point is to measure on yours.
