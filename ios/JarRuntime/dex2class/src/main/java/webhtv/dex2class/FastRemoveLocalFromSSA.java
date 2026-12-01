/*
 * Derived from dex2jar's com.googlecode.dex2jar.ir.ts.RemoveLocalFromSSA
 * (de.femtopedia.dex2jar:dex-ir 2.4.39, https://github.com/ThexXTURBOXx/dex2jar), Apache License 2.0.
 * Changed for W-339: removeLoopFromPhi rewritten to run in linear time and memory, simpleAssign removes in one
 * pass; the rest is unchanged.
 */
package webhtv.dex2class;

import com.googlecode.dex2jar.ir.ts.Cfg;
import com.googlecode.dex2jar.ir.ts.StatedTransformer;

import com.googlecode.dex2jar.ir.IrMethod;
import com.googlecode.dex2jar.ir.expr.Local;
import com.googlecode.dex2jar.ir.expr.Value;
import com.googlecode.dex2jar.ir.stmt.AssignStmt;
import com.googlecode.dex2jar.ir.stmt.LabelStmt;
import com.googlecode.dex2jar.ir.stmt.Stmt;
import com.googlecode.dex2jar.ir.stmt.StmtList;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.Set;

final class FastRemoveLocalFromSSA extends StatedTransformer {

    static <T extends Value> void replaceAssign(List<AssignStmt> assignStmtList, Map<Local, T> toReplace) {
        for (AssignStmt as : assignStmtList) {
            Value right = as.getOp2();
            T to = toReplace.get(right);
            if (to != null) {
                as.setOp2(to);
            }
        }
    }

    private boolean simpleAssign(List<LabelStmt> phiLabels, List<AssignStmt> assignStmtList,
                                 Map<Local, Local> toReplace, StmtList stmts) {
        Set<Value> usedInPhi = new HashSet<>();
        if (phiLabels != null) {
            for (LabelStmt labelStmt : phiLabels) {
                for (AssignStmt phi : labelStmt.phis) {
                    usedInPhi.addAll(Arrays.asList(phi.getOp2().getOps()));
                }
            }
        }
        // removeIf compacts the ArrayList once; stock removed through the iterator, O(n) per removal.
        return assignStmtList.removeIf(as -> {
            if (usedInPhi.contains(as.getOp1())) {
                return false;
            }
            stmts.remove(as);
            toReplace.put((Local) as.getOp1(), (Local) as.getOp2());
            return true;
        });
    }

    private void replacePhi(List<LabelStmt> phiLabels, Map<Local, Local> toReplace, Set<Value> set) {
        if (phiLabels != null) {
            for (LabelStmt labelStmt : phiLabels) {
                for (AssignStmt phi : labelStmt.phis) {
                    Value[] ops = phi.getOp2().getOps();
                    for (Value op : ops) {
                        Value n = toReplace.get(op);
                        if (n != null) {
                            set.add(n);
                        } else {
                            set.add(op);
                        }
                    }
                    set.remove(phi.getOp1());
                    phi.getOp2().setOps(set.toArray(new Value[0]));
                    set.clear();
                }
            }
        }
    }

    private boolean simplePhi(List<LabelStmt> phiLabels, Map<Local, Local> toReplace, Set<Value> set) {
        boolean changed = false;
        if (phiLabels != null) {
            Iterator<LabelStmt> itLabel = phiLabels.iterator();
            while (itLabel.hasNext()) {
                LabelStmt labelStmt = itLabel.next();
                Iterator<AssignStmt> it = labelStmt.phis.iterator();
                while (it.hasNext()) {
                    AssignStmt phi = it.next();
                    set.addAll(Arrays.asList(phi.getOp2().getOps()));
                    set.remove(phi.getOp1());
                    if (set.size() == 1) {
                        it.remove();
                        changed = true;
                        toReplace.put((Local) phi.getOp1(), (Local) set.iterator().next());
                    }
                    set.clear();
                }
                if (labelStmt.phis.isEmpty()) {
                    labelStmt.phis = null;
                    itLabel.remove();
                }
            }
        }
        return changed;
    }

    /** Sentinel for "more than one non-phi local feeds this phi". */
    private static final Local MANY = new Local(-1);

    // Stock dex2jar copies every ancestor set into every descendant phi until a fixpoint, which is quadratic in
    // time and memory on large methods (one 180 KB class took 6.5 s and ~1 GB of heap). Only "exactly one
    // non-phi local feeds this phi" matters, so this propagates none / one local / MANY to the same fixpoint;
    // each phi changes at most twice.
    private boolean removeLoopFromPhi(List<LabelStmt> phiLabels, Map<Local, Local> toReplace) {
        if (phiLabels == null) {
            return false;
        }
        Map<Local, AssignStmt> defs = new HashMap<>();
        for (LabelStmt labelStmt : phiLabels) {
            for (AssignStmt phi : labelStmt.phis) {
                defs.put((Local) phi.getOp1(), phi);
            }
        }
        Map<Local, List<Local>> users = new HashMap<>();
        Map<Local, Local> root = new HashMap<>();
        ArrayDeque<Local> work = new ArrayDeque<>();
        for (AssignStmt phi : defs.values()) {
            Local self = (Local) phi.getOp1();
            for (Value op : phi.getOp2().getOps()) {
                if (op == self) {
                    continue;
                }
                Local in = (Local) op;
                users.computeIfAbsent(in, k -> new ArrayList<>()).add(self);
                if (!defs.containsKey(in) && join(root, self, in)) {
                    work.add(self);
                }
            }
        }
        while (!work.isEmpty()) {
            Local p = work.poll();
            List<Local> us = users.get(p);
            if (us == null) {
                continue;
            }
            Local v = root.get(p);
            for (Local u : us) {
                if (join(root, u, v)) {
                    work.add(u);
                }
            }
        }
        Set<Local> toDeletePhiAssign = new HashSet<>();
        for (Local self : defs.keySet()) {
            Local r = root.get(self);
            if (r != null && r != MANY) {
                toReplace.put(self, r);
                toDeletePhiAssign.add(self);
            }
        }
        Iterator<LabelStmt> itLabel = phiLabels.iterator();
        while (itLabel.hasNext()) {
            LabelStmt labelStmt = itLabel.next();
            labelStmt.phis.removeIf(phi -> toDeletePhiAssign.contains(phi.getOp1()));
            if (labelStmt.phis.isEmpty()) {
                labelStmt.phis = null;
                itLabel.remove();
            }
        }
        return !toDeletePhiAssign.isEmpty();
    }

    private static boolean join(Map<Local, Local> root, Local node, Local v) {
        Local cur = root.get(node);
        if (cur == v || cur == MANY || v == null) {
            return false;
        }
        root.put(node, cur == null ? v : MANY);
        return true;
    }

    static <T> void fixReplace(Map<Local, T> toReplace) {
        List<Map.Entry<Local, T>> set = new ArrayList<>(toReplace.entrySet());
        set.sort(Comparator.comparingInt(localTEntry -> localTEntry.getKey().lsIndex));

        boolean changed = true;
        while (changed) {
            changed = false;
            for (Map.Entry<Local, T> e : set) {
                T b = e.getValue();
                if (b instanceof Local) {
                    T n = toReplace.get(b);
                    if (n != null && b != n) {
                        changed = true;
                        e.setValue(n);
                    }
                }
            }
        }
    }

    @Override
    public boolean transformReportChanged(IrMethod method) {
        boolean irChanged = false;
        List<AssignStmt> assignStmtList = new ArrayList<>();
        List<LabelStmt> phiLabels = method.phiLabels;
        for (Stmt p = method.stmts.getFirst(); p != null; p = p.getNext()) {
            if (p.st == Stmt.ST.ASSIGN) {
                AssignStmt as = (AssignStmt) p;
                if (as.getOp1().vt == Value.VT.LOCAL && as.getOp2().vt == Value.VT.LOCAL) {
                    assignStmtList.add(as);
                }
            }
        }
        final Map<Local, Local> toReplace = new HashMap<>();
        Set<Value> set = new HashSet<>();
        boolean changed = true;
        while (changed) {
            changed = false;

            if (removeLoopFromPhi(phiLabels, toReplace)) {
                fixReplace(toReplace);
                replacePhi(phiLabels, toReplace, set);
            }

            while (simplePhi(phiLabels, toReplace, set)) { // remove a = phi(b)
                fixReplace(toReplace);
                replacePhi(phiLabels, toReplace, set);
            }
            while (simpleAssign(phiLabels, assignStmtList, toReplace, method.stmts)) { // remove a=b
                fixReplace(toReplace);
                replaceAssign(assignStmtList, toReplace);
                changed = true;
                irChanged = true;
            }
            replacePhi(phiLabels, toReplace, set);
        }

        for (Local local : toReplace.keySet()) {
            method.locals.remove(local);
            irChanged = true;
        }
        if (!toReplace.isEmpty()) {
            Cfg.travelMod(method.stmts, new Cfg.TravelCallBack() {
                @Override
                public Value onAssign(Local v, AssignStmt as) {
                    return v;
                }

                @Override
                public Value onUse(Local v) {
                    Local n = toReplace.get(v);
                    return n == null ? v : n;
                }
            }, true);
        }
        return irChanged;
    }

}
