(ch-10)=
# 10. Embeddings 101: Turning Text into Vectors Your Services Can Search

## Welcome to Part II: LLMs and Practical Paths

Part I gave you the mental model: a model is a function whose body is a weights file, training is the build step, inference is the runtime, and a vector is a point in a space where nearness carries meaning.
Part II is where that model leaves the whiteboard and meets your codebase.

A few notes before we start. The examples reuse the tools from earlier chapters, and everything goes through the OpenAI-compatible wire format, so nothing here ties you to one engine. Embeddings come first because everything after them reaches back for them: retrieval searches with them, evaluation can score answers with them, and prompt injection often arrives inside documents that retrieval fetched. Part II builds the pipeline in the diagram below end to end, then hardens it: guarding what goes in, validating what comes out, and measuring the result.

```mermaid
flowchart TB
    subgraph ING["Ingestion (offline, batch)"]
        D["Documents"] -->|"embed"| I[("Vector index")]
    end
    subgraph REQ["Request path (online)"]
        Q["User question"] -->|"embed, search"| R["Retrieved top-K chunks"]
        R --> IG["Input guard<br/>(untrusted-text checks)"]
        IG --> P["Prompt assembly"]
        P --> M["Model<br/>(sampling, structured output)"]
        M --> OV["Output validation<br/>(schema, tool-call, safety checks)"]
        OV --> O["Answer or action"]
    end
    I --> R
    E["Evaluation harness (offline)<br/>eval set + scoring"] -.->|"measures"| REQ
```

Solid arrows carry data: documents are embedded into an index ahead of time, and each user question flows down the request path from top to bottom. The input guard and the output validation are checkpoints on that path; they inspect or reject data in transit, like the validation layers you already put around any service. The dashed arrow is different: the evaluation harness never handles a live request. It replays a fixed set of questions through the request path, scores the results, and tells you which stage to tune.

| Stage in the diagram | What happens there | The Java instinct it reuses |
|---|---|---|
| **Ingestion: embed and index** | Documents are converted to vectors once and stored in a vector index | Building a database index ahead of query time |
| **Embed, search, retrieve** | The question is embedded and the nearest chunks are fetched from the index | A key lookup with some threshold, with similarity in place of equality |
| **Input guard** | Retrieved text is treated as untrusted input before it reaches the model | Input validation; the SQL-injection mindset |
| **Prompt assembly** | Instructions, retrieved chunks and the question are combined into one request | A request DTO built against an API contract |
| **Model** | The model generates the answer under sampling settings and an output-format constraint | A remote service call behind a stable interface (JDBC-style) |
| **Output validation** | The answer is parsed and checked against a schema; tool calls and unsafe content are rejected | Deserialization plus bean validation; RPC argument checks |
| **Evaluation harness** | A fixed question set is replayed and scored, offline | A regression test suite |

---

## What an Embedding Is

An **embedding** is the output of feeding text into a specialized model whose only job is to compress meaning into a fixed-length vector, typically 384 to 4096 numbers (`float[]`), regardless of whether the input was one word or three paragraphs.

```mermaid
flowchart LR
    T["'The invoice was overdue by 30 days'"] --> M[Embedding model]
    M --> V["[0.021, -0.443, 0.118, ..., 0.077]<br/>(fixed length, e.g. 768 floats)"]
```

As we just discussed previously, two texts with similar meaning produce vectors that are close together by cosine similarity, even if they don't share a single word:

```
embed("late payment")        ~ [0.019, -0.440, 0.121, ...]   -- close to "overdue invoice"
embed("cute puppy photos")   ~ [-0.512, 0.077, -0.301, ...]  -- far away
```

This is the key capability that unlocks **semantic search**: instead of matching keywords (`LIKE '%overdue%'`), you match *meaning*. A support ticket search for "customer wants a refund" can surface a ticket that says "asking for money back": zero shared keywords, high semantic similarity.

## Where Embeddings Came From

The idea is older than it looks, and the history explains why the modern version works.

**Keywords fail because people disagree about words.** [Deerwester et al. (1990)](../references.md#ref-lsa) opened their paper on *latent semantic analysis* with a sobering observation, citing earlier user studies: two people asked to name the same everyday object pick the same main keyword less than a fifth of the time. A search index built on exact words is therefore betting on a coincidence. Their fix was a matrix decomposition (singular-value decomposition) that squeezed a huge term-by-document table down to roughly 100 numbers per document, so that a query and a document could be close even when they shared no terms. Today's embedding models are the same idea with a learned neural encoder and a few hundred to a few thousand numbers instead of about a hundred.

**The vector table became a learned artifact in 2003.** [Bengio et al. (2003)](../references.md#ref-neural-lm) started from an uncomfortable piece of arithmetic: modelling the joint distribution of just 10 consecutive words over a 100,000-word vocabulary needs on the order of 10^50 free parameters if you treat words as unrelated symbols. Their way out was to give every word a learned vector and let the model share statistical strength between words with nearby vectors, so a sentence never seen in training could still score well if it resembled one that was. That lookup table of learned vectors is exactly the embedding table you met in [Chapter 7](#ch-07), and [word2vec](../references.md#ref-word2vec) ([Chapter 9](#ch-09)) later made learning it cheap.

**Sentence-level embeddings made search practical in 2019.** Plain BERT could compare two sentences very accurately, but only by reading them *together*, which is useless for search over a large collection. [Reimers & Gurevych (2019)](../references.md#ref-sbert) fixed that with Sentence-BERT: encode each text once, independently, and compare the resulting vectors with cosine similarity. Fact 1 below puts a number on how much that matters.

## How an Embedding Model Is Trained: Pull Together, Push Apart

Most modern embedding models are trained with a **contrastive objective**: show the model pairs of texts that should be neighbors (a question and the passage that answers it, two paraphrases) and texts that should not, and adjust the weights so that positives end up close and negatives end up far apart.

```mermaid
flowchart LR
    A["anchor: 'late payment'"] -->|"pull closer"| P["positive: 'overdue invoice'"]
    A -.->|"push apart"| N["negative: 'cute puppy photos'"]
```

You can think of it as training a hash function in reverse. A normal hash is designed so that similar inputs scatter ([Chapter 9](#ch-09)); an embedding model is trained so that similar *meanings* collide into the same neighborhood.

How little supervision this needs is striking. [Gao et al. (2021)](../references.md#ref-simcse) showed with **SimCSE** that you can take a sentence, run it through the encoder twice with different random dropout masks, and treat the two slightly different outputs as a positive pair, with the other sentences in the batch serving as negatives. The only "augmentation" is the ordinary dropout noise that neural networks already use during training, and removing it makes the representations collapse. Retrieval systems use the same recipe with real labels: [Karpukhin et al. (2020)](../references.md#ref-dpr) trained separate question and passage encoders on a comparatively modest number of question-passage pairs and beat a strong keyword baseline on open-domain question answering.

## Using Embeddings from Java

From a Java engineering point of view, an embedding model is a pure function: text in, `float[]` out. You call it once per document at ingestion time and once per query at search time, then compare the results with the similarity measures from [Chapter 9](#ch-09).

### Where the vectors come from

You can get embeddings from a hosted API, from a local server such as **llama.cpp**'s `llama-server` or **Ollama** (pull an embedding model like `nomic-embed-text` and call its HTTP endpoint; `ollama run` on such a model also prints a vector, which is handy for a first experiment), or in-process: Juno's `JunoPlayer.embed(messages)` returns the model's last hidden state as a `float[]` with no separate embedding model or network call, reusing the same GGUF that also does chat. That convenience comes with a caveat: a chat model's hidden state was not trained with the contrastive objective above, so before using it for production search, compare it against a dedicated embedding model on your own data (fact 3 explains how).

The rest of this section talks to the endpoint that hosted APIs, Ollama and llama.cpp's server all expose: `POST /v1/embeddings`. `input` takes one string or an array of strings, and the response carries one vector per input, in input order:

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

### Queries and documents are not the same kind of text

Many embedding models are trained with a marker in front of every input and expect the same marker at inference time. `nomic-embed-text` wants `search_document: ` before every document and `search_query: ` before every query, and its model card calls the prefix a requirement ([nomic-embed-text model card](../rtfms.md#ref-nomic-embed-model-card)). The E5 family uses `passage: ` and `query: ` ([Wang et al., 2022](../references.md#ref-e5)). OpenAI's `text-embedding-3` models take plain text. The server does not add the marker for you.

This is a silent bug. Leave the prefix out and the call still succeeds, the vector still has the right length, and every score is still a number between -1 and 1. Retrieval quality just gets worse, and no exception tells you. So the prefixes belong to the model's contract, not to the call sites. Keep them in the same object as the model id. The five code blocks in this section are one file, `SemanticSearchDemo.java`, shown in order:

```java
import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.PriorityQueue;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public class SemanticSearchDemo {

    /** An embedding model is a contract: its id plus the prefixes it was trained to expect. */
    record EmbeddingModel(String id, String queryPrefix, String documentPrefix) {
        static final EmbeddingModel NOMIC = new EmbeddingModel(
            "nomic-embed-text", "search_query: ", "search_document: ");
        static final EmbeddingModel OPENAI_SMALL = new EmbeddingModel(
            "text-embedding-3-small", "", "");   // takes no prefixes
    }
```

### The client

The client sends a batch, puts the right prefix in front of each text, checks the status code, and normalizes every vector on the way in. Parsing is a regular expression only so that the file runs on the JDK alone; in a service, use Jackson.

```java
    /** One call to POST {baseUrl}/v1/embeddings: the same JSON for OpenAI, Ollama, llama.cpp, Juno. */
    static final class EmbeddingClient {
        private static final Pattern VECTOR =
            Pattern.compile("\"embedding\"\\s*:\\s*\\[([^\\]]*)\\]");

        private final HttpClient http = HttpClient.newHttpClient();
        private final String baseUrl;
        private final String apiKey;              // null for local servers
        final EmbeddingModel model;

        EmbeddingClient(String baseUrl, String apiKey, EmbeddingModel model) {
            this.baseUrl = baseUrl;
            this.apiKey = apiKey;
            this.model = model;
        }

        List<float[]> embedDocuments(List<String> texts) throws IOException, InterruptedException {
            return embed(texts, model.documentPrefix());
        }

        float[] embedQuery(String query) throws IOException, InterruptedException {
            return embed(List.of(query), model.queryPrefix()).get(0);
        }

        private List<float[]> embed(List<String> texts, String prefix)
                throws IOException, InterruptedException {
            var inputs = new StringBuilder();
            for (String t : texts) {
                if (inputs.length() > 0) inputs.append(',');
                inputs.append(jsonString(prefix + t));
            }
            String body = "{\"model\":" + jsonString(model.id()) + ",\"input\":[" + inputs + "]}";

            var request = HttpRequest.newBuilder(URI.create(baseUrl + "/v1/embeddings"))
                .header("Content-Type", "application/json")
                .POST(HttpRequest.BodyPublishers.ofString(body));
            if (apiKey != null) request.header("Authorization", "Bearer " + apiKey);

            HttpResponse<String> response =
                http.send(request.build(), HttpResponse.BodyHandlers.ofString());
            if (response.statusCode() != 200) {
                throw new IOException("Embedding call failed: HTTP " + response.statusCode()
                    + " " + response.body());
            }

            // The response is {"data":[{"index":0,"embedding":[...]}, ...], ...}, in input order.
            // A real service would use Jackson; a regex keeps this file runnable with the JDK alone.
            var vectors = new ArrayList<float[]>();
            Matcher m = VECTOR.matcher(response.body());
            while (m.find()) {
                String[] parts = m.group(1).split(",");
                float[] v = new float[parts.length];
                for (int i = 0; i < parts.length; i++) v[i] = Float.parseFloat(parts[i].trim());
                vectors.add(normalize(v));        // normalize once, on the way in
            }
            if (vectors.size() != texts.size()) {
                throw new IOException("Sent " + texts.size() + " texts, got " + vectors.size() + " vectors");
            }
            return vectors;
        }
    }
```

### Normalize once, on ingest

If every stored vector has length 1, cosine similarity is a plain dot product ([Chapter 9](#ch-09), fact 2): no square roots at query time. So the client normalizes each vector as it arrives, and the search loop below is a single multiply-and-sum. Vectors are stored as `float[]`, four bytes per number ([Chapter 9](#ch-09), fact 6), where Chapter 9's illustrative methods used `double[]`; the arithmetic is identical. Normalizing twice changes nothing, so it is safe even when the server already returns unit vectors (Ollama's native endpoint does).

```java
    /** Scale to length 1, so cosine similarity becomes a plain dot product (Chapter 9, fact 2). */
    static float[] normalize(float[] v) {
        double sumSquares = 0;
        for (float x : v) sumSquares += (double) x * x;
        double norm = Math.sqrt(sumSquares);
        float[] unit = new float[v.length];
        for (int i = 0; i < v.length; i++) unit[i] = (float) (v[i] / norm);
        return unit;
    }

    static float dot(float[] a, float[] b) {
        float sum = 0;
        for (int i = 0; i < a.length; i++) sum += a[i] * b[i];
        return sum;
    }

    static String jsonString(String s) {
        var sb = new StringBuilder("\"");
        for (char c : s.toCharArray()) {
            switch (c) {
                case '"'  -> sb.append("\\\"");
                case '\\' -> sb.append("\\\\");
                case '\n' -> sb.append("\\n");
                case '\r' -> sb.append("\\r");
                case '\t' -> sb.append("\\t");
                default   -> { if (c < 0x20) sb.append(String.format("\\u%04x", (int) c)); else sb.append(c); }
            }
        }
        return sb.append('"').toString();
    }
```

### Store the model next to the vector

A frequent beginner mistake is comparing embeddings from *two different models*. Embedding spaces are not universal coordinate systems: model A's vector for "dog" and model B's vector for "dog" live in unrelated spaces, the way two different hash functions produce unrelated hashes for the same input. Embed queries and documents with the *same* model, and re-embed everything if you ever switch.

Because a vector is meaningless without knowing which model produced it, store that fact next to it. This is [Chapter 3](#ch-03)'s "feature engineering is schema design" applied to the vector store. A `modelId` column plays the same role as a schema-version column: it is what lets you detect a mixed index, and it is what makes "re-embed everything" a controlled migration instead of an archaeological dig. The index below refuses a chunk from another model or with another dimension count, and its search is a full scan that keeps the best K hits in a small min-heap:

```java
    record EmbeddedChunk(String chunkId, String text, String modelId, int dimensions, float[] vector) {}

    record Hit(EmbeddedChunk chunk, float score) {}

    /** A full scan with a bounded min-heap: O(N * dimensions) per query, no index to maintain. */
    static final class BruteForceIndex {
        private final String modelId;
        private final List<EmbeddedChunk> chunks = new ArrayList<>();

        BruteForceIndex(String modelId) { this.modelId = modelId; }

        void add(EmbeddedChunk chunk) {
            if (!chunk.modelId().equals(modelId)) {
                throw new IllegalArgumentException(
                    "Index holds " + modelId + " vectors, chunk was embedded with " + chunk.modelId());
            }
            if (!chunks.isEmpty() && chunk.dimensions() != chunks.get(0).dimensions()) {
                throw new IllegalArgumentException("Dimension mismatch for chunk " + chunk.chunkId());
            }
            chunks.add(chunk);
        }

        List<Hit> search(float[] query, int k) {
            var best = new PriorityQueue<Hit>(Comparator.comparing(Hit::score));   // weakest hit on top
            for (EmbeddedChunk c : chunks) {
                float score = dot(query, c.vector());
                if (best.size() < k) best.add(new Hit(c, score));
                else if (score > best.peek().score()) { best.poll(); best.add(new Hit(c, score)); }
            }
            var result = new ArrayList<>(best);
            result.sort(Comparator.comparing(Hit::score).reversed());
            return result;
        }
    }
```

### Run it

`main` embeds five support tickets as one batch, then searches with a query that shares no keyword with the best match:

```java
    public static void main(String[] args) throws Exception {
        // Ollama on its default port; for OpenAI use "https://api.openai.com" plus an API key.
        var client = new EmbeddingClient(
            System.getProperty("baseUrl", "http://localhost:11434"), null, EmbeddingModel.NOMIC);

        List<String> tickets = List.of(
            "Asking for money back after the double charge",
            "Invoice #4411 is overdue by 30 days",
            "Password reset email never arrives",
            "App crashes on startup after the 2.3 update",
            "How do I export my data as CSV?");

        // Ingestion: documents in, one batch, document prefix applied by the client.
        var index = new BruteForceIndex(client.model.id());
        List<float[]> vectors = client.embedDocuments(tickets);
        for (int i = 0; i < tickets.size(); i++) {
            index.add(new EmbeddedChunk("ticket-" + i, tickets.get(i),
                client.model.id(), vectors.get(i).length, vectors.get(i)));
        }

        // Request path: one query, query prefix applied by the client.
        float[] query = client.embedQuery("customer wants a refund");
        for (Hit hit : index.search(query, 3)) {
            System.out.printf("%.3f  %s%n", hit.score(), hit.chunk().text());
        }
    }
}
```

```bash
ollama pull nomic-embed-text
java SemanticSearchDemo.java        # JDK 17 or newer
```

The same file is a ready-to-build Maven project in `examples/Part2/ch10-embeddings/semantic-search-demo`.

Expect the "money back" ticket on top, with the other four tickets scoring well below it; the exact scores depend on the model. To use a hosted API instead, change one line: `new EmbeddingClient("https://api.openai.com", System.getenv("OPENAI_API_KEY"), EmbeddingModel.OPENAI_SMALL)`.

## Eight Facts Worth Knowing Before You Ship Embeddings

None of these are needed to call `embed()`. Each one explains a behavior or a risk that otherwise shows up in production as a mystery.

**1. Independent encoding is what makes search possible at all.** Comparing two sentences by feeding both through BERT together costs one forward pass per *pair*. For a collection of 10,000 sentences, finding the most similar pair needs about 50 million such passes, which [Reimers & Gurevych (2019)](../references.md#ref-sbert) measured at roughly 65 hours on a V100 GPU. Encoding each sentence once and comparing cosines reduced the same job to about 5 seconds (plus a hundredth of a second for the comparisons). This is the same trade as building an index: pay once per document at ingestion so that each query is cheap.

**2. Dense retrieval is not automatically better than keywords.** On open-domain question answering, [Karpukhin et al. (2020)](../references.md#ref-dpr) reported top-20 retrieval accuracy 9 to 19 points (absolute) above a strong [BM25](../references.md#ref-bm25) baseline, and noted that dense and sparse signals are complementary, so combining them helps further. But when [Thakur et al. (2021)](../references.md#ref-beir) tested 10 retrieval systems zero-shot across 18 different datasets in the BEIR benchmark, BM25 turned out to be a robust baseline, and the cheap dense models often underperformed the other approaches outside the data they were trained on. That was 2021, so re-measure with the models you would actually deploy, but the lesson stands: keep a keyword path next to the vector path. As a rule of thumb (not a cited result), exact identifiers such as error codes and SKUs have little "meaning" to embed, which is where exact matching earns its keep.

**3. There is no best embedding model, only the best one for your data.** [Muennighoff et al. (2023)](../references.md#ref-mteb) built MTEB, a benchmark spanning eight kinds of embedding tasks (retrieval, clustering, classification, reranking and others) across dozens of datasets and 112 languages, and ran 33 models through it. Their headline finding is that no single method wins across all tasks. A leaderboard is a shortlist generator, not a verdict. The decision procedure is plain engineering: build a small, versioned evaluation set of real queries with known good results from *your* corpus, and score each candidate model on it.

**4. The training objective shapes the geometry you see.** [Chapter 9](#ch-09)'s fact 7 noted that raw cosine scores between unrelated texts can be surprisingly high because vectors crowd into a narrow cone. [Gao et al. (2021)](../references.md#ref-simcse) show, both in theory and in experiments, that the contrastive objective spreads that cone out and makes the space more uniform. So how "spread out" a model's scores are is partly an artifact of how it was trained, which is one more reason never to copy a similarity threshold from one model to another.

**5. Spaces from different models are cousins, not strangers.** The rule stands: embed queries and documents with the *same* model, as the `EmbeddedChunk` example above enforces. But the reason is subtler than "the spaces are unrelated." [Mikolov, Le & Sutskever (2013)](../references.md#ref-linear-map-languages) trained word-vector spaces for two languages separately, then found that a single learned linear map, fitted from a small bilingual dictionary, carried words from one space to the other with accuracy near 90% (precision at five candidates, English to Spanish). Separately trained spaces can have a similar geometric arrangement, because they describe the same world. That is research territory, not a production recipe for sentence embeddings, but it explains why migrating between models is feasible at all, and it is the same flavor of idea as training a small add-on instead of redoing the whole model: when two things almost agree, learn the small difference.

**6. An embedding is not an anonymized copy of the text.** It is tempting to assume that a list of floats cannot leak the sentence behind it. [Morris et al. (2023)](../references.md#ref-vec2text) showed otherwise: an iterative method that guesses text, re-embeds it, and corrects the guess recovered 92% of 32-token passages *exactly* from their embeddings, and pulled full names out of a dataset of clinical notes. Their headline result is for short passages, and exact recovery is harder for longer text, but the principle is what matters. Treat the vector store with the same access controls, PII redaction and retention rules as the source text, and make sure a deletion request covers the vectors too.

**7. Embeddings inherit the biases of the text they were trained on.** [Bolukbasi et al. (2016)](../references.md#ref-bolukbasi) showed that word vectors trained on Google News carried strong gender stereotypes, to a degree the authors called disturbing, and that the bias lived along a recoverable *direction* in the space, the same "directions carry meaning" property that makes `king - man + woman` work ([Chapter 9](#ch-09)). Sentence embeddings are a different generation of model, but in a search or recommendation feature the practical risk is the same: the ranking can quietly encode stereotypes nobody wrote down. Probe your own queries for it, and fold the cases you find into your evaluation set.

**8. One vector per chunk is one blended meaning per chunk.** An embedding squeezes any input into a fixed number of dimensions, so a long passage covering three topics becomes a single point somewhere between them, close to none. Every embedding model also has a maximum input length, and what happens beyond it depends on the runtime: some reject the request, some cut the text silently. Ollama's `/api/embed` has a `truncate` flag that defaults to `true`, so over-long input is trimmed and the vector describes only its beginning ([Ollama API reference](../rtfms.md#ref-ollama-embeddings)). It is the same failure mode as the context window in [Chapter 7](#ch-07). Both problems have the same remedy: split documents into passages of a sensible size before embedding them. This is a practical rule rather than a cited result. Chunking is the first design decision when you build retrieval over your own documents, and the chunk size is a parameter you tune against your evaluation set, not a constant you inherit.

## Sizing Note

**Ingestion is a batch job.** Embedding 10,000 support tickets is one offline pass over the corpus, the same kind of job as building a search index, and it never runs on the request path. Send the texts in batches, since `input` takes an array: 32 per request means 313 calls for 10,000 tickets.

**The vectors fit in memory.** A 768-dimension vector is 768 × 4 bytes = 3 KB. 10,000 vectors take 31 MB, 100,000 take 307 MB, and 1,000,000 take 3 GB ([Chapter 9](#ch-09), fact 6).

**A brute-force scan is the right search at this size.** It is O(N) per query, and the cost is small. The benchmark in `examples/Part2/ch10-embeddings/benchmark` runs the same scan loop as the `BruteForceIndex` above on random 768-dimension vectors, top 5, one thread. On a 2.1 GHz Xeon cloud VM (JDK 21) it reports the median of 30 queries: about 8 ms for 10,000 vectors, about 90 ms for 100,000, and about 220 ms for 250,000. Run it on your own hardware; the absolute numbers move with the CPU, the linear growth does not. Up to about 100,000 vectors you need no index, no tuning and no extra service, and every answer is exact. At this rate a million vectors costs about 0.9 seconds per query. When a scan no longer fits your latency budget, an approximate index such as HNSW ([Chapter 9](#ch-09), fact 4) takes over from it.

**Further reading:**

*Where embeddings come from*

- Deerwester, S., Dumais, S. T., Furnas, G. W., Landauer, T. K., & Harshman, R. (1990). [Indexing by Latent Semantic Analysis](https://doi.org/10.1002/%28SICI%291097-4571%28199009%2941:6%3C391::AID-ASI1%3E3.0.CO;2-9). *Journal of the American Society for Information Science*, 41(6), 391-407 ([References](../references.md#ref-lsa)) - search by position in a learned low-dimensional space rather than by shared words, decades before neural embeddings.
- Bengio, Y., Ducharme, R., Vincent, P., & Jauvin, C. (2003). [A Neural Probabilistic Language Model](https://www.jmlr.org/papers/v3/bengio03a.html). *Journal of Machine Learning Research*, 3, 1137-1155 ([References](../references.md#ref-neural-lm)) - the paper that learned a vector per word and the language model together, and the arithmetic behind the 10^50 parameters.
- Reimers, N., & Gurevych, I. (2019). [Sentence-BERT: Sentence Embeddings using Siamese BERT-Networks](https://arxiv.org/abs/1908.10084). *EMNLP-IJCNLP 2019*, 3982-3992 ([References](../references.md#ref-sbert)) - encode once, compare with cosine; the source of the 65-hours-versus-5-seconds comparison.
- Gao, T., Yao, X., & Chen, D. (2021). [SimCSE: Simple Contrastive Learning of Sentence Embeddings](https://arxiv.org/abs/2104.08821). *EMNLP 2021* ([References](../references.md#ref-simcse)) - contrastive training with dropout as the only noise, and why the objective makes the space more uniform.

*Calling an embedding endpoint*

- OpenAI. [Embeddings API reference](https://platform.openai.com/docs/api-reference/embeddings) ([References](../references.md#ref-openai-embeddings-api)) - the `/v1/embeddings` request and response shapes used by the code above.
- Ollama. [Embeddings](https://docs.ollama.com/capabilities/embeddings) and [Generate embeddings](https://docs.ollama.com/api/embed) ([RTFMs](../rtfms.md#ref-ollama-embeddings)) - batching through `input`, normalized output, and the `truncate` flag (fact 8).
- nomic-ai. [nomic-embed-text-v1.5 model card](https://huggingface.co/nomic-ai/nomic-embed-text-v1.5) ([RTFMs](../rtfms.md#ref-nomic-embed-model-card)) - the `search_document:` and `search_query:` prefixes.
- Wang, L. et al. (2022). [Text Embeddings by Weakly-Supervised Contrastive Pre-training](https://arxiv.org/abs/2212.03533). arXiv:2212.03533 ([References](../references.md#ref-e5)) - E5, and the `query:` / `passage:` convention.

*Retrieval and benchmarks*

- Karpukhin, V. et al. (2020). [Dense Passage Retrieval for Open-Domain Question Answering](https://arxiv.org/abs/2004.04906). *EMNLP 2020* ([References](../references.md#ref-dpr)) - dual-encoder retrieval that beat BM25 on question answering, and the observation that the two are complementary.
- Thakur, N., Reimers, N., Rücklé, A., Srivastava, A., & Gurevych, I. (2021). [BEIR: A Heterogeneous Benchmark for Zero-shot Evaluation of Information Retrieval Models](https://arxiv.org/abs/2104.08663). *NeurIPS 2021, Datasets and Benchmarks Track* ([References](../references.md#ref-beir)) - why BM25 is still the baseline to beat when the data is not the data the model was trained on.
- Muennighoff, N., Tazi, N., Magne, L., & Reimers, N. (2023). [MTEB: Massive Text Embedding Benchmark](https://arxiv.org/abs/2210.07316). *EACL 2023* ([References](../references.md#ref-mteb)) - the standard way to shortlist embedding models, and the finding that none dominates every task.
- Robertson, S., & Zaragoza, H. (2009). [The Probabilistic Relevance Framework: BM25 and Beyond](https://doi.org/10.1561/1500000019). *Foundations and Trends in Information Retrieval*, 3(4), 333-389 ([References](../references.md#ref-bm25)) - the keyword-ranking function that every dense retriever is measured against.

*Spaces, privacy, and bias*

- Mikolov, T., Le, Q. V., & Sutskever, I. (2013). [Exploiting Similarities among Languages for Machine Translation](https://arxiv.org/abs/1309.4168). arXiv:1309.4168 ([References](../references.md#ref-linear-map-languages)) - separately trained vector spaces related by a learned linear map (fact 5).
- Morris, J. X., Kuleshov, V., Shmatikov, V., & Rush, A. M. (2023). [Text Embeddings Reveal (Almost) As Much As Text](https://arxiv.org/abs/2310.06816). *EMNLP 2023* ([References](../references.md#ref-vec2text)) - embedding inversion, and why a vector store deserves the same care as the documents it was built from (fact 6).
- Bolukbasi, T., Chang, K.-W., Zou, J. Y., Saligrama, V., & Kalai, A. T. (2016). [Man is to Computer Programmer as Woman is to Homemaker? Debiasing Word Embeddings](https://proceedings.neurips.cc/paper/2016/hash/a486cd07e4ac3d270571622f4f316ec5-Abstract.html). *NeurIPS 2016*, 4349-4357 ([References](../references.md#ref-bolukbasi)) - bias as a direction in the space, and a method to remove it (fact 7).

---

[← Chapter 9: Vectors and Similarity, Not Just Embeddings: Cosine, Dot Product, and Why "Closeness" Works](#ch-09) &nbsp;|&nbsp; [Table of Contents](../index.md)
