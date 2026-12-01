package sample;

import java.io.BufferedReader;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Function;

/** Self-owned sample spider: exercises the bytecode shapes real CatVod spiders use. */
public class DemoSpider extends Spider implements Named {

    private static final Map<String, String> TYPES = new LinkedHashMap<>();
    private static final long SEED = 0x5DEECE66DL;
    private String ext = "";
    private final Object lock = new Object();
    private int calls;

    static {
        TYPES.put("1", "電影");
        TYPES.put("2", "劇集");
        TYPES.put("3", "動漫");
    }

    /** Static nested class. */
    static final class Vod {
        final String id;
        final String name;
        final int score;

        Vod(String id, String name, int score) {
            this.id = id;
            this.name = name;
            this.score = score;
        }

        String json() {
            return "{\"vod_id\":\"" + id + "\",\"vod_name\":\"" + name + "\",\"score\":" + score + "}";
        }
    }

    @Override
    public void init(String extend) {
        ext = extend == null ? "" : extend;
    }

    @Override
    public String homeContent(boolean filter) {
        StringBuilder sb = new StringBuilder("{\"class\":[");
        boolean first = true;
        for (Map.Entry<String, String> e : TYPES.entrySet()) {
            if (!first) sb.append(',');
            first = false;
            sb.append("{\"type_id\":\"").append(e.getKey()).append("\",\"type_name\":\"").append(e.getValue()).append("\"}");
        }
        sb.append("],\"filter\":").append(filter).append(",\"ext\":\"").append(ext).append("\",\"by\":\"")
                .append(name()).append("\",\"inner\":\"")
                // Needs the InnerClasses attribute that the header pass rebuilds.
                .append(Vod.class.getSimpleName()).append('@').append(Vod.class.getEnclosingClass().getSimpleName())
                .append("\"}");
        return sb.toString();
    }

    @Override
    public String categoryContent(String tid, String pg) {
        int page = parse(pg);
        List<Vod> list = new ArrayList<>();
        long r = SEED ^ tid.hashCode();
        for (int i = 0; i < 5; i++) {
            r = (r * 0x5DEECE66DL + 0xBL) & ((1L << 48) - 1);
            int score = (int) (r >>> 40) % 100;
            list.add(new Vod(tid + "-" + page + "-" + i, label(tid) + " " + i, Math.abs(score)));
        }
        // Anonymous class.
        Collections.sort(list, new Comparator<Vod>() {
            @Override
            public int compare(Vod a, Vod b) {
                return b.score != a.score ? Integer.compare(b.score, a.score) : a.id.compareTo(b.id);
            }
        });
        // Lambda.
        Function<Vod, String> toJson = Vod::json;
        StringBuilder sb = new StringBuilder("{\"page\":").append(page).append(",\"list\":[");
        for (int i = 0; i < list.size(); i++) {
            if (i > 0) sb.append(',');
            sb.append(toJson.apply(list.get(i)));
        }
        synchronized (lock) {
            calls++;
        }
        return sb.append("],\"calls\":").append(calls).append(",\"mix\":").append(mix(page + 3)).append('}').toString();
    }

    @Override
    public String playerContent(String flag, String id) throws Exception {
        String kind;
        switch (flag) {
            case "m3u8":
                kind = "hls";
                break;
            case "mp4":
                kind = "file";
                break;
            default:
                kind = "parse";
        }
        double[] rates = {1.0, 1.25, 1.5};
        double sum = 0;
        for (double v : rates) sum += v;
        // Reflection on another class in the same JAR.
        Object helper = Class.forName("sample.Helper").getDeclaredConstructor().newInstance();
        return "{\"parse\":" + ("parse".equals(kind) ? 1 : 0) + ",\"url\":\"https://example.invalid/" + id + "."
                + flag + "\",\"kind\":\"" + kind + "\",\"rates\":" + sum + ",\"helper\":\"" + helper + "\",\"asset\":\""
                + asset() + "\"}";
    }

    /** Swap and lost-copy loops: phi values that interfere, the cases UnSSA has to split. */
    static int mix(int n) {
        int a = 1, b = 2, last = 0, x = 0;
        for (int i = 0; i < n; i++) {
            int t = a;
            a = b;
            b = t + i;
        }
        do {
            last = x;
            x = x + a;
        } while (x < n * 7 && x > -1000);
        return a * 1000 + b * 100 + last + x;
    }

    private static int parse(String pg) {
        try {
            return Integer.parseInt(pg);
        } catch (NumberFormatException e) {
            return 1;
        } finally {
            TYPES.size();
        }
    }

    private static String label(String tid) {
        String v = TYPES.get(tid);
        return v != null ? v : "其他";
    }

    private String asset() throws Exception {
        try (InputStream in = getClass().getClassLoader().getResourceAsStream("assets/hello.txt")) {
            if (in == null) return "missing";
            return new BufferedReader(new InputStreamReader(in, StandardCharsets.UTF_8)).readLine();
        }
    }
}
