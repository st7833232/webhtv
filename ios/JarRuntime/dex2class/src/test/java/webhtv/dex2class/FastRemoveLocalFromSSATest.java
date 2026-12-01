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
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.io.InputStream;
import java.lang.reflect.Method;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.zip.ZipFile;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** The linear removeLoopFromPhi must pick exactly the replacements stock dex2jar picks. */
class FastRemoveLocalFromSSATest {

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

    @Test
    void sameDecisionsAsStock() throws Exception {
        SampleJar sample = SampleJar.build(tmp, 21);
        DexFileNode dex = new DexFileNode();
        try (ZipFile zip = new ZipFile(sample.jar.toFile());
             InputStream in = zip.getInputStream(zip.getEntry("classes.dex"))) {
            new DexFileReader(in).accept(dex, DexFileReader.SKIP_DEBUG);
        }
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
}
