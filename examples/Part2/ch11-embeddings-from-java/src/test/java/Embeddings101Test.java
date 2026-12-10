import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.sun.net.httpserver.HttpServer;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/** Offline checks of the chapter's claims: a stub server stands in for Ollama, Juno or llama.cpp. */
class Embeddings101Test {

    HttpServer stub;
    final AtomicReference<String> lastRequest = new AtomicReference<>();
    volatile String nextResponse = "";

    @BeforeEach
    void start() throws Exception {
        stub = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        stub.createContext("/v1/embeddings", exchange -> {
            lastRequest.set(new String(exchange.getRequestBody().readAllBytes(), StandardCharsets.UTF_8));
            byte[] out = nextResponse.getBytes(StandardCharsets.UTF_8);
            exchange.sendResponseHeaders(200, out.length);
            exchange.getResponseBody().write(out);
            exchange.close();
        });
        stub.start();
    }

    @AfterEach
    void stop() {
        stub.stop(0);
    }

    Embeddings101.Server server(Embeddings101.Model model, String pooling, Integer dimensions) {
        return new Embeddings101.Server("stub", "http://127.0.0.1:" + stub.getAddress().getPort(), model, pooling, dimensions);
    }

    static String response(String model, String... vectors) {
        StringBuilder data = new StringBuilder();
        for (int i = 0; i < vectors.length; i++) {
            if (i > 0) data.append(',');
            data.append("{\"object\":\"embedding\",\"index\":").append(i).append(",\"embedding\":[").append(vectors[i]).append("]}");
        }
        return "{\"object\":\"list\",\"data\":[" + data + "],\"model\":\"" + model + "\"}";
    }

    @Test
    void normalizeGivesUnitLength() {
        float[] v = Embeddings101.normalize(new float[] {3, 4});
        assertEquals(0.6f, v[0], 1e-6);
        assertEquals(0.8f, v[1], 1e-6);
    }

    @Test
    void cosineOfUnitVectorsIsTheirDotProduct() {
        var a = new Embeddings101.Embedding("m", Embeddings101.normalize(new float[] {1, 0}));
        var b = new Embeddings101.Embedding("m", Embeddings101.normalize(new float[] {1, 1}));
        assertEquals((float) Math.sqrt(0.5), Embeddings101.cosine(a, b), 1e-6);
    }

    @Test
    void cosineRefusesTwoSpaces() {
        var a = new Embeddings101.Embedding("tinyllama, mean pooling, 2048 dimensions", new float[] {1, 0});
        var b = new Embeddings101.Embedding("tinyllama, cls pooling, 2048 dimensions", new float[] {1, 0});
        assertThrows(IllegalArgumentException.class, () -> Embeddings101.cosine(a, b));
    }

    @Test
    void requestCarriesPrefixModelPoolingAndDimensions() throws Exception {
        nextResponse = response("nomic-embed-text", "1,0");
        Embeddings101.embed(server(Embeddings101.NOMIC, "mean", 256), List.of("the bill is late"), "search_query: ");
        String body = lastRequest.get();
        assertTrue(body.contains("\"model\":\"nomic-embed-text\""), body);
        assertTrue(body.contains("\"x_juno_pooling\":\"mean\""), body);
        assertTrue(body.contains("\"dimensions\":256"), body);
        assertTrue(body.contains("\"input\":[\"search_query: the bill is late\"]"), body);
    }

    @Test
    void emptyFieldsAreLeftOut() throws Exception {
        nextResponse = response("tinyllama", "1,0");
        Embeddings101.embed(server(Embeddings101.LOADED, null, null), List.of("x"), "");
        assertEquals("{\"input\":[\"x\"]}", lastRequest.get());
    }

    @Test
    void theSpaceCarriesTheReportedIdPoolingAndLength() throws Exception {
        nextResponse = response("nomic-embed-text-v1.5", "3,4", "0,2");
        var out = Embeddings101.embed(server(Embeddings101.NOMIC, null, null), List.of("a", "b"), "");
        assertEquals("nomic-embed-text-v1.5, default pooling, 2 dimensions", out.get(0).space());
        assertEquals(1f, Embeddings101.cosine(out.get(0), out.get(0)), 1e-6);   // normalized on the way in
    }

    @Test
    void aCutVectorIsNormalizedAgain() throws Exception {
        nextResponse = response("nomic-embed-text", "0.6,0.0");   // a 2-of-3 cut of a unit vector: length 0.6
        var out = Embeddings101.embed(server(Embeddings101.NOMIC, null, 2), List.of("a"), "");
        assertEquals(1f, out.get(0).vector()[0], 1e-6);
    }

    @Test
    void aShortResponseIsABug() {
        nextResponse = response("m", "1,0");
        assertThrows(IllegalStateException.class,
            () -> Embeddings101.embed(server(Embeddings101.LOADED, null, null), List.of("a", "b"), ""));
    }

    @Test
    void anErrorBodyIsABug() {
        nextResponse = "{\"error\":\"This server does not support embeddings\"}";
        assertThrows(IllegalStateException.class,
            () -> Embeddings101.embed(server(Embeddings101.LOADED, null, null), List.of("a"), ""));
    }
}
