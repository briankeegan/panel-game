#!/usr/bin/env python3
"""privacy.py SITE_DIR  --  keeps players who do not share their games publicly off the stats page.

Panel Attack lets a player choose what the server may do with their games (Options > "save replays publicly": "with my name",
"anonymously", "not at all"). The server keeps that choice to itself, but it acts on it: a game is saved to its public replay folder
(https://panelattack.com/replays/v<engine>/YYYY/MM/DD/<name>-vs-<name>/) only when NEITHER player said "not at all", and a player who said
"anonymously" appears there as "anonymous". So a folder that names the opponent next to a Ranmaru is the evidence that the opponent lets
their games be shown with their name -- the only thing this page has ever needed.

For every game row not yet checked (no "pv" field) in SITE_DIR/data/games.json:
  - a public folder names the opponent beside a Ranmaru on the game's day (or the day before / after: the server's clock is not UTC)
      -> pv = 1, nothing changes;
  - no such folder ("not at all", "anonymously", or simply not saved)
      -> the opponent becomes "Name not shared N" (a number per player), the replay is dropped (its file is deleted, and listed in SITE_DIR/../site-prune.txt
         for dashboard/site_git.sh), pv = 0.
Rows are checked once; the result stays. It does not guess: if the archive cannot be read, nothing is published (exit 2), and the publisher
tries again next time. Run it on every publish (site_push does).
"""
import gzip, json, os, re, sys, datetime, time, urllib.request, urllib.error

BASE = os.environ.get("PA_REPLAYS", "https://panelattack.com/replays/").rstrip("/") + "/"
ANON = "Name not shared"      # the opponent becomes "Name not shared 1", "Name not shared 2", ... (one number per player within a run)
BOT = ("Ranmaru", "CPU_BRAMP_GM", "CPU_BRAMP_CUSTOM", "CPU_vs_", "CPU_")   # (CPU_: the custom bot playing an unchanged preset is CPU_<preset>, CPU_Turtle; any CPU_ folder still shows its other player's name)   # the bot's account names start with one of these (Ranmaru_p88_CPU; CPU_BRAMP_GM from 2026-12-10; the custom bot logs in as CPU_vs_<player>)


def get(url):
    """The page's text, "" for 404 (no replays were saved that day), an exception for anything else (so nothing is published on a guess)."""
    last = None
    for attempt in range(3):
        try:
            return urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "stats-privacy-check"}), timeout=40).read().decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            if e.code == 404: return ""
            last = e
        except Exception as e:
            last = e
        time.sleep(2 * (attempt + 1))
    raise RuntimeError("cannot read %s: %s" % (url, last))


def listing(url):
    return [h.rstrip("/") for h in re.findall(r'href="([^"?#]+)"', get(url)) if not h.startswith("..") and not h.startswith("/")]


def names_in(folder):
    return folder.split("-vs-")


def public_names_by_day(days, base=BASE):
    """{day: {lowercased opponent name}} from the public archive, for each day wanted (every engine version folder)."""
    BASE = base
    versions = [v for v in listing(BASE) if re.match(r"^v\d+$", v)]
    if not versions: raise RuntimeError("the replay archive lists no engine versions")
    out = {}
    for d in sorted(days):
        y, m, dd = d.split("-"); seen = set()
        for v in versions:
            for f in listing("%s%s/%s/%s/%s/" % (BASE, v, y, m, dd)):
                parts = names_in(f)
                if any(p.startswith(BOT) for p in parts):
                    seen.update(p.lower() for p in parts if not p.startswith(BOT))
        out[d] = seen
    return out


# THE OWNER'S HIDDEN COPY: a game kept off the page is still kept whole for the owner -- its row with the real name and account, and its
# replay -- ENCRYPTED to the owner's public key below, so the public branch and data copy hold nothing readable. The page shows them only
# with ?debug=<the private key> in its address (loader.js decrypts in the browser). Per item: an ephemeral P-256 key, ECDH with the owner's
# key, HKDF-SHA256 (info "ranmaru-hidden-v1") to an AES-256-GCM key. data/<set>/hid.json: {"v": 1, "rows": [<encrypted row>, ...]}, appended;
# data/<set>/hid_<token>.bin: the encrypted gzipped replay, the hidden row's "replay" being "H<token>". No key on this side: nothing to keep secret.
OWNER_X, OWNER_Y = "ngKYJ65dLGUVJQsh44P4qSGliQsQs85jmm5z5UK5i_M", "mFJ7mxOalF92Z6JvTfO9ktVU5IEdHk8WkusT0dGiFKY"


def _seal(data):
    import base64
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.hazmat.primitives.kdf.hkdf import HKDF
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    u = lambda s: int.from_bytes(base64.urlsafe_b64decode(s + "=" * (-len(s) % 4)), "big")
    owner = ec.EllipticCurvePublicNumbers(u(OWNER_X), u(OWNER_Y), ec.SECP256R1()).public_key()
    eph = ec.generate_private_key(ec.SECP256R1())
    key = HKDF(algorithm=hashes.SHA256(), length=32, salt=None, info=b"ranmaru-hidden-v1").derive(eph.exchange(ec.ECDH(), owner))
    iv = os.urandom(12)
    e = eph.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
    b = lambda x: base64.b64encode(x).decode()
    return {"e": b(e), "i": b(iv), "c": b(AESGCM(key).encrypt(iv, data, None))}


def keep_hidden(site, rel, g):
    """The owner's encrypted copy of one game about to be made anonymous (its row as it is, and its replay). Never stops a publish."""
    try:
        import hashlib
        d = os.path.join(site, "data", rel); row = dict(g)
        r = row.get("replay")
        if r and os.path.exists(os.path.join(d, "replay_%s.json.gz" % r)):
            tok = hashlib.sha256(("%s|%s|%s|%s" % (row.get("run"), row.get("at"), row.get("opp"), r)).encode()).hexdigest()[:16]
            with open(os.path.join(d, "replay_%s.json.gz" % r), "rb") as f: blob = _seal(f.read())
            json.dump(blob, open(os.path.join(d, "hid_%s.bin" % tok), "w"), separators=(",", ":"))
            row["replay"] = "H" + tok
        else:
            row.pop("replay", None)
        hp = os.path.join(d, "hid.json")
        h = json.load(open(hp)) if os.path.exists(hp) else {"v": 1, "rows": []}
        h["rows"].append(_seal(json.dumps(row, separators=(",", ":")).encode()))
        json.dump(h, open(hp, "w"), separators=(",", ":"))
        return True
    except Exception as e:
        print("privacy: the hidden copy of one game was not kept (%s)" % type(e).__name__)
        return False


def near(d):
    t = datetime.date.fromisoformat(d)
    return [(t + datetime.timedelta(days=k)).isoformat() for k in (-1, 0, 1)]


# THE SETS, ONE RULE: Ranmaru's games are data/, checked against panelattack.com's public replay folder; the chaos bot's are data/chaos/,
# checked the same way against the chaos server's own folder -- CHAOS_REPLAYS (a repository variable: its address, the same layout as
# panelattack.com's). While that is not set, the chaos server gives no evidence, so every opponent there stays "Name not shared":
# never shown on a guess.
ARCHIVES = {"": BASE, "custom": BASE, "chaos": (os.environ.get("CHAOS_REPLAYS") or "").strip().rstrip("/") + "/" if (os.environ.get("CHAOS_REPLAYS") or "").strip() else None}


def main(site):
    rc = 0
    sets = [""] + sorted(n + "/" for n in os.listdir(os.path.join(site, "data")) if os.path.isfile(os.path.join(site, "data", n, "games.json"))) \
        if os.path.isdir(os.path.join(site, "data")) else [""]
    for rel in sets:
        rc = main_set(site, rel, ARCHIVES.get(rel.rstrip("/"))) or rc
    return rc


def main_set(site, rel, archive):
    path = os.path.join(site, "data", rel, "games.json")
    if not os.path.exists(path): print("privacy%s: no games.json yet" % (" (" + rel.rstrip("/") + ")" if rel else "")); return 0
    games = json.load(open(path))
    todo = [g for g in games if "pv" not in g and not str(g.get("opp", "")).startswith(ANON)]
    if not todo: print("privacy%s: every game is already checked" % (" (" + rel.rstrip("/") + ")" if rel else "")); return 0
    days = {nd for g in todo for nd in near(g["date"])}
    evid = public_names_by_day(days, archive) if archive else {}
    hidden = {}; shown = 0; dropped = []; kept = 0
    # the numbers already given stay; a new player gets the next one. (Real names are never kept, so the same player in a LATER publish gets a new number.)
    nums = [int(m.group(1)) for g in games for m in [re.match(re.escape(ANON) + r" (\d+)$", str(g.get("opp", "")))] if m]
    nxt = max(nums, default=0) + 1; label = {}
    for g in todo:
        name = (g.get("opp") or "").lower()
        # a bot as the opponent (any CPU_ account, ours or not: a custom set queued from the ?bots=true page): always shown, by the owner's
        # choice, on the custom page like any other game.
        if str(g.get("opp") or "").startswith(BOT) or str(g.get("opp") or "").upper().startswith("CPU_"): g["pv"] = 1; shown += 1; continue
        if any(name in evid.get(nd, ()) for nd in near(g["date"])):
            g["pv"] = 1; shown += 1
        else:
            if keep_hidden(site, rel, g): kept += 1
            hidden[g["opp"]] = hidden.get(g["opp"], 0) + 1
            if g["opp"] not in label: label[g["opp"]] = "%s %d" % (ANON, nxt); nxt += 1
            g["opp"] = label[g["opp"]]; g["pv"] = 0; g.pop("pid", None)   # no account id either: it would tie the hidden games to the player
            r = g.pop("replay", None)
            if r: dropped.append("replay_%s.json.gz" % r)
    for n in dropped:
        f = os.path.join(site, "data", rel, n)
        if os.path.exists(f): os.remove(f)
    if dropped:
        with open(os.path.join(site, "..", "site-prune.txt"), "a") as p:
            p.write("".join("data/%s%s\n" % (rel, n) for n in dropped))
    json.dump(games, open(path, "w"), separators=(",", ":"))
    # (only counts are printed: the log of a public repository must not name the players kept off the page)
    print("privacy%s: %d games checked, %d shown with the opponent's name, %d made anonymous (%d players), %d replays dropped, %d kept hidden"
          % ((" (" + rel.rstrip("/") + ")" if rel else ""), len(todo), shown, len(todo) - shown, len(hidden), len(dropped), kept))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1]))
    except Exception as e:
        print("privacy: FAILED (%s); nothing is published" % e, file=sys.stderr)
        sys.exit(2)
