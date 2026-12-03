package webhtv.dex2class;

import org.objectweb.asm.ClassReader;
import org.objectweb.asm.Type;

import java.lang.management.ManagementFactory;
import java.lang.management.MemoryPoolMXBean;
import java.lang.management.MemoryType;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayDeque;
import java.util.HashSet;
import java.util.Set;

/**
 * Measures conversion cost on a desktop JVM (run with -Xint to approximate an interpreter-only JVM).
 *
 * <pre>
 * closure &lt;jar&gt; &lt;cacheRoot&gt; &lt;root class&gt;...  convert the in-JAR classes reachable from the roots
 * full    &lt;jar&gt; &lt;cacheRoot&gt;                 convert every class (whole-JAR baseline)
 * sample  &lt;out.jar&gt;                         write the self-owned sample DEX JAR
 * </pre>
 * The closure follows every class constant and descriptor, so it is an upper bound of what lazy class
 * loading touches. Run twice with the same cache to get the warm (cached) numbers.
 */
public final class Bench {
    public static void main(String[] a) throws Exception {
        if (a[0].equals("sample")) { // writes the self-owned sample DEX JAR to a[1]
            Path work = java.nio.file.Files.createTempDirectory("dex2class-sample");
            java.nio.file.Files.copy(SampleJar.build(work, 21).jar, Paths.get(a[1]),
                    java.nio.file.StandardCopyOption.REPLACE_EXISTING);
            return;
        }
        // Bytes allocated by this thread: the interpreter-independent cost (an interpreter pays per allocation too).
        com.sun.management.ThreadMXBean threads =
                (com.sun.management.ThreadMXBean) ManagementFactory.getThreadMXBean();
        long alloc0 = threads.getCurrentThreadAllocatedBytes();
        long cpu0 = threads.getCurrentThreadCpuTime(); // unlike wall time, not inflated when the machine is loaded
        long t0 = System.nanoTime();
        Path jar = Paths.get(a[1]);
        DexClassStore store = DexClassStore.open(jar, null, Paths.get(a[2]), "bench");
        long tOpen = System.nanoTime();
        ArrayDeque<String> queue = new ArrayDeque<>();
        Set<String> seen = new HashSet<>();
        if (a[0].equals("full")) {
            for (String n : store.classNames()) queue.add(n);
        } else {
            for (int i = 3; i < a.length; i++) queue.add(a[i]);
        }
        long bytes = 0;
        java.util.List<String> slow = new java.util.ArrayList<>();
        while (!queue.isEmpty()) {
            String name = queue.poll();
            if (!seen.add(name)) continue;
            long c0 = System.nanoTime();
            byte[] b = store.classBytes(name);
            if (b == null) continue;
            slow.add(String.format("%08d %s %d", (System.nanoTime() - c0) / 1000, name, b.length));
            bytes += b.length;
            if (a[0].equals("closure")) {
                for (String ref : references(b)) {
                    if (store.contains(ref) && !seen.contains(ref)) queue.add(ref);
                }
            }
        }
        long t1 = System.nanoTime();
        long peak = 0;
        for (MemoryPoolMXBean p : ManagementFactory.getMemoryPoolMXBeans()) {
            if (p.getType() == MemoryType.HEAP) peak += p.getPeakUsage().getUsed();
        }
        System.out.printf("mode=%s openMs=%d workMs=%d totalMs=%d cpuMs=%d classBytes=%d allocMiB=%d heapPeakMiB=%.1f "
                        + "converterLoaded=%s %s%n",
                a[0], (tOpen - t0) / 1_000_000, (t1 - tOpen) / 1_000_000, (t1 - t0) / 1_000_000,
                (threads.getCurrentThreadCpuTime() - cpu0) / 1_000_000, bytes,
                (threads.getCurrentThreadAllocatedBytes() - alloc0) >> 20, peak / 1048576.0,
                store.converterLoaded(), store.stats());
        slow.sort(java.util.Collections.reverseOrder());
        System.out.println("slowest (us name bytes): " + slow.subList(0, Math.min(8, slow.size())));
    }

    private static Set<String> references(byte[] b) {
        ClassReader r = new ClassReader(b);
        Set<String> out = new HashSet<>();
        char[] buf = new char[r.getMaxStringLength()];
        for (int i = 1; i < r.getItemCount(); i++) {
            int off = r.getItem(i);
            if (off == 0) continue;
            int tag = b[off - 1];
            if (tag == 7) addInternal(out, r.readUTF8(off, buf));          // CONSTANT_Class
            else if (tag == 12) addDescriptor(out, r.readUTF8(off + 2, buf)); // NameAndType descriptor
        }
        if (r.getSuperName() != null) addInternal(out, r.getSuperName());
        return out;
    }

    private static void addInternal(Set<String> out, String internal) {
        if (internal.startsWith("[")) addDescriptor(out, internal);
        else out.add(internal.replace('/', '.'));
    }

    private static void addDescriptor(Set<String> out, String desc) {
        Type t = Type.getType(desc);
        Type[] types = t.getSort() == Type.METHOD ? concat(t.getArgumentTypes(), t.getReturnType()) : new Type[]{t};
        for (Type x : types) {
            while (x.getSort() == Type.ARRAY) x = x.getElementType();
            if (x.getSort() == Type.OBJECT) out.add(x.getClassName());
        }
    }

    private static Type[] concat(Type[] args, Type ret) {
        Type[] all = new Type[args.length + 1];
        System.arraycopy(args, 0, all, 0, args.length);
        all[args.length] = ret;
        return all;
    }
}
