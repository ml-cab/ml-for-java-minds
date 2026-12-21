(ch-11)=
# 11. Embeddings from Java: One Request, Several Engines

[Chapter 10](#ch-10) explained what an embedding is and why nearness in its space means something. Now let's put embeddings to work. We need one HTTP request that every engine understands, a search that is a plain loop, and a measurement: what does a dedicated embedding model get right, what does a chat model get right, and what changes when we swap the engine underneath?

For a Java engineer, an embedding model is a pure function: text in, `float[]` out. We call it once per document at ingestion time, once per query at search time, and compare the results with the similarity measures from [Chapter 9](#ch-09). That's it.

## Where the vectors come from

Vectors come from a hosted API or from a local server. Locally, we put three engines side by side.

**llama.cpp**'s `llama-server` is the reference. Start it with `--embeddings` on a dedicated embedding model such as `nomic-embed-text`, and `/v1/embeddings` answers. Start it with `--embeddings --pooling mean` on a *chat* model, and it embeds with that too, by averaging the vectors the model computes for each token (more on that below).

**Ollama** makes the first case a one-liner: `ollama pull nomic-embed-text`, and the model is ready. `ollama run` on it even prints a vector, handy for a first experiment. But Ollama decides from the file whether a model embeds at all, and for a chat model every embeddings route answers "This server does not support embeddings". And don't assume Ollama is just llama.cpp with a friendlier face, as [Chapter 6](#ch-06)'s engine table puts it in general. Version 0.19.0 runs `nomic-embed-text` on its own engine, and later in this chapter we'll see what that does to a ranking.

**Juno** serves both kinds of model from the same JVM. Load a dedicated embedding model, one of the BERT-style encoders such as `nomic-embed-text` or `bge-small-en-v1.5`, and `/v1/embeddings` is on, no flag needed. Start it with `--embeddings`, and any chat model it loads embeds too, with the pooling chosen per request. From Java, the `JunoPlayer` facade returns the same vectors in-process, with no network call at all ([Juno Embeddings API](../rtfms.md#ref-juno-embeddings)).

One caveat on the chat-model route: a chat model's hidden state was never trained with the contrastive objective from [Chapter 10](#ch-10). Later in this chapter we'll measure what that costs, on the same queries, side by side with a dedicated model.

From here on we talk to the endpoint that hosted APIs, Ollama, llama.cpp's server and Juno all expose: `POST /v1/embeddings`. `input` takes one string or an array of strings, and the response carries one vector per input, in input order. The request:

```json
{"model": "nomic-embed-text",
 "input": ["search_document: Invoice #4411 is overdue by 30 days",
           "search_document: Password reset email never arrives"]}
```

The response, abridged:

```json
{"object": "list",
 "data": [{"object": "embedding", "index": 0, "embedding": [0.021, -0.443, 0.118, ...]},
          {"object": "embedding", "index": 1, "embedding": [-0.307, 0.092, 0.254, ...]}],
 "model": "nomic-embed-text"}
```

Ollama also has a native `POST /api/embed`, which returns an `embeddings` array instead of `data`. We stick to `/v1/embeddings`, because then the same code runs against every backend ([Ollama embeddings docs](../rtfms.md#ref-ollama-embeddings), [OpenAI embeddings reference](../references.md#ref-openai-embeddings-api)).

## Queries and documents are not the same kind of text

Many embedding models were trained with a marker in front of every input, and they expect the same marker at inference time. `nomic-embed-text` wants `search_document: ` before every document and `search_query: ` before every query, and its model card calls the prefix a requirement ([nomic-embed-text model card](../rtfms.md#ref-nomic-embed-model-card)). The E5 family uses `passage: ` and `query: ` ([Wang et al., 2022](../references.md#ref-e5)). OpenAI's `text-embedding-3` models take plain text: every example in its embeddings guide embeds a bare string ([OpenAI embeddings guide](../references.md#ref-openai-embeddings-guide)). The server won't add the marker for you. Juno's model store goes one step further than a model card: each embedding model's entry records the prefixes next to the model's pinned file, so the contract travels with the weights ([Juno Model Store](../rtfms.md#ref-juno-model-store)). Applying them is still our client's job.

This is a silent bug. Leave the prefix out, and the call still succeeds, the vector still has the right length, and every score is still a number between -1 and 1. Retrieval quality can get worse, and no exception tells you. *Can*, not *will*: on this chapter's eight tickets, nomic ranked all six answers first without the prefixes, with a wider mean margin than with them (+0.103 against +0.061, both on Juno). The model card still calls them a requirement, and eight tickets are not an evaluation set. Whether the prefixes help on *your* data is a measurement, not a guess. Either way, the prefixes belong to the model's contract, not to the call sites. Keep them in the same object as the model id.

All the code in this chapter is one file, `Embeddings101.java`, in `examples/Part2/ch11-embeddings-from-java` ([what the example does and what to try with it](../rtfms.md#ref-example-embeddings101)). It needs the JDK and nothing else, and `// ...` in the excerpts marks lines left out. The model contract is a record, and `NOMIC` is one instance of it:

```java
/** A model id plus the prefixes the model was trained with: together, its contract. */
record Model(String id, String queryPrefix, String documentPrefix) {}

static final Model NOMIC = new Model("nomic-embed-text", "search_query: ", "search_document: ");
```

*In the example: [`Model` and `NOMIC`, lines 14–28](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L14-L28).*

## The client

All the HTTP lives in one method, `embed`. We call it in two places, once for the tickets and once for each query, and the only thing to get right is the prefix. Tickets get `documentPrefix`, queries get `queryPrefix`:

```java
List<Embedding> tickets = embed(server, TICKETS, server.model().documentPrefix());
// ...
Embedding q = embed(server, List.of(query.text()), server.model().queryPrefix()).get(0);
```

*In the example: [the two calls in `search`, lines 77–82](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L77-L82).*

All eight tickets travel in one request, while each query gets its own, just as it would in a live search. Now let's look inside `embed`. It does three things: puts the prefix in front of every text, sends the request, and turns the response into a list of `Embedding` records, one per text:

```java
/** POST {url}/v1/embeddings: the same request for Ollama, llama.cpp's server, Juno and OpenAI. */
static List<Embedding> embed(Server server, List<String> texts, String prefix) throws Exception {
    String input = texts.stream().map(text -> json(prefix + text)).collect(Collectors.joining(","));
    String body = "{" + field("model", server.model().id()) + field("x_juno_pooling", server.pooling())
        + (server.dimensions() == null ? "" : "\"dimensions\":" + server.dimensions() + ",")
        + "\"input\":[" + input + "]}";
    var request = HttpRequest.newBuilder(URI.create(server.url() + "/v1/embeddings"))
        .header("Content-Type", "application/json")
        .POST(HttpRequest.BodyPublishers.ofString(body))
        .build();
    String response = HTTP.send(request, HttpResponse.BodyHandlers.ofString()).body();

    var model = MODEL.matcher(response);
    String modelId = model.find() ? model.group(1) : server.model().id();
    String pooling = server.pooling() == null ? "default" : server.pooling();
    List<Embedding> embeddings = VECTOR.matcher(response).results()
        .map(vector -> parse(vector.group(1)))
        .map(v -> new Embedding(modelId + ", " + pooling + " pooling, " + v.length + " dimensions", normalize(v)))
        .toList();
    if (embeddings.size() != texts.size()) throw new IllegalStateException(response);
    return embeddings;
}
```

*In the example: [`embed`, lines 99–120](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L99-L120).*

The same request works against Ollama, llama.cpp's server and Juno. A hosted API such as OpenAI's also wants an `Authorization: Bearer` header.

Three fields are optional, and we send each one only when it has a value:

- `model`: a server that serves the one model it loaded doesn't need it.
- `x_juno_pooling`: overrides Juno's default pooling, so we can compare `mean`, `cls` and `last` on one running chat model without restarting the server.
- `dimensions`: only for a request that asks for a shorter vector.

Yes, the JSON is built by hand and the response is read with two regular expressions. That's only so the file runs on the bare JDK. In a real service, use Jackson.

Before returning, we check that we got as many vectors as we sent texts. An HTTP error or a short response fails that check, and we throw: either one is a bug, not a partial result. Each vector also comes back labelled with its *space*. Two sections down we'll see why.

## Normalize once, on ingest

If every stored vector has length 1, cosine similarity is a plain dot product, as [Chapter 9](#ch-09) showed: no square roots at query time. So the client normalizes each vector as it arrives, and the search loop below is a single multiply-and-sum. We store vectors as `float[]`, four bytes per number, where Chapter 9's illustrative methods used `double[]`; the arithmetic is the same. Ollama documents that its native `/api/embed` returns unit vectors ([Ollama embeddings docs](../rtfms.md#ref-ollama-embeddings)), and its `/v1/embeddings` did too in our runs. Juno returns them by default (a request that wants the raw vector sets `x_juno_normalize: false`). Normalizing again changes nothing, and it keeps the search correct against any server that doesn't.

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

*In the example: [`normalize`, lines 122–129](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L122-L129).*

## Store the space next to the vector

A classic beginner mistake: comparing embeddings from *two different models*. Embedding spaces are not universal coordinate systems. Model A's vector for "dog" and model B's vector for "dog" are written in different coordinates, so comparing them number by number means nothing, even though the two spaces may be related by a learned map ([Chapter 10](#ch-10), fact 5). Embed queries and documents with the *same* model, and if you ever switch, re-embed everything.

A vector is meaningless unless we know which model produced it, so let's store that fact right next to it. This is [Chapter 3](#ch-03)'s "feature engineering is schema design", applied to the vector store. A `modelId` column plays the same role as a schema-version column: it lets us detect a mixed index, and it turns "re-embed everything" into a controlled migration instead of an archaeological dig.

The model id alone is not enough, though. The same model pooled two ways gives two spaces, and so does a vector cut to 256 numbers next to the full 768 (both come later in this chapter). And the id is only a name. llama.cpp echoes whatever id you sent, Ollama reports its registry tag, and Juno names the model after the file it loaded. So one and the same nomic model comes back as `nomic-embed-text`, as `nomic-embed-text-v1.5`, or even as `sha256-970aa74c…`, when Juno loads Ollama's own file, which is named after its hash. Meanwhile, two engines that rank differently can report the very same name. That's why, in the example, a vector never travels alone. The client wraps each one in an `Embedding` together with its *space* (the reported model id, the pooling and the number of dimensions), and the similarity function refuses to compare across spaces:

```java
/** A vector plus its space: the model that made it, the pooling, the number of dimensions. */
record Embedding(String space, float[] vector) {}

/** The dot product of two unit vectors, refused across spaces: their coordinates don't match. */
static float cosine(Embedding a, Embedding b) {
    if (!a.space().equals(b.space())) throw new IllegalArgumentException(a.space() + " vs " + b.space());
    float sum = 0;
    for (int i = 0; i < a.vector().length; i++) sum += a.vector()[i] * b.vector()[i];
    return sum;
}
```

*In the example: [`Embedding`, lines 17–18](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L17-L18) and [`cosine`, lines 131–137](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L131-L137).*

In a real index, give the space its own columns: the model id, the pooling, the dimensions and the prefixes. Ideally add the SHA-256 of the model file and the engine version too, since a name can't tell two builds apart. Juno's model store pins a SHA-256 for every entry ([Juno Model Store](../rtfms.md#ref-juno-model-store)).

## Search is a loop

There is no index. The tickets sit in a `List`, and a search is a `for` loop that scores every one of them. On the way, it remembers the best ticket and the best *wrong* one, the ticket that came closest without being the answer:

```java
for (int i = 0; i < scores.length; i++) {
    scores[i] = cosine(q, tickets.get(i));
    if (scores[i] > scores[top]) top = i;
    if (i != query.answer()) bestWrong = Math.max(bestWrong, scores[i]);
}
```

*In the example: [`search`, lines 76–97](https://github.com/ml-cab/ml-for-java-minds/blob/cbb188972e0c4c29c4016f2cb3d358a3a8cc7c07/examples/Part2/ch11-embeddings-from-java/src/main/java/Embeddings101.java#L76-L97).*

The loop keeps only the top ticket. For the top K that [Chapter 10](#ch-10)'s pipeline retrieves, keep a `PriorityQueue` of size K in the same loop. The right ticket's score minus `bestWrong` is the query's *margin*: positive when the right ticket won, and it tells us by how much. Raw scores can't be compared across models ([Chapter 9](#ch-09), fact 7), but rankings can, and so can the sign of a margin (did the right ticket win?). Its size is in the model's own units.

Six queries with known answers are a miniature of the evaluation set from [Chapter 10](#ch-10) (fact 3), and top-1 and mean margin are its metrics. Swap in questions from your own tickets, and the same loop is how you choose a model. It costs one dot product per ticket; the sizing note below shows how far that goes.

## Run it

`main` runs the search on every server in a list: eight support tickets, and six queries that share no keyword with their answer. Let's start with Ollama:

```bash
ollama pull nomic-embed-text
cd examples/Part2/ch11-embeddings-from-java
java src/main/java/Embeddings101.java          # JDK 17 or newer, no build step
```

*Want every server in the list at once? One command installs them, starts them, runs the tests and shuts everything down again. From the example folder, run `scripts/debian/test.sh` on Debian or Ubuntu, or `powershell -ExecutionPolicy Bypass -File scripts\windows\test.ps1` on Windows 10 or 11. Short on memory? Add `nomic` or `chat`, and it runs one group at a time. [The example's README](https://github.com/ml-cab/ml-for-java-minds/tree/master/examples/Part2/ch11-embeddings-from-java#readme) has the details.*

```
=== Ollama, nomic-embed-text at http://127.0.0.1:11434
space: nomic-embed-text, default pooling, 768 dimensions
ok   0.600  customer wants a refund                            -> Asking for money back after the double charge
ok   0.581  the bill is a month late                           -> Invoice #4411 is overdue by 30 days
ok   0.595  locked out, the recovery message never shows up    -> Password reset email never arrives
MISS 0.545  the program dies right after I open it             -> Please cancel my subscription and close the account
ok   0.521  download everything as a spreadsheet               -> How do I export my data as CSV?
ok   0.562  stop charging me, I am leaving for good            -> Please cancel my subscription and close the account
top-1 5/6, mean margin +0.044
```

Five of six right, and no query shares a word with its answer. Not bad! The one miss is "the program dies right after I open it", which lands on the cancellation ticket instead of the crash. Looks like the model's limit, right? It isn't, and the next section shows why. A server from the list that isn't running just prints `not running`, so the program works with whatever you've started.

## One file, three engines

Ollama keeps the model as an F16 GGUF file (`ollama show nomic-embed-text --modelfile` prints its path). Run `test.sh` once, and it links that file into the example folder as `build/models/nomic-embed-text-v1.5.f16.gguf`. Let's hand that very file to llama.cpp's server on port 8091 and to Juno on port 8081, each in its own terminal:

```bash
PORT=8091 POOLING=mean scripts/debian/setup/llamacpp-embeddings.sh build/models/nomic-embed-text-v1.5.f16.gguf
PORT=8081 scripts/debian/setup/juno-embeddings.sh build/models/nomic-embed-text-v1.5.f16.gguf
```

On Windows, the `.ps1` twins in `scripts\windows\setup\` do the same, with `$env:PORT`. The same program gives:

| Engine | The nomic file | Top-1 | Mean margin |
|---|---|---|---|
| llama.cpp `llama-server` | Ollama's F16 file | 6 / 6 | +0.064 |
| Juno | Ollama's F16 file | 6 / 6 | +0.064 |
| Juno | the Q8_0 build from the Hugging Face Hub | 6 / 6 | +0.061 |
| Ollama 0.19.0 | its own F16 file | 5 / 6 | +0.044 |

llama.cpp and Juno, two engines that share no code, agree to the third decimal on every score, and both rank all six answers first: the crash query finds the crash ticket. Ollama, reading the same bytes, does not. Its server log tells us why: `ollama runner --ollama-engine`. For this model, Ollama 0.19.0 doesn't call llama.cpp at all. It runs `nomic-bert` on its own Go engine, and that engine's vectors differ from the other two (a cosine of only 0.90 to 0.95 between Ollama's vector and llama.cpp's for the same text). One close call flips.

Now look at what did *not* warn us. The response had the right model id, the right length, unit-length vectors, and scores in a plausible range. Nothing failed. The only thing that caught the difference was a handful of queries with known answers. An engine upgrade can change your vectors just as surely as a model change can. So pin the engine version next to the model, and treat an upgrade as a re-embedding migration that has to pass your evaluation set first.

The third row is Juno's own way to fetch the model. `--hf` downloads the GGUF from the Hugging Face Hub once, and since the file is an embedding model, Juno switches `/v1/embeddings` on by itself:

```bash
./juno local --hf nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0 --api-port 8081
```

That's the server `test.sh` starts on port 8081. To start it yourself from the example folder, run `PORT=8081 scripts/debian/setup/juno-embeddings.sh nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0`. It even builds Juno first if it has to.

```
=== Juno, nomic-embed-text at http://127.0.0.1:8081
space: nomic-embed-text-v1.5, default pooling, 768 dimensions
ok   0.644  customer wants a refund                            -> Asking for money back after the double charge
ok   0.610  the bill is a month late                           -> Invoice #4411 is overdue by 30 days
ok   0.615  locked out, the recovery message never shows up    -> Password reset email never arrives
ok   0.591  the program dies right after I open it             -> App crashes on startup after the 2.3 update
ok   0.491  download everything as a spreadsheet               -> How do I export my data as CSV?
ok   0.535  stop charging me, I am leaving for good            -> Please cancel my subscription and close the account
top-1 6/6, mean margin +0.061
```

The same order, and every score within 0.01 of the F16 file's. The small differences come from the weights, not the engine: this file stores them rounded to 8 bits instead of 16, and loading the F16 file into Juno removes them, as the table shows. Repeated runs move the third decimal by up to 0.002. The client didn't change either. Juno answers with its own id, `nomic-embed-text-v1.5`, and the `Embedding` records simply carry that id.

## A chat model as an embedding model

The list also holds a chat model, TinyLlama 1.1B. Juno (port 8080, started with `--embeddings`) and llama.cpp's server (port 8090, `--embeddings --pooling mean`) both load it from the very same `Q4_K_M` file. The start scripts are the same two as above, `juno-embeddings.sh` and `llamacpp-embeddings.sh` in `scripts/debian/setup/`, with `.ps1` twins for Windows.

**Pooling, chosen per request.** A transformer produces one vector per token ([Chapter 7](#ch-07): four tokens in, four contextualised vectors out). That vector is the token's *hidden state*: what the model makes of the token in the light of everything it can see. *Pooling* turns the hidden states into one vector per text: `mean` averages them, `last` takes the final token's, `cls` takes the first token's. Juno lets each request choose with `x_juno_pooling`, so one running server compares all three on the chat model, as three rows of the server list. Here they are next to the dedicated model:

| Engine | Model | Pooling | Top-1 | Mean margin |
|---|---|---|---|---|
| llama.cpp | `nomic-embed-text` (F16) | from the file (`mean`) | 6 / 6 | +0.064 |
| Juno | TinyLlama 1.1B Chat | `mean` | 3 / 6 | -0.035 |
| llama.cpp | the same TinyLlama file | `mean` | 3 / 6 | -0.039 |
| Juno | TinyLlama 1.1B Chat | `last` | 3 / 6 | +0.017 |
| Juno | TinyLlama 1.1B Chat | `cls` | 1 / 6 | 0.000 |

The dedicated model ranked every answer first. The chat model missed at least half, however we pooled it. Under mean pooling, one ticket, "Asking for money back after the double charge", won every miss, even for "download everything as a spreadsheet". That's the "hub" behavior from [Chapter 9](#ch-09) (fact 8): one point that sits near everything. Juno and llama.cpp agreed to within 0.005 on every score they printed, so the misses belong to the model, not to the engine. (Close calls like these can also flip with the machine: on another laptop, both mean-pooling rows came out 2 / 6.) And notice this: TinyLlama's raw scores under mean pooling (0.66 to 0.76) were *higher* than nomic's, yet it ranked worse. A similarity threshold never carries over from one model to another ([Chapter 9](#ch-09), fact 7; [Chapter 10](#ch-10), fact 4).

`cls` gave every text the *same* vector. Every query scored 1.000 against the first ticket, and its one "hit" was pure tie-breaking luck. Why? A chat model reads left to right, so the first position sees only itself, and it always holds the same start-of-text token (the `<BOS_TOKEN>` in [Chapter 7](#ch-07)'s tokenizer example). In an encoder such as BERT, every position sees the whole input, and models like `bge-small-en-v1.5` are trained to put their summary in that first position. That's why their GGUF files declare `cls` pooling, and why Juno reads the default pooling from the file for embedding models.

**Shorter vectors, on purpose.** `nomic-embed-text` v1.5 is a Matryoshka model ([Chapter 9](#ch-09), fact 5; [Kusupati et al., 2022](../references.md#ref-matryoshka)): the first part of its vector is a usable embedding on its own. Both Juno and Ollama accept OpenAI's `dimensions` field for it ([OpenAI embeddings guide](../references.md#ref-openai-embeddings-guide)). Juno takes only the sizes the model publishes (768, 512, 256, 128 or 64 for nomic) and answers any other with an HTTP 400; Ollama cuts to whatever size you ask. Ask for 256 dimensions instead of 768, and each vector takes 1 KB instead of 3 KB, and the search loop does a third of the work. Cutting a unit vector leaves it shorter than 1. Both servers scale it back, and the client's `normalize` would fix it on any server that didn't. On these tickets, the 256-dimension row costs one answer: 5 / 6 and a mean margin of +0.047, against 6 / 6 and +0.061 at full length on the same server. Is that trade worth it on your data? That's a question for your evaluation set.

## Sizing note

**Ingestion is a batch job.** Embedding 10,000 support tickets is one offline pass over the corpus, the same kind of job as building a search index, and it never runs on the request path. Send the texts in batches, since `input` takes an array: 32 per request means 313 calls for 10,000 tickets. Check each text against the model's input limit before sending it, because Ollama trims over-long input silently by default ([Chapter 10](#ch-10), fact 8).

**The vectors fit in memory.** A 768-dimension vector is 768 × 4 bytes = 3 KB. 10,000 vectors take 31 MB, 100,000 take 307 MB, and 1,000,000 take 3 GB.

**A loop is the right search at this size.** Searching 100,000 vectors of 768 dimensions is a `for` loop over a 100,000-element `List` that computes a 768-term sum for each element: about 77 million multiply-adds. Sounds like a lot? Measured on one core of a laptop CPU (an Intel Core i5-1240P), a plain Java loop like the one above takes 88 ms for 100,000 vectors, and the time grows in step with the list: 9 ms for 10,000, 0.9 s for a million. So up to about 100,000 vectors we need no index, no tuning and no extra service, and every answer is exact. When a full scan no longer fits the latency budget, an approximate nearest-neighbor index such as HNSW (Hierarchical Navigable Small World), the subject of the next chapter, takes over.

## Conclusion

Strip away the vocabulary, and an embedding model is a dependency like any other: a pure function from `String` to `float[]`, called once per document at ingestion and once per query at request time. Everything in this chapter treats that function with the discipline we already give to any external contract. Here's the checklist to bring to code review:

- **The contract is more than the model id.** Prefixes such as `search_query:` and `search_document:` belong in the same object as the id. A missing prefix doesn't throw; it quietly changes the vectors.
- **Normalize once, on the way in.** Unit-length vectors turn cosine similarity into a dot product, and the hot loop into a multiply-and-sum.
- **A vector without its space is data without a schema.** Store the model id with the pooling and the dimensions, and never compare vectors from two spaces. Changing models is a re-embedding migration, and the index should refuse to mix them.
- **Pin the engine with the model.** The same nomic file ranked every answer first on llama.cpp and on Juno, and missed one on Ollama's new engine, with nothing in the response to tell them apart.
- **A chat model can embed; an embedding model searches.** Pooling a chat model's hidden states gives you a vector with no extra download, fine for a prototype. On the same queries, though, the dedicated model ranked every answer first and the chat model missed at least half.
- **Start with a loop.** Up to about 100,000 vectors, a loop over every vector is exact, fast enough, and needs no extra infrastructure.
- **Measure on your own data.** Keep a keyword path next to the vector path ([Chapter 10](#ch-10), fact 2), and pick a model, and an engine, with a small evaluation set of your own queries, like the six in this chapter's example, not with a leaderboard.

Now look back at the diagram at the top of [Chapter 10](#ch-10). We've built its first two boxes: documents are embedded into an index, and a question is embedded and matched against it. Everything else in the diagram stands on them. The retrieved chunks are what the model will answer from, and they are where the input guard and the evaluation harness start. The vocabulary will keep changing, but the engineering underneath stays familiar: contracts, schemas, indexes, and tests.

**Further reading:**

- OpenAI. [Embeddings API reference](https://platform.openai.com/docs/api-reference/embeddings) ([References](../references.md#ref-openai-embeddings-api)) - the `/v1/embeddings` request and response shapes used by the code above.
- OpenAI. [Vector embeddings guide](https://developers.openai.com/api/docs/guides/embeddings) ([References](../references.md#ref-openai-embeddings-guide)) - plain-text inputs, and the `dimensions` parameter for shorter vectors.
- Ollama. [Embeddings](https://docs.ollama.com/capabilities/embeddings) and [Generate embeddings](https://docs.ollama.com/api/embed) ([RTFMs](../rtfms.md#ref-ollama-embeddings)) - batching through `input`, normalized output, and the `truncate` flag that silently shortens long input.
- Juno. [Embeddings API](https://ml.cab/juno-documentation/embeddings-api) ([RTFMs](../rtfms.md#ref-juno-embeddings)) and [Model Store](https://ml.cab/juno-documentation/model-store) ([RTFMs](../rtfms.md#ref-juno-model-store)) - dedicated encoders and chat-model pooling behind one endpoint, pooling per request, unit-length vectors by default, `dimensions`, and model entries that carry their prefixes and a pinned SHA-256.
- nomic-ai. [nomic-embed-text-v1.5 model card](https://huggingface.co/nomic-ai/nomic-embed-text-v1.5) ([RTFMs](../rtfms.md#ref-nomic-embed-model-card)) - the `search_document:` and `search_query:` prefixes.
- Wang, L. et al. (2022). [Text Embeddings by Weakly-Supervised Contrastive Pre-training](https://arxiv.org/abs/2212.03533). arXiv:2212.03533 ([References](../references.md#ref-e5)) - E5, and the `query:` / `passage:` convention.
- Kusupati, A. et al. (2022). [Matryoshka Representation Learning](https://proceedings.neurips.cc/paper_files/paper/2022/hash/c32319f4868da7613d78af9993100e42-Abstract.html). *NeurIPS 2022* ([References](../references.md#ref-matryoshka)) - embeddings whose leading dimensions are usable on their own, the idea behind the `dimensions` field.
- ml-cab. [`Embeddings101.java`, the example for this chapter](https://github.com/ml-cab/ml-for-java-minds/tree/master/examples/Part2/ch11-embeddings-from-java) ([RTFMs](../rtfms.md#ref-example-embeddings101)) - the servers it compares, what to expect, and what to try once it runs.

---

[← Chapter 10: Embeddings 101: Turning Text into Vectors Your Services Can Search](#ch-10) &nbsp;|&nbsp; [Table of Contents](../index.md) &nbsp;|&nbsp; [Chapter 12: Vector Databases and ANN Indexes: HNSW for People Who Think in B-Trees →](#ch-12)
