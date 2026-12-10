# Chapter 11 examples

One file for [Chapter 11: Embeddings from Java](../../../part2/11-embeddings-from-java.md):
`src/main/java/Embeddings101.java`. JDK 17+, no dependencies. Run it straight from this folder:

```bash
java src/main/java/Embeddings101.java
```

or build it with Maven (`mvn -q package`) and run `java -cp target/classes Embeddings101`.
`mvn test` runs offline tests of the client (request body, parsing, normalizing, the space guard)
against a stub server from the JDK; no embedding server is needed.

It embeds eight support tickets and six queries that share no keyword with their answer, on every
server in its list, and prints the top ticket for each query and the *margin*: the right ticket's
score minus the best wrong ticket's. Every vector carries its *space* (the model id the server
reported, the pooling, the number of dimensions), and the program refuses to compare vectors from two
spaces. A server that isn't running prints `not running`.

| Server in the list | Port | Start it with |
|---|---|---|
| Ollama, `nomic-embed-text` | 11434 | `ollama pull nomic-embed-text` |
| llama.cpp, `nomic-embed-text` | 8091 | `PORT=8091 ./llamacpp-embeddings.sh /path/to/nomic-embed-text-v1.5.f16.gguf` (Ollama's copy: `ollama show nomic-embed-text --modelfile` prints its path) |
| Juno, `nomic-embed-text`: plain, without prefixes, and cut to 256 dimensions | 8081 | from your Juno checkout `./juno local --hf nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0 --api-port 8081`, or `PORT=8081 ./juno-embeddings.sh /path/to/nomic-embed-text.gguf` |
| Juno, chat model, pooling `mean`, `cls`, `last` | 8080 | `./juno-embeddings.sh /path/to/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf` |
| llama.cpp, the same chat model, pooling `mean` | 8090 | `./llamacpp-embeddings.sh /path/to/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf` |

`juno-embeddings.sh` needs `JUNO_HOME` set to your Juno checkout. Juno opens its console in the same
terminal, so give each server its own terminal.

All servers at once need several GB of memory: on a 7 GB laptop they ran out. On a small machine,
start a few at a time and run the program once per group: a server that isn't running is skipped.

## What to expect

One run on a CPU-only laptop (Intel Core i5-1240P, Ollama 0.19.0):

| Server | Top-1 | Mean margin |
|---|---|---|
| Ollama, `nomic-embed-text` (F16, Ollama's own engine) | 5 / 6 | +0.044 |
| llama.cpp, `nomic-embed-text` (the same F16 file) | 6 / 6 | +0.064 |
| Juno, `nomic-embed-text` (Q8_0 from the Hub) | 6 / 6 | +0.061 |
| Juno, `nomic-embed-text`, no prefixes | 6 / 6 | +0.103 |
| Juno, `nomic-embed-text`, 256 dimensions | 5 / 6 | +0.047 |
| Juno, TinyLlama, `mean` pooling | 3 / 6 | -0.035 |
| Juno, TinyLlama, `cls` pooling | 1 / 6 | 0.000 |
| Juno, TinyLlama, `last` pooling | 3 / 6 | +0.017 |
| llama.cpp, TinyLlama, `mean` pooling | 3 / 6 | -0.039 |

- **One file, three engines.** Ollama keeps nomic as an F16 GGUF. Served by llama.cpp and by Juno,
  that same file gives the same scores to the third decimal (6 / 6, +0.064). Ollama 0.19.0 runs this
  model on its own engine (`ollama runner --ollama-engine` in its log), not on llama.cpp, and misses
  "the program dies right after I open it". Nothing in the response says so: same id, same length,
  unit vectors.
- **Weights, not kernels.** Juno's `--hf` command fetches the Q8_0 build. Its scores stay within 0.01
  of the F16 file's, in the same order; loaded with the F16 file, Juno matches llama.cpp exactly.
  Repeated Q8_0 runs move the third decimal by up to 0.002.
- **Prefixes: can, not will.** Without them nomic still ranked all six first, with a wider margin.
  Eight tickets are not an evaluation set.
- **Shorter vectors cost something.** Cut to 256 dimensions, nomic misses one answer. Juno accepts
  only the sizes the model publishes (768, 512, 256, 128, 64; anything else is an HTTP 400) and
  returns unit vectors after the cut; Ollama cuts to any size.
- **A dedicated embedding model beats a chat model.** TinyLlama's hidden state missed at least half,
  however it was pooled, and under mean pooling one ticket ("Asking for money back after the double
  charge") won every miss: a "hub" that sits near everything. Juno and llama.cpp loaded the same
  TinyLlama file and agreed to within 0.005 on every printed score. Close calls flip with the
  machine: on another laptop both mean rows came out 2 / 6.
- **Raw scores don't travel.** TinyLlama's scores under mean pooling (0.66 to 0.76) were higher than
  nomic's, and it still ranked worse: a similarity threshold never moves from one model to another.
- **Pooling, per request.** Juno takes the pooling mode with each request (`x_juno_pooling`), so one
  server gives all three rows. `cls` takes the first token's vector. A chat model reads left to right,
  so that position sees only the start-of-text token, and every text gets the same vector: every
  query scores 1.000 against the first ticket. In a BERT-style encoder such as `nomic-embed-text` or
  `bge-small-en-v1.5`, the first position sees the whole text, the file declares the pooling mode,
  and Juno uses it.
- **The id is only a name.** The same nomic model comes back as `nomic-embed-text` (Ollama;
  llama.cpp echoes the id you sent), `nomic-embed-text-v1.5` or `nomic-embed-text-v1.5.f16` (Juno
  names it after the file). That is why the space records pooling and dimensions too, and why a real
  index should also store the file's hash and the engine version.

**Why llama.cpp and not Ollama for the chat model?** Ollama decides from the GGUF whether a model is
an embedding model, and for TinyLlama every embeddings route answers "This server does not support
embeddings". `llama-server` has an explicit `--embeddings --pooling mean` switch. Ollama may ship the
`llama-server` binary it runs underneath; `llamacpp-embeddings.sh` uses that copy when there is no
other on `PATH`, and `LLAMA_SERVER` points it at your own build.
