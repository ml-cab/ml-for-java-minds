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

    public static void main(String[] args) throws Exception {
        // Ollama on its default port; for OpenAI use "https://api.openai.com" plus an API key.
        var client = new EmbeddingClient(
            System.getProperty("baseUrl", "http://127.0.0.1:11434"), null, EmbeddingModel.NOMIC);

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
