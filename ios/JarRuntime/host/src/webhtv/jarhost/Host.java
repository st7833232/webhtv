package webhtv.jarhost;

import android.content.Context;

import com.github.catvod.crawler.Spider;

import java.io.File;
import java.io.PrintWriter;
import java.io.StringWriter;
import java.lang.reflect.Constructor;
import java.lang.reflect.Method;
import java.net.URL;
import java.net.URLClassLoader;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.zip.ZipFile;

import org.json.JSONArray;
import org.json.JSONObject;

/**
 * The single entry point the app calls: {@code request(json) -> json}.
 *
 * <pre>
 * {"op":"load","key":site,"jar":path,"sha256":hex,"class":"csp_X","ext":text,"root":dir}
 * {"op":"call","key":site,"method":"homeContent","args":[...]}
 * {"op":"destroy","key":site}
 * </pre>
 * Replies are {@code {"result":...}} or {@code {"error":...}}. One class loader per JAR
 * (keyed by SHA-256) and one spider per site key, as FongMi keys them.
 */
public final class Host {

    private static final Map<String, ClassLoader> LOADERS = new HashMap<>();
    private static final Map<String, Context> CONTEXTS = new HashMap<>();
    private static final Map<String, Spider> SPIDERS = new HashMap<>();
    private static final ThreadLocal<String> CURRENT = new ThreadLocal<>();

    private Host() {
    }

    static String currentKey() {
        String key = CURRENT.get();
        return key == null ? "" : key;
    }

    public static String request(String requestJson) {
        JSONObject reply = new JSONObject();
        try {
            JSONObject req = new JSONObject(requestJson);
            String key = req.getString("key");
            CURRENT.set(key);
            switch (req.getString("op")) {
                case "load":
                    load(key, req);
                    reply.put("result", "");
                    break;
                case "call":
                    reply.put("result", call(spider(key), req.getString("method"), req.optJSONArray("args")));
                    break;
                case "destroy":
                    Spider s = remove(key);
                    if (s != null) s.destroy();
                    reply.put("result", "");
                    break;
                default:
                    throw new IllegalArgumentException("unknown op");
            }
        } catch (Throwable e) {
            Throwable cause = e instanceof java.lang.reflect.InvocationTargetException && e.getCause() != null ? e.getCause() : e;
            StringWriter trace = new StringWriter();
            cause.printStackTrace(new PrintWriter(trace));
            try {
                reply.put("error", cause.toString());
                reply.put("trace", trace.toString());
            } catch (Exception ignored) {
                return "{\"error\":\"host failure\"}";
            }
        } finally {
            CURRENT.remove();
        }
        return reply.toString();
    }

    private static synchronized Spider spider(String key) {
        Spider s = SPIDERS.get(key);
        if (s == null) throw new IllegalStateException("spider not loaded: " + key);
        return s;
    }

    private static synchronized Spider remove(String key) {
        return SPIDERS.remove(key);
    }

    private static void load(String key, JSONObject req) throws Exception {
        String sha = req.getString("sha256");
        File jar = new File(req.getString("jar"));
        File root = new File(req.getString("root"));
        ClassLoader loader;
        Context context;
        boolean fresh;
        synchronized (Host.class) {
            loader = LOADERS.get(sha);
            fresh = loader == null;
            if (fresh) {
                loader = loaderFor(jar, sha, new File(root, "classes"));
                LOADERS.put(sha, loader);
                CONTEXTS.put(sha, new AppContext(root));
            }
            context = CONTEXTS.get(sha);
        }
        if (fresh) runInit(loader, context);
        String name = req.getString("class");
        if (name.startsWith("csp_")) name = name.substring(4);
        Spider spider = (Spider) loader.loadClass("com.github.catvod.spider." + name).getDeclaredConstructor().newInstance();
        spider.siteKey = key;
        spider.init(context, req.optString("ext", ""));
        Spider old;
        synchronized (Host.class) {
            old = SPIDERS.put(key, spider);
        }
        if (old != null) old.destroy();
    }

    /**
     * A JAR with classes.dex goes through the DEX converter (W-339); a plain class JAR loads as is.
     * shortcut: no explicit deny list yet. Today child processes throw (the iOS patch stubs
     * ProcessImpl), DexClassLoader does not exist here, and System.load finds no foreign library
     * in a static JVM; stage 1 must still refuse exec / System.load* / dynamic loaders by name
     * (W-337 §7.1 ④) before running a third-party JAR.
     */
    private static ClassLoader loaderFor(File jar, String sha, File cacheRoot) throws Exception {
        boolean dex;
        try (ZipFile zip = new ZipFile(jar)) {
            dex = zip.getEntry("classes.dex") != null;
        }
        ClassLoader parent = Host.class.getClassLoader();
        if (!dex) return new URLClassLoader(new URL[]{jar.toURI().toURL()}, parent);
        Class<?> storeClass = Class.forName(System.getProperty("webhtv.dex.store", "webhtv.dex2class.DexClassStore"));
        Class<?> loaderClass = Class.forName(System.getProperty("webhtv.dex.loader", "webhtv.dex2class.DexJarClassLoader"));
        Method open = storeClass.getMethod("open", java.nio.file.Path.class, String.class, java.nio.file.Path.class, String.class);
        Object store = open.invoke(null, jar.toPath(), sha, cacheRoot.toPath(), System.getProperty("webhtv.compat.version", "1"));
        Constructor<?> constructor = loaderClass.getConstructor(storeClass, ClassLoader.class);
        return (ClassLoader) constructor.newInstance(store, parent);
    }

    /** FongMi calls {@code Init.init(context)} once per JAR before any spider. Optional. */
    private static void runInit(ClassLoader loader, Context context) throws Exception {
        Class<?> init;
        try {
            init = loader.loadClass("com.github.catvod.spider.Init");
        } catch (ClassNotFoundException e) {
            return;
        }
        init.getMethod("init", Context.class).invoke(null, context);
    }

    private static Object call(Spider s, String method, JSONArray args) throws Exception {
        synchronized (s) {
            switch (method) {
                case "homeContent": return s.homeContent(args.getBoolean(0));
                case "homeVideoContent": return s.homeVideoContent();
                case "categoryContent": return s.categoryContent(args.getString(0), args.getString(1), args.getBoolean(2), map(args.optJSONObject(3)));
                case "detailContent": return s.detailContent(list(args.getJSONArray(0)));
                case "searchContent": return s.searchContent(args.getString(0), args.getBoolean(1), args.getString(2));
                case "playerContent": return s.playerContent(args.getString(0), args.getString(1), list(args.optJSONArray(2)));
                case "liveContent": return s.liveContent(args.getString(0));
                case "isVideoFormat": return s.isVideoFormat(args.getString(0));
                case "manualVideoCheck": return s.manualVideoCheck();
                case "action": return s.action(args.getString(0));
                default: throw new IllegalArgumentException("unsupported method " + method);
            }
        }
    }

    private static HashMap<String, String> map(JSONObject json) throws Exception {
        HashMap<String, String> out = new HashMap<>();
        if (json != null) for (Iterator<String> it = json.keys(); it.hasNext(); ) {
            String k = it.next();
            out.put(k, json.getString(k));
        }
        return out;
    }

    private static List<String> list(JSONArray json) throws Exception {
        List<String> out = new ArrayList<>();
        if (json != null) for (int i = 0; i < json.length(); i++) out.add(json.getString(i));
        return out;
    }
}
