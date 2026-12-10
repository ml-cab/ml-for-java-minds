import java.net.ConnectException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.util.List;
import java.util.Locale;
import java.util.regex.Pattern;
import java.util.stream.Collectors;

/** Chapter 11: semantic search over support tickets on several embedding servers, with the JDK alone. */
public class Embeddings101 {

    /** A model id plus the prefixes the model was trained with: together, its contract. */
    record Model(String id, String queryPrefix, String documentPrefix) {}

    /** A vector plus its space: the model that made it, the pooling, the number of dimensions. */
    record Embedding(String space, float[] vector) {}

    /** {@code pooling} is Juno's x_juno_pooling, {@code dimensions} OpenAI's field; null keeps the server's default. */
    record Server(String name, String url, Model model, String pooling, Integer dimensions) {}

    /** A query and the ticket a person would pick for it. They share no keyword. */
    record Query(String text, int answer) {}

    static final Model NOMIC = new Model("nomic-embed-text", "search_query: ", "search_document: ");
    static final Model NOMIC_BARE = new Model("nomic-embed-text", "", "");   // the same model, prefixes left out
    static final Model LOADED = new Model("", "", "");   // whatever one model the server loaded

    static final List<Server> SERVERS = List.of(
        new Server("Ollama, nomic-embed-text", "http://127.0.0.1:11434", NOMIC, null, null),
        new Server("llama.cpp, nomic-embed-text", "http://127.0.0.1:8091", NOMIC, null, null),
        new Server("Juno, nomic-embed-text", "http://127.0.0.1:8081", NOMIC, null, null),
        new Server("Juno, nomic-embed-text, no prefixes", "http://127.0.0.1:8081", NOMIC_BARE, null, null),
        new Server("Juno, nomic-embed-text, 256 dimensions", "http://127.0.0.1:8081", NOMIC, null, 256),
        new Server("Juno, chat model, mean pooling", "http://127.0.0.1:8080", LOADED, "mean", null),
        new Server("Juno, chat model, cls pooling", "http://127.0.0.1:8080", LOADED, "cls", null),
        new Server("Juno, chat model, last pooling", "http://127.0.0.1:8080", LOADED, "last", null),
        new Server("llama.cpp, chat model, mean pooling", "http://127.0.0.1:8090", LOADED, null, null));

    static final List<String> TICKETS = List.of(
        "Asking for money back after the double charge",
        "Invoice #4411 is overdue by 30 days",
        "Password reset email never arrives",
        "App crashes on startup after the 2.3 update",
        "How do I export my data as CSV?",
        "Two-factor codes are rejected at login",
        "Dark mode resets to light after every restart",
        "Please cancel my subscription and close the account");

    /** A miniature evaluation set: queries with known answers. */
    static final List<Query> QUERIES = List.of(
        new Query("customer wants a refund", 0),
        new Query("the bill is a month late", 1),
        new Query("locked out, the recovery message never shows up", 2),
        new Query("the program dies right after I open it", 3),
        new Query("download everything as a spreadsheet", 4),
        new Query("stop charging me, I am leaving for good", 7));

    static final HttpClient HTTP = HttpClient.newHttpClient();
    static final Pattern VECTOR = Pattern.compile("\"embedding\"\\s*:\\s*\\[([^\\]]*)\\]");
    static final Pattern MODEL = Pattern.compile("\"model\"\\s*:\\s*\"([^\"]*)\"");

    public static void main(String[] args) throws Exception {
        Locale.setDefault(Locale.ROOT);
        for (Server server : SERVERS) {
            System.out.printf("%n=== %s at %s%n", server.name(), server.url());
            try {
                search(server);
            } catch (ConnectException e) {
                System.out.println("not running");
            }
        }
    }

    static void search(Server server) throws Exception {
        List<Embedding> tickets = embed(server, TICKETS, server.model().documentPrefix());
        System.out.println("space: " + tickets.get(0).space());
        int hits = 0;
        float marginSum = 0;
        for (Query query : QUERIES) {
            Embedding q = embed(server, List.of(query.text()), server.model().queryPrefix()).get(0);
            float[] scores = new float[tickets.size()];
            int top = 0;
            float bestWrong = -1;   // a cosine is never below -1
            for (int i = 0; i < scores.length; i++) {
                scores[i] = cosine(q, tickets.get(i));
                if (scores[i] > scores[top]) top = i;
                if (i != query.answer()) bestWrong = Math.max(bestWrong, scores[i]);
            }
            if (top == query.answer()) hits++;
            marginSum += scores[query.answer()] - bestWrong;
            System.out.printf("%-4s %.3f  %-50s -> %s%n", top == query.answer() ? "ok" : "MISS",
                scores[top], query.text(), TICKETS.get(top));
        }
        System.out.printf("top-1 %d/%d, mean margin %+.3f%n", hits, QUERIES.size(), marginSum / QUERIES.size());
    }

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

    /** Scale to length 1, so cosine similarity becomes a plain dot product. */
    static float[] normalize(float[] v) {
        double sumSquares = 0;
        for (float x : v) sumSquares += x * x;
        float norm = (float) Math.sqrt(sumSquares);
        for (int i = 0; i < v.length; i++) v[i] /= norm;
        return v;
    }

    /** The dot product of two unit vectors, refused across spaces: their coordinates don't match. */
    static float cosine(Embedding a, Embedding b) {
        if (!a.space().equals(b.space())) throw new IllegalArgumentException(a.space() + " vs " + b.space());
        float sum = 0;
        for (int i = 0; i < a.vector().length; i++) sum += a.vector()[i] * b.vector()[i];
        return sum;
    }

    static float[] parse(String commaSeparated) {
        String[] parts = commaSeparated.split(",");
        float[] v = new float[parts.length];
        for (int i = 0; i < v.length; i++) v[i] = Float.parseFloat(parts[i].trim());
        return v;
    }

    static String field(String name, String value) {
        return value == null || value.isEmpty() ? "" : json(name) + ":" + json(value) + ",";
    }

    static String json(String s) {
        return "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"") + "\"";
    }
}
