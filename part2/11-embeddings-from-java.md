(ch-11)=
# 11. Embeddings from Java: One Request, Several Engines

[Chapter 10](#ch-10) explained what an embedding is and why nearness in its space means something. This chapter puts embeddings to work: one HTTP request that every engine understands, a search that is a plain loop, and a measured comparison of what a dedicated embedding model and a chat model each get right.

From a Java engineering point of view, an embedding model is a pure function: text in, `float[]` out. You call it once per document at ingestion time and once per query at search time, then compare the results with the similarity measures from [Chapter 9](#ch-09).

## Where the vectors come from

You can get embeddings from a hosted API or from a local server. **Ollama** and **llama.cpp**'s `llama-server` serve dedicated embedding models such as `nomic-embed-text` (`ollama run` on one also prints a vector, which is handy for a first experiment). **Juno** serves two kinds of model from the same JVM. Load a dedicated embedding model, one of the BERT-style encoders such as `nomic-embed-text` or `bge-small-en-v1.5`, and `/v1/embeddings` is on with no flag. Start it with `--embeddings` and it can also embed with any chat model it loads, by pooling that model's hidden states. From Java, the `JunoPlayer` facade returns the same vectors in-process, with no network call ([Juno Embeddings API](../rtfms.md#ref-juno-embeddings)).

The chat-model route comes with a caveat: a chat model's hidden state was not trained with the contrastive objective from [Chapter 10](#ch-10). Later in this chapter you'll measure what that costs, on the same queries, side by side with a dedicated model.

The rest of this section talks to the endpoint that hosted APIs, Ollama, llama.cpp's server and Juno all expose: `POST /v1/embeddings`. `input` takes one string or an array of strings, and the response carries one vector per input, in input order:

```json
// request
{"model": "nomic-embed-text",
 "input": ["search_document: Invoice #4411 is overdue by 30 days",
           "search_document: Password reset email never arrives"]}

// response (abridged)
{"object": "list",
 "data": [{"object": "embedding", "index": 0, "embedding": [0.021, -0.443, 0.118, ...]},
          {"object": "embedding", "index": 1, "embedding": [-0.307, 0.092, 0.254, ...]}],
 "model": "nomic-embed-text"}
```

Ollama also has a native `POST /api/embed` that returns an `embeddings` array instead of `data`. This chapter sticks to `/v1/embeddings` because the same code then runs against every backend ([Ollama embeddings docs](../rtfms.md#ref-ollama-embeddings), [OpenAI embeddings reference](../references.md#ref-openai-embeddings-api)).

## Queries and documents are not the same kind of text

Many embedding models are trained with a marker in front of every input and expect the same marker at inference time. `nomic-embed-text` wants `search_document: ` before every document and `search_query: ` before every query, and its model card calls the prefix a requirement ([nomic-embed-text model card](../rtfms.md#ref-nomic-embed-model-card)). The E5 family uses `passage: ` and `query: ` ([Wang et al., 2022](../references.md#ref-e5)). OpenAI's `text-embedding-3` models take plain text. The server does not add the marker for you. Juno's model store goes one step further than a model card: its entry for each embedding model records the prefixes next to the model's pinned file, so the contract travels with the weights ([Juno Model Store](../rtfms.md#ref-juno-model-store)). Applying them is still your client's job.

This is a silent bug. Leave the prefix out and the call still succeeds, the vector still has the right length, and every score is still a number between -1 and 1. Retrieval quality can get worse, and no exception tells you. So the prefixes belong to the model's contract, not to the call sites. Keep them in the same object as the model id.

The code in this section is one file, `Embeddings101.java`, in `examples/Part2/ch11-embeddings-from-java` ([what the example does and what to try with it](../rtfms.md#ref-example-embeddings101)). It uses the JDK alone, and `// ...` in the excerpts marks lines left out. The model contract is a record, and `NOMIC` is one instance of it:

```java
/** A model id plus the prefixes the model was trained with: together, its contract. */
record Model(String id, String queryPrefix, String documentPrefix) {}

static final Model NOMIC = new Model("nomic-embed-text", "search_query: ", "search_document: ");
```

*In the example: [`Model` and `NOMIC`, lines 14–26](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L14-L26).*

## The client

One method calls the server, and the caller passes the prefix. There are exactly two such calls, so there are exactly two places to get right: tickets are embedded with `documentPrefix`, queries with `queryPrefix`:

```java
List<Embedding> tickets = embed(server, TICKETS, server.model().documentPrefix());
// ...
Embedding q = embed(server, List.of(query.text()), server.model().queryPrefix()).get(0);
```

*In the example: [the two calls in `search`, lines 71–77](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L71-L77).*

```java
/** POST {url}/v1/embeddings: the same request for Ollama, llama.cpp's server, Juno and OpenAI. */
static List<Embedding> embed(Server server, List<String> texts, String prefix) throws Exception {
    String input = texts.stream().map(text -> json(prefix + text)).collect(Collectors.joining(","));
    String body = "{" + field("model", server.model().id()) + field("x_juno_pooling", server.pooling())
        + "\"input\":[" + input + "]}";
    var request = HttpRequest.newBuilder(URI.create(server.url() + "/v1/embeddings"))
        .header("Content-Type", "application/json")
        .POST(HttpRequest.BodyPublishers.ofString(body))
        .build();
    String response = HTTP.send(request, HttpResponse.BodyHandlers.ofString()).body();

    var model = MODEL.matcher(response);
    String modelId = model.find() ? model.group(1) : server.model().id();
    List<Embedding> embeddings = VECTOR.matcher(response).results()
        .map(vector -> new Embedding(modelId, normalize(parse(vector.group(1)))))
        .toList();
    if (embeddings.size() != texts.size()) throw new IllegalStateException(response);
    return embeddings;
}
```

*In the example: [`embed`, lines 93–111](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L93-L111).*

The same request works against Ollama, llama.cpp's server and Juno; a hosted API such as OpenAI's also wants an `Authorization: Bearer` header. `field` leaves out a field that has no value: a server that serves the one model it loaded needs no model id, and `x_juno_pooling` is a Juno extension, sent only to Juno. The JSON is built by hand and the response read with two regular expressions, only so that the file runs on the JDK alone; in a service, use Jackson. One check guards the result: as many vectors as texts sent. An HTTP error or a short response fails it, and either one is a bug, not a partial result.

## Normalize once, on ingest

If every stored vector has length 1, cosine similarity is a plain dot product, as [Chapter 9](#ch-09) showed: no square roots at query time. So the client normalizes each vector as it arrives, and the search loop below is a single multiply-and-sum. Vectors are stored as `float[]`, four bytes per number, where Chapter 9's illustrative methods used `double[]`; the arithmetic is identical. OpenAI and Ollama document that they return unit vectors, and Juno does by default (a request that wants the raw vector sets `x_juno_normalize: false`). Normalizing again changes nothing, and it keeps the search correct against any server that doesn't.

```java
/** Scale to length 1, so cosine similarity becomes a plain dot product. */
static float[] normalize(float[] v) {
    double sumSquares = 0;
    for (float x : v) sumSquares += x * x;
    float norm = (float) Math.sqrt(sumSquares);
    for (int i = 0; i < v.length; i++) v[i] /= norm;
    return v;
}
```

*In the example: [`normalize`, lines 113–120](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L113-L120).*

## Store the model next to the vector

A frequent beginner mistake is comparing embeddings from *two different models*. Embedding spaces are not universal coordinate systems: model A's vector for "dog" and model B's vector for "dog" are written in different coordinates, so comparing them number by number is meaningless, even though the two spaces may be related by a learned map ([Chapter 10](#ch-10), fact 5). Embed queries and documents with the *same* model, and re-embed everything if you ever switch.

Because a vector is meaningless without knowing which model produced it, store that fact next to it. This is [Chapter 3](#ch-03)'s "feature engineering is schema design" applied to the vector store. A `modelId` column plays the same role as a schema-version column: it is what lets you detect a mixed index, and it is what makes "re-embed everything" a controlled migration instead of an archaeological dig. In the example, a vector never travels alone: the client wraps each one in an `Embedding` with the model id the server reported, and the similarity function refuses to compare across models:

```java
/** A vector plus the model that made it. */
record Embedding(String model, float[] vector) {}

/** The dot product of two unit vectors, refused across models: their coordinates don't match. */
static float cosine(Embedding a, Embedding b) {
    if (!a.model().equals(b.model())) throw new IllegalArgumentException(a.model() + " vs " + b.model());
    float sum = 0;
    for (int i = 0; i < a.vector().length; i++) sum += a.vector()[i] * b.vector()[i];
    return sum;
}
```

*In the example: [`Embedding`, lines 17–18](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L17-L18) and [`cosine`, lines 122–128](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L122-L128).*

## Search is a loop

There is no index. The tickets sit in a `List`, and a search is a `for` loop that scores every one. On the way, it remembers the best ticket and the best *wrong* one, the ticket that came closest without being the answer:

```java
for (int i = 0; i < scores.length; i++) {
    scores[i] = cosine(q, tickets.get(i));
    if (scores[i] > scores[top]) top = i;
    if (i != query.answer()) bestWrong = Math.max(bestWrong, scores[i]);
}
```

*In the example: [`search`, lines 71–91](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L71-L91).*

The right ticket's score minus `bestWrong` is the query's *margin*: positive when the right ticket won, and by how much. Raw scores can't be compared across models; rankings and margins can. The loop costs one dot product per ticket, and the sizing note below shows how far that goes.

## Run it

`main` runs the search on every server in a list: eight support tickets, and six queries that share no keyword with their answer. Start with Ollama:

```bash
ollama pull nomic-embed-text
cd examples/Part2/ch11-embeddings-from-java
java src/main/java/Embeddings101.java          # JDK 17 or newer, no build step
```

*Start commands for every server in the list: [the example's README](https://github.com/ml-cab/ml-for-java-minds/tree/master/examples/Part2/ch11-embeddings-from-java#readme).*

```
=== Ollama, nomic-embed-text at http://127.0.0.1:11434
ok   0.641  customer wants a refund                            -> Asking for money back after the double charge
ok   0.610  the bill is a month late                           -> Invoice #4411 is overdue by 30 days
ok   0.618  locked out, the recovery message never shows up    -> Password reset email never arrives
ok   0.591  the program dies right after I open it             -> App crashes on startup after the 2.3 update
ok   0.501  download everything as a spreadsheet               -> How do I export my data as CSV?
ok   0.539  stop charging me, I am leaving for good            -> Please cancel my subscription and close the account
top-1 6/6, mean margin +0.064
```

Every right ticket came first, although none shares a word with its query. Your scores may differ in the last digits with another build or quantization of the model; the order should not. A server in the list that isn't running prints `not running`, so the program works with whatever you have started.

To add Juno serving the same model, start it on port 8081. `--hf` fetches the GGUF from the Hugging Face Hub once, and because the file is an embedding model, Juno switches `/v1/embeddings` on by itself:

```bash
./juno local --hf nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0 --api-port 8081
```

```
=== Juno, nomic-embed-text at http://127.0.0.1:8081
ok   0.643  customer wants a refund                            -> Asking for money back after the double charge
ok   0.609  the bill is a month late                           -> Invoice #4411 is overdue by 30 days
ok   0.617  locked out, the recovery message never shows up    -> Password reset email never arrives
ok   0.592  the program dies right after I open it             -> App crashes on startup after the 2.3 update
ok   0.492  download everything as a spreadsheet               -> How do I export my data as CSV?
ok   0.536  stop charging me, I am leaving for good            -> Please cancel my subscription and close the account
top-1 6/6, mean margin +0.062
```

The same order, and every score within 0.01 of Ollama's. The small differences come from Juno's CPU kernels, which round activations to 8 bits; the model's answers don't change. The client didn't change either: Juno answers with its own id, `nomic-embed-text-v1.5`, and the `Embedding` records simply carry that id.

## A chat model as an embedding model

The list also holds a chat model, TinyLlama 1.1B, whose hidden states Juno (port 8080, started with `--embeddings`) and llama.cpp's server (port 8090) both pool by averaging. Both engines load the very same TinyLlama file; the example folder has a start script for each:

| Engine | Model | Top-1 | Mean margin |
|---|---|---|---|
| Ollama | `nomic-embed-text` | 6 / 6 | +0.064 |
| Juno | `nomic-embed-text` | 6 / 6 | +0.062 |
| Juno | TinyLlama 1.1B Chat, mean pooling | 2 / 6 | -0.030 |
| llama.cpp | the same TinyLlama file, mean pooling | 2 / 6 | -0.030 |

The dedicated model ranked every answer first, on both engines. The chat model missed four of six, and in three of the misses the same ticket, "Asking for money back after the double charge", won, even for "download everything as a spreadsheet". That is the "hub" behavior from [Chapter 9](#ch-09): one point that sits near everything. The two engines agreed to within 0.006 on every score they printed, so the misses belong to the model, not to the engine. Notice too that TinyLlama's raw scores (0.66 to 0.78) were *higher* than nomic's, and it still ranked worse: a similarity threshold never carries over from one model to another.

**Pooling, chosen per request.** A transformer produces one vector per token, and *pooling* turns them into one vector per text: `mean` averages them, `last` takes the final token's, `cls` takes the first token's. Juno lets each request choose with `x_juno_pooling`, so one running server compares all three on the chat model, as three rows of the server list:

| `x_juno_pooling` | Top-1 | Mean margin |
|---|---|---|
| `mean` | 2 / 6 | -0.030 |
| `last` | 3 / 6 | +0.002 |
| `cls` | 1 / 6 | 0.000 |

`cls` gave every text the *same* vector: every query scored 1.000 against the first ticket, and its one "hit" was an accident of tie-breaking. A chat model reads left to right, so the first position sees only itself, and it always holds the same start-of-text token. In an encoder such as BERT, every position sees the whole input, and models like `bge-small-en-v1.5` are trained to put their summary in that first position. That is why their GGUF files declare `cls` pooling, and why Juno reads the default pooling from the file for embedding models.

**Shorter vectors, on purpose.** Some embedding models are trained so that the first part of the vector is a good embedding on its own ([Kusupati et al., 2022](../references.md#ref-matryoshka)); `nomic-embed-text` v1.5 is one of them. Juno accepts OpenAI's `dimensions` field for such models, with the sizes the model publishes (768, 512, 256, 128 or 64 for nomic; any other size gets an HTTP 400). Ask for 256 dimensions instead of 768 and each vector takes 1 KB instead of 3 KB, and the search loop does a third of the work. What it costs in quality is a question for your evaluation set.

## Sizing Note

**Ingestion is a batch job.** Embedding 10,000 support tickets is one offline pass over the corpus, the same kind of job as building a search index, and it never runs on the request path. Send the texts in batches, since `input` takes an array: 32 per request means 313 calls for 10,000 tickets.

**The vectors fit in memory.** A 768-dimension vector is 768 × 4 bytes = 3 KB. 10,000 vectors take 31 MB, 100,000 take 307 MB, and 1,000,000 take 3 GB.

**A loop is the right search at this size.** Searching 100,000 vectors of 768 dimensions is like a `for` loop over a 100,000-element `List` that computes a 768-term sum for each element: about 77 million multiply-adds. One CPU core gets through that in roughly a tenth of a second, and the time grows in step with the list: ten times the vectors, ten times the wait. Up to about 100,000 vectors you need no index, no tuning and no extra service, and every answer is exact. At a million vectors the loop takes about a second per query; when that no longer fits your latency budget, an approximate index such as HNSW, the subject of the next chapter, takes over from it.

## Conclusion

Strip away the vocabulary, and an embedding model is a dependency like any other: a pure function from `String` to `float[]`, called once per document at ingestion and once per query at request time. Everything in this chapter treats that function with the discipline you already give to any external contract. Here's the checklist to bring to code review:

- **The contract is more than the model id.** Prefixes such as `search_query:` and `search_document:` belong in the same object as the id. A missing prefix doesn't throw; it just makes search quietly worse.
- **Normalize once, on the way in.** Unit-length vectors turn cosine similarity into a dot product, and the hot loop into a multiply-and-sum.
- **A vector without its `modelId` is data without a schema.** Never compare vectors from two models. Changing models is a re-embedding migration, and the index should refuse to mix them.
- **A chat model can embed; an embedding model searches.** Pooling a chat model's hidden states gives you a vector with no extra download, which is fine for a prototype. On the same queries, though, the dedicated model ranked every answer first and the chat model missed most of them.
- **Start with a loop.** Up to about 100,000 vectors, a loop over every vector is exact, fast enough, and needs no extra infrastructure.
- **Measure on your own data.** Keep a keyword path next to the vector path, and pick a model with a small evaluation set of your own queries, not with a leaderboard.


Look back at the diagram at the top of [Chapter 10](#ch-10). You've now built its first two boxes: documents are embedded into an index, and a question is embedded and matched against it. Everything else in the diagram stands on them: the retrieved chunks are what the model will answer from, and they are where the input guard and the evaluation harness start. When a full scan no longer fits your latency budget, an approximate index such as HNSW takes over, without changing anything you built here. The vocabulary will keep changing, but the engineering underneath stays familiar: contracts, schemas, indexes, and tests.

**Further reading:**

- OpenAI. [Embeddings API reference](https://platform.openai.com/docs/api-reference/embeddings) ([References](../references.md#ref-openai-embeddings-api)) - the `/v1/embeddings` request and response shapes used by the code above.
- Ollama. [Embeddings](https://docs.ollama.com/capabilities/embeddings) and [Generate embeddings](https://docs.ollama.com/api/embed) ([RTFMs](../rtfms.md#ref-ollama-embeddings)) - batching through `input`, normalized output, and the `truncate` flag that silently shortens long input.
- Juno. [Embeddings API](https://ml.cab/juno-documentation/embeddings-api) and [Model Store](https://ml.cab/juno-documentation/model-store) ([RTFMs](../rtfms.md#ref-juno-embeddings)) - dedicated encoders and chat-model pooling behind one endpoint, pooling per request, unit-length vectors by default, `dimensions`, and model entries that carry their prefixes.
- nomic-ai. [nomic-embed-text-v1.5 model card](https://huggingface.co/nomic-ai/nomic-embed-text-v1.5) ([RTFMs](../rtfms.md#ref-nomic-embed-model-card)) - the `search_document:` and `search_query:` prefixes.
- Wang, L. et al. (2022). [Text Embeddings by Weakly-Supervised Contrastive Pre-training](https://arxiv.org/abs/2212.03533). arXiv:2212.03533 ([References](../references.md#ref-e5)) - E5, and the `query:` / `passage:` convention.
- Kusupati, A. et al. (2022). [Matryoshka Representation Learning](https://proceedings.neurips.cc/paper_files/paper/2022/hash/c32319f4868da7613d78af9993100e42-Abstract.html). *NeurIPS 2022* ([References](../references.md#ref-matryoshka)) - embeddings whose leading dimensions are usable on their own, the idea behind the `dimensions` field.

---

[← Chapter 10: Embeddings 101: Turning Text into Vectors Your Services Can Search](#ch-10) &nbsp;|&nbsp; [Table of Contents](../index.md) &nbsp;|&nbsp; [Chapter 12: Vector Databases and ANN Indexes: HNSW for People Who Think in B-Trees →](#ch-12)
