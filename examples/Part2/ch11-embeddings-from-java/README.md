# Chapter 11 examples

One file for [Chapter 11: Embeddings from Java](../../../part2/11-embeddings-from-java.md):
`src/main/java/Embeddings101.java`. JDK 17+, no dependencies. Run it straight from this folder:

```bash
java src/main/java/Embeddings101.java
```

or build it with Maven (`mvn -q package`) and run `java -cp target/classes Embeddings101`.

It embeds eight support tickets and six queries that share no keyword with their answer, on every
server in its list, and prints the top ticket for each query and the *margin*: the right ticket's
score minus the best wrong ticket's. A server that isn't running prints `not running`.

| Server in the list | Port | Start it with |
|---|---|---|
| Ollama, `nomic-embed-text` | 11434 | `ollama pull nomic-embed-text` |
| Juno, `nomic-embed-text` | 8081 | `PORT=8081 ./juno-embeddings.sh /path/to/nomic-embed-text-v1.5.Q8_0.gguf`, or from your Juno checkout `./juno local --hf nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0 --api-port 8081` |
| Juno, chat model, pooling `mean`, `cls`, `last` | 8080 | `./juno-embeddings.sh /path/to/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf` |
| llama.cpp, the same chat model, pooling `mean` | 8090 | `./llamacpp-embeddings.sh /path/to/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf` |

`juno-embeddings.sh` needs `JUNO_HOME` set to your Juno checkout. Juno opens its console in the same
terminal, so give each server its own terminal.

All four servers at once ran out of memory on a 7 GB laptop. On a small machine, start a few at a time and
run the program once per group: a server that isn't running is skipped.

## What to expect

One run on a CPU-only machine:

| Server | Top-1 | Mean margin |
|---|---|---|
| Ollama, `nomic-embed-text` | 6 / 6 | +0.064 |
| Juno, `nomic-embed-text` | 6 / 6 | +0.062 |
| Juno, TinyLlama, `mean` pooling | 2 / 6 | -0.030 |
| Juno, TinyLlama, `cls` pooling | 1 / 6 | 0.000 |
| Juno, TinyLlama, `last` pooling | 3 / 6 | +0.002 |
| llama.cpp, TinyLlama, `mean` pooling | 2 / 6 | -0.030 |

- **A dedicated embedding model beats a chat model.** nomic ranked every answer first, on Ollama and
  on Juno. TinyLlama's hidden state (mean pooling) missed four of six, and one ticket ("Asking for
  money back after the double charge") won three of the misses: a "hub" that sits near everything.
- **The model, not the engine.** Ollama and Juno served the same nomic file and agreed to within 0.01
  on every score; Juno answers with its own model id, `nomic-embed-text-v1.5`. Juno and llama.cpp
  loaded the same TinyLlama file and agreed to within 0.006.
- **Raw scores don't travel.** TinyLlama's scores (0.66 to 0.78) were higher than nomic's, and it
  still ranked worse: a similarity threshold never moves from one model to another.
- **Pooling, per request.** Juno takes the pooling mode with each request (`x_juno_pooling`), so one
  server gives all three rows. `cls` takes the first token's vector. A chat model reads left to right,
  so that position sees only the start-of-text token, and every text gets the same vector: every
  query scores 1.000 against the first ticket. In a BERT-style encoder such as `nomic-embed-text` or
  `bge-small-en-v1.5`, the first position sees the whole text, the file declares the pooling mode,
  and Juno uses it.
- **Juno's vectors are unit length** for every model; the example normalizes again anyway, which
  changes nothing and keeps it correct on any server that doesn't.

**Why llama.cpp and not Ollama for the chat model?** Ollama decides from the GGUF whether a model is
an embedding model, and for TinyLlama every embeddings route answers "This server does not support
embeddings". `llama-server` has an explicit `--embeddings --pooling mean` switch. Ollama ships the
`llama-server` binary it runs underneath, and `llamacpp-embeddings.sh` uses that copy when there is
no other on `PATH`.
