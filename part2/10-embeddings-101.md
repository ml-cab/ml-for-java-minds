(ch-10)=
# 10. Embeddings 101: Turning Text into Vectors Your Services Can Search

## Welcome to Part II: LLMs and Practical Paths

In the previous chapters, we developed the mental picture: a model is a function whose body is a weights file, training is the build step, inference is the runtime, and a vector is a point in a space where nearness carries meaning. **Part II** is where that model leaves the whiteboard and meets your codebase.

Embeddings come first because everything after them reaches back for them: retrieval searches with them, evaluation can score answers with them, and prompt injection often arrives inside documents that retrieval fetched. Part II builds the pipeline in the diagram below end to end, then hardens it: guarding what goes in, validating what comes out, and measuring the result. By default, every engine is reached through the OpenAI-compatible wire format, so nothing ties you to one of them. This chapter explains what an embedding is and why it works; the next chapter puts embeddings to work from Java.

```mermaid
flowchart TB
    subgraph ING["Ingestion (offline, batch)"]
        D["Documents"] -->|"embed"| I[("Vector index")]
    end
    subgraph REQ["Request path (online)"]
        Q["User question"] -->|"embed, search"| R["Retrieved top-K chunks"]
        R --> IG["Input guard<br/>(untrusted-text checks)"]
        Q --> IG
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
| **Embed, search, retrieve** | The question is embedded and the nearest chunks are fetched from the index | An `ORDER BY score DESC LIMIT K` query, with similarity in place of equality |
| **Input guard** | The question and the retrieved text are treated as untrusted input before they reach the model | Input validation; the SQL-injection mindset |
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

As [Chapter 9](#ch-09) showed, two texts with similar meaning produce vectors that are close together by cosine similarity, even if they don't share a single word:

```
embed("late payment")        ~ [0.019, -0.440, 0.121, ...]   -- close to "overdue invoice"
embed("cute puppy photos")   ~ [-0.512, 0.077, -0.301, ...]  -- far away
```

This is the key capability that unlocks **semantic search**: instead of matching keywords (`LIKE '%overdue%'`), you match *meaning*. A support ticket search for "customer wants a refund" can surface a ticket that says "asking for money back": zero shared keywords, high semantic similarity.

## Where Embeddings Came From

The idea is older than it looks, and the history explains why the modern version works.

**Keywords fail because people disagree about words.** [Deerwester et al. (1990)](../references.md#ref-lsa) opened their paper on *latent semantic analysis* with a sobering observation, citing earlier user studies: two people asked to name the same everyday object pick the same main keyword less than a fifth of the time. A search index built on exact words is therefore betting on a coincidence, and that includes the document vectors of [Chapter 9](#ch-09)'s vector space model, which can only be close if the documents share words. Their fix was a matrix decomposition (singular-value decomposition) that squeezed a huge term-by-document table down to roughly 100 numbers per document, so that a query and a document could be close even when they shared no terms. Today's embedding models are the same idea with a learned neural encoder and a few hundred to a few thousand numbers instead of about a hundred.

**The vector table became a learned artifact in 2003.** [Bengio et al. (2003)](../references.md#ref-neural-lm) started from an uncomfortable piece of arithmetic: modelling the joint distribution of just 10 consecutive words over a 100,000-word vocabulary needs on the order of 10^50 free parameters if you treat words as unrelated symbols. Their way out was to give every word a learned vector and let the model share statistical strength between words with nearby vectors, so a sentence never seen in training could still score well if it resembled one that was. That lookup table of learned vectors is exactly the embedding table you met in [Chapter 7](#ch-07), and [word2vec](../references.md#ref-word2vec) ([Chapter 9](#ch-09)) later made learning it cheap.

**Sentence-level embeddings made search practical in 2019.** BERT, a Transformer ([Chapter 7](#ch-07)) that reads its whole input at once instead of generating left to right, could compare two sentences very accurately, but only by reading them *together*, which is useless for search over a large collection. [Reimers & Gurevych (2019)](../references.md#ref-sbert) fixed that with Sentence-BERT: encode each text once, independently, and compare the resulting vectors with cosine similarity (fact 1 below puts numbers on the difference).

## How an Embedding Model Is Trained: Pull Together, Push Apart

Most modern embedding models are trained with a **contrastive objective**: show the model pairs of texts that should be neighbors (a question and the passage that answers it, two paraphrases) and texts that should not, and adjust the weights so that positives end up close and negatives end up far apart.

The negatives cost nothing extra. Training runs on a batch of positive pairs, and every other pair's passage serves as a negative. Score every question in a batch of three against every passage and you get a grid:

| | "Invoice is overdue by 30 days" | "Asking for money back" | "App crashes on startup" |
|---|---|---|---|
| **"the bill is a month late"** | ⬆ pull up | ⬇ push down | ⬇ push down |
| **"customer wants a refund"** | ⬇ push down | ⬆ pull up | ⬇ push down |
| **"the app dies when I open it"** | ⬇ push down | ⬇ push down | ⬆ pull up |

Each row is a small classification problem: *which of these passages is mine?* The row's cosine scores go through a softmax, the same step that turns logits into next-token probabilities in [Chapter 7](#ch-07), and the loss rewards probability on the diagonal. One weight update raises the diagonal score and lowers the rest of the row at the same time: that is the whole of "pull together, push apart". A batch of N pairs gives each question N − 1 negatives for the price of encoding N passages, so a bigger batch means more negatives for the same work. The most useful negatives are the ones that are *almost* right: [Karpukhin et al. (2020)](../references.md#ref-dpr) added to each question a passage that keyword search ranked highly but that did not contain the answer, so the model had to learn more than topic overlap.

This is the mechanism behind [Chapter 9](#ch-09)'s hash analogy. A normal hash (think `hashCode()` or SHA-256) is designed so that similar inputs scatter; pulling and pushing is how an embedding model learns to make similar *meanings* collide into the same neighborhood.

How little supervision this needs is striking. [Gao et al. (2021)](../references.md#ref-simcse) showed with **SimCSE** (Simple Contrastive learning of Sentence Embeddings) that you can take a sentence, run it through the encoder twice with different random dropout masks (dropout switches off a random fraction of the network's units on each pass, a standard training technique), and treat the two slightly different outputs as a positive pair, with the rest of the batch as negatives, exactly as in the grid above. The only "augmentation" is the ordinary dropout noise that neural networks already use during training, and removing it makes the representations collapse. Retrieval systems use the same recipe with real labels: Karpukhin et al.'s **Dense Passage Retrieval** (DPR) trained separate question and passage encoders on a comparatively modest number of question-passage pairs.

## Eight Facts Worth Knowing Before You Ship Embeddings

None of these are needed to call `embed()`. Each one explains a behavior or a risk that otherwise shows up in production as a mystery.

**1. Independent encoding is what makes search possible at all.** Feeding two sentences through BERT *together* is the most accurate way to compare them, because every word of one can attend to every word of the other, but it costs one forward pass per *pair*. For a collection of 10,000 sentences, finding the most similar pair needs about 50 million such passes, which [Reimers & Gurevych (2019)](../references.md#ref-sbert) measured at roughly 65 hours on a V100 GPU. Encoding each sentence once and comparing cosines reduced the same job to about 5 seconds (plus a hundredth of a second for the comparisons). This is the same trade as building an index: pay once per document at ingestion so that each query is cheap.

**2. Dense retrieval is not automatically better than keywords.** Let's looks at how DPR compares with keyword search. On open-domain question answering, [Karpukhin et al. (2020)](../references.md#ref-dpr) reported top-20 retrieval accuracy 9 to 19 points (absolute) above a strong [BM25](../references.md#ref-bm25) baseline, and noted that dense and sparse signals are complementary, so combining them helps further. But when [Thakur et al. (2021)](../references.md#ref-beir) tested 10 retrieval systems zero-shot across 18 different datasets in the BEIR benchmark, BM25 turned out to be a robust baseline, and the dense models, though cheaper to run than rerankers, often underperformed the other approaches outside the data they were trained on. That was 2021, so re-measure with the models you would actually deploy, but the lesson stands: keep a keyword path next to the vector path. As a rule of thumb (not a cited result), exact identifiers such as error codes and SKUs have little "meaning" to embed, which is where exact matching earns its keep.

**3. There is no best embedding model, only the best one for your data.** [Muennighoff et al. (2023)](../references.md#ref-mteb) built MTEB, a benchmark spanning eight kinds of embedding tasks (retrieval, clustering, classification, reranking and others) across dozens of datasets and 112 languages, and ran 33 models through it. Their headline finding is that no single method wins across all tasks. A leaderboard is a shortlist generator, not a verdict. The decision procedure is plain engineering: build a small, versioned evaluation set of real queries with known good results from *your* corpus, and score each candidate model on it.

**4. The training objective shapes the geometry you see.** As [Chapter 9](#ch-09) noted, raw cosine scores between unrelated texts can be surprisingly high, because vectors crowd into a narrow cone. [Gao et al. (2021)](../references.md#ref-simcse) show, both in theory and in experiments, that the contrastive objective spreads that cone out and makes the space more uniform. So how "spread out" a model's scores are is partly an artifact of how it was trained, which is one more reason never to copy a similarity threshold from one model to another.

**5. Spaces from different models are cousins, not strangers.** Queries and documents must be embedded with the *same* model: dimension 17 in one model's vector has nothing to do with dimension 17 in another's, so comparing the two coordinate by coordinate is meaningless. But that does not make the spaces unrelated. [Mikolov, Le & Sutskever (2013)](../references.md#ref-linear-map-languages) trained word-vector spaces for two languages separately, then found that a single learned linear map, fitted from a small bilingual dictionary, carried words from one space to the other with precision@5 of up to about 90% (the right translation among the top five candidates, English to Spanish). Separately trained spaces can have a similar geometric arrangement, because they describe the same world. That is research territory, not a production recipe for sentence embeddings, but it explains why migrating between models is feasible at all, and it is the same flavor of idea as training a small add-on instead of redoing the whole model: when two things almost agree, learn the small difference.

**6. An embedding is not an anonymized copy of the text.** It is tempting to assume that a list of floats cannot leak the sentence behind it. [Morris et al. (2023)](../references.md#ref-vec2text) showed otherwise: an iterative method that guesses text, re-embeds it, and corrects the guess recovered 92% of 32-token passages *exactly* from their embeddings, and pulled full names out of a dataset of clinical notes. Their headline result is for short passages, and exact recovery is harder for longer text, but the principle is what matters. Treat the vector store with the same access controls, PII redaction and retention rules as the source text, and make sure a deletion request covers the vectors too.

**7. Embeddings inherit the biases of the text they were trained on.** [Bolukbasi et al. (2016)](../references.md#ref-bolukbasi) showed that word vectors trained on Google News carried strong gender stereotypes, to a degree the authors called disturbing, and that the bias lived along a recoverable *direction* in the space, the same "directions carry meaning" property that makes `king - man + woman` work ([Chapter 9](#ch-09)). Sentence embeddings are a different generation of model, but in a search or recommendation feature the practical risk is the same: the ranking can quietly encode stereotypes nobody wrote down. Probe your own queries for it, and fold the cases you find into your evaluation set.

**8. One vector per chunk is one blended meaning per chunk.** An embedding squeezes any input into a fixed number of dimensions, so a long passage covering three topics becomes a single point somewhere between them, close to none. Every embedding model also has a maximum input length, and what happens beyond it depends on the runtime: some reject the request, some cut the text silently. Ollama's `/api/embed` has a `truncate` flag that defaults to `true`, so over-long input is trimmed and the vector describes only its beginning ([Ollama API reference](../rtfms.md#ref-ollama-embeddings)). It is the same failure mode as the context window in [Chapter 7](#ch-07). Both problems have the same remedy: split documents into passages of a sensible size before embedding them (a practical rule rather than a cited result). Chunking is the first design decision when you build retrieval over your own documents, and the chunk size is a parameter you tune against your evaluation set, not a constant you inherit.

## Conclusion

An embedding is a learned compression: a model reads a text and returns a fixed-length `float[]` whose position, not its spelling, carries the meaning. The idea is older than neural language models. What changed is that the compression is now learned, by pulling texts that belong together closer and pushing the rest apart, and that each text is encoded once, on its own, so a whole collection can be searched.

Three things from this chapter matter whenever you choose and run a model. No model is best everywhere, so measure candidates on your own queries. A keyword path still earns its place next to the vector path. And a vector store holds something close to the text itself, so it needs the text's access, retention and deletion rules. [Chapter 11](#ch-11) turns all of this into Java: one request to any engine, a search that is a plain loop, and a measured comparison of what different models get right.

**Further reading:**

*Where embeddings come from*

- Deerwester, S., Dumais, S. T., Furnas, G. W., Landauer, T. K., & Harshman, R. (1990). [Indexing by Latent Semantic Analysis](https://doi.org/10.1002/%28SICI%291097-4571%28199009%2941:6%3C391::AID-ASI1%3E3.0.CO;2-9). *Journal of the American Society for Information Science*, 41(6), 391-407 ([References](../references.md#ref-lsa)) - search by position in a learned low-dimensional space rather than by shared words, decades before neural embeddings.
- Bengio, Y., Ducharme, R., Vincent, P., & Jauvin, C. (2003). [A Neural Probabilistic Language Model](https://www.jmlr.org/papers/v3/bengio03a.html). *Journal of Machine Learning Research*, 3, 1137-1155 ([References](../references.md#ref-neural-lm)) - the paper that learned a vector per word and the language model together, and the arithmetic behind the 10^50 parameters.
- Reimers, N., & Gurevych, I. (2019). [Sentence-BERT: Sentence Embeddings using Siamese BERT-Networks](https://arxiv.org/abs/1908.10084). *EMNLP-IJCNLP 2019*, 3982-3992 ([References](../references.md#ref-sbert)) - encode once, compare with cosine; the source of the 65-hours-versus-5-seconds comparison.
- Gao, T., Yao, X., & Chen, D. (2021). [SimCSE: Simple Contrastive Learning of Sentence Embeddings](https://arxiv.org/abs/2104.08821). *EMNLP 2021* ([References](../references.md#ref-simcse)) - contrastive training with dropout as the only noise, and why the objective makes the space more uniform.

*Retrieval and benchmarks*

- Karpukhin, V. et al. (2020). [Dense Passage Retrieval for Open-Domain Question Answering](https://arxiv.org/abs/2004.04906). *EMNLP 2020* ([References](../references.md#ref-dpr)) - dual-encoder retrieval that beat BM25 on question answering, and the observation that the two are complementary.
- Thakur, N., Reimers, N., Rücklé, A., Srivastava, A., & Gurevych, I. (2021). [BEIR: A Heterogeneous Benchmark for Zero-shot Evaluation of Information Retrieval Models](https://arxiv.org/abs/2104.08663). *NeurIPS 2021, Datasets and Benchmarks Track* ([References](../references.md#ref-beir)) - why BM25 is still the baseline to beat when the data is not the data the model was trained on.
- Muennighoff, N., Tazi, N., Magne, L., & Reimers, N. (2023). [MTEB: Massive Text Embedding Benchmark](https://arxiv.org/abs/2210.07316). *EACL 2023* ([References](../references.md#ref-mteb)) - the standard way to shortlist embedding models, and the finding that none dominates every task.
- Robertson, S., & Zaragoza, H. (2009). [The Probabilistic Relevance Framework: BM25 and Beyond](https://doi.org/10.1561/1500000019). *Foundations and Trends in Information Retrieval*, 3(4), 333-389 ([References](../references.md#ref-bm25)) - the keyword-ranking function that every dense retriever is measured against.

*Spaces, privacy, and bias*

- Mikolov, T., Le, Q. V., & Sutskever, I. (2013). [Exploiting Similarities among Languages for Machine Translation](https://arxiv.org/abs/1309.4168). arXiv:1309.4168 ([References](../references.md#ref-linear-map-languages)) - separately trained vector spaces related by a learned linear map.
- Morris, J. X., Kuleshov, V., Shmatikov, V., & Rush, A. M. (2023). [Text Embeddings Reveal (Almost) As Much As Text](https://arxiv.org/abs/2310.06816). *EMNLP 2023* ([References](../references.md#ref-vec2text)) - embedding inversion, and why a vector store deserves the same care as the documents it was built from.
- Bolukbasi, T., Chang, K.-W., Zou, J. Y., Saligrama, V., & Kalai, A. T. (2016). [Man is to Computer Programmer as Woman is to Homemaker? Debiasing Word Embeddings](https://proceedings.neurips.cc/paper/2016/hash/a486cd07e4ac3d270571622f4f316ec5-Abstract.html). *NeurIPS 2016*, 4349-4357 ([References](../references.md#ref-bolukbasi)) - bias as a direction in the space, and a method to remove it.

---

[← Chapter 9: Vectors and Similarity, Not Just Embeddings: Cosine, Dot Product, and Why "Closeness" Works](#ch-09) &nbsp;|&nbsp; [Table of Contents](../index.md) &nbsp;|&nbsp; [Chapter 11: Embeddings from Java: One Request, Several Engines →](#ch-11)
