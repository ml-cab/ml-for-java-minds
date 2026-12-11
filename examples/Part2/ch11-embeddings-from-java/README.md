# Chapter 11 example: one embeddings client, several engines

This is the example for [Chapter 11: Embeddings from Java](https://github.com/ml-cab/ml-for-java-minds/blob/master/part2/11-embeddings-from-java.md).
One file, `Embeddings101.java`, nothing but the JDK. It embeds 8 support tickets and 6 queries that share no keyword
with their answer, on 9 server configurations, and scores each one:
**top-1** (right ticket ranked first) and **mean margin** (right ticket's score minus the best wrong one's).

First we set up the environment, then we run the tests. Let's go.

## 1. HOWTO: install the environment

### What you need

- **Linux.** The scripts were written and run on Debian/Ubuntu (Linux Mint 22). On other distributions they still
  work, but install the build tools below yourself.
- **JDK 17+ and curl.** That's all the client needs.
- **About 5 GB of free memory** for all servers at once. Less than that? Start one group at a time (see below).
- **About 1 GB of disk for the models** (TinyLlama 637 MB, nomic 262 MB), plus the llama.cpp and Juno builds.

Everything else gets installed for you. On Debian or Ubuntu, missing build tools (git, cmake, a C++ compiler,
Maven, JDK 25 for Juno) come from `apt-get`, so expect a sudo prompt.

### Install everything with one command

```bash
./install-servers.sh          # all servers, about 5 GB of memory
./install-servers.sh nomic    # or one group at a time on a small machine
./install-servers.sh chat
```

The first run installs and builds everything, then starts the servers. Building llama.cpp and Juno takes a few
minutes. Run it again, and it skips what's done and leaves servers that are already up alone.

Here's what it does, step by step:

| Step | What `install-servers.sh` does | By hand |
|---|---|---|
| 1 | Checks the client's tools: JDK 17+ and curl | `sudo apt-get install -y openjdk-25-jdk curl` |
| 2 | Installs Ollama, pulls the embedding model | `curl -fsSL https://ollama.com/install.sh \| sh` then `ollama pull nomic-embed-text` |
| 3 | Builds llama.cpp's `llama-server` for the CPU into `deps/` (`./llamacpp-embeddings.sh --install`) | `git clone --depth 1 https://github.com/ggml-org/llama.cpp` then `cmake -B build -DLLAMA_CURL=OFF -DLLAMA_OPENSSL=OFF && cmake --build build --target llama-server -j` |
| 4 | Clones and builds Juno with JDK 25 into `deps/` (`./juno-embeddings.sh --install`) | `git clone https://github.com/ml-cab/juno` then `mvn clean package -DskipTests` |
| 5 | Fills `models/` | TinyLlama: [`tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf`](https://huggingface.co/TheBloke/TinyLlama-1.1B-Chat-v1.0-GGUF); nomic: a link to Ollama's own F16 file (`ollama show nomic-embed-text --modelfile`) |
| 6 | Starts the servers below and waits until each answers; logs go to `logs/` | each engine script on its own, one terminal per server |

When it's done, these are up:

| Port | Engine | Model |
|---|---|---|
| 11434 | Ollama (its own service) | `nomic-embed-text`, F16 |
| 8091 | llama.cpp | the same F16 file |
| 8081 | Juno | `nomic-embed-text` Q8_0, fetched from the Hugging Face Hub |
| 8090 | llama.cpp | TinyLlama 1.1B Chat, Q4_K_M, mean pooling |
| 8080 | Juno | the same TinyLlama file, pooling chosen per request |

### Where things go

Everything stays inside this folder, and git ignores all of it:

- `deps/`: the llama.cpp and Juno builds, plus `deps/env.sh`, which remembers where they are.
- `models/`: the TinyLlama file, and a link to Ollama's nomic file (the same bytes for every engine).
- `logs/`: one log per server, and the process ids `stop-servers.sh` uses.

Ollama is the exception: its official installer puts it on the system, and it runs as its own service.

### Already have llama.cpp or Juno?

Point at your builds, and steps 3–4 are skipped:

```bash
LLAMA_SERVER=/path/to/llama-server JUNO_HOME=/path/to/juno ./install-servers.sh
```

### Prefer to start the servers yourself?

Each engine script works on its own. On the first run it installs its engine, then it starts the server in the
foreground. Give each one its own terminal:

```bash
PORT=8091 POOLING=mean ./llamacpp-embeddings.sh models/nomic-embed-text-v1.5.f16.gguf
PORT=8081 ./juno-embeddings.sh nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0
PORT=8090 ./llamacpp-embeddings.sh models/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf
PORT=8080 ./juno-embeddings.sh models/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf
```

Juno opens its console in the same terminal, so leave that terminal running.

### Check that the servers are up

Each server answers `GET /v1/models`, so a quick loop over the ports tells you who is there:

```bash
for port in 11434 8091 8081 8090 8080; do
  curl -s -m 2 -o /dev/null "http://127.0.0.1:$port/v1/models" && echo "$port: up" || echo "$port: down"
done
```

### When something goes wrong

- **A server didn't start.** Look at its log in `logs/`, for example `logs/juno-nomic.log`.
- **Out of memory.** Run one group at a time: `./install-servers.sh nomic`, run the tests, `./stop-servers.sh`,
  then the same with `chat`.
- **A port is busy.** Something else is listening there. Stop it, or start that server by hand on another port
  and change its URL in `SERVERS` in `Embeddings101.java`.
- **Not Debian or Ubuntu.** There is no `apt-get` to install the build tools, so the scripts stop and name what's
  missing. Install those with your package manager and run the script again.

## 2. HOWTO: run the tests

With the servers up:

```bash
./run-tests.sh            # unit tests, then the comparison
./run-tests.sh unit       # only the offline unit tests: the client against a stub server
./run-tests.sh compare    # only the comparison: java src/main/java/Embeddings101.java
```

The unit tests need no server at all. For the comparison, there's no need to start every server either: one that
isn't running just prints `not running`, and the comparison goes on with whatever is up.

## 3. Stop

```bash
./stop-servers.sh                        # logs stay in logs/
```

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
