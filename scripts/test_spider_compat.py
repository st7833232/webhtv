#!/usr/bin/env python3
"""Offline check of the IOS-POC-55 rules in `audit_spider_jars.py` on small decompiled-looking trees.

    python3 scripts/test_spider_compat.py
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
import subprocess
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from audit_spider_jars import (ALGORITHM, CALL_DEPTH, Fingerprinter, Tree, classify, compare, compat,  # noqa: E402
                               decide, golden_evidence, run_golden)
from spider_pack import mapping_problems  # noqa: E402

EXTERNAL = {"Spider", "String", "HashMap", "Map", "put", "MessageDigest", "getInstance", "digest", "getBytes",
            "JSONObject", "toString", "Override", "StringBuilder", "append", "Exception", "post"}

SPIDER = """package com.github.catvod.spider;
import com.github.catvod.crawler.Spider;
import com.github.catvod.spider.merge.%(pkg)s.%(helper)s;
import java.util.HashMap;
import java.util.Map;
public class %(name)s extends Spider {
    %(initializers)s
    private String label() { return %(label)s; }
    private String %(field)s = "https://api.example.com";
    private Map<String, String> %(headers)s() {
        HashMap map = new HashMap();
        map.put("User-Agent", "okhttp/3.12.0");
        %(referer)s
        return map;
    }
    @Override
    public String homeContent(boolean z) {
        String %(local)s = %(helper)s.%(sign)s("%(seed)s" + this.%(field)s + "/api/home");
        return %(helper)s.%(post)s(this.%(field)s + "/api/home?sign=" + %(local)s, %(headers)s());
    }
}
"""
HELPER = """package com.github.catvod.spider.merge.%(pkg)s;
import java.security.MessageDigest;
import java.util.Map;
public class %(helper)s {
    public static String %(md5)s(String str) throws Exception {
        return new String(MessageDigest.getInstance("%(algo)s").digest(str.getBytes()));
    }
    public static String %(sha)s(String str) throws Exception {
        return new String(MessageDigest.getInstance("SHA-1").digest(str.getBytes()));
    }
    public static String %(post)s(String str, Map map) {
        return new JSONObject().toString();
    }
}
"""
SHIM = """package com.github.catvod.spider;
public class %(name)s extends Loader {
}
"""


def tree(root, name, pkg="a", helper="b", field="a", headers="c", local="str", md5="d", sha="e", post="f",
         sign=None, algo="MD5", referer='map.put("Referer", "https://api.example.com/");',
         label='"fixed"', seed=None, initialization=None, with_layout=False,
         initializers="static int first = 1; static int second = read(); static int read() { return first; }"):
    values = dict(name=name, pkg=pkg, helper=helper, field=field, headers=headers, local=local, md5=md5,
                  sha=sha, post=post, sign=sign or md5, algo=algo, referer=referer, label=label,
                  seed=seed or name, initializers=initializers)
    spider = os.path.join(root, "sources/com/github/catvod/spider")
    os.makedirs(os.path.join(spider, "merge", pkg), exist_ok=True)
    open(os.path.join(spider, name + ".java"), "w").write(SPIDER % values)
    open(os.path.join(spider, "merge", pkg, helper + ".java"), "w").write(HELPER % values)
    if initialization is not None:
        open(os.path.join(spider, "Init.java"), "w").write(
            'package com.github.catvod.spider; class Init { static int value() { return '
            + str(initialization) + '; } }')
    source = Tree(os.path.join(root, "sources"))
    fqn = "com.github.catvod.spider." + name
    printer = Fingerprinter(source, EXTERNAL)
    result = printer.fingerprint(fqn)
    if with_layout:
        result["layoutProof"] = printer.layout_proof(fqn)
    return result


def revalidation(work: Path, candidate: dict, baseline: dict) -> None:
    config = "https://example.invalid/config.json"
    jar = "https://example.invalid/spider.jar"
    ext = "./rules.json"
    old = {"config": config + "?old=1", "site": "probe", "class": "Copy", "jar": jar,
           "jarSha256": hashlib.sha256(b"old jar").hexdigest(), "adapter": "XBPQ"}
    prior = work / "previous.json"
    prior.write_text(json.dumps({"mappings": [old]}))
    baselines = work / "baselines.json"
    origin = {"class": "XBPQ", "originJar": "spider.jar", "jarSha256": old["jarSha256"], **baseline}
    baselines.write_text(json.dumps({"algorithm": ALGORITHM, "callDepth": CALL_DEPTH, "baselines": {"XBPQ": origin}}))
    args = argparse.Namespace(config=[config], baselines=str(baselines), work=str(work / "compat"),
                              runtime=True, previous_mappings=str(prior))

    def fetch_fixture(url, path):
        if url == config:
            Path(path).write_text(json.dumps({"spider": jar, "sites": [
                {"key": "probe", "api": "csp_Copy", "type": 3, "ext": ext}]}))
        else:
            assert url == jar
            Path(path).write_bytes(b"new jar; unrelated class changed")

    def read_mappings():
        return json.loads(Path(args.work, "mappings.json").read_text())["mappings"]

    registry = {"ported": set(), "aliases": {}}
    with (patch("audit_spider_jars.fetch_to", side_effect=fetch_fixture),
          patch("audit_spider_jars.class_fingerprint", return_value=(candidate, "http-json")),
          patch("audit_spider_jars.registry_names", return_value=registry),
          patch("audit_spider_jars.run_golden", return_value=(True, "offline golden fixture")) as golden):
        assert compat(args) == 0
        [mapping] = read_mappings()
        golden.assert_called_once()
        assert golden.call_args.args[0]["ext"] == "https://example.invalid/rules.json"
        assert golden.call_args.args[0]["api"] == "csp_XBPQ"
        assert mapping["jarSha256"] == hashlib.sha256(b"new jar; unrelated class changed").hexdigest()
        assert mapping["evidence"]["revalidatedFrom"] == old["jarSha256"]
        assert mapping["evidence"]["match"] == "literal-return-layout"
        assert len(mapping["evidence"]["layoutProof"]["class"]) == 64
        adapters = {mapping["adapter"]: mapping["adapterSha256"]}
        assert not mapping_problems([mapping], adapters)
        assert mapping_problems([mapping, dict(mapping, config=config + "?new=2", jarSha256=old["jarSha256"])], adapters)
        assert mapping_problems([mapping], {mapping["adapter"]: "changed-adapter"})
        assert mapping_problems([dict(mapping, config=["not a URL"])], adapters)

        # A previous match is never carried over when the current runtime failed or was not run.
        golden.return_value = (False, "offline simulated runtime failure")
        assert compat(args) == 0 and read_mappings() == []
        golden.reset_mock()
        args.runtime = False
        assert compat(args) == 0 and read_mappings() == []
        golden.assert_not_called()

        # Changing the adapter for the same scope requires a separate compatibility decision.
        args.runtime = True
        prior.write_text(json.dumps({"mappings": [dict(old, adapter="AnotherAdapter")]}))
        assert compat(args) == 0 and read_mappings() == []
        golden.assert_not_called()


def main():
    with tempfile.TemporaryDirectory() as work:
        def at(folder, **kwargs):
            return tree(os.path.join(work, folder), **kwargs)

        base = at("base", name="Orig")
        baselines = {"Orig": base}

        # Renaming the class, its helper class and package, every method, field and local changes nothing.
        renamed = at("renamed", name="Copy", pkg="zz", helper="q", field="x", headers="y", local="s9",
                     md5="m", sha="n", post="p")
        assert compare(renamed, base) == [], compare(renamed, base)
        assert decide("Copy", renamed, "http-crypto", {"ported": set(), "aliases": {}}, baselines)["status"] == "candidate"

        # Looks the same, sends one header fewer: a request difference, reported, never mapped.
        lookalike = at("lookalike", name="Copy", referer="")
        reasons = compare(lookalike, base)
        assert reasons and any("Referer" in r for r in reasons), reasons
        decision = decide("Copy", lookalike, "http-crypto", {"ported": set(), "aliases": {}}, baselines)
        assert decision["status"] == "pending" and decision["closest"] == "Orig", decision

        # The class is byte-for-byte the same; only the helper it calls was updated (md5 -> sha-256).
        updated = at("updated", name="Copy", algo="SHA-256")
        reasons = compare(updated, base)
        assert any("helper 實作不同" in r for r in reasons), reasons

        # Calling the helper's *other* method is a signing difference even though every name is
        # obfuscated: calls are compared by what they call, not by what they are called.
        other_call = at("other_call", name="Copy", sign="e")
        assert compare(other_call, base), "a call to sha1 instead of md5 must not look identical"

        # Two adapters whose originals are the same protocol: no automatic choice.
        decision = decide("Copy", renamed, "http-crypto", {"ported": set(), "aliases": {}},
                          {"Orig": base, "Twin": at("twin", name="Twin")})
        assert decision["status"] == "pending" and decision["candidates"] == ["Orig", "Twin"], decision

        # The same class name in two JARs is two decisions, made on each JAR's own bytes.
        assert decide("Copy", renamed, None, {"ported": set(), "aliases": {}}, baselines)["status"] == "candidate"
        assert decide("Copy", lookalike, None, {"ported": set(), "aliases": {}}, baselines)["status"] == "pending"

        # An empty shim over an encrypted loader is pending, whatever its name suggests.
        shim_dir = os.path.join(work, "shim/sources/com/github/catvod/spider")
        os.makedirs(shim_dir)
        open(os.path.join(shim_dir, "OrigAmns.java"), "w").write(SHIM % {"name": "OrigAmns"})
        category, _, _ = classify(os.path.join(shim_dir, "OrigAmns.java"), False)
        decision = decide("OrigAmns", renamed, category, {"ported": set(), "aliases": {}}, baselines)
        assert decision["status"] == "pending" and "原生／加密載入" in decision["reasons"][0], decision

        # A name the app already drives keeps its binding and is only reported on.
        decision = decide("Orig", lookalike, "http-crypto", {"ported": {"Orig"}, "aliases": {}}, baselines)
        assert decision["status"] == "existing" and len(decision["reasons"]) > 1, decision

        layout_base = at("layout-base", name="Orig", seed="fixed-seed", with_layout=True, initialization=1)
        layout_copy = at("layout-copy", name="Copy", seed="fixed-seed", label='("fixed")', with_layout=True, initialization=1)
        assert compare(layout_copy, layout_base), "the original fingerprint must still detect the difference"
        registry = {"ported": set(), "aliases": {}}
        assert decide("Copy", layout_copy, "http-crypto", registry, {"Orig": layout_base})["match"] == "literal-return-layout"
        assert decide("Copy", layout_copy, "http-crypto", registry, baselines)["status"] == "pending", "legacy baselines cannot prove initializer parity"
        assert decide("Copy", layout_copy, "jni-native", registry, {"Orig": layout_base})["status"] == "pending"
        assert decide("Copy", layout_copy, "http-crypto", registry, {"Orig": layout_base, "Twin": layout_base})["status"] == "pending"
        for name, mutation in {"literal": {"label": '("changed")'}, "init": {"initialization": 2},
                               "header": {"referer": ""}, "helper": {"algo": "SHA-1"},
                               "seed": {"seed": "Copy"},
                               "field-order": {"initializers": "static int second = read(); static int first = 1; static int read() { return first; }"}}.items():
            options = dict(label='("fixed")', seed="fixed-seed", with_layout=True, initialization=1) | mutation
            changed = at("layout-" + name, name="Copy", **options)
            assert decide("Copy", changed, "http-crypto", registry, {"Orig": layout_base})["status"] == "pending", name
        exact_with_changed_init = at("exact-with-changed-init", name="Copy", seed="fixed-seed",
                                     with_layout=True, initialization=2)
        assert compare(exact_with_changed_init, layout_base) == []
        assert decide("Copy", exact_with_changed_init, "http-crypto", registry,
                      {"Orig": layout_base})["status"] == "pending"
        revalidation(Path(work), layout_copy, layout_base)

    output = "\n".join(['[golden] home classes: ["Category"]', "[golden] category 1: 1 items",
                        '[golden] detail sample: flags=["one"], episodes=1',
                        "[golden] search 我: 1 results", "[golden] player: parse=0 url=https://example.invalid/?token=private"])
    passed, evidence = golden_evidence(output, 0, searchable=True)
    assert passed and "private" not in evidence
    assert not golden_evidence(output.replace("1 results", "0 results"), 0, searchable=True)[0]
    assert golden_evidence(output.replace("1 results", "0 results"), 0, searchable=False)[0]
    assert not golden_evidence(output.splitlines()[-1], 0, searchable=True)[0]
    assert not golden_evidence(output, 1, searchable=True)[0]
    with patch("audit_spider_jars.subprocess.run", side_effect=subprocess.TimeoutExpired("swift", 1)):
        assert not run_golden({})[0]
    print("ok: rename, lookalike, helper update, call target, ambiguity, per-JAR, protected, existing, layout, golden")


if __name__ == "__main__":
    main()
