package webhtv.jarhost;

import android.content.SharedPreferences;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.HashMap;
import java.util.Iterator;
import java.util.Map;

import org.json.JSONObject;

/** SharedPreferences kept as one JSON file; every commit rewrites it. */
final class Prefs implements SharedPreferences {

    private final File file;
    private final Map<String, Object> values = new HashMap<>();

    Prefs(File file) {
        this.file = file;
        try {
            if (file.exists()) {
                JSONObject json = new JSONObject(new String(Files.readAllBytes(file.toPath()), StandardCharsets.UTF_8));
                for (Iterator<String> it = json.keys(); it.hasNext(); ) {
                    String k = it.next();
                    values.put(k, json.get(k));
                }
            }
        } catch (Exception e) {
            // A damaged file starts empty, as a fresh install would.
            values.clear();
        }
    }

    @Override
    public synchronized Map<String, ?> getAll() {
        return new HashMap<>(values);
    }

    @Override
    public synchronized String getString(String key, String defValue) {
        Object v = values.get(key);
        return v == null ? defValue : v.toString();
    }

    @Override
    public synchronized int getInt(String key, int defValue) {
        Object v = values.get(key);
        return v instanceof Number ? ((Number) v).intValue() : defValue;
    }

    @Override
    public synchronized long getLong(String key, long defValue) {
        Object v = values.get(key);
        return v instanceof Number ? ((Number) v).longValue() : defValue;
    }

    @Override
    public synchronized boolean getBoolean(String key, boolean defValue) {
        Object v = values.get(key);
        return v instanceof Boolean ? (Boolean) v : defValue;
    }

    @Override
    public synchronized boolean contains(String key) {
        return values.containsKey(key);
    }

    @Override
    public Editor edit() {
        final Map<String, Object> pending = new HashMap<>();
        final boolean[] clear = {false};
        return new Editor() {
            public Editor putString(String key, String value) { pending.put(key, value); return this; }
            public Editor putInt(String key, int value) { pending.put(key, value); return this; }
            public Editor putLong(String key, long value) { pending.put(key, value); return this; }
            public Editor putBoolean(String key, boolean value) { pending.put(key, value); return this; }
            public Editor remove(String key) { pending.put(key, null); return this; }
            public Editor clear() { clear[0] = true; return this; }
            public void apply() { commit(); }

            public boolean commit() {
                synchronized (Prefs.this) {
                    if (clear[0]) values.clear();
                    for (Map.Entry<String, Object> e : pending.entrySet()) {
                        if (e.getValue() == null) values.remove(e.getKey());
                        else values.put(e.getKey(), e.getValue());
                    }
                    try {
                        Files.write(file.toPath(), new JSONObject(values).toString().getBytes(StandardCharsets.UTF_8));
                        return true;
                    } catch (Exception e) {
                        return false;
                    }
                }
            }
        };
    }
}
