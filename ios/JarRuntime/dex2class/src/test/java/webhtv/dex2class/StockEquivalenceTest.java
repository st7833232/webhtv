package webhtv.dex2class;

import com.googlecode.d2j.dex.Dex2Asm;
import com.googlecode.d2j.node.DexClassNode;
import com.googlecode.d2j.node.DexFileNode;
import com.googlecode.d2j.node.DexMethodNode;
import com.googlecode.d2j.reader.DexFileReader;
import com.googlecode.dex2jar.ir.IrMethod;
import com.googlecode.dex2jar.ir.expr.Local;
import com.googlecode.dex2jar.ir.ts.CleanLabel;
import com.googlecode.dex2jar.ir.ts.DeadCodeTransformer;
import com.googlecode.dex2jar.ir.ts.RemoveLocalFromSSA;
import com.googlecode.dex2jar.ir.ts.UnSSATransformer;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.io.InputStream;
import java.lang.reflect.Method;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.zip.ZipFile;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** The rewritten dex2jar steps must decide exactly as stock dex2jar 2.4.39 does, method by method. */
class StockEquivalenceTest {

    @TempDir
    Path tmp;

    private static Map<Integer, Integer> replacements(Object transformer, IrMethod ir) throws Exception {
        Method m = transformer.getClass().getDeclaredMethod("removeLoopFromPhi", List.class, Map.class);
        m.setAccessible(true);
        Map<Local, Local> toReplace = new HashMap<>();
        m.invoke(transformer, ir.phiLabels, toReplace);
        // Locals are compared by position, since the two runs work on separate copies of the IR.
        Map<Integer, Integer> out = new TreeMap<>();
        for (Map.Entry<Local, Local> e : toReplace.entrySet()) {
            out.put(ir.locals.indexOf(e.getKey()), ir.locals.indexOf(e.getValue()));
        }
        return out;
    }

    private DexFileNode sampleDex() throws Exception {
        SampleJar sample = SampleJar.build(tmp, 21);
        DexFileNode dex = new DexFileNode();
        try (ZipFile zip = new ZipFile(sample.jar.toFile());
             InputStream in = zip.getInputStream(zip.getEntry("classes.dex"))) {
            new DexFileReader(in).accept(dex, DexFileReader.SKIP_DEBUG);
        }
        return dex;
    }

    @Test
    void removeLoopFromPhiSameAsStock() throws Exception {
        DexFileNode dex = sampleDex();
        Dex2Asm d2a = new Dex2Asm();
        int withPhi = 0;
        for (DexClassNode cls : dex.clzs) {
            if (cls.methods == null) continue;
            for (DexMethodNode mn : cls.methods) {
                if (mn.codeNode == null) continue;
                IrMethod ir = d2a.dex2ir(mn);
                new CleanLabel().transform(ir);
                new DeadCodeTransformer().transform(ir);
                if (ir.phiLabels == null || ir.phiLabels.isEmpty()) continue;
                withPhi++;
                IrMethod copy = ir.clone();
                assertEquals(replacements(new RemoveLocalFromSSA(), copy),
                        replacements(new FastRemoveLocalFromSSA(), ir), cls.className + mn.method);
            }
        }
        assertTrue(withPhi >= 3, "sample must exercise phis, got " + withPhi);
    }

    /** Runs stock dex2jar's optimize steps up to UnSSA; returns null when the method has no phi left. */
    private static final class UpToUnSsa extends Dex2Asm {
        IrMethod prepare(DexMethodNode mn) {
            IrMethod m = dex2ir(mn);
            T_CLEAN_LABEL.transform(m);
            T_DEAD_CODE.transform(m);
            T_REMOVE_LOCAL.transform(m);
            T_REMOVE_CONST.transform(m);
            T_ZERO.transform(m);
            if (T_NPE.transformReportChanged(m)) {
                T_DEAD_CODE.transform(m);
                T_REMOVE_LOCAL.transform(m);
                T_REMOVE_CONST.transform(m);
            }
            T_NEW.transform(m);
            T_FILL_ARRAY.transform(m);
            T_AGG.transform(m);
            T_MULTI_ARRAY.transform(m);
            T_VOID_INVOKE.transform(m);
            T_DEAD_CODE.transform(m);
            T_REMOVE_LOCAL.transform(m);
            T_REMOVE_CONST.transform(m);
            T_TYPE.transform(m);
            return m.phiLabels == null || m.phiLabels.isEmpty() ? null : m;
        }
    }

    /** Label names in IrMethod.toString are identity hashes; number them in order of appearance. */
    private static String canonical(IrMethod m) {
        Matcher mt = Pattern.compile("\\bL[0-9a-f]{6,8}\\b").matcher(m.toString());
        Map<String, String> ids = new HashMap<>();
        StringBuffer sb = new StringBuffer();
        while (mt.find()) {
            ids.putIfAbsent(mt.group(), "L" + ids.size());
            mt.appendReplacement(sb, ids.get(mt.group()));
        }
        return mt.appendTail(sb).toString();
    }

    @Test
    void unSsaSameAsStock() throws Exception {
        DexFileNode dex = sampleDex();
        UpToUnSsa d2a = new UpToUnSsa();
        int withPhi = 0;
        for (DexClassNode cls : dex.clzs) {
            if (cls.methods == null) continue;
            for (DexMethodNode mn : cls.methods) {
                if (mn.codeNode == null) continue;
                IrMethod ir = d2a.prepare(mn);
                if (ir == null) continue;
                withPhi++;
                IrMethod copy = ir.clone();
                new UnSSATransformer().transform(copy);
                new FastUnSSATransformer().transform(ir);
                assertEquals(canonical(copy), canonical(ir), cls.className + mn.method);
            }
        }
        assertTrue(withPhi >= 3, "sample must exercise phis, got " + withPhi);
    }
}
