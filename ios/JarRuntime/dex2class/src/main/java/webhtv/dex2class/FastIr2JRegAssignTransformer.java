/*
 * Derived from dex2jar's com.googlecode.dex2jar.ir.ts.Ir2JRegAssignTransformer
 * (de.femtopedia.dex2jar:dex-ir 2.4.39, https://github.com/ThexXTURBOXx/dex2jar), Apache License 2.0.
 * Changed for W-342, assignments unchanged: edges between registers of different types are never added
 * (stock added them and deleted them all in groupAndCleanUpByType), and the live analysis marks values with an
 * ArrayDeque instead of UniqueQueue + HashSet.
 */
package webhtv.dex2class;

import com.googlecode.dex2jar.ir.ts.Cfg;
import com.googlecode.dex2jar.ir.ts.Transformer;

import com.googlecode.dex2jar.ir.IrMethod;
import com.googlecode.dex2jar.ir.expr.Local;
import com.googlecode.dex2jar.ir.expr.RefExpr;
import com.googlecode.dex2jar.ir.expr.Value;
import com.googlecode.dex2jar.ir.expr.Value.VT;
import com.googlecode.dex2jar.ir.stmt.Stmt;
import com.googlecode.dex2jar.ir.stmt.Stmt.ST;
import com.googlecode.dex2jar.ir.ts.an.SimpleLiveAnalyze;
import com.googlecode.dex2jar.ir.ts.an.SimpleLiveValue;
import java.util.ArrayList;
import java.util.BitSet;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * <ol>
 * <li>Share same reg between locals with same type.</li>
 * <li>@This always assign as 0, and not share with others.</li>
 * <li>long/double tasks two index</li>
 * </ol>
 *
 * @author bob
 */
final class FastIr2JRegAssignTransformer implements Transformer {

    public static class Reg {

        public Set<Reg> excludes = new HashSet<>(4);

        public Set<Reg> prefers = new HashSet<>(3);

        int reg = -1;

        public char type;

    }

    private static final Comparator<Reg> ORDER_REG_ASSIGN_BY_PREFERRED_SIZE_DESC = (o1, o2) -> {
        int x = o2.prefers.size() - o1.prefers.size();
        if (x == 0) {
            x = o2.excludes.size() - o1.excludes.size();
        }
        return x;
    };

    private Reg[] genGraph(IrMethod method, final Reg[] regs) {
        Reg[] args;
        if (method.isStatic) {
            args = new Reg[method.args.length];
        } else {
            args = new Reg[method.args.length + 1];
        }

        Set<Stmt> tos = new HashSet<>();
        for (Stmt stmt : method.stmts) {
            if (stmt.st == ST.ASSIGN || stmt.st == ST.IDENTITY) {
                if (stmt.getOp1().vt == VT.LOCAL) {
                    Local left = (Local) stmt.getOp1();
                    Value op2 = stmt.getOp2();
                    int idx = left.lsIndex;
                    Reg leftReg = regs[idx];

                    // a new local can't effect next value live in next frame
                    Cfg.collectTos(stmt, tos);
                    for (Stmt next : tos) {
                        SimpleLiveValue[] frame = (SimpleLiveValue[]) next.frame;
                        if (frame == null) {
                            continue;
                        }
                        for (int i = 0; i < frame.length; i++) {
                            if (i == idx) {
                                continue;
                            }
                            SimpleLiveValue v = frame[i];
                            if (v != null && v.used) {
                                Reg rightReg = regs[i];
                                if (rightReg.type == leftReg.type) {
                                    leftReg.excludes.add(rightReg);
                                    rightReg.excludes.add(leftReg);
                                }
                            }
                        }
                    }
                    tos.clear();

                    // Preferred same reg can save load-store
                    if (op2.vt == VT.LOCAL) {
                        Reg rightReg = regs[((Local) op2).lsIndex];
                        if (rightReg.type == leftReg.type) {
                            leftReg.prefers.add(rightReg);
                            rightReg.prefers.add(leftReg);
                        }
                    }

                    // record @this @parameter_x
                    if (op2.vt == VT.THIS_REF) {
                        args[0] = leftReg;
                    } else if (op2.vt == VT.PARAMETER_REF) {
                        RefExpr refExpr = (RefExpr) op2;
                        if (method.isStatic) {
                            args[refExpr.parameterIndex] = leftReg;
                        } else {
                            args[refExpr.parameterIndex + 1] = leftReg;
                        }
                    }
                }
            }
        }
        // remove the link between itself
        for (Reg reg : regs) {
            reg.excludes.remove(reg);
            reg.prefers.remove(reg);
        }
        return args;
    }

    Map<Character, List<Reg>> groupAndCleanUpByType(Reg[] regs) {
        Map<Character, List<Reg>> groups = new HashMap<>();
        for (Reg reg : regs) {
            char simpleType = reg.type;
            List<Reg> group = groups.computeIfAbsent(simpleType, k -> new ArrayList<>());
            group.add(reg);

            // No cross-type edge is ever added (genGraph and the @this loop check the type), so nothing to remove.
        }
        return groups;
    }

    private void initExcludeColor(BitSet excludeColor, Reg as) {
        excludeColor.clear();
        for (Reg ex : as.excludes) {
            if (ex.reg >= 0) {
                excludeColor.set(ex.reg);
                if (ex.type == 'J' || ex.type == 'D') {
                    excludeColor.set(ex.reg + 1);
                }
            }
        }
    }

    private void initSuggestColor(BitSet suggestColor, Reg as) {
        suggestColor.clear();
        for (Reg ex : as.prefers) {
            if (ex.reg >= 0) {
                suggestColor.set(ex.reg);
            }
        }
    }

    @Override
    public void transform(IrMethod method) {
        if (method.locals.isEmpty()) {
            return;
        }
        SimpleLiveAnalyze sa = new QueueLiveAnalyze(method);
        sa.analyze();

        // init regs
        int maxLocalSize = sa.getLocalSize();
        final Reg[] regs = new Reg[maxLocalSize];
        for (Local local : method.locals) {
            Reg reg = new Reg();
            char type = local.valueType.charAt(0);
            if (type == '[') {
                type = 'L';
            }
            reg.type = type;
            local.tag = reg;
            regs[local.lsIndex] = reg;
        }

        // gen graph
        Reg[] args = genGraph(method, regs);

        // fix up the graph, make sure @this is not share index with others
        if (!method.isStatic) {
            Reg atThis = args[0];
            for (Reg reg : regs) {
                if (reg == atThis || reg.type != atThis.type) {
                    continue;
                }
                reg.excludes.add(atThis);
                atThis.excludes.add(reg);
            }
        }

        { // assgin @this, @parameter_x from index 0
            int i = 0;
            int index = 0;
            if (!method.isStatic) {
                args[i++].reg = index++;
            }
            for (int j = 0; j < method.args.length; j++) {
                Reg reg = args[i++];
                String type = method.args[j];
                if (reg == null) {
                    index++;
                } else {
                    reg.reg = index++;
                }
                if ("J".equals(type) || "D".equals(type)) {
                    index++;
                }
            }
        }

        Map<Character, List<Reg>> groups = groupAndCleanUpByType(regs);
        // type each group
        BitSet excludeColor = new BitSet();
        BitSet suggestColor = new BitSet();
        BitSet globalExcludes = new BitSet();
        BitSet usedInOneType = new BitSet();
        for (Map.Entry<Character, List<Reg>> e : groups.entrySet()) {
            List<Reg> assigns = e.getValue();
            assigns.sort(ORDER_REG_ASSIGN_BY_PREFERRED_SIZE_DESC);
            char type = e.getKey();
            boolean doubleOrLong = type == 'J' || type == 'D';
            for (Reg as : assigns) {
                if (as.reg < 0) { // need color

                    initExcludeColor(excludeColor, as);
                    excludeParameters(excludeColor, args, type);

                    excludeColor.or(globalExcludes); // exclude index used by other types

                    initSuggestColor(suggestColor, as);

                    // first find a preferred color
                    for (int i = suggestColor.nextSetBit(0); i >= 0; i = suggestColor.nextSetBit(i + 1)) {
                        if (doubleOrLong) { // need 2
                            if (!excludeColor.get(i) && !excludeColor.get(i + 1)) {
                                as.reg = i;
                                break;
                            }
                        } else {
                            if (!excludeColor.get(i)) {
                                as.reg = i;
                                break;
                            }
                        }
                    }
                    if (as.reg < 0) {
                        if (doubleOrLong) {
                            int reg = -1;
                            do {
                                reg++;
                                reg = excludeColor.nextClearBit(reg);
                            } while (excludeColor.get(reg + 1));
                            as.reg = reg;
                        } else {
                            as.reg = excludeColor.nextClearBit(0);
                        }
                    }
                }
                usedInOneType.set(as.reg);
                if (doubleOrLong) {
                    usedInOneType.set(as.reg + 1);
                }
            }
            globalExcludes.or(usedInOneType);
            usedInOneType.clear();
        }

        for (Local local : method.locals) {
            Reg as = (Reg) local.tag;
            local.lsIndex = as.reg;
            local.tag = null;
        }
        for (Stmt stmt : method.stmts) {
            stmt.frame = null;
        }
    }

    private void excludeParameters(BitSet excludeColor, Reg[] args, char type) {
        for (Reg arg : args) {
            if (arg.type != type) {
                excludeColor.set(arg.reg);
                if (arg.type == 'J' || arg.type == 'D') {
                    excludeColor.set(arg.reg + 1);
                }
            }
        }
    }


    /** SimpleLiveAnalyze whose markUsed walks an ArrayDeque; the resulting used flags are the same closure. */
    private static final class QueueLiveAnalyze extends SimpleLiveAnalyze {
        QueueLiveAnalyze(IrMethod method) {
            super(method, true);
        }

        @Override
        protected Set<SimpleLiveValue> markUsed() {
            // A value is queued when it becomes used; processing one twice only re-reads flags that are already set.
            java.util.ArrayDeque<SimpleLiveValue> q = new java.util.ArrayDeque<>();
            for (SimpleLiveValue sv : aValues) {
                if (sv.used) {
                    q.add(sv);
                }
            }
            while (!q.isEmpty()) {
                SimpleLiveValue v = q.poll();
                SimpleLiveValue p = v.parent;
                if (p != null && !p.used) {
                    p.used = true;
                    q.add(p);
                }
                if (v.otherParents != null) {
                    for (SimpleLiveValue o : v.otherParents) {
                        if (!o.used) {
                            o.used = true;
                            q.add(o);
                        }
                    }
                    v.otherParents = null;
                }
            }
            return null; // only analyzeValue calls this, and it ignores the result
        }
    }
}
