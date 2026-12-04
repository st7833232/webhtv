package okhttp3;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;

/** Case-insensitive, multi-valued, insertion-ordered names (W-338 shell). */
public final class Headers {

    final List<String> names = new ArrayList<>();
    final List<String> values = new ArrayList<>();

    public String get(String name) {
        for (int i = names.size() - 1; i >= 0; i--) if (names.get(i).equalsIgnoreCase(name)) return values.get(i);
        return null;
    }

    public List<String> values(String name) {
        List<String> out = new ArrayList<>();
        for (int i = 0; i < names.size(); i++) if (names.get(i).equalsIgnoreCase(name)) out.add(values.get(i));
        return Collections.unmodifiableList(out);
    }

    public int size() {
        return names.size();
    }

    public String name(int index) {
        return names.get(index);
    }

    public String value(int index) {
        return values.get(index);
    }

    public Set<String> names() {
        TreeMap<String, Boolean> set = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);
        for (String n : names) set.put(n, true);
        return Collections.unmodifiableSet(set.keySet());
    }

    public Map<String, List<String>> toMultimap() {
        TreeMap<String, List<String>> map = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);
        for (int i = 0; i < names.size(); i++) map.computeIfAbsent(names.get(i).toLowerCase(Locale.US), k -> new ArrayList<>()).add(values.get(i));
        return map;
    }

    void add(String name, String value) {
        names.add(name);
        values.add(value);
    }

    void set(String name, String value) {
        removeAll(name);
        add(name, value);
    }

    void removeAll(String name) {
        for (int i = names.size() - 1; i >= 0; i--) {
            if (names.get(i).equalsIgnoreCase(name)) {
                names.remove(i);
                values.remove(i);
            }
        }
    }

    Headers copy() {
        Headers h = new Headers();
        h.names.addAll(names);
        h.values.addAll(values);
        return h;
    }
}
