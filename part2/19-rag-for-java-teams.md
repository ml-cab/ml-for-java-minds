(ch-19)=
# 19. RAG for Java Teams: Retrieve Documents, Then Ask the Model
**Retrieval-Augmented Generation (RAG)**, a term coined by [Lewis et al. (2020)](../references.md#ref-rag), solves a very concrete problem: a model's knowledge is frozen at training time and limited to what it happened to see, but your users need answers grounded in your company's current, private documents: support tickets, internal wikis, product specs the model was never trained on and never will be.

The pattern is almost aggressively simple once you strip the buzzword away, and it composes directly from [Chapters 9–12](#ch-09):

```mermaid
flowchart LR
    subgraph Ingest["1. INGEST (offline, batch job)"]
        D[documents] --> C[chunk into passages] --> E[embed each chunk] --> V[store in a vector index]
    end
    subgraph Query["2. QUERY (online, per-request)"]
        Q[user question] --> EQ[embed the question] --> VS[vector search] --> TK[top-K relevant chunks]
        TK --> SP[stuff chunks into prompt as context] --> ASK["ask the LLM to answer USING ONLY that context"] --> RET["return the answer (often with citations)"]
    end
```

This is, structurally, the same shape as a search-then-render web application: you're building a retrieval pipeline ([Chapter 12](#ch-12)'s job) and a rendering step, except the "rendering" is an LLM synthesizing a fluent answer from retrieved passages instead of a template engine populating HTML. If you've built faceted search before, you already understand most of the plumbing; the new part is the prompt-construction step below and the final generation call.

A minimal Java sketch:

```java
List<Chunk> relevant = vectorStore.search(embed(userQuestion), 5);
String context = relevant.stream().map(Chunk::text).collect(Collectors.joining("\n\n"));
String prompt = """
    Answer the question using ONLY the context below. If the answer isn't
    in the context, say you don't know.

    Context:
    %s

    Question: %s
    """.formatted(context, userQuestion);
String answer = llmClient.chat(prompt);
```

Why RAG beats "just fine-tune the model on our docs" for most knowledge-freshness problems (see [Chapter 23](#ch-23) for the fuller comparison): retrieval indexes update the moment a document changes: no retraining, no redeployment, and the model's answer is explicitly grounded in retrieved text you can show the user as a citation, which is both a trust feature and a debugging feature: when the answer is wrong, you can inspect exactly which passages it was given.

RAG does not eliminate hallucination (a model can still misread or ignore the provided context), but it substantially reduces it by giving the model the actual answer to paraphrase instead of asking it to recall from parametric memory. [Chapter 21](#ch-21) covers what still has to be your application's responsibility on top of RAG.

## Chunking: Cutting Documents into Passages

The ingest half of the diagram hides the decision that shapes retrieval quality most: how you cut. [Chapter 10](#ch-10) gave the reason. One vector is one blended meaning, so a passage that covers three topics matches none of them well, and anything beyond the embedding model's input limit is rejected or silently trimmed. This is the complete procedure.

**Split on structure first.** Cut at section boundaries, then paragraphs, then sentences, and fall back to a fixed window only when a unit is longer than the limit. Never cut through a sentence, a code block or a table row. For Markdown or HTML, the heading tree is already the structure.

**Start with a few hundred tokens.** A first setting of 200 to 400 tokens per chunk (roughly 800 to 1,600 characters of English) is a rule of thumb, not a cited result; chunk size is a parameter you tune. Two limits bound it from above: the embedding model's maximum input (the prefix from [Chapter 11](#ch-11) counts against it), and your prompt budget. Five chunks of 400 tokens put 2,000 tokens of context into every request ([Chapter 7](#ch-07)). Count in tokens, not characters. About four characters per token is a fair guess for English prose, but code, identifiers and non-English text pack fewer characters into a token, so such chunks are bigger in tokens than they look.

**Overlap by a sentence or two.** Starting each chunk with the last one or two sentences of the previous chunk keeps a fact that straddles a boundary retrievable from at least one side. The price is a larger index, roughly in proportion to the overlap.

```java
static List<String> chunk(String section, int maxChars, int overlapSentences) {
    List<String> sentences = new ArrayList<>();
    BreakIterator it = BreakIterator.getSentenceInstance(Locale.ENGLISH);
    it.setText(section);
    for (int start = it.first(), end = it.next(); end != BreakIterator.DONE; start = end, end = it.next()) {
        String s = section.substring(start, end).strip();
        if (!s.isEmpty()) sentences.add(s);
    }
    List<String> chunks = new ArrayList<>();
    int from = 0;
    while (from < sentences.size()) {
        int to = from, length = 0;
        while (to < sentences.size() && (to == from || length + sentences.get(to).length() + 1 <= maxChars)) {
            length += sentences.get(to).length() + 1;
            to++;
        }
        chunks.add(String.join(" ", sentences.subList(from, to)));
        if (to == sentences.size()) break;
        from = Math.max(from + 1, to - overlapSentences);   // always advance
    }
    return chunks;
}
```

`java.text.BreakIterator` finds the sentence boundaries, and the loop packs whole sentences up to `maxChars`. A sentence longer than the limit becomes a chunk of its own, so split such text further before calling this. Call the method once per section, never on a whole document, so that no chunk crosses a heading.

**Carry the context with the chunk.** A chunk that reads "It is waived for the first offence." no longer says what *it* is. Keep the document title, the section heading and the source URL as metadata next to every chunk. Then embed the heading together with the text, `heading + "\n" + chunk`, while storing the plain chunk for the prompt and the heading separately for the citation. The vector now carries the topic the pronoun lost.

**Late chunking is the model-side alternative.** [Günther et al. (2024)](../references.md#ref-late-chunking) embed the whole document with a long-context model first and cut afterwards: the token vectors are pooled per chunk, so each chunk vector was computed with the surrounding text in view, and no extra training is needed. It requires a runtime that exposes token-level vectors. `/v1/embeddings` returns one pooled vector per input, so with the endpoint used in [Chapter 11](#ch-11) the heading technique above is the practical choice.

**Tune it like any other parameter.** Embed the corpus at two or three chunk sizes, run the evaluation set from [Chapter 10](#ch-10) against each, and keep the winner. Re-chunking means re-embedding, so record the chunking parameters next to the model id of every stored vector.

**Further reading:**

- Lewis, P. et al. (2020). [Retrieval-Augmented Generation for Knowledge-Intensive NLP Tasks](https://arxiv.org/abs/2005.11401). *NeurIPS 2020*.
- Günther, M., Mohr, I., Williams, D. J., Wang, B., & Xiao, H. (2024). [Late Chunking: Contextual Chunk Embeddings Using Long-Context Embedding Models](https://arxiv.org/abs/2409.04701). arXiv:2409.04701 ([References](../references.md#ref-late-chunking)) - chunk after the transformer, before pooling.

---

[← Chapter 18: OpenAI-Compatible APIs: One Client Interface, Many Backends](#ch-18) &nbsp;|&nbsp; [Table of Contents](../index.md) &nbsp;|&nbsp; [Chapter 20: Prompt Injection: The SQL Injection of the LLM Era →](#ch-20)
