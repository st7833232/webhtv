package webhtv.dex2class;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.zip.CRC32;

/**
 * JVM class files for one DEX JAR, converted one class at a time on first use and kept on disk.
 *
 * <p>Cache layout: {@code <cacheRoot>/<jar sha256>-<converter version>-<compat version>/}, holding
 * {@code classes.idx} (the DEX class names, one per line) and {@code <line number>.class} files, each
 * prefixed with a CRC32 of its bytes. A change of JAR bytes, converter or compat layer selects a new
 * directory; older directories for the same JAR are deleted. A class file whose CRC32 does not match is
 * deleted and converted again.
 *
 * <p>Files are named by index line instead of class name because obfuscated JARs define classes that
 * differ only in case ({@code a} and {@code A}), which collide on a case-insensitive file system.
 */
public final class DexClassStore {

    /** Bump whenever conversion output can change (dex2jar version, flags, translator code). */
    public static final String CONVERTER_VERSION = "d2j2.4.39-w339.1";
    private static final String INDEX = "classes.idx";

    private final Path jar;
    private final Path dir;
    private final List<String> names;
    private final Map<String, Integer> ordinal;
    private DexConverter converter;

    private int hits;
    private int conversions;
    private int repaired;
    private long convertNanos;

    private DexClassStore(Path jar, Path dir, List<String> names, DexConverter converter) {
        this.jar = jar;
        this.dir = dir;
        this.names = names;
        this.converter = converter;
        this.ordinal = new HashMap<>(names.size() * 2);
        for (int i = 0; i < names.size(); i++) ordinal.put(names.get(i), i);
    }

    /**
     * @param jarSha256     SHA-256 of the JAR bytes the host already verified, or null to hash here
     *                      (hashing in Java is slow under an interpreter-only JVM, so pass it when known)
     * @param compatVersion version of the android/CatVod compat layer the classes will link against
     */
    public static DexClassStore open(Path jar, String jarSha256, Path cacheRoot, String compatVersion)
            throws IOException {
        String sha = jarSha256 != null ? jarSha256.toLowerCase(Locale.ROOT) : sha256(jar);
        if (!sha.matches("[0-9a-f]{64}")) throw new IllegalArgumentException("bad sha256: " + jarSha256);
        if (!compatVersion.matches("[A-Za-z0-9._]+")) {
            throw new IllegalArgumentException("bad compat version: " + compatVersion);
        }
        Files.createDirectories(cacheRoot);
        Path dir = cacheRoot.resolve(sha + "-" + CONVERTER_VERSION + "-" + compatVersion);
        deleteStale(cacheRoot, sha + "-", dir);
        Path index = dir.resolve(INDEX);
        if (Files.isRegularFile(index)) {
            List<String> names = new ArrayList<>(Arrays.asList(
                    new String(Files.readAllBytes(index), StandardCharsets.UTF_8).split("\n")));
            if (!names.isEmpty()) return new DexClassStore(jar, dir, names, null);
        }
        DexConverter converter = new DexConverter(jar);
        List<String> names = converter.classNames();
        Files.createDirectories(dir);
        writeAtomically(dir, INDEX, String.join("\n", names).getBytes(StandardCharsets.UTF_8));
        return new DexClassStore(jar, dir, names, converter);
    }

    public Path jar() {
        return jar;
    }

    /** Binary names of every class the DEX files define, in index order. */
    public List<String> classNames() {
        return java.util.Collections.unmodifiableList(names);
    }

    public boolean contains(String name) {
        return ordinal.containsKey(name);
    }

    /** The JVM class file for a binary class name, converting it on first use; null if the DEX lacks it. */
    public synchronized byte[] classBytes(String name) throws IOException {
        Integer i = ordinal.get(name);
        if (i == null) return null;
        String file = i + ".class";
        Path path = dir.resolve(file);
        if (Files.isRegularFile(path)) {
            byte[] stored = Files.readAllBytes(path);
            byte[] data = stored.length >= 4 ? Arrays.copyOfRange(stored, 4, stored.length) : new byte[0];
            if (stored.length >= 4 && readInt(stored) == crc(data)) {
                hits++;
                return data;
            }
            Files.deleteIfExists(path);
            repaired++;
        }
        long t0 = System.nanoTime();
        if (converter == null) converter = new DexConverter(jar);
        byte[] data = converter.convert(name);
        convertNanos += System.nanoTime() - t0;
        conversions++;
        byte[] stored = new byte[data.length + 4];
        writeInt(stored, crc(data));
        System.arraycopy(data, 0, stored, 4, data.length);
        writeAtomically(dir, file, stored);
        return data;
    }

    /** Counters for measurement: cache hits, conversions, repaired files, failed methods, timings. */
    public synchronized String stats() {
        return String.format(Locale.ROOT,
                "classes=%d hits=%d conversions=%d repaired=%d failedMethods=%d convertMs=%d headerMs=%d",
                names.size(), hits, conversions, repaired, converter == null ? 0 : converter.failedMethods,
                convertNanos / 1_000_000, converter == null ? 0 : converter.headerNanos / 1_000_000);
    }

    public synchronized int conversions() {
        return conversions;
    }

    public synchronized int hits() {
        return hits;
    }

    /** True once dex2jar has been loaded in this process; a fully cached run keeps it false. */
    public synchronized boolean converterLoaded() {
        return converter != null;
    }

    static String sha256(Path file) throws IOException {
        MessageDigest md;
        try {
            md = MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
        byte[] buf = new byte[64 << 10];
        try (InputStream in = Files.newInputStream(file)) {
            for (int n; (n = in.read(buf)) > 0; ) md.update(buf, 0, n);
        }
        StringBuilder sb = new StringBuilder(64);
        for (byte b : md.digest()) sb.append(String.format("%02x", b & 0xff));
        return sb.toString();
    }

    private static void deleteStale(Path root, String prefix, Path keep) throws IOException {
        try (DirectoryStream<Path> ds = Files.newDirectoryStream(root, prefix + "*")) {
            for (Path p : ds) {
                if (!p.equals(keep)) deleteTree(p);
            }
        }
    }

    private static void deleteTree(Path p) throws IOException {
        if (Files.isDirectory(p)) {
            try (DirectoryStream<Path> ds = Files.newDirectoryStream(p)) {
                for (Path c : ds) deleteTree(c);
            }
        }
        Files.deleteIfExists(p);
    }

    /** Temp file plus rename, so a crash mid-write never leaves a truncated file under the final name. */
    private static void writeAtomically(Path dir, String name, byte[] data) throws IOException {
        Path tmp = Files.createTempFile(dir, name, ".tmp");
        try {
            Files.write(tmp, data);
            Files.move(tmp, dir.resolve(name), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        } finally {
            Files.deleteIfExists(tmp);
        }
    }

    // CRC32 is a native intrinsic, so it stays cheap under an interpreter. It guards against torn or
    // corrupted files; the cache lives in the app sandbox, which only the app itself can write.
    private static int crc(byte[] data) {
        CRC32 c = new CRC32();
        c.update(data, 0, data.length);
        return (int) c.getValue();
    }

    private static int readInt(byte[] b) {
        return (b[0] & 0xff) << 24 | (b[1] & 0xff) << 16 | (b[2] & 0xff) << 8 | (b[3] & 0xff);
    }

    private static void writeInt(byte[] b, int v) {
        b[0] = (byte) (v >>> 24);
        b[1] = (byte) (v >>> 16);
        b[2] = (byte) (v >>> 8);
        b[3] = (byte) v;
    }
}
