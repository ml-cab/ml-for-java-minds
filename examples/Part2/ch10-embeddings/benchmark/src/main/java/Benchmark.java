import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.List;
import java.util.PriorityQueue;
import java.util.Random;

/**
 * How long does one brute-force top-K query take?
 *
 * The scan is the same as BruteForceIndex in ../semantic-search-demo: a dot product against every
 * stored unit vector, with a bounded min-heap that keeps the best K. The vectors are random, which is
 * fine for timing: a dense dot product costs the same whatever the numbers are.
 *
 * Usage: java -cp target/classes Benchmark [dimensions] [k] [vector counts...]
 * Default: 768 dimensions, top 5, 10,000 and 100,000 vectors.
 * 250,000 vectors need about 770 MB of heap: add -Xmx2g.
 */
public class Benchmark {

    record Hit(int id, float score) {}

    static volatile int sink;                               // consuming the results keeps the JIT from dropping the scan

    public static void main(String[] args) {
        int dims = args.length > 0 ? Integer.parseInt(args[0]) : 768;
        int k = args.length > 1 ? Integer.parseInt(args[1]) : 5;
        int[] sizes = args.length > 2
            ? Arrays.stream(args).skip(2).mapToInt(Integer::parseInt).toArray()
            : new int[] {10_000, 100_000};

        System.out.printf("JDK %s, %d CPU(s), %s, scan runs on one thread%n",
            System.getProperty("java.version"), Runtime.getRuntime().availableProcessors(),
            System.getProperty("os.arch"));

        Random random = new Random(42);
        for (int n : sizes) {
            float[][] vectors = new float[n][];
            for (int i = 0; i < n; i++) vectors[i] = randomUnitVector(dims, random);
            float[] query = randomUnitVector(dims, random);

            for (int i = 0; i < 20; i++) sink += topK(vectors, query, k).get(0).id();   // warm-up

            long[] nanos = new long[30];
            for (int i = 0; i < nanos.length; i++) {
                long start = System.nanoTime();
                sink += topK(vectors, query, k).get(0).id();
                nanos[i] = System.nanoTime() - start;
            }
            Arrays.sort(nanos);

            System.out.printf("%,9d vectors x %d dims: median %6.1f ms per query (%.0f MB of vectors)%n",
                n, dims, nanos[nanos.length / 2] / 1e6, n * (long) dims * 4 / 1e6);
        }
    }

    static List<Hit> topK(float[][] vectors, float[] query, int k) {
        var best = new PriorityQueue<Hit>(Comparator.comparing(Hit::score));   // weakest hit on top
        for (int id = 0; id < vectors.length; id++) {
            float score = dot(query, vectors[id]);
            if (best.size() < k) best.add(new Hit(id, score));
            else if (score > best.peek().score()) { best.poll(); best.add(new Hit(id, score)); }
        }
        var result = new ArrayList<>(best);
        result.sort(Comparator.comparing(Hit::score).reversed());
        return result;
    }

    static float dot(float[] a, float[] b) {
        float sum = 0;
        for (int i = 0; i < a.length; i++) sum += a[i] * b[i];
        return sum;
    }

    static float[] randomUnitVector(int dims, Random random) {
        float[] v = new float[dims];
        double sumSquares = 0;
        for (int i = 0; i < dims; i++) { v[i] = (float) random.nextGaussian(); sumSquares += (double) v[i] * v[i]; }
        double norm = Math.sqrt(sumSquares);
        for (int i = 0; i < dims; i++) v[i] /= (float) norm;
        return v;
    }
}
