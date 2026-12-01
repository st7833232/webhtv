package webhtv.dex2class;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.io.IOException;
import java.lang.reflect.Method;
import java.net.URL;
import java.net.URLClassLoader;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class DexClassStoreTest {

    @TempDir
    Path tmp;

    /** Every call the sample spider supports; outputs must match javac-compiled classes exactly. */
    private static List<String> run(ClassLoader loader) throws Exception {
        Class<?> c = Class.forName("sample.DemoSpider", true, loader);
        Object s = c.getDeclaredConstructor().newInstance();
        c.getMethod("init", String.class).invoke(s, "ext-值");
        List<String> out = new ArrayList<>();
        out.add((String) c.getMethod("homeContent", boolean.class).invoke(s, true));
        Method cat = c.getMethod("categoryContent", String.class, String.class);
        out.add((String) cat.invoke(s, "1", "2"));
        out.add((String) cat.invoke(s, "9", "x"));
        Method play = c.getMethod("playerContent", String.class, String.class);
        out.add((String) play.invoke(s, "m3u8", "a1"));
        out.add((String) play.invoke(s, "web", "b2"));
        return out;
    }

    private static List<String> reference(SampleJar sample) throws Exception {
        try (URLClassLoader jvm = new URLClassLoader(new URL[]{sample.classes.toUri().toURL()}, null)) {
            return run(jvm);
        }
    }

    private static Path cacheDir(Path root) throws IOException {
        try (DirectoryStream<Path> ds = Files.newDirectoryStream(root)) {
            Path only = null;
            for (Path p : ds) {
                if (only != null) throw new AssertionError("more than one cache dir");
                only = p;
            }
            return only;
        }
    }

    private void convertsOnDemandAndMatchesJvm(int minApi, String dexVersion) throws Exception {
        SampleJar sample = SampleJar.build(tmp.resolve("work"), minApi);
        assertEquals(dexVersion, new String(SampleJar.dexHeader(sample.jar), 4, 3, "US-ASCII"));
        Path cache = tmp.resolve("cache");
        List<String> expected = reference(sample);

        DexClassStore cold = DexClassStore.open(sample.jar, null, cache, "compat1");
        assertEquals(expected, run(new DexJarClassLoader(cold, null)), cold.stats());
        assertTrue(cold.contains("sample.Unused"));
        int used = cold.conversions();
        assertTrue(used > 0 && cold.hits() == 0, cold.stats());
        // Unused was never converted: loading it now costs exactly one more conversion.
        DexJarClassLoader probe = new DexJarClassLoader(cold, null);
        assertEquals("unused", Class.forName("sample.Unused", true, probe).getMethod("hello").invoke(null));
        assertEquals(used + 1, cold.conversions());

        // Second process: same cache, new store, no conversion and no dex2jar on the path.
        DexClassStore warm = DexClassStore.open(sample.jar, DexClassStore.sha256(sample.jar), cache, "compat1");
        assertEquals(expected, run(new DexJarClassLoader(warm, null)));
        assertEquals(0, warm.conversions(), warm.stats());
        assertEquals(used, warm.hits(), warm.stats());
        assertFalse(warm.converterLoaded());
    }

    @Test
    void dex035ConvertsOnDemandAndMatchesJvm() throws Exception {
        convertsOnDemandAndMatchesJvm(21, "035");
    }

    /** DEX 037+ becomes class version 52, which the verifier only accepts with stack map frames. */
    @Test
    void dex038ConvertsWithFramesAndMatchesJvm() throws Exception {
        convertsOnDemandAndMatchesJvm(26, "038");
    }

    @Test
    void corruptedClassFileIsConvertedAgain() throws Exception {
        SampleJar sample = SampleJar.build(tmp.resolve("work"), 21);
        Path cache = tmp.resolve("cache");
        List<String> expected = reference(sample);
        run(new DexJarClassLoader(DexClassStore.open(sample.jar, null, cache, "c1"), null));
        int files = 0;
        try (DirectoryStream<Path> ds = Files.newDirectoryStream(cacheDir(cache), "*.class")) {
            for (Path p : ds) {
                byte[] b = Files.readAllBytes(p);
                b[b.length - 1] ^= 0x5a;
                Files.write(p, b);
                files++;
            }
        }
        DexClassStore again = DexClassStore.open(sample.jar, null, cache, "c1");
        assertEquals(expected, run(new DexJarClassLoader(again, null)));
        assertEquals(files, again.conversions(), again.stats());
        assertTrue(again.stats().contains("repaired=" + files), again.stats());
    }

    @Test
    void compatOrConverterChangeUsesNewDirAndDropsOld() throws Exception {
        SampleJar sample = SampleJar.build(tmp.resolve("work"), 21);
        Path cache = tmp.resolve("cache");
        run(new DexJarClassLoader(DexClassStore.open(sample.jar, null, cache, "c1"), null));
        Path first = cacheDir(cache);
        Path other = Files.createDirectories(cache.resolve("0".repeat(64) + "-x-c1"));
        DexClassStore next = DexClassStore.open(sample.jar, null, cache, "c2");
        run(new DexJarClassLoader(next, null));
        assertTrue(next.conversions() > 0);
        assertFalse(Files.exists(first), "stale dir of the same JAR must be removed");
        assertTrue(Files.exists(other), "other JARs' caches stay");
    }

    /** Two stores of the same JAR (as a background prefetch and a foreground open would be) converting at once. */
    @Test
    void twoStoresConvertConcurrently() throws Exception {
        SampleJar sample = SampleJar.build(tmp.resolve("work"), 26);
        List<String> expected = reference(sample);
        DexClassStore a = DexClassStore.open(sample.jar, null, tmp.resolve("cacheA"), "c1");
        DexClassStore b = DexClassStore.open(sample.jar, null, tmp.resolve("cacheB"), "c1");
        java.util.concurrent.ExecutorService pool = java.util.concurrent.Executors.newFixedThreadPool(2);
        try {
            java.util.concurrent.CyclicBarrier start = new java.util.concurrent.CyclicBarrier(2);
            List<java.util.concurrent.Future<List<String>>> runs = new ArrayList<>();
            for (DexClassStore s : new DexClassStore[]{a, b}) {
                runs.add(pool.submit(() -> {
                    start.await();
                    return run(new DexJarClassLoader(s, null));
                }));
            }
            for (java.util.concurrent.Future<List<String>> f : runs) assertEquals(expected, f.get());
        } finally {
            pool.shutdownNow();
        }
        // Same classes converted by both; bytes are not compared because dex2jar's output depends on
        // identity-hash order, which differs between conversions inside one JVM (also without threads).
        assertEquals(a.conversions(), b.conversions());
    }
}
