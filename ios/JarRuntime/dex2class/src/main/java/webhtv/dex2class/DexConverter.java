package webhtv.dex2class;

import com.googlecode.d2j.DexConstants;
import com.googlecode.d2j.Method;
import com.googlecode.d2j.dex.ExDex2Asm;
import com.googlecode.d2j.dex.DexExceptionHandler;
import com.googlecode.d2j.node.DexClassNode;
import com.googlecode.d2j.node.DexFileNode;
import com.googlecode.d2j.node.DexMethodNode;
import com.googlecode.d2j.reader.DexFileReader;
import com.googlecode.dex2jar.ir.IrMethod;
import com.googlecode.dex2jar.ir.ts.StatedTransformer;
import org.objectweb.asm.ClassVisitor;
import org.objectweb.asm.ClassWriter;
import org.objectweb.asm.MethodVisitor;
import org.objectweb.asm.Opcodes;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/**
 * Converts one DEX class at a time with dex2jar. Only {@link DexClassStore} touches this class, and only on a
 * cache miss, so a fully cached run never loads dex2jar or ASM.
 */
final class DexConverter {

    /** Same reader flags dex2jar's own CLI uses by default: debug info is dropped. */
    private static final int READ_CLASS = DexFileReader.SKIP_DEBUG;
    /** Header pass: class-level annotations only (inner/outer class relations). */
    private static final int READ_HEADERS = DexFileReader.SKIP_CODE | DexFileReader.SKIP_DEBUG
            | DexFileReader.SKIP_FIELD_CONSTANT;

    private final List<DexFileReader> readers = new ArrayList<>();
    /** binary name -> {reader index, class_def index}; the first DEX wins, as on Android. */
    private final Map<String, int[]> where = new LinkedHashMap<>();
    private final Translator translator;
    private Map<String, String> superByDesc;
    int failedMethods;
    long headerNanos;

    DexConverter(Path jar) throws IOException {
        translator = new Translator(new FastRemoveLocalFromSSA());
        try (ZipFile zip = new ZipFile(jar.toFile())) {
            for (int i = 1; ; i++) {
                ZipEntry e = zip.getEntry(i == 1 ? "classes.dex" : "classes" + i + ".dex");
                if (e == null) break;
                DexFileReader reader;
                try (InputStream in = zip.getInputStream(e)) {
                    reader = new DexFileReader(readAll(in));
                }
                int r = readers.size();
                readers.add(reader);
                List<String> names = reader.getClassNames();
                for (int c = 0; c < names.size(); c++) {
                    String desc = names.get(c);
                    String name = desc.substring(1, desc.length() - 1).replace('/', '.');
                    if (!where.containsKey(name)) where.put(name, new int[]{r, c});
                }
            }
        }
        if (readers.isEmpty()) throw new IOException("no classes.dex in " + jar);
    }

    List<String> classNames() {
        return new ArrayList<>(where.keySet());
    }

    /**
     * dex2jar's transformers are static instances shared by every converter (Dex2Asm.T_*), so conversions
     * run one at a time across the whole process, not just per store.
     */
    private static final Object D2J_LOCK = new Object();

    /** Returns the JVM class file for {@code name}, or null when the DEX does not define it. */
    byte[] convert(String name) {
        synchronized (D2J_LOCK) {
            return convertLocked(name);
        }
    }

    private byte[] convertLocked(String name) {
        int[] at = where.get(name);
        if (at == null) return null;
        if (superByDesc == null) headerPass();
        DexFileReader reader = readers.get(at[0]);
        DexFileNode node = new DexFileNode();
        reader.accept(node, at[1], READ_CLASS);
        if (node.clzs.size() != 1) throw new IllegalStateException("dex2class: cannot read " + name);
        DexClassNode cls = node.clzs.get(0);
        // dex2jar writes V1_8 for DEX 037+; class files >= 51 must carry stack map frames to pass the verifier.
        boolean frames = reader.getDexVersion() >= DexConstants.DEX_037;
        final ClassWriter cw = frames ? new HierarchyWriter() : new ClassWriter(ClassWriter.COMPUTE_MAXS);
        translator.convert(reader.getDexVersion(), cls, cw);
        return cw.toByteArray();
    }

    /**
     * Inner/outer class attributes need every class's annotations, as in dex2jar's whole-file conversion.
     * One pass without code; runs at most once per process and only after the first cache miss.
     */
    private void headerPass() {
        long t0 = System.nanoTime();
        DexFileNode all = new DexFileNode();
        for (int[] at : where.values()) readers.get(at[0]).accept(all, at[1], READ_HEADERS);
        superByDesc = new HashMap<>();
        for (DexClassNode c : all.clzs) {
            if (c.superClass != null) superByDesc.put(internal(c.className), internal(c.superClass));
        }
        translator.collect(all);
        headerNanos = System.nanoTime() - t0;
    }

    private static String internal(String desc) {
        return desc.substring(1, desc.length() - 1);
    }

    private static byte[] readAll(InputStream in) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream(1 << 20);
        byte[] buf = new byte[64 << 10];
        for (int n; (n = in.read(buf)) > 0; ) out.write(buf, 0, n);
        return out.toByteArray();
    }

    /** Frame computation resolves common supertypes from the DEX itself before asking the JVM (as dex2jar does). */
    private final class HierarchyWriter extends ClassWriter {
        HierarchyWriter() {
            super(ClassWriter.COMPUTE_FRAMES);
        }

        @Override
        protected String getCommonSuperClass(String a, String b) {
            if (a.equals(b)) return a;
            java.util.Set<String> parents = new java.util.HashSet<>();
            for (String t = a; t != null; t = superByDesc.get(t)) parents.add(t);
            for (String t = b; t != null; t = superByDesc.get(t)) {
                if (parents.contains(t)) return t;
            }
            try {
                return super.getCommonSuperClass(a, b);
            } catch (Throwable t) {
                return "java/lang/Object";
            }
        }
    }

    /** dex2jar's translator and IR pipeline; a method that fails to convert throws when called. */
    private final class Translator extends ExDex2Asm {
        private final StatedTransformer removeLocal;
        private final FastUnSSATransformer unSsa = new FastUnSSATransformer();
        private final FastIr2JRegAssignTransformer regAssign = new FastIr2JRegAssignTransformer();

        Translator(StatedTransformer removeLocal) {
            super(new DexExceptionHandler() {
                @Override
                public void handleFileException(Exception e) {
                    throw new IllegalStateException(e);
                }

                @Override
                public void handleMethodTranslateException(Method m, DexMethodNode n, MethodVisitor mv, Exception e) {
                    failedMethods++;
                    String msg = "dex2class: cannot convert " + m + ": " + e;
                    mv.visitTypeInsn(Opcodes.NEW, "java/lang/RuntimeException");
                    mv.visitInsn(Opcodes.DUP);
                    mv.visitLdcInsn(msg);
                    mv.visitMethodInsn(Opcodes.INVOKESPECIAL, "java/lang/RuntimeException", "<init>",
                            "(Ljava/lang/String;)V", false);
                    mv.visitInsn(Opcodes.ATHROW);
                }
            });
            this.removeLocal = removeLocal;
        }

        /** Dex2Asm.optimize of dex2jar 2.4.39, step for step, with RemoveLocalFromSSA, UnSSATransformer and
         * Ir2JRegAssignTransformer swapped for the faster copies in this package. */
        @Override
        public void optimize(IrMethod irMethod) {
            T_CLEAN_LABEL.transform(irMethod);
            T_DEAD_CODE.transform(irMethod);
            removeLocal.transform(irMethod);
            T_REMOVE_CONST.transform(irMethod);
            T_ZERO.transform(irMethod);
            if (T_NPE.transformReportChanged(irMethod)) {
                T_DEAD_CODE.transform(irMethod);
                removeLocal.transform(irMethod);
                T_REMOVE_CONST.transform(irMethod);
            }
            T_NEW.transform(irMethod);
            T_FILL_ARRAY.transform(irMethod);
            T_AGG.transform(irMethod);
            T_MULTI_ARRAY.transform(irMethod);
            T_VOID_INVOKE.transform(irMethod);
            T_DEAD_CODE.transform(irMethod);
            removeLocal.transform(irMethod);
            T_REMOVE_CONST.transform(irMethod);
            T_TYPE.transform(irMethod);
            unSsa.transform(irMethod);
            T_TRIM_EX.transform(irMethod);
            regAssign.transform(irMethod);
        }

        private Map<String, Clz> info;

        void collect(DexFileNode all) {
            info = collectClzInfo(all);
        }

        void convert(int dexVersion, DexClassNode cls, final ClassVisitor out) {
            // No LambadaNameSafeClassAdapter: '-' is legal in JVM class names, and renaming would break lookups by DEX name.
            convertClass(dexVersion, cls, name -> out, info);
        }
    }
}
