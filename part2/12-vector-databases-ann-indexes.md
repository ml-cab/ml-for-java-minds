(ch-12)=
# 12. Vector Databases and ANN Indexes: HNSW for People Who Think in B-Trees
You already know why a `B-tree` index beats a full table scan: it lets the database skip most rows instead of comparing against every one. Vector search has the identical problem and the identical motivation for an index, except the query isn't "find rows where `id = 42`," it's "find the K vectors closest to this vector," and there's no natural ordering to build a B-tree on.

**Brute-force** vector search is a full scan: compute cosine similarity against every stored vector, sort, take the top K. Correct, and, as [Chapter 11](#ch-11)'s sizing note showed, fast enough up to about 100,000 vectors: roughly a tenth of a second per query on one core. Beyond that, it doesn't scale, because it's O(N) per query, always.

**Approximate Nearest Neighbor (ANN)** indexes trade a small amount of accuracy for a huge amount of speed, the same bargain a probabilistic data structure like a Bloom filter makes. The dominant algorithm today is **HNSW** (Hierarchical Navigable Small World), introduced by [Malkov & Yashunin (2018)](../references.md#ref-hnsw).

The intuition: HNSW builds several layers of a graph connecting vectors to their approximate neighbors, coarsest layer on top:

```mermaid
flowchart TD
    Q[Query enters here] --> L2A((•))
    subgraph L2["Layer 2 (few nodes, long jumps)"]
        L2A((•)) --- L2B((•))
    end
    subgraph L1["Layer 1 (more nodes, medium jumps)"]
        L1A((•)) --- L1B((•)) --- L1C((•)) --- L1D((•))
    end
    subgraph L0["Layer 0 (all nodes, short jumps)"]
        L0A((•)) --- L0B((•)) --- L0C((•)) --- L0D((•)) --- L0E((•)) --- L0F((•))
    end
    L2A -.->|descend| L1A
    L1C -.->|descend, narrowing search| L0C
```

Search starts at the sparse top layer, greedily walks toward the query vector, then drops down a layer and repeats with finer granularity, much like how a B-tree walks from a coarse root node down to a precise leaf, except HNSW's "tree" is a graph with fuzzy, probabilistic shortcuts instead of exact sorted keys.

| Concept you know | Vector search equivalent |
|---|---|
| B-tree index | HNSW / IVF index |
| `WHERE id = 42` (exact match) | `ORDER BY distance LIMIT K` (nearest neighbor) |
| Full table scan | Brute-force vector scan |
| Index build time vs. query time trade-off | Same trade-off, plus a *recall* dial (accuracy vs. speed) |

Vector databases (Pinecone, Weaviate, Qdrant, pgvector as a Postgres extension) wrap an ANN index with the CRUD, filtering, and persistence layer you'd expect from any datastore. `pgvector` deserves a special mention for Java teams: if you already run Postgres, adding a `vector` column and an HNSW index (`CREATE INDEX ... USING hnsw (embedding vector_cosine_ops)`) may be less operational overhead than standing up a dedicated vector database, at least until your scale genuinely demands it.

One practical knob every ANN index exposes: **recall vs. latency.** Tuning HNSW's `ef_search` parameter higher gives more accurate nearest-neighbor results at the cost of slower queries, conceptually identical to trading index selectivity for query planner cost in a relational database.

## Hybrid Search: Keywords and Vectors Together

[Chapter 10](#ch-10) (fact 2) ended with a rule: keep a keyword path next to the vector path. This is the complete material behind that rule.

**The two retrievers fail in opposite ways.** A vector path finds "asking for money back" when the user searches "customer wants a refund", because it matches meaning. A keyword path is exact on identifiers and blind to paraphrase. As a rule of thumb, an error code such as `ERR-4411` or a SKU has little meaning to embed, so a vector search can return tickets that are about errors in general and not about that one. The evidence in Chapter 10 points the same way: dense and sparse retrieval turned out to be complementary ([Karpukhin et al., 2020](../references.md#ref-dpr)), and BM25 stayed a robust baseline on data the embedding models had not been trained on ([Thakur et al., 2021](../references.md#ref-beir)). Hybrid search runs both paths and merges the results.

**The keyword path is BM25.** BM25 ([Robertson & Zaragoza, 2009](../references.md#ref-bm25)) is what `LIKE '%overdue%'` grows up into. It scores a document by the query terms it contains: rare terms count for more, repeated occurrences of a term help with diminishing returns, and long documents are discounted so that length alone does not win. You will rarely implement it yourself. Lucene-based engines (Elasticsearch, OpenSearch, Solr) rank with BM25 by default, and Postgres can hold both signals in one database: full-text search (`tsvector`) next to a `pgvector` column. Postgres's `ts_rank` is a different formula from BM25, but it is the same kind of signal, an exact-term score.

**Merge by rank, not by score.** BM25 scores are unbounded and depend on the corpus. Cosine scores sit between -1 and 1 on a scale that is specific to the model ([Chapter 9](#ch-09), fact 7). Adding or averaging them mixes units. **Reciprocal rank fusion (RRF)** ignores the scores and uses only the positions: every list gives each document `1 / (k + rank)`, and the document's final score is the sum. [Cormack, Clarke & Büttcher (2009)](../references.md#ref-rrf) fixed `k = 60` in a pilot study and reported that it was near-optimal and that the exact choice was not critical.

```java
static List<String> reciprocalRankFusion(List<List<String>> rankings, int k) {
    Map<String, Double> score = new HashMap<>();
    for (List<String> ranking : rankings) {
        for (int i = 0; i < ranking.size(); i++) {
            score.merge(ranking.get(i), 1.0 / (k + i + 1), Double::sum);   // rank is 1-based
        }
    }
    return score.entrySet().stream()
        .sorted(Map.Entry.<String, Double>comparingByValue().reversed())
        .map(Map.Entry::getKey)
        .toList();
}
```

Worked example with `k = 60`. The keyword path returns `[A, B, C]` and the vector path returns `[C, A, D]`. A scores 1/61 + 1/62 = 0.0325, C scores 1/63 + 1/61 = 0.0323, B scores 1/62 = 0.0161, and D scores 1/63 = 0.0159. The fused order is `A, C, B, D`: documents that both paths like beat documents that only one path likes.

Put the retrievers behind an interface and the hybrid becomes one more implementation of it, the way you would compose any other strategy:

```java
interface Retriever {
    List<String> search(String query, int k);        // chunk ids, best first
}

record HybridRetriever(Retriever keyword, Retriever vector, int candidates) implements Retriever {
    public List<String> search(String query, int k) {
        List<String> fused = reciprocalRankFusion(
            List.of(keyword.search(query, candidates), vector.search(query, candidates)), 60);
        return fused.subList(0, Math.min(k, fused.size()));
    }
}
```

Ask each path for more candidates than you need (50 is a common starting point) and cut to `k` after fusing, so that a document ranked 8th by one path and 3rd by the other still has a chance to surface.

**Rerank the short list.** Chapter 10 (fact 1) explained that reading a query and a passage *together* is the most accurate way to compare them, but costs one forward pass per pair. Over a whole corpus that is unaffordable; over the 20 to 50 candidates left after fusion it is not. A **reranker** (a cross-encoder model) scores each candidate against the query and you keep the top K. The cost is one pass per candidate, not one per document. This is the trade that [BEIR](../references.md#ref-beir) measured: re-ranking models did best on average, at high computational cost, so you pay for them only on a short list. Rerankers are separate models with their own endpoints; unlike embeddings, there is no OpenAI endpoint to standardize on, so check what your backend exposes.

**Decide with numbers.** Run the evaluation set from Chapter 10 (fact 3) four times: keyword only, vector only, fused, and fused plus rerank. Keep the simplest pipeline whose gain over the previous step is worth its extra latency and operational cost.

**Further reading:**

- Malkov, Y. A., & Yashunin, D. A. (2018). [Efficient and Robust Approximate Nearest Neighbor Search Using Hierarchical Navigable Small World Graphs](https://arxiv.org/abs/1603.09320). *IEEE TPAMI*, 42(4), 824–836.
- Robertson, S., & Zaragoza, H. (2009). [The Probabilistic Relevance Framework: BM25 and Beyond](https://doi.org/10.1561/1500000019). *Foundations and Trends in Information Retrieval*, 3(4), 333-389 ([References](../references.md#ref-bm25)) - the keyword-ranking function behind the keyword path.
- Cormack, G. V., Clarke, C. L. A., & Büttcher, S. (2009). [Reciprocal rank fusion outperforms Condorcet and individual rank learning methods](https://doi.org/10.1145/1571941.1572114). *SIGIR 2009*, 758-759 ([References](../references.md#ref-rrf)) - the `1 / (k + rank)` merge and the `k = 60` pilot.

---

[← Chapter 11: Embeddings from Java: One Request, Several Engines](#ch-11) &nbsp;|&nbsp; [Table of Contents](../index.md) &nbsp;|&nbsp; [Chapter 13: Prompt Engineering for Engineers: Specs, Contracts, and Failure Modes →](#ch-13)
