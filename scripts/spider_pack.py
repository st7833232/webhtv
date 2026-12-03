#!/usr/bin/env python3
"""Build and verify an iOS Spider compatibility pack.

A pack is a manifest plus the JavaScript spiders it describes, published at any HTTPS location the
app's configuration can reach. The app verifies every script against the SHA-256 in the manifest
before adopting it, so this tool's job is to produce hashes that are true and to tell you when the
JAR a script was written from has changed underneath it.

  build        emit manifest.json + scripts/ from a directory of spiders, plus the scoped class
               mappings `audit_spider_jars.py compat` verified (IOS-POC-55)
  verify       fetch a published pack (or read a local one) and re-check schema, hashes, completeness
               and that every mapping names a script the pack carries, at that script's digest
  fingerprint  re-hash the origin JARs and report which scripts were written from a different build

This tool never decompiles, executes or unpacks a JAR. It reads bytes and computes a digest.
"""

import argparse, hashlib, json, os, pathlib, shutil, sys, urllib.parse, urllib.request

SCHEMA = 1
HOST_API = 6
# What every packed script needs at least (IOS-POC-54's host.isVideoFormat). A script needing more
# carries its own `minHostApi` (IOS-POC-44G), so an older app skips just that script, says why, and
# still takes the rest of the pack instead of refusing all of it.
BASE_HOST_API = 2
# host.js and the two bridges are the runtime's own SDK, not compatibility logic: they are what
# `minHostApi` describes, so they ship with the app and are deliberately not packable. Same set as
# `RuntimeABI.nativeScripts` in the app, which a test keeps equal (IOS-POC-12).
NOT_PACKABLE = {"host.js", "drpy-bridge.js", "js-spider.js"}
# Ports that need the app's folder navigation (vod_tag "folder", catvod.result 1.3, IOS-POC-60) ship with
# the IPA only: an older app would open a folder as a video and fail (FOLDER-04,
# artifacts/qist-ikanbot-folder-2026-10-09.md §7.1). This is the compatibility pack's rule (Manager #2166);
# the official pack, read only by apps that have folders, carries them (IOS-POC-61 S5: the IPA no longer does).
IPA_ONLY = {"Ikanbot.js", "Djuu.js"}

# Provenance for the ports this repository carries: which JAR each one was read from, that JAR's
# SHA-256 at the time it was read, and any configured class name the script also serves. Written into
# the manifest by `build` and the baseline for `fingerprint`. Recording a digest is not
# unpacking anything: the JAR is a specification to read, never something to ship or execute.
DEFAULT_ORIGINS = {
    "AppGet":   {"originJar": "river-fman.jar",
                 "jarSha256": "3133519d148c35d03b947dc4b571ae7d59214422a181772ae5e4fe29ec680392"},
    "AppQi":    {"originJar": "river-fman.jar",
                 "jarSha256": "3133519d148c35d03b947dc4b571ae7d59214422a181772ae5e4fe29ec680392",
                 "notes": "xiaosa-0807 and 愛影 carry variants; the port covers their union"},
    "App99":    {"originJar": "river-fman.jar",
                 "jarSha256": "3133519d148c35d03b947dc4b571ae7d59214422a181772ae5e4fe29ec680392",
                 "notes": "xiaosa-0807 variant parses through /app/vodParser"},
    "App3Q":    {"originJar": "river-fman.jar",
                 "jarSha256": "3133519d148c35d03b947dc4b571ae7d59214422a181772ae5e4fe29ec680392"},
    "Bili":     {"originJar": "river-fman.jar",
                 "jarSha256": "3133519d148c35d03b947dc4b571ae7d59214422a181772ae5e4fe29ec680392",
                 "notes": "progressive durl instead of the original's DASH proxy; AVPlayer has no DASH"},
    "JianPian": {"originJar": "river-fman.jar",
                 "jarSha256": "3133519d148c35d03b947dc4b571ae7d59214422a181772ae5e4fe29ec680392",
                 "aliases": ["JPianAmns", "Jianpian"],
                 "notes": "JPianAmns is a protected shim; qist 0825's Jianpian is the same API (W-99); this drives both"},
    "XBPQ":     {"originJar": "xyqxbpq.jar",
                 "jarSha256": "7b732f2289236619b791d9c5a0d862d42c9bf3e5bb6123a6982736329bbe9e16"},
    "XYQHiker": {"originJar": "xyqxbpq.jar",
                 "jarSha256": "7b732f2289236619b791d9c5a0d862d42c9bf3e5bb6123a6982736329bbe9e16"},
    # IOS-POC-44A–44F, recorded in IOS-POC-55 so every port has a baseline to be compared against.
    **{name: {"originJar": "xiaosa-0807.jar",
              "jarSha256": "90f70a10123456a97e4d9dac8270bf9e533259c3e157a8f6b67cf1dadc3e41fc"}
       for name in ("WeiguanDJ", "HemaDJ", "QimaoDJ", "HaokanDJ", "Feiyu", "MiaoWu", "AppYQK", "MoDu")},
    "Jpys":     {"originJar": "river-fman.jar",
                 "jarSha256": "3133519d148c35d03b947dc4b571ae7d59214422a181772ae5e4fe29ec680392",
                 "notes": "Jys is a hand-proven alias in SpiderRegistry, not a pack alias"},
    "AppYsV2":  {"originJar": "river-fman.jar",
                 "jarSha256": "3133519d148c35d03b947dc4b571ae7d59214422a181772ae5e4fe29ec680392",
                 "notes": "the .vod dialect only"},
    "GuaziTY":  {"originJar": "river-fman.jar",
                 "jarSha256": "3133519d148c35d03b947dc4b571ae7d59214422a181772ae5e4fe29ec680392"},
    # IOS-POC-44G: the first ports that need js.host 1.3 (RSA, binary HTTP, AES hex output).
    "AppDrama": {"originJar": "river-fman.jar",
                 "jarSha256": "3133519d148c35d03b947dc4b571ae7d59214422a181772ae5e4fe29ec680392",
                 "minHostApi": 3, "notes": "protobuf over binary HTTP; RSA PKCS#1 public-key signature"},
    "Uvod":     {"originJar": "custom_spider.jar",
                 "jarSha256": "fd624e376b63c9a942ab27f31caf5a8163ae633490f3c47c30eb5935bb096b02",
                 "minHostApi": 3, "notes": "RSA PKCS#1 private-key decryption of every reply"},
    # IOS-POC-57B-1/57B-2 (qist): the spider.jar the configs pin (md5 b6fc17ad…). 57B-1's 391065e9 was
    # the 2026-10-06 download; FirstAid.java in this build carries FirstAid.js's host, UA and selectors.
    "FirstAid":  {"originJar": "spider.jar",
                  "jarSha256": "72a1f3928eca281d878e44fc57162ff6a1f3ef779a2da05a2b351b241b110d69"},
    "TuXiaoBei": {"originJar": "spider.jar",
                  "jarSha256": "72a1f3928eca281d878e44fc57162ff6a1f3ef779a2da05a2b351b241b110d69"},
    # IOS-POC-57B-3: the first port on js.host 1.4 (P-256, HKDF, AES-GCM/CBC, zlib); older apps skip it.
    "Gulu":      {"originJar": "spider.jar",
                  "jarSha256": "72a1f3928eca281d878e44fc57162ff6a1f3ef779a2da05a2b351b241b110d69",
                  "minHostApi": 4, "notes": "private protobuf API; direct lines only, no keyed parse services"},
    "BeiLeHu":   {"originJar": "spider.jar",
                  "jarSha256": "72a1f3928eca281d878e44fc57162ff6a1f3ef779a2da05a2b351b241b110d69"},
    # IOS-POC-57B-5: 独播库, requests signed with java.util.Random rewritten in plain JS (base host API).
    "Duboku":    {"originJar": "spider.jar",
                  "jarSha256": "72a1f3928eca281d878e44fc57162ff6a1f3ef779a2da05a2b351b241b110d69"},
    # IOS-POC-57B-9: 博看听书, the first audio-only source (base host API).
    "TingBokan": {"originJar": "spider.jar",
                  "jarSha256": "72a1f3928eca281d878e44fc57162ff6a1f3ef779a2da05a2b351b241b110d69"},
    # IOS-POC-57B-10: 蜻蜓FM live radio (base host API).
    "QingtingFM": {"originJar": "spider.jar",
                   "jarSha256": "72a1f3928eca281d878e44fc57162ff6a1f3ef779a2da05a2b351b241b110d69"},
    # IOS-POC-57B-6: 戏曲多多 opera videos (base host API).
    "AppLY":     {"originJar": "spider.jar",
                  "jarSha256": "72a1f3928eca281d878e44fc57162ff6a1f3ef779a2da05a2b351b241b110d69"},
    # IOS-POC-57B-7: 星芽短剧 short dramas (base host API).
    "ShortXingya": {"originJar": "spider.jar",
                    "jarSha256": "72a1f3928eca281d878e44fc57162ff6a1f3ef779a2da05a2b351b241b110d69"},
    # IOS-POC-57B-11: 咖啡体育 live sports (base host API).
    "SportsKafei": {"originJar": "spider.jar",
                    "jarSha256": "72a1f3928eca281d878e44fc57162ff6a1f3ef779a2da05a2b351b241b110d69"},
    # IOS-POC-57B-12: 堇夏听书 audiobooks (base host API).
    "TingJinxia":  {"originJar": "spider.jar",
                    "jarSha256": "72a1f3928eca281d878e44fc57162ff6a1f3ef779a2da05a2b351b241b110d69"},
    # IOS-POC-57B-14: 88看球 live sports (base host API). The pack alias keeps Kanqiu on the same script
    # when a pack updates Sports88; Kanqiu itself was read from qist's pg jar (pg_upgraded).
    "Sports88":    {"originJar": "spider.jar",
                    "jarSha256": "72a1f3928eca281d878e44fc57162ff6a1f3ef779a2da05a2b351b241b110d69",
                    "aliases": ["Kanqiu"],
                    "notes": "88player-wrapped HLS lines only; qist 0825's Kanqiu (pg jar) is the same site (W-102)"},
    # IOS-POC-57B-18: 世界听书 audiobooks (base host API), read from the newer qist spider.jar (md5 bf32cf12…).
    "TingShijie":  {"originJar": "spider.jar",
                    "jarSha256": "03bef7dd5f86e4005f00b10e7cfeb0427fe3f8b99893cca7e44b9a6e400cd6b1",
                    "notes": "audio needs an okhttp User-Agent; upstream's config host is not asked (W-148 gate)"},
    # IOS-POC-57B-19: LIBVIO, read from 摸魚's jar (md5 e521e2cc…; FishGuard .so, but Libvio itself is plain Java).
    "Libvio":      {"originJar": "439065876_1_1791894280503.jar",
                    "jarSha256": "8adcedbd51c3ba467fd16ee3b127224dab0ee904c7975607453f64f5d77b138c",
                    "notes": "CDN SHA-256 PoW cookie; online lines only, net-disk lines never listed (W-162/W-165 gate)"},
    # IOS-POC-57B-20: 豆瓣 ranking lists, read from recha's river-fman.jar (md5 ca48f92e…; plain Java, no .so).
    "Douban":      {"originJar": "river-fman.jar",
                    "jarSha256": "3133519d148c35d03b947dc4b571ae7d59214422a181772ae5e4fe29ec680392",
                    "notes": "titles are msearch:<id> with no lines; the App searches other sites for the name (W-173 gate)"},
    # W-266: spider.jar's first batch, read from recha c953e7c's spider.jar (W-255 triage).
    **{name: {"originJar": "spider.jar",
              "jarSha256": "5be3d16a600bb1a9cbf74810070ad098d4a43b8b4a0e2b947a7c58156bc45aeb",
              "notes": notes}
       for name, notes in {
           "Yidong4K":   "each title a public 139 cloud share, listed and played anonymously; other drives never",
           "AnimeHuazi": "search answers empty while the site asks for a captcha (never solved)",
           "XingChen":   "play page's player JSON m3u8; the site may refuse clients (nginx 444), never worked around",
           "AnimeGiri":  "direct HLS episodes; detail posters joined to the list image host",
           "AppFox":     "Appfox API on the ext host; ext cms and category 2 not ported",
           "AnimeBashi": "hhplayer url/t/key through its /api/parse",
           "SaoHuo":     "ext host or the shapp.us mirror's first; play resolves the hhplayer iframe directly, the sniffer (parse 1) only when that fails",
       }.items()},
    # W-281: spider.jar's second batch (W-273 evaluation), the same recha c953e7c spider.jar.
    "AnimeXifan":  {"originJar": "spider.jar",
                    "jarSha256": "5be3d16a600bb1a9cbf74810070ad098d4a43b8b4a0e2b947a7c58156bc45aeb",
                    "notes": "search uses the site's own Supabase publishable key, as upstream; lists, detail and play need none"},
}

# What the app reads from a mapping (`SpiderPack.ClassMapping`). `evidence` is provenance only.
MAPPING_KEYS = ("config", "site", "class", "jar", "jarSha256", "adapter", "adapterSha256")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def fetch(url: str) -> bytes:
    with urllib.request.urlopen(url, timeout=30) as response:
        return response.read()


def build(args) -> int:
    scripts_dir = pathlib.Path(args.scripts)
    out = pathlib.Path(args.out)
    (out / "scripts").mkdir(parents=True, exist_ok=True)

    entries = []
    for path in sorted(scripts_dir.glob("*.js")):
        if path.name in NOT_PACKABLE or path.name in IPA_ONLY:
            continue
        body = path.read_bytes()
        name = path.stem
        meta = DEFAULT_ORIGINS.get(name, {})
        entry = {
            "class": name,
            "path": f"./scripts/{name}.js",
            "sha256": sha256_bytes(body),
        }
        if meta.get("minHostApi", BASE_HOST_API) > BASE_HOST_API:
            entry["minHostApi"] = meta["minHostApi"]
        for key in ("aliases", "originJar", "jarSha256", "notes"):
            if meta.get(key) is not None:
                entry[key] = meta[key]
        entries.append(entry)
        shutil.copyfile(path, out / "scripts" / f"{name}.js")

    manifest = {"schema": SCHEMA, "version": args.version, "minHostApi": BASE_HOST_API, "scripts": entries}
    if args.mappings:
        mappings = json.loads(pathlib.Path(args.mappings).read_text())["mappings"]
        problems = mapping_problems(mappings, {e["class"]: e["sha256"] for e in entries})
        if problems:
            print("refusing to pack mappings that do not match the scripts being packed:")
            for problem in problems:
                print(f"  ! {problem}")
            return 1
        manifest["mappings"] = mappings
    (out / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
    print(f"{len(entries)} scripts -> {out/'manifest.json'} (version {args.version}, minHostApi {BASE_HOST_API})")
    for entry in entries:
        print(f"  {entry['class']:<12} {entry['sha256'][:16]}… {entry.get('originJar', '-')}")
    for mapping in manifest.get("mappings", []):
        print(f"  map {mapping['class']} @ {mapping['jar'].rsplit('/', 1)[-1]} ({mapping['site']}) -> {mapping['adapter']}")
    return 0


def mapping_scope(mapping: dict) -> tuple:
    config = urllib.parse.urlsplit(mapping["config"])._replace(query="", fragment="").geturl()
    return config, mapping["site"], mapping["class"], mapping["jar"]


def mapping_problems(mappings, scripts) -> list:
    """A mapping is only meaningful against the exact adapter bytes it was verified with."""
    problems = []
    seen = {}
    for mapping in mappings:
        missing = [key for key in MAPPING_KEYS if not isinstance(mapping.get(key), str) or not mapping[key]]
        if missing:
            problems.append(f"{mapping.get('class')}: missing or invalid {', '.join(missing)}")
            continue
        if scripts.get(mapping["adapter"]) != mapping["adapterSha256"]:
            problems.append(f"{mapping['class']} -> {mapping['adapter']}: adapter is "
                            f"{(scripts.get(mapping['adapter']) or 'absent')[:16]}…, analysed against "
                            f"{mapping['adapterSha256'][:16]}… — run `audit_spider_jars.py compat` again")
        try:
            scope = mapping_scope(mapping)
        except ValueError:
            problems.append(f"{mapping['class']} ({mapping['site']}): invalid configuration URL")
            continue
        version = (mapping["jarSha256"], mapping["adapter"], mapping["adapterSha256"])
        if seen.setdefault(scope, version) != version:
            problems.append(f"{mapping['class']} ({mapping['site']}): conflicting mappings for one scope")
    return problems


def verify(args) -> int:
    local = not args.url.startswith("http")
    read = (lambda location: pathlib.Path(location).read_bytes()) if local else fetch
    manifest = json.loads(read(os.path.join(args.url, "manifest.json") if local else args.url))
    problems = []
    if manifest.get("schema") != SCHEMA:
        problems.append(f"schema {manifest.get('schema')} != {SCHEMA}")
    if (manifest.get("minHostApi") or 0) > HOST_API:
        problems.append(f"minHostApi {manifest['minHostApi']} > this tool's {HOST_API}")
    base = args.url.rstrip("/") + "/" if local else args.url.rsplit("/", 1)[0] + "/"
    for entry in manifest.get("scripts", []):
        url = entry["path"] if entry["path"].startswith("http") else base + entry["path"].lstrip("./")
        try:
            actual = sha256_bytes(read(url))
        except Exception as error:                      # noqa: BLE001 - reported, not raised
            problems.append(f"{entry['class']}: {type(error).__name__} {error}")
            continue
        status = "ok" if actual == entry["sha256"] else "MISMATCH"
        if status != "ok":
            problems.append(f"{entry['class']}: declared {entry['sha256'][:16]}… served {actual[:16]}…")
        print(f"  {entry['class']:<12} {status}")
    problems += mapping_problems(manifest.get("mappings", []),
                                 {e["class"]: e["sha256"] for e in manifest.get("scripts", [])})
    print(f"pack {manifest.get('version')}: {len(manifest.get('scripts', []))} scripts, "
          f"{len(manifest.get('mappings', []))} mapping(s), {len(problems)} problem(s)")
    for problem in problems:
        print(f"  ! {problem}")
    return 1 if problems else 0


def fingerprint(args) -> int:
    """Which ports were written from a JAR that has since changed?

    Unchanged digest  -> nothing to do.
    Changed digest    -> read that one class again and diff it against the port. If the behaviour is
                         the same, update jarSha256 and republish the manifest; if the protocol moved,
                         update the script too. Neither case rebuilds the app unless the script needs
                         a host primitive this build does not have.
    """
    manifest = json.loads(pathlib.Path(args.manifest).read_text())
    if not manifest.get("scripts"):
        print("manifest has no scripts")
        return 1
    changed = []
    for entry in manifest.get("scripts", []):
        origin, declared = entry.get("originJar"), entry.get("jarSha256")
        if not origin or not declared:
            print(f"  {entry['class']:<12} no fingerprint recorded")
            continue
        location = os.path.join(args.jars, origin) if not origin.startswith("http") else origin
        try:
            data = fetch(location) if location.startswith("http") else pathlib.Path(location).read_bytes()
        except Exception as error:                      # noqa: BLE001
            print(f"  {entry['class']:<12} {origin}: unreadable ({type(error).__name__})")
            continue
        actual = sha256_bytes(data)
        same = actual == declared
        print(f"  {entry['class']:<12} {origin} {'unchanged' if same else 'CHANGED'}")
        if not same:
            changed.append((entry["class"], origin, actual))
    if changed:
        print("\nre-read these classes, then update jarSha256 (and the script only if behaviour moved):")
        for name, origin, actual in changed:
            print(f"  {name}: {origin} -> {actual}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)

    b = sub.add_parser("build")
    b.add_argument("--scripts", default="ios/Spiders")
    b.add_argument("--out", default="build/spider-pack")
    b.add_argument("--version", required=True)
    b.add_argument("--mappings", help="mappings.json written by `audit_spider_jars.py compat`")
    b.set_defaults(func=build)

    v = sub.add_parser("verify")
    v.add_argument("--url", required=True, help="manifest URL, or a local pack directory")
    v.set_defaults(func=verify)

    f = sub.add_parser("fingerprint")
    f.add_argument("--manifest", required=True)
    f.add_argument("--jars", default=".", help="directory of JARs, or ignored when originJar is a URL")
    f.set_defaults(func=fingerprint)

    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
