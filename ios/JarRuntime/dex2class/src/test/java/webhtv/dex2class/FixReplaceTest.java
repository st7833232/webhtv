package webhtv.dex2class;

import com.googlecode.dex2jar.ir.expr.Local;
import org.junit.jupiter.api.Test;

import java.lang.reflect.Method;
import java.util.HashMap;
import java.util.Map;
import java.util.Random;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** fixReplace must leave exactly the map stock dex2jar leaves, chains, self-maps and cycles included. */
class FixReplaceTest {

    @Test
    void sameAsStockOnRandomReplacementGraphs() throws Exception {
        Method stock = Class.forName("com.googlecode.dex2jar.ir.ts.RemoveLocalFromSSA")
                .getDeclaredMethod("fixReplace", Map.class);
        stock.setAccessible(true);
        Random rnd = new Random(342);
        int cyclic = 0;
        for (int round = 0; round < 3000; round++) {
            int n = 1 + rnd.nextInt(12);
            Local[] locals = new Local[n];
            for (int i = 0; i < n; i++) locals[i] = new Local(rnd.nextInt(n)); // lsIndex may repeat, as in real IR
            // Both maps get the same puts in the same order: with equal lsIndex, stock's result depends on the
            // map's iteration order, so a copy with another table size would not be a fair comparison.
            Map<Local, Local> a = new HashMap<>();
            Map<Local, Local> b = new HashMap<>();
            for (int i = 0; i < n; i++) {
                if (rnd.nextInt(3) > 0) {
                    Local to = locals[rnd.nextInt(n)];
                    a.put(locals[i], to);
                    b.put(locals[i], to);
                }
            }
            Map<Local, Local> before = new HashMap<>(a);
            stock.invoke(null, a);
            FastRemoveLocalFromSSA.fixReplace(b);
            assertEquals(a, b, "replacements " + before);
            if (hasCycle(before)) cyclic++;
        }
        assertTrue(cyclic > 100, "random graphs must include cycles, got " + cyclic);
    }

    private static boolean hasCycle(Map<Local, Local> m) {
        for (Local start : m.keySet()) {
            Local x = m.get(start);
            for (int i = 0; i <= m.size() && x != null && x != m.get(x); i++) {
                if (x == start) return true;
                x = m.get(x);
            }
        }
        return false;
    }
}
