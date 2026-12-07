# Chapter 10 examples

Two minimal Maven projects (JDK 17+, Maven 3.9+, no dependencies) that accompany
[Chapter 10: Embeddings 101](../../../part2/10-embeddings-101.md).

| Project | What it is |
|---|---|
| `semantic-search-demo` | The complete program from the chapter: calls `POST /v1/embeddings`, applies the query and document prefixes, normalizes vectors, and runs a brute-force top-K search. |
| `benchmark` | Times one brute-force top-K query over N random vectors; the source of the numbers in the chapter's sizing note. |

## semantic-search-demo

```bash
ollama pull nomic-embed-text
cd semantic-search-demo
mvn -q compile
java -cp target/classes SemanticSearchDemo
```

It talks to `http://localhost:11434` by default. For another server, pass `-DbaseUrl=http://host:port`
(`java -DbaseUrl=... -cp target/classes SemanticSearchDemo`); for a hosted API such as OpenAI, see the
one-line change at the end of the chapter's "Run it" section.

## benchmark

```bash
cd benchmark
mvn -q compile
java -cp target/classes Benchmark                      # 768 dims, top 5, 10,000 and 100,000 vectors
java -Xmx2g -cp target/classes Benchmark 768 5 10000 100000 250000
```

Arguments: `[dimensions] [k] [vector counts...]`. The vectors are random, which is fine for timing a
dense dot product. Each size gets 20 warm-up queries, then the median of 30 timed queries is printed.
