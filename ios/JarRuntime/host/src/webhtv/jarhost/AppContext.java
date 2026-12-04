package webhtv.jarhost;

import android.content.Context;
import android.content.SharedPreferences;

import java.io.File;
import java.util.HashMap;
import java.util.Map;

/** One Context per JAR: its own folder under the app's sandbox. */
final class AppContext extends Context {

    private final File root;
    private final Map<String, Prefs> prefs = new HashMap<>();

    AppContext(File root) {
        this.root = root;
        new File(root, "files").mkdirs();
        new File(root, "cache").mkdirs();
    }

    @Override
    public File getFilesDir() {
        return new File(root, "files");
    }

    @Override
    public File getCacheDir() {
        return new File(root, "cache");
    }

    @Override
    public synchronized SharedPreferences getSharedPreferences(String name, int mode) {
        return prefs.computeIfAbsent(name, n -> new Prefs(new File(root, "prefs-" + n.replaceAll("[^\\w.-]", "_") + ".json")));
    }
}
