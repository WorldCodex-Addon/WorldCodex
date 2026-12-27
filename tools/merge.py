#!/usr/bin/env python3
"""Merge WorldCodex uploads into the community dataset shipped with the addon.

Inputs can be SavedVariables files (WTF/Account/<name>/SavedVariables/WorldCodex.lua), text files
containing share strings from `/worldcodex export` (one per line), or directories containing either.

    python3 tools/merge.py uploads/ --out Data/Community.lua --json dataset.json

Every upload carries a random installation id (meta.uid) and no character names. The newest
upload per id wins, so re-uploads never double count. A delta upload (v = 2: only what changed after
the installation's upload with revision `base`) is laid over that earlier upload, so keep it.
Contributions that disagree wildly with everyone else's data for the same source are rejected
(binomial z-test against the pooled rate).

With --states DIR the merged state of every installation is kept between runs, so a run reads only the uploads that
are new since the last one. The result is the same as without it (load_states). --corrections FILE takes the names the
website's admins moved to another language (load_corrections).

The JSON output is the interchange format for the website and the Lua output the same dataset as the addon
loads it; both are specified in docs/interface_xxx.md.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import io
import json
import math
import os
import pickle
import re
import shutil
import sys
import tempfile
import time
import zlib
from pathlib import Path
from typing import Any

# --------------------------------------------------------------------------- Lua table parsing


class LuaParseError(ValueError):
    pass


# Comments end where Lua ends them (check_lua relies on it): a line comment also at \r. One that opens with a long
# bracket of another level (--[=[ ... ]=]) is refused, merge.py and the client never write any.
_TOKEN = re.compile(
    r"""
    (?P<ws>\s+|--\[\[.*?\]\]|--(?!\[=*\[)[^\r\n]*)
  | (?P<str>"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')
  | (?P<num>-?0[xX][0-9a-fA-F]+|-?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)
  | (?P<name>[A-Za-z_][A-Za-z0-9_]*)
  | (?P<sym>[{}\[\]=,;])
    """,
    re.VERBOSE | re.DOTALL,
)

_ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "\\": "\\", '"': '"', "'": "'", "\n": "\n", "a": "\a", "b": "\b", "f": "\f", "v": "\v"}


def _unescape(body: str) -> str:
    out, i = [], 0
    while i < len(body):
        c = body[i]
        if c != "\\":
            out.append(c)
            i += 1
            continue
        nxt = body[i + 1] if i + 1 < len(body) else ""
        if nxt.isdigit():
            m = re.match(r"\d{1,3}", body[i + 1 :])
            out.append(chr(int(m.group(0))))
            i += 1 + len(m.group(0))
        else:
            out.append(_ESCAPES.get(nxt, nxt))
            i += 2
    raw = "".join(out)
    try:
        return raw.encode("latin-1").decode("utf-8")
    except (UnicodeEncodeError, UnicodeDecodeError):
        return raw


def _tokens(text: str):
    pos = 0
    while pos < len(text):
        m = _TOKEN.match(text, pos)
        if not m:
            raise LuaParseError(f"unexpected character {text[pos]!r} at {pos}")
        pos = m.end()
        kind = m.lastgroup
        if kind == "ws":
            continue
        yield kind, m.group(kind)
    yield "eof", None


class _Parser:
    def __init__(self, text: str):
        self.toks = list(_tokens(text))
        self.i = 0

    def peek(self):
        return self.toks[self.i]

    def take(self, kind=None, value=None):
        tok = self.toks[self.i]
        if (kind and tok[0] != kind) or (value is not None and tok[1] != value):
            raise LuaParseError(f"expected {value or kind}, got {tok[1]!r}")
        self.i += 1
        return tok

    def value(self):
        kind, val = self.peek()
        if kind == "str":
            self.i += 1
            return _unescape(val[1:-1])
        if kind == "num":
            self.i += 1
            if val.lower().lstrip("-").startswith("0x"):
                return int(val, 16)
            f = float(val)
            return int(f) if f.is_integer() and "." not in val and "e" not in val.lower() else f
        if kind == "name":
            self.i += 1
            if val in ("true", "false"):
                return val == "true"
            if val == "nil":
                return None
            raise LuaParseError(f"unexpected name {val}")
        if kind == "sym" and val == "{":
            return self.table()
        raise LuaParseError(f"unexpected token {val!r}")

    def table(self):
        self.take("sym", "{")
        result: dict[Any, Any] = {}
        index = 1
        while True:
            kind, val = self.peek()
            if kind == "sym" and val == "}":
                self.i += 1
                return result
            if kind == "sym" and val == "[":
                self.i += 1
                key = self.value()
                self.take("sym", "]")
                self.take("sym", "=")
                result[key] = self.value()
            elif kind == "name" and self.toks[self.i + 1] == ("sym", "="):
                self.i += 2
                result[val] = self.value()
            else:
                result[index] = self.value()
                index += 1
            kind, val = self.peek()
            if kind == "sym" and val in (",", ";"):
                self.i += 1

    def assignments(self):
        out = {}
        while self.peek()[0] != "eof":
            _, name = self.take("name")
            self.take("sym", "=")
            out[name] = self.value()
        return out


def parse_saved_variables(text: str) -> dict[str, Any]:
    """Parses `Name = value` assignments as written by WoW into Python values."""
    return _Parser(text).assignments()


def _lua_number_key(key: Any) -> Any:
    """A table key as Lua sees it: 5.0 is 5. None for a bool (Python takes True for 1)."""
    if isinstance(key, bool):
        return None
    if isinstance(key, float) and key.is_integer():
        return int(key)
    return key


# --------------------------------------------------------------------------- share strings

_PREFIX = "WCX1:"
_OLD_PREFIX = "IDB1:"  # share strings from before the rename (ItemsDB)
MAX_UNPACKED = 128 * 1024 * 1024  # bytes a compressed share string may unpack to


def _parse_ser(s: bytes, i: int = 0, depth: int = 0):
    c = s[i : i + 1]
    if c == b"n":
        j = s.index(b";", i + 1)
        num = float(s[i + 1 : j])
        if not math.isfinite(num):
            raise ValueError("number out of range")
        return (int(num) if num.is_integer() else num), j + 1
    if c == b"s":
        j = s.index(b":", i + 1)
        n = int(s[i + 1 : j])
        if n < 0 or j + 1 + n > len(s):
            raise ValueError("bad string length")
        return s[j + 1 : j + 1 + n].decode("utf-8", "replace"), j + 1 + n
    if c == b"T":
        return True, i + 1
    if c == b"F":
        return False, i + 1
    if c == b"{":
        if depth > 12:
            raise ValueError("too deep")
        t: dict[Any, Any] = {}
        i += 1
        while True:
            if s[i : i + 1] == b"}":
                return t, i + 1
            k, i = _parse_ser(s, i, depth + 1)
            if isinstance(k, (bool, dict)):
                raise ValueError("bad table key")
            v, i = _parse_ser(s, i, depth + 1)
            t[k] = v
    raise ValueError(f"unexpected {c!r} at {i}")


def _inflate(raw: bytes) -> bytes:
    """Raw DEFLATE up to MAX_UNPACKED bytes: a few KB can unpack to gigabytes."""
    d = zlib.decompressobj(-15)
    out = d.decompress(raw, MAX_UNPACKED)
    if not d.eof:
        raise ValueError("too large" if len(out) >= MAX_UNPACKED else "incomplete data")
    return out


def decode_share_string(text: str) -> dict[str, Any]:
    text = re.sub(r"\s", "", text)
    if text.startswith(_OLD_PREFIX):
        text = _PREFIX + text[len(_OLD_PREFIX):]
    if not text.startswith(_PREFIX):
        raise ValueError("not a WorldCodex share string")
    mode, data = text[len(_PREFIX) : len(_PREFIX) + 1], text[len(_PREFIX) + 2 :]
    raw = base64.b64decode(data)
    if mode == "Z":
        raw = _inflate(raw)
    elif mode != "R":
        raise ValueError("unknown mode")
    value, end = _parse_ser(raw)
    if end != len(raw):
        raise ValueError("trailing data")
    return value


# --------------------------------------------------------------------------- snapshots


def _base(rec: dict) -> int:
    """Same as Store.Base: looted-or-empty corpses for mobs, attempts otherwise."""
    if rec.get("kind") == "mob":
        if rec.get("lb") is not None:
            return int(rec["lb"])
        if (rec.get("kills") or 0) > 0:
            return int(rec["kills"])
    return int(rec.get("attempts") or 0)


def _quest_state(items: dict, item_id) -> str | None:
    """Same as Store.QuestState: "gated" (drops only with its quest), "free" or None."""
    it = items.get(item_id)
    if not isinstance(it, dict):
        return None
    if (it.get("qx") or 0) >= 2:
        return "free"
    return "gated" if it.get("qd") else None


def _shared_loot(rec: dict, n: int, items: dict) -> tuple[dict, dict]:
    """Same as Store.SharedLoot: loot, and the attempts of quest items (only while the quest was active)."""
    loot, bases = {}, {}
    counted = {_lua_number_key(i): b for i, b in (rec.get("qb") or {}).items() if isinstance(b, dict)}
    waiting = _table(rec.get("qp"))  # attempts of items that never dropped, by the objective's name
    is_quest = rec.get("kind") == "quest"
    for item_id, x in (rec.get("loot") or {}).items():
        if not isinstance(x, dict):
            continue
        item_id = _lua_number_key(item_id)
        state = None if is_quest else _quest_state(items, item_id)
        if state == "gated":
            b = counted.get(item_id) or {"n": waiting.get(items[item_id].get("n")) or 0}
            bases[item_id] = b.get("n", 0)
            loot[item_id] = [min(b.get("d", 0), b.get("n", 0)), b.get("q", 0), b.get("h") or {}]
            continue
        if state == "free":
            bases[item_id] = n
        loot[item_id] = [x.get("d", 0), x.get("q", 0), x.get("h") or {}]
    if not is_quest:
        for item_id, b in counted.items():
            if item_id not in loot and _quest_state(items, item_id) == "gated":
                bases[item_id] = b.get("n", 0)
    return loot, bases


_HD_FIELDS = ("mi", "md", "mn", "mx", "q", "c")


def _decode_days(hd: str) -> dict:
    """Prices.DecodeDays in Python: the addon saves an item's daily price rollups as one string
    "day:mi,md,mn,mx,q,c;..." (ah[id].hd; older saved files have ah[id].days tables)."""
    days = {}
    for part in hd[:20000].split(";"):
        day, _, body = part.partition(":")
        if not day.isdigit():
            continue
        d = {}
        for f, v in zip(_HD_FIELDS, body.split(",")):
            try:
                num = float(v)
            except ValueError:
                continue
            d[f] = int(num) if num.is_integer() else num
        if "md" in d:
            d.setdefault("c", 1)
            days[int(day)] = d
    return days


def snapshot_from_saved(db: dict) -> dict:
    """Builds the same compact snapshot the addon shares (Store.Snapshot) from SavedVariables."""
    meta = db.get("meta") or {}
    src = {}
    quest_items = {_lua_number_key(i): e for i, e in (db.get("items") or {}).items()}
    for key, rec in (db.get("sources") or {}).items():
        if not isinstance(rec, dict):
            continue
        n = _base(rec)
        if n <= 0:
            continue
        loot, bases = _shared_loot(rec, n, quest_items)
        src[_lua_number_key(key)] = {
            "nm": rec.get("name"), "lc": rec.get("lc"), "k": rec.get("kind", "other"), "n": n, "m": rec.get("money", 0),
            "l": loot, "qb": bases, "sp": rec.get("spawns") or {}, "zn": rec.get("zn") or {},
            "ch": rec.get("choice") or {}, "rp": rec.get("rep"),
            "cm": [rec.get("mc", 0), rec["ca"], rec.get("mmin"), rec.get("mmax")] if rec.get("ca") else None,
            "lv": [rec["lmin"], rec.get("lmax", rec["lmin"])] if rec.get("lmin") else None,
            "cl": rec.get("cls"), "qg": rec.get("gid"), "qt": rec.get("tid"), "rq": rec.get("req"), "si": rec.get("si"),
            "rg": rec.get("rg"),
        }
    vendors = {}
    currencies = {_lua_number_key(cid): c for cid, c in (db.get("currencies") or {}).items()}
    for npc, v in (db.get("vendors") or {}).items():
        if isinstance(v, dict) and isinstance(v.get("i"), dict):
            cy = {cid: c for e in v["i"].values() if isinstance(e, dict)
                  for cid in (e.get("cu") or {}) if isinstance(c := currencies.get(_lua_number_key(cid)), dict)}
            vendors[_lua_number_key(npc)] = {"nm": v.get("nm"), "lc": v.get("lc"), "sp": v.get("sp") or {}, "i": v["i"],
                                             "cy": cy}
    ah, ahd = {}, {}
    for item_id, r in (db.get("ah") or {}).items():
        if isinstance(r, dict):
            if isinstance(r.get("last"), dict):
                ah[_lua_number_key(item_id)] = r["last"]
            if isinstance(r.get("days"), dict):
                ahd[_lua_number_key(item_id)] = r["days"]
            elif isinstance(r.get("hd"), str):
                ahd[_lua_number_key(item_id)] = _decode_days(r["hd"])
    items = {}
    for item_id, e in (db.get("items") or {}).items():
        if isinstance(e, dict) and e.get("n"):
            items[_lua_number_key(item_id)] = {k: e.get(k) for k in _ITEM_FIELDS + _ITEM_DETAILS + ("lc",)}
    npcs = {}
    for key, r in (db.get("npcs") or {}).items():
        if isinstance(r, dict):
            npcs[_lua_number_key(key)] = {k: r.get(k) for k in ("nm", "lc", "sp", "lv", "cl", "r", "f") + _NPC_FACTS}
    recipes = {}
    for key, r in (db.get("recipes") or {}).items():
        if isinstance(r, dict):
            recipes[_lua_number_key(key)] = {k: r.get(k) for k in ("pf", "mn", "mx", "r", "sid")}
    spells = {}
    for spell_id, r in (db.get("spells") or {}).items():
        if isinstance(r, dict) and r.get("n"):
            spells[_lua_number_key(spell_id)] = {k: r.get(k) for k in ("n", "rk", "ic", "ds", "lc")}
    sets = {}
    for set_id, r in (db.get("sets") or {}).items():
        if isinstance(r, dict):
            sets[_lua_number_key(set_id)] = {k: r.get(k) for k in ("n", "lc", "il", "i", "b")}
    trainers = {}
    for npc, r in (db.get("trainers") or {}).items():
        if isinstance(r, dict) and isinstance(r.get("s"), dict) and r["s"]:
            services = {
                _lua_number_key(k): {f: e.get(f) for f in _TRAINER_SERVICE_FIELDS + ("lc",)}
                for k, e in r["s"].items() if isinstance(e, dict)
            }
            trainers[_lua_number_key(npc)] = {k: r.get(k) for k in ("nm", "lc", "tt", "pf", "cls")} | {"s": services}
    web = db.get("web") if isinstance(db.get("web"), dict) else {}
    web_sections = {
        name: {_lua_number_key(k): {f: r.get(f) for f in ("lc",) + fields}
               for k, r in (web.get(section) or {}).items() if isinstance(r, dict)}
        for section, (name, fields) in _WEB_SECTIONS.items()
    }
    return web_sections | {
        "v": 1, "uid": meta.get("uid"), "rev": meta.get("rev", 0), "t": meta.get("saved", 0),
        "lc": meta.get("locale"), "src": src, "vd": vendors, "rc": recipes, "np": npcs,
        "tr": trainers, "sl": spells, "is": sets, "ah": ah, "ahd": ahd, "it": items, "rl": meta.get("realm"), "fc": meta.get("faction"),
    }


def _num(v, maxv=None):
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) or v < 0:
        return None
    if maxv is not None and v > maxv:
        return None
    return v


_CLASSIFICATIONS = {"elite", "rare", "rareelite", "worldboss"}
# Forever's own dungeons Krol'dok (instance 3039) and City of Dalaran (2959) give addons the map outside
# (Eastern Kingdoms, Alterac Mountains) without a position, so addons before ns.PlayerZone counted that
# map as their zone. The open world always has a position, so a zone count on these maps is the dungeon.
_DUNGEON_MAPS = {1415: -3039, 1416: -2959}
_ITEM_FIELDS = ("n", "ql", "v", "il", "rq", "cl", "sc", "eq", "ic", "sk", "bd")
# item details (Items.lua, docs/interface_xxx.md): numbers voted like the facts above, st/wd voted as a whole,
# fx (effect texts) kept per locale
_ITEM_DETAIL_NUMBERS = (("iv", 40), ("du", 1000), ("set", 1e6), ("un", 100), ("us", 1e7))
_ITEM_DETAILS = tuple(f for f, _ in _ITEM_DETAIL_NUMBERS) + ("st", "wd", "fx")
_EFFECT_TRIGGERS = ("use", "equip", "proc", "learn")
_PRICE_FIELDS = ("mi", "md", "mn", "mx", "q")
# more than any real upload holds
MAX_SOURCES, MAX_LOOT, MAX_MAPS = 100000, 5000, 200
CLOCK_TOLERANCE = 86400  # seconds an upload's price times may lie in the future (wrong clocks, time zones)


def _table(v) -> dict:
    """v when it is a table, else an empty one (uploads are untrusted: any field can be anything)."""
    return v if isinstance(v, dict) else {}


def _one_of(v, allowed):
    """v when it is one of the allowed strings, else None (v can be a table, which has no hash)."""
    return v if isinstance(v, str) and v in allowed else None


def _arr(v) -> list | None:
    """Lua arrays arrive as lists (SavedVariables) or {1: .., 2: ..} dicts (share strings)."""
    if isinstance(v, list):
        return v
    if isinstance(v, dict):
        return [v.get(i) for i in range(1, len(v) + 1)]
    return None


def _npc_key(v):
    v = _lua_number_key(v)
    if isinstance(v, int) and not isinstance(v, bool) and 0 < v < 10**8:
        return v
    if isinstance(v, str) and re.fullmatch(r"go:\d{1,9}", v):
        return v
    return None


def _item_counts(t, limit: int, max_count: float) -> dict | None:
    if not isinstance(t, dict):
        return None
    out = {}
    for item_id, n in list(t.items())[:limit]:
        item_id = _lua_number_key(item_id)
        if isinstance(item_id, int) and item_id > 0 and _num(n, max_count) and n >= 1:
            out[item_id] = n
    return out or None


def _cells(cells, limit: int) -> dict:
    out = {}
    if isinstance(cells, dict):
        for c, cnt in list(cells.items())[:limit]:
            c = _lua_number_key(c)
            if _num(c, 9999) is not None and _num(cnt, 1e7):
                out[c] = int(cnt)
    return out


def _clean_offer(e: dict) -> dict:
    """One vendor offer (Store CleanVendors): price, stack, limited stock, item costs x, currency costs cu."""
    entry = {"p": e["p"], "st": _num(e.get("st"), 1000) or 1}
    if e.get("lim") is True:
        entry["lim"] = True
    for field, max_count in (("x", 1e6), ("cu", 1e7)):
        costs = _item_counts(e.get(field), 5, max_count)
        if costs:
            entry[field] = costs
    return entry


def _clean_vendors(vd) -> dict:
    out = {}
    if not isinstance(vd, dict):
        return out
    for npc, v in list(vd.items())[:5000]:
        npc = _lua_number_key(npc)
        if not (isinstance(npc, int) and npc > 0) or not isinstance(v, dict) or not isinstance(v.get("i"), dict):
            continue
        items = {}
        for item_id, e in list(v["i"].items())[:300]:
            item_id = _lua_number_key(item_id)
            if isinstance(item_id, int) and isinstance(e, dict) and _num(e.get("p"), 1e9) is not None:
                items[item_id] = _clean_offer(e)
        spawns = {}
        for m, cells in list(_table(v.get("sp")).items())[:MAX_MAPS]:
            m = _lua_number_key(m)
            if isinstance(m, int):
                spawns[m] = _cells(cells, 16)
        name = v.get("nm")
        out[npc] = {"nm": name.replace("|", "")[:80] if isinstance(name, str) else None, "sp": spawns, "i": items}
        currencies = _clean_currencies(v.get("cy"))
        if currencies:
            out[npc]["cy"] = currencies
    return out


def _clean_currencies(cy) -> dict:
    """Names and icons of the currencies a vendor's offers cost (the addon's db.currencies): {id: {n, ic, lc}}."""
    out = {}
    for cid, c in list(cy.items())[:20] if isinstance(cy, dict) else []:
        cid = _lua_number_key(cid)
        if not (isinstance(cid, int) and not isinstance(cid, bool) and 0 < cid < 10**7) or not isinstance(c, dict):
            continue
        if not isinstance(c.get("n"), str) or not c["n"].strip():
            continue
        entry = {"n": c["n"].replace("|", "")[:80]}
        icon = _lua_number_key(c.get("ic"))
        if isinstance(icon, int) and not isinstance(icon, bool) and 1 <= icon <= 10**9:
            entry["ic"] = icon
        if _locale(c.get("lc")):
            entry["lc"] = c["lc"]
        out[cid] = entry
    return out


_REACTIONS = {"hostile", "neutral", "friendly"}
_ROLES = {"gossip", "vendor", "quest", "trainer", "taxi", "banker"}
# creature facts of an NPC record (the addon's Npcs.lua): type, family, abilities, objective kills, rare sightings
_NPC_FACTS = ("ct", "cf", "ab", "ko", "ls", "rz")


def _counts(t, limit: int, max_key: float, signed: bool = False) -> dict | None:
    """{id: count}: ids 1..max_key (also negative with `signed`: instance map ids), counts 1..1e7."""
    if not isinstance(t, dict):
        return None
    out = {}
    for k, n in list(t.items())[:limit]:
        k = _lua_number_key(k)
        if isinstance(k, int) and not isinstance(k, bool) and k != 0 and abs(k) <= max_key and (signed or k > 0) \
                and _int(n, 1e7):
            out[k] = int(n)
    return out or None


def _clean_npc_facts(r: dict) -> dict:
    ko = {}
    raw = r.get("ko") if isinstance(r.get("ko"), dict) else {}
    for quest_id, per in list(raw.items())[:20]:
        quest_id = _int(_lua_number_key(quest_id), 1e8)
        c = _counts(per, 10, 10)
        if quest_id and c:
            ko[quest_id] = c
    return {
        "ct": _int(r.get("ct"), 1000), "cf": _int(r.get("cf"), 10000), "ab": _counts(r.get("ab"), 40, 1e8),
        "ko": ko or None, "ls": _int(r.get("ls"), 4e9), "rz": _counts(r.get("rz"), 8, 1e7, signed=True),
    }


def _clean_reputation(rg) -> dict | None:
    """Reputation changes of a source: {factionId: [n, sum]}, n 1..1e7, |sum| <= 1e9."""
    if not isinstance(rg, dict):
        return None
    out = {}
    for fid, e in list(rg.items())[:20]:
        fid = _int(_lua_number_key(fid), 1e6)
        vals = _list(e)
        n = _int(vals[0], 1e7) if len(vals) >= 2 else None
        v = vals[1] if len(vals) >= 2 else None
        if fid and n and isinstance(v, (int, float)) and not isinstance(v, bool) and float(v).is_integer() \
                and abs(v) <= 1e9:
            out[fid] = [n, int(v)]
    return out or None


def _clean_npcs(np) -> dict:
    out = {}
    if not isinstance(np, dict):
        return out
    for key, r in list(np.items())[:20000]:
        key = _npc_key(key)
        if key is None or not isinstance(r, dict):
            continue
        roles = sorted(k for k, v in _table(r.get("f")).items() if k in _ROLES and v is True)
        # locations come from interactions only (the addon's Npcs.lua); records without a role
        # are sightings, whose locations older addon versions stored and are dropped here
        spawns = {}
        for m, cells in list(_table(r.get("sp")).items())[:8] if roles else []:
            m = _lua_number_key(m)
            if isinstance(m, int):
                spawns[m] = _cells(cells, 24)
        lv = _arr(r.get("lv"))
        level = None
        if lv and len(lv) >= 2:
            a, b = _num(lv[0], 100), _num(lv[1], 100)
            if a and b and 1 <= a <= b:
                level = [int(a), int(b)]
        name = r.get("nm")
        out[key] = {
            "nm": name.replace("|", "")[:80] if isinstance(name, str) else None,
            "sp": spawns, "lv": level,
            "cl": _one_of(r.get("cl"), _CLASSIFICATIONS),
            "r": _one_of(r.get("r"), _REACTIONS),
            "f": roles,
        } | {f: v for f, v in _clean_npc_facts(r).items() if v is not None}
    return out


def _clean_prices(ah, future: list) -> dict:
    """Latest scan per item: {t, mi, md, mn, mx, q}. Scans from the future are dropped: one wrong clock would
    move the window of the shipped prices (_lua_prices) past everybody else's. The times from which on they would
    be accepted are added to `future` (load_states)."""
    out = {}
    latest = time.time() + CLOCK_TOLERANCE
    if not isinstance(ah, dict):
        return out
    for item_id, a in list(ah.items())[:50000]:
        item_id = _lua_number_key(item_id)
        if not isinstance(item_id, int) or not isinstance(a, dict):
            continue
        t, md = _num(a.get("t"), latest), _num(a.get("md"), 1e12)
        if t is None and (late := _num(a.get("t"))) and late > latest:
            future.append(late - CLOCK_TOLERANCE)
        if t and md and md >= 1:
            e = {"t": int(t)}
            for f in _PRICE_FIELDS:
                v = _num(a.get(f), 1e12)
                if v is not None:
                    e[f] = int(v)
            out[item_id] = e
    return out


def _clean_history(ahd, future: list) -> dict:
    """Daily rollups per item: {day: {mi, md, mn, mx, q, c}}, day = unix time // 86400. An item's days arrive as
    a table (SavedVariables, the desktop app) or as the addon's saved string "day:mi,md,mn,mx,q,c;..." (share
    strings: the addon sends its saved `hd` cut to the shared days, Store.Snapshot opts.ahHistory). Days in the
    future are dropped, as in _clean_prices."""
    out = {}
    latest = int(time.time() + CLOCK_TOLERANCE) // 86400
    if not isinstance(ahd, dict):
        return out
    for item_id, days in list(ahd.items())[:50000]:
        item_id = _lua_number_key(item_id)
        if isinstance(days, str):
            days = _decode_days(days)
        if not isinstance(item_id, int) or not isinstance(days, dict):
            continue
        clean = {}
        for day, d in list(days.items())[:90]:
            day = _lua_number_key(day)
            if isinstance(day, int) and day > latest:
                future.append(day * 86400 - CLOCK_TOLERANCE)
            if isinstance(day, int) and 10000 < day <= latest and isinstance(d, dict) and (_num(d.get("md"), 1e12) or 0) >= 1:
                e = {f: int(d[f]) for f in _PRICE_FIELDS if _num(d.get(f), 1e12) is not None}
                e["c"] = max(1, int(_num(d.get("c"), 1e6) or 1))
                clean[day] = e
        if clean:
            out[item_id] = clean
    return out


def _clean_item_details(e: dict) -> dict:
    """Same as CleanItemDetails in Store.lua."""
    out: dict = {}
    for f, cap in _ITEM_DETAIL_NUMBERS:
        v = _num(e.get(f), cap)
        if v is not None:
            out[f] = int(v)
    st = e.get("st")
    if isinstance(st, dict):
        clean = {}
        for k, v in list(st.items())[:40]:
            if (isinstance(k, str) and len(k) <= 48 and re.fullmatch(r"[A-Z0-9_]+", k)
                    and isinstance(v, (int, float)) and not isinstance(v, bool) and v == v and abs(v) < 1e6):
                clean[k] = int(v) if float(v).is_integer() else round(float(v), 1)
        if clean:
            out["st"] = clean
    wd = _arr(e.get("wd"))
    if wd and len(wd) >= 2:
        lo, hi = _num(wd[0], 1e5), _num(wd[1], 1e5)
        speed = _num(wd[2], 10000) if len(wd) > 2 else None
        if lo is not None and hi is not None and hi >= lo:
            out["wd"] = [int(lo), int(hi)] + ([int(speed)] if speed is not None else [])
    fx = _arr(e.get("fx"))
    if fx:
        clean_fx = []
        for x in fx[:8]:
            x = _arr(x)
            if x and len(x) >= 2 and _one_of(x[0], _EFFECT_TRIGGERS) and isinstance(x[1], str) and x[1].strip():
                clean_fx.append([x[0], x[1].replace("|", "")[:250]])
        if clean_fx:
            out["fx"] = clean_fx
    return out


def _clean_items(it) -> dict:
    out = {}
    if not isinstance(it, dict):
        return out
    for item_id, e in list(it.items())[:50000]:
        item_id = _lua_number_key(item_id)
        if not isinstance(item_id, int) or item_id <= 0 or not isinstance(e, dict) or not isinstance(e.get("n"), str):
            continue
        entry = {"n": e["n"].replace("|", "")[:80]}
        for f, cap in (("ql", 10), ("v", 1e9), ("il", 1000), ("rq", 100), ("cl", 100), ("sc", 100), ("sk", 10000), ("bd", 10)):
            v = _num(e.get(f), cap)
            if v is not None:
                entry[f] = int(v)
        if isinstance(e.get("eq"), str) and re.fullmatch(r"INVTYPE_[A-Z_]+", e["eq"]):
            entry["eq"] = e["eq"]
        icon = e.get("ic")
        if (isinstance(icon, int) and not isinstance(icon, bool) and icon > 0) or (isinstance(icon, str) and len(icon) <= 120):
            entry["ic"] = icon
        entry.update(_clean_item_details(e))
        out[item_id] = entry
    return out


def _clean_recipes(rc) -> dict:
    out = {}
    if not isinstance(rc, dict):
        return out
    for key, r in list(rc.items())[:5000]:
        key = _lua_number_key(key)
        ok_key = (isinstance(key, int) and key > 0) or (isinstance(key, str) and re.fullmatch(r"enchant:\d{1,9}", key))
        if not ok_key or not isinstance(r, dict):
            continue
        reagents = _item_counts(r.get("r"), 12, 1000)
        pf = r.get("pf")
        if not reagents or not isinstance(pf, str) or not re.fullmatch(r"\w{1,24}", pf):
            continue
        mn = _num(r.get("mn"), 100) or 1
        mx = _num(r.get("mx"), 100) or 1
        out[key] = {"pf": pf, "mn": mn, "mx": max(mn, mx), "r": reagents}
        sid = _lua_number_key(r.get("sid"))
        if isinstance(sid, int) and not isinstance(sid, bool) and 1 <= sid <= 10**8:
            out[key]["sid"] = sid
    return out


def _clean_spells(sl) -> dict:
    """Spells in the uploader's language (the addon's Spells.lua, Store CleanSpells)."""
    out = {}
    if not isinstance(sl, dict):
        return out
    for spell_id, r in list(sl.items())[:20000]:
        spell_id = _lua_number_key(spell_id)
        if not (isinstance(spell_id, int) and not isinstance(spell_id, bool) and 0 < spell_id < 10**8):
            continue
        if not isinstance(r, dict) or not isinstance(r.get("n"), str) or not r["n"]:
            continue
        entry = {"n": r["n"].replace("|", "")[:80]}
        if isinstance(r.get("rk"), str) and r["rk"]:
            entry["rk"] = r["rk"].replace("|", "")[:80]
        icon = _lua_number_key(r.get("ic"))
        if isinstance(icon, int) and not isinstance(icon, bool) and 1 <= icon <= 10**9:
            entry["ic"] = icon
        if isinstance(r.get("ds"), str) and r["ds"]:
            entry["ds"] = r["ds"][:1000].replace("|", "")
        out[spell_id] = entry
    return out


def _int(v, maxv) -> int | None:
    v = _num(v, maxv)
    return int(v) if v is not None and v >= 1 and float(v).is_integer() else None


def _clean_sets(sets) -> dict:
    """Item sets in the uploader's language (the addon's Sets.lua, Store CleanSets): name, item level, the
    pieces the loot journal lists, bonuses [{p: pieces, tx: text, s: spell id}] in the tooltip's order."""
    out = {}
    if not isinstance(sets, dict):
        return out
    for set_id, r in list(sets.items())[:5000]:
        set_id = _lua_number_key(set_id)
        if not (isinstance(set_id, int) and not isinstance(set_id, bool) and 0 < set_id < 10**6) or not isinstance(r, dict):
            continue
        entry: dict = {}
        if isinstance(r.get("n"), str) and r["n"]:
            entry["n"] = r["n"].replace("|", "")[:80]
        il = _int(r.get("il"), 1000)
        if il:
            entry["il"] = il
        pieces = [i for i in (_int(x, 10**8) for x in (_arr(r.get("i")) or [])[:40]) if i]
        if pieces:
            entry["i"] = pieces
        bonuses = []
        for x in (_arr(r.get("b")) or [])[:10]:
            if not isinstance(x, dict):
                continue
            b = {k: v for k, v in (("p", _int(x.get("p"), 50)), ("s", _int(x.get("s"), 10**8))) if v}
            if isinstance(x.get("tx"), str) and x["tx"].strip():
                b["tx"] = x["tx"].replace("|", "")[:250]
            if b:
                bonuses.append(b)
        if bonuses:
            entry["b"] = bonuses
        if entry:
            out[set_id] = entry
    return out


_TRAINER_KINDS = {"class", "profession", "pet", "general"}
_TRAINER_SERVICE_FIELDS = ("c", "lv", "sk", "it", "nm")


def _clean_trainers(tr) -> dict:
    """What trainers teach (the addon's Trainers.lua, Store CleanTrainers): services keyed by spell id,
    or "n:<name>" when the client gave no spell id."""
    out = {}
    if not isinstance(tr, dict):
        return out
    for npc, r in list(tr.items())[:5000]:
        npc = _lua_number_key(npc)
        if not (isinstance(npc, int) and not isinstance(npc, bool) and 0 < npc < 10**8):
            continue
        if not isinstance(r, dict) or not isinstance(r.get("s"), dict):
            continue
        services = {}
        for key, e in list(r["s"].items())[:400]:
            key = _lua_number_key(key)
            if isinstance(key, int) and not isinstance(key, bool) and 0 < key < 10**8:
                named = False
            elif isinstance(key, str) and len(key) <= 80 and key.startswith("n:") and len(key) > 2:
                key, named = key.replace("|", ""), True
            else:
                continue
            if not isinstance(e, dict):
                continue
            entry = {}
            for f, maxv in (("c", 1e9), ("lv", 100), ("sk", 1000)):
                v = _num(e.get(f), maxv)
                if v is not None:
                    entry[f] = int(v)
            item = _lua_number_key(e.get("it"))
            if isinstance(item, int) and not isinstance(item, bool) and 1 <= item <= 10**8:
                entry["it"] = item
            name = e.get("nm")
            if named and isinstance(name, str) and name:
                entry["nm"] = name.replace("|", "")[:80]
                # language of the service name when it is not the upload's (saved before a language switch)
                if _locale(e.get("lc")):
                    entry["lc"] = e["lc"]
            services[key] = entry
        if not services:
            continue
        kind = _one_of(r.get("tt"), _TRAINER_KINDS) or "general"
        pf, cls = r.get("pf"), r.get("cls")
        name = r.get("nm")
        out[npc] = {
            "nm": name.replace("|", "")[:80] if isinstance(name, str) else None,
            "tt": kind,
            "pf": pf if kind == "profession" and isinstance(pf, str) and re.fullmatch(r"[A-Za-z0-9]{1,24}", pf) else None,
            "cls": cls if kind == "class" and isinstance(cls, str) and re.fullmatch(r"[A-Z]{1,20}", cls) else None,
            "s": services,
        }
    return out


# Website-only data (the addon's Web.lua, db.web): saved section -> (snapshot section, fields)
_WEB_SECTIONS = {"q": ("wq", ("nm", "hd", "tx", "ob", "km", "xp", "lg")), "m": ("wm", ("ct", "cf", "ab")), "i": ("wi", ("ur", "sx", "sn"))}
_WEB_TEXTS = {"wq": ("nm", "hd", "tx", "ob"), "wm": (), "wi": ("ur", "sn")}  # fields in the record's language (lc)
_WEB_COUNTS = {"wq": ("km",), "wm": ("ab",), "wi": ("sx",)}  # counts that only grow
_WEB_FACTS = {"wq": ("lg",), "wm": (), "wi": ()}  # fact tables laid over the earlier ones key by key
_QUEST_TEXTS = ("d", "o", "p", "c")  # description, objective, progress, completion
_WEB_MAX_TEXT, _WEB_MAX_LINE, _WEB_MAX_NAME = 2000, 250, 80


def _text(v, max_len: int) -> str | None:
    return v[:max_len].replace("|", "") if isinstance(v, str) and v else None


def _list(v) -> list:
    """A Lua array as decoded (list, or dict with keys 1..n) as a list; stops at the first gap."""
    if isinstance(v, list):
        return v
    if not isinstance(v, dict):
        return []
    out = []
    while (len(out) + 1) in v or str(len(out) + 1) in v:
        out.append(v.get(len(out) + 1, v.get(str(len(out) + 1))))
    return out


def _id_counts(t, limit: int, max_count: float) -> dict | None:
    """{id: n} with ids 1..1e8 and counts 1..max_count (Web.lua IdCounts)."""
    if not isinstance(t, dict):
        return None
    out = {}
    for k, n in list(t.items())[:limit]:
        k = _lua_number_key(k)
        if _int(k, 1e8) and _int(n, max_count):
            out[int(k)] = int(n)
    return out or None


def _web_spots(t) -> dict | None:
    """{mapId: {cell: n}}, at most 4 maps and 4 cells each (Web.lua Spots)."""
    if not isinstance(t, dict):
        return None
    out = {}
    for m, cells in list(t.items())[:4]:
        m = _lua_number_key(m)
        if _int(m, 1e7) and isinstance(cells, dict) and (c := _cells(dict(list(cells.items())[:4]), 4)):
            out[int(m)] = c
    return out or None


def _clean_quest_facts(lg) -> dict | None:
    """wq lg: what the quest log, the accept and the hand-in window tell before a turn-in (Web.lua CleanFacts)."""
    if not isinstance(lg, dict):
        return None
    xp = _list(lg.get("xp"))
    rs = []
    for v in _list(lg.get("rs"))[:10]:
        if not _int(v, 1e8):
            break
        rs.append(int(v))
    out = {f: _int(lg.get(f), mx) for f, mx in (("lv", 100), ("dl", 100), ("sg", 40), ("fq", 10), ("tg", 1e6),
                                                ("ty", 1e6), ("ta", 1e6), ("rm", 1e10), ("mo", 1e10), ("si", 1e8))}
    out.update({
        "el": 1 if lg.get("el") == 1 else None,
        "xp": [int(xp[0]), _int(xp[1], 100) if len(xp) > 1 else None] if xp and _int(xp[0], 1e7) else None,
        "rw": _id_counts(lg.get("rw"), 10, 1e4), "ch": _id_counts(lg.get("ch"), 10, 1e4),
        "cu": _id_counts(lg.get("cu"), 10, 1e7), "rs": rs or None,
        "qg": _npc_key(lg.get("qg")), "qt": _npc_key(lg.get("qt")),
        "rq": _id_counts(lg.get("rq"), 20, 1000), "sp": _web_spots(lg.get("sp")),
    })
    return {f: v for f, v in out.items() if v is not None} or None


def _clean_web_quest(e: dict) -> dict:
    tx = {f: t for f in _QUEST_TEXTS if (t := _text((e.get("tx") or {}).get(f) if isinstance(e.get("tx"), dict) else None, _WEB_MAX_TEXT))}
    ob = []
    for o in _list(e.get("ob"))[:10]:
        if not isinstance(o, dict):
            break
        t = o.get("t")
        ob.append({"t": t[:20] if isinstance(t, str) and t.isalpha() else None, "n": _int(o.get("n"), 1e7),
                   "tx": _text(o.get("tx"), _WEB_MAX_LINE)})
    km = {}
    raw = e.get("km") if isinstance(e.get("km"), dict) else {}
    for i in range(1, 11):
        c = _counts(raw.get(i, raw.get(str(i))), 20, 1e8, signed=True)
        if c:
            km[i] = c
    xp = _list(e.get("xp"))
    xp = [int(xp[0]), _int(xp[1], 100) if len(xp) > 1 else None] if xp and _int(xp[0], 1e7) else None
    return {"nm": _text(e.get("nm"), _WEB_MAX_NAME), "hd": _text(e.get("hd"), _WEB_MAX_NAME), "tx": tx or None,
            "ob": ob or None, "km": km or None, "xp": xp, "lg": _clean_quest_facts(e.get("lg"))}


def _clean_web_mob(e: dict) -> dict:
    return {"ct": _int(e.get("ct"), 1000), "cf": _int(e.get("cf"), 10000), "ab": _counts(e.get("ab"), 40, 1e8, signed=True)}


def _clean_web_item(e: dict) -> dict:
    ur = []
    for line in _list(e.get("ur"))[:8]:
        line = _text(line, _WEB_MAX_LINE)
        if not line:
            break
        ur.append(line)
    sn = {}
    for k, v in (e.get("sn") or {}).items() if isinstance(e.get("sn"), dict) else []:
        k, v = _lua_number_key(k), _text(v, _WEB_MAX_NAME)
        if isinstance(k, int) and not isinstance(k, bool) and k != 0 and abs(k) <= 1e6 and v:
            sn[k] = v
    return {"ur": ur or None, "sx": _counts(e.get("sx"), 40, 1e6, signed=True), "sn": sn or None}


_WEB_CLEAN = {"wq": _clean_web_quest, "wm": _clean_web_mob, "wi": _clean_web_item}


def _clean_web(snap: dict, default_lc: str | None) -> dict:
    """The website-only sections wq, wm, wi (Web.Validate in the addon). Every record gets "lc", the
    language of its texts: its own, else the upload's."""
    out = {}
    for name, clean in _WEB_CLEAN.items():
        section = {}
        raw = snap.get(name)
        for key, e in list(raw.items())[:50000] if isinstance(raw, dict) else []:
            key = _lua_number_key(key)
            if not (isinstance(key, int) and not isinstance(key, bool) and 0 < key < 10**8 and isinstance(e, dict)):
                continue
            r = {f: v for f, v in clean(e).items() if v is not None}
            if r:
                r["lc"] = _locale(e.get("lc")) or default_lc
                section[key] = r
        out[name] = section
    return out


def _clean_quest_bases(x: dict, n: float) -> dict:
    """Attempts of quest items (0 is valid: known to drop, never tried with the quest)."""
    bases = {}
    for item_id, qn in list(x["qb"].items())[:500] if isinstance(x.get("qb"), dict) else []:
        item_id = _lua_number_key(item_id)
        if isinstance(item_id, int) and not isinstance(item_id, bool) and item_id > 0 and _num(qn, n) is not None:
            bases[item_id] = int(qn)
    return bases


def _clean_loot(x: dict, n: float, bases: dict) -> dict:
    """{itemId: [drops, quantity, {stack size: count}]}, never more drops than attempts."""
    loot = {}
    for item_id, e in list(_table(x.get("l")).items())[:MAX_LOOT]:
        item_id = _lua_number_key(item_id)
        if not isinstance(item_id, int) or not isinstance(e, (dict, list)):
            continue
        vals = [e.get(1), e.get(2), e.get(3)] if isinstance(e, dict) else list(e) + [None]
        if len(vals) < 3:
            continue
        d, q = _num(vals[0]), _num(vals[1], 1e12)
        if d is not None and q is not None and d <= bases.get(item_id, n):
            hist = {}
            if isinstance(vals[2], dict):
                for size, cnt in list(vals[2].items())[:50]:
                    size = _lua_number_key(size)
                    if isinstance(size, int) and 1 <= size <= 10000 and _num(cnt, 1e7):
                        hist[size] = int(cnt)
                if sum(hist.values()) > d:
                    hist = {}
            loot[item_id] = [int(d), int(q), hist]
    return loot


def _clean_spawns(x: dict) -> dict:
    """{mapId: {cell: count}}."""
    spawns = {}
    for m, cells in list(_table(x.get("sp")).items())[:MAX_MAPS]:
        m = _lua_number_key(m)
        if isinstance(m, int) and isinstance(cells, dict):
            spawns[m] = {
                _lua_number_key(c): int(cnt) for c, cnt in cells.items()
                if _num(_lua_number_key(c), 9999) is not None and _num(cnt, 1e7)
            }
    return spawns


def _clean_zones(x: dict) -> dict:
    """Zones without a position (instances): {mapId: count}."""
    zones = {}
    for m, cnt in list((x.get("zn") or {}).items())[:16] if isinstance(x.get("zn"), dict) else []:
        m = _lua_number_key(m)
        # map ids, or negative instance ids (instances give addons no map id)
        if isinstance(m, int) and not isinstance(m, bool) and m != 0 and -10**7 < m < 10**7 and _num(cnt, 1e7) and cnt >= 1:
            m = _DUNGEON_MAPS.get(m, m)
            zones[m] = zones.get(m, 0) + int(cnt)
    return zones


def _clean_coin(cm) -> list | None:
    """[coin drops, looted attempts, min, max]."""
    if isinstance(cm, dict):
        cm = [cm.get(i) for i in range(1, 5)]
    coin = None
    if isinstance(cm, list) and len(cm) >= 2:
        mc, ca = _num(cm[0], 1e7), _num(cm[1], 1e7)
        if mc is not None and ca and mc <= ca:
            lo = _num(cm[2], 1e9) if len(cm) > 2 else None
            hi = _num(cm[3], 1e9) if len(cm) > 3 else None
            coin = [int(mc), int(ca), lo, hi]
    return coin


def _clean_level(v) -> list | None:
    """[lowest, highest] level."""
    lv = _arr(v)
    level = None
    if lv and len(lv) >= 2:
        a, b = _num(lv[0], 100), _num(lv[1], 100)
        if a and b and 1 <= a <= b:
            level = [int(a), int(b)]
    return level


def _clean_source(x: dict) -> dict | None:
    """One source record of an upload, None without attempts."""
    n = _num(x.get("n"), 1e7)
    if not n:
        return None
    bases = _clean_quest_bases(x, n)
    loot = _clean_loot(x, n, bases)
    name = x.get("nm")
    choices = {
        _lua_number_key(i) for i, v in _table(x.get("ch")).items()
        if v is True and _lua_number_key(i) in loot
    }
    repeat = _one_of(x.get("rp"), ("daily", "weekly"))
    si = _lua_number_key(x.get("si"))
    return {
        "lv": _clean_level(x.get("lv")),
        "cl": _one_of(x.get("cl"), _CLASSIFICATIONS),
        "qg": _npc_key(x.get("qg")), "qt": _npc_key(x.get("qt")),
        "rq": _item_counts(x.get("rq"), 20, 1000),
        "si": si if isinstance(si, int) and not isinstance(si, bool) and si > 0 else None,
        "ch": choices, "rp": repeat, "cm": _clean_coin(x.get("cm")), "rg": _clean_reputation(x.get("rg")),
        "nm": name.replace("|", "")[:80] if isinstance(name, str) else None,
        "k": _text(x.get("k"), 80) or "other",
        "n": int(n), "m": _num(x.get("m"), 1e12) or 0, "l": loot, "qb": bases, "sp": _clean_spawns(x), "zn": _clean_zones(x),
    }


def validate(snap: dict) -> dict | None:
    if not isinstance(snap, dict) or not isinstance(snap.get("src"), dict):
        return None
    # v = 2: a delta holding only the records changed after revision `base` (Store.Snapshot opts.since)
    version = None if isinstance(snap.get("v"), bool) else snap.get("v")
    base = _int(snap.get("base"), 1e12) if version == 2 else None
    if version != 1 and not base:
        return None
    uid = snap.get("uid")
    if not isinstance(uid, str) or not re.fullmatch(r"[0-9a-zA-Z]{4,40}", uid):
        return None
    out = {"uid": uid, "rev": int(_num(snap.get("rev"), 1e12) or 0), "base": base, "src": {}}
    for key, x in list(snap["src"].items())[:MAX_SOURCES]:
        if not isinstance(x, dict):
            continue
        key = _lua_number_key(key)
        if not ((isinstance(key, int) and key > 0) or (isinstance(key, str) and len(key) <= 80)):
            continue
        source = _clean_source(x)
        if source:
            out["src"][key] = source
    out["lc"] = _locale(snap.get("lc"))
    out["vd"] = _clean_vendors(snap.get("vd"))
    out["rc"] = _clean_recipes(snap.get("rc"))
    out["np"] = _clean_npcs(snap.get("np"))
    out["tr"] = _clean_trainers(snap.get("tr"))
    out["sl"] = _clean_spells(snap.get("sl"))
    out["is"] = _clean_sets(snap.get("is"))
    future: list = []
    out["ah"] = _clean_prices(snap.get("ah"), future)
    out["ahd"] = _clean_history(snap.get("ahd"), future)
    if future:
        out["until"] = min(future)  # from then on this upload is cleaned differently (load_states)
    out["it"] = _clean_items(snap.get("it"))
    out.update(_clean_web(snap, out["lc"]))
    realm = snap.get("rl")
    out["rl"] = realm if isinstance(realm, str) and 0 < len(realm) <= 40 and "|" not in realm else None
    out["fc"] = _one_of(snap.get("fc"), ("Alliance", "Horde"))
    _stamp_locales(out, snap)
    return out


def _locale(v) -> str | None:
    return v if isinstance(v, str) and re.fullmatch(r"[a-zA-Z]{4}", v) else None


# snapshot section -> the field of its records that holds a name (names are counted per language)
_NAMED = {"src": "nm", "vd": "nm", "np": "nm", "tr": "nm", "it": "n", "sl": "n", "is": "n"}


def _stamp_locales(out: dict, snap: dict) -> None:
    """Every named record gets the language of its name in "lc": its own lc (the addon sends one for
    names saved in another client language than the upload's, Store.Localized) or the upload's. The
    record's own lc is marked "lcx" (trusted; _guess_locales leaves it alone). Records keep their
    language when a later delta of another language is laid over them (_overlay)."""
    default = out.get("lc")
    for field in _NAMED:
        raw = snap.get(field)
        raw = {_lua_number_key(k): r for k, r in raw.items()} if isinstance(raw, dict) else {}
        for key, rec in (out.get(field) or {}).items():
            r = raw.get(key)
            own = _locale(r.get("lc")) if isinstance(r, dict) else None
            rec["lc"] = own or default
            if own:
                rec["lcx"] = True


# texts of those records besides the name, in the same language
_RECORD_TEXTS = {"it": ("fx",), "sl": ("rk", "ds"), "is": ("b",)}

_ENGLISH = ("enUS", "enGB")
_GERMAN_LETTERS = re.compile("[äöüÄÖÜß]")
_TRANSLATED = ("it", "sl", "is")  # sections whose names every client language translates


def _guess_locales(snaps: list[dict]) -> list[str]:
    """Uploads from addon versions without a language per record labelled every name with the client
    language at upload time, so names saved before a language switch arrived under the new language (German names as
    enUS). Each name without a language of its own ("lcx") is checked against the other uploaders
    (one vote per uploader):
    - another uploader has the same name in the same language: kept;
    - others have this name only in another language Y and a different name in this one: relabelled Y;
    - others have it only in Y and nobody else names the record in this language (unclear), and the name
      is labelled English: an item or spell name is relabelled Y (they are always translated). The name of
      an NPC, vendor, trainer or source is often the same in every language ("Hogger"), so it is only
      relabelled when the upload has at least 3 clear cases (it is evidently mixed);
    - nobody else has it, it is labelled English and has German letters (ä, ö, ü, ß): relabelled deDE.
    Names in other languages are only relabelled in clear cases, and names nobody else has stay as they
    are. Changes the records in place; returns notes."""
    votes: dict[tuple, dict] = {}  # (section, key) -> lc -> name -> uploaders
    for s in snaps:
        for field, nf in _NAMED.items():
            for key, r in (s.get(field) or {}).items():
                name, loc = r.get(nf), r.get("lc")
                if name and loc:
                    _count(votes.setdefault((field, key), {}).setdefault(loc, {}), name)
    notes = []
    for s in snaps:
        clear, unclear = [], []
        for field, nf in _NAMED.items():
            for key, r in (s.get(field) or {}).items():
                name, loc = r.get(nf), r.get("lc")
                if not name or not loc or r.get("lcx"):
                    continue
                per = votes.get((field, key), {})
                same = per.get(loc, {})
                if same.get(name, 0) > 1:
                    continue  # someone else has it in this language too
                elsewhere = [lc for lc, c in per.items() if lc != loc and c.get(name)]
                if elsewhere:
                    best = max(elsewhere, key=lambda lc: per[lc][name])
                    if any(n != name for n in same):
                        clear.append((r, best))
                    elif loc in _ENGLISH:
                        unclear.append((r, best, field in _TRANSLATED))
                elif loc in _ENGLISH and _GERMAN_LETTERS.search(name):
                    clear.append((r, "deDE"))
        mixed = len(clear) >= 3
        moved = clear + [(r, best) for r, best, translated in unclear if translated or mixed]
        for r, loc in moved:
            r["lc"] = loc
        if moved:
            notes.append(f"{s['uid']}: {len(moved)} names relabelled to the language other uploaders give them")
    return notes


# the record types of the website's name corrections -> the sections that hold their names
_CORRECTED = {"item": ("it",), "spell": ("sl",), "npc": ("np",), "vendor": ("vd",), "trainer": ("tr",),
              "mob": ("src",), "quest": ("src", "wq"), "profession": ("src",), "container": ("src",)}


def load_corrections(path: Path) -> list[dict]:
    """The names an admin of the website moved to another language: a JSON list of {type, key, from, name, to}, the
    oldest first (type: _CORRECTED). Entries that make no sense are left out."""
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, list):
        raise ValueError(f"{path}: not a list of corrections")
    return [c for c in data if isinstance(c, dict) and isinstance(c.get("type"), str) and c["type"] in _CORRECTED
            and isinstance(c.get("key"), str) and isinstance(c.get("name"), str) and c["name"]
            and _locale(c.get("from")) and _locale(c.get("to")) and c["from"] != c["to"]]


def _correct_locales(snaps: list[dict], corrections: list[dict]) -> None:
    """Gives every record an admin corrected its right language, with the texts it holds in that language. The name
    then is the record's name in that language, whatever other uploaders call it, as on the website. Changes the
    records in place."""
    for c in corrections:
        records = []
        for field in _CORRECTED[c["type"]]:
            key: Any = c["key"].removeprefix("quest:") if field == "wq" else c["key"]
            key = int(key) if re.fullmatch(r"\d{1,15}", key) else key
            nf = _NAMED.get(field, "nm")
            records += [(r, nf) for s in snaps if (r := (s.get(field) or {}).get(key)) and r.get(nf)]
        wrong = [r for r, nf in records if r.get("lc") == c["from"] and r[nf] == c["name"]]
        if not wrong:
            continue
        for r in wrong:
            r["lc"] = c["to"]
        for r, nf in records:
            if r.get("lc") == c["to"]:
                r[nf] = c["name"]


def _snapshot_from_file(text: str) -> dict:
    parsed = parse_saved_variables(text)
    db = parsed.get("WorldCodexDB")
    if not isinstance(db, dict):
        db = parsed.get("ItemsDB")  # name before the rename; an empty WorldCodexDB is a wiped database
    if not isinstance(db, dict):
        raise ValueError("no WorldCodexDB table")
    return snapshot_from_saved(db)


def _input_files(paths: list[Path]) -> list[Path]:
    files: list[Path] = []
    for p in paths:
        if p.is_dir():
            files.extend(sorted(x for x in p.rglob("*") if x.suffix in (".lua", ".txt")))
        else:
            files.append(p)
    return files


def _read_uploads(suffix: str, text: str) -> tuple[list[dict], list[tuple[int, str]]]:
    """The valid snapshots of one file, and (line, reason) per upload that was skipped (line 0 = the whole file)."""
    snaps, problems = [], []

    def add(line: int, read) -> None:
        # uploads are untrusted: whatever one of them breaks, the others are still merged
        try:
            snap = validate(read())
        except Exception as e:
            problems.append((line, str(e) if isinstance(e, ValueError) else f"{type(e).__name__}: {e}"))
            return
        if snap:
            snaps.append(snap)
        else:
            problems.append((line, "invalid data"))

    if suffix == ".lua" and _PREFIX not in text[:200] and _OLD_PREFIX not in text[:200]:
        add(0, lambda: _snapshot_from_file(text))
    else:
        for line_no, line in enumerate(text.splitlines(), 1):
            start = max(line.find(_PREFIX), line.find(_OLD_PREFIX))
            if start >= 0:
                add(line_no, lambda: decode_share_string(line[start:]))
    return snaps, problems


def _problem_lines(f: Path, problems) -> list[str]:
    return [f"{f}:{line}: {reason}" if line else f"{f}: {reason}" for line, reason in problems]


def load_inputs(paths: list[Path]) -> tuple[list[dict], list[str]]:
    """The valid snapshots of all files, and a line per upload that was skipped."""
    snaps, problems = [], []
    for f in _input_files(paths):
        found, skipped = _read_uploads(f.suffix, f.read_text(encoding="utf-8", errors="replace"))
        snaps += found
        problems += _problem_lines(f, skipped)
    return snaps, problems


# --------------------------------------------------------------------------- merging


MIN_SAMPLE = 20  # attempts an upload needs before its rate is compared with the others
MIN_DIFFERENCE = 5  # drops more or fewer than expected: fewer are chance at any rate


def outlier_z(d: float, n: float, rest_d: float, rest_n: float) -> float:
    """How many standard deviations d drops in n attempts are away from the rate of the rest (two samples, pooled
    rate); 0 when the difference is too small to mean anything."""
    p = (d + rest_d) / (n + rest_n)
    if p <= 0 or p >= 1 or abs(d - n * rest_d / rest_n) < MIN_DIFFERENCE:
        return 0.0
    return abs(d / n - rest_d / rest_n) / math.sqrt(p * (1 - p) * (1 / n + 1 / rest_n))


SCHEMA = 2  # dataset format version (docs/interface_xxx.md); the addon reads every schema >= 1


def _vote(counter: dict):
    """Most common value (ties: the first seen)."""
    best, best_n = None, -1
    for value, n in counter.items():
        if n > best_n:
            best, best_n = value, n
    return best


def _preferred_name(per_locale: dict):
    """The default name of a record from its names per language ({locale: {name: weight}}): the English
    one when known, else the most common name of any language."""
    for loc in _ENGLISH:
        if per_locale.get(loc):
            return _vote(per_locale[loc])
    totals: dict = {}
    for counter in per_locale.values():
        for name, n in counter.items():
            totals[name] = totals.get(name, 0) + n
    return _vote(totals)


def _count(counter: dict, value, weight=1):
    if value is not None:
        counter[value] = counter.get(value, 0) + weight


def _lay_history(old: dict, new: dict) -> dict:
    """An installation's daily price rollups after a later upload: the later upload's days replace the same
    days (that day's rollup kept growing), every other earlier day stays."""
    out = {item_id: dict(days) for item_id, days in old.items()}
    for item_id, days in new.items():
        out.setdefault(item_id, {}).update(days)
    return out


def _lay_prices(markets: dict, snap: dict) -> dict:
    """An installation's prices per market, {(rl, fc): {"ah", "ahd"}}, after a later upload. An upload holds the
    prices of one market and changes only that one. Its days are laid over the market's earlier days
    (_lay_history: a share string carries only the last 14, an earlier upload can hold older ones); its latest
    scans replace the market's (full upload, also when it has none) or are merged into them (delta)."""
    key = (snap.get("rl"), snap.get("fc"))
    ah, ahd = snap.get("ah") or {}, snap.get("ahd") or {}
    delta = snap.get("base") is not None
    if None in key or (delta and not ah and not ahd):  # prices of unknown origin are worthless
        return markets
    old = markets.get(key) or {"ah": {}, "ahd": {}}
    return {**markets, key: {"ah": {**old["ah"], **ah} if delta else ah, "ahd": _lay_history(old["ahd"], ahd)}}


def _lay_web(old: dict, new: dict, name: str) -> dict:
    """An installation's website-only records after a later upload. Records the later upload lacks stay:
    the addon drops uploaded website data from its saved file (Web.Drop), so a missing record says
    nothing. A record sent again replaces the earlier one field by field; its counts never shrink
    (after a drop they start again from zero: the larger count per key is kept); texts in another
    language than the earlier record's replace all of its texts."""
    out = dict(old)
    for key, r in new.items():
        prev = old.get(key)
        if not prev:
            out[key] = r
            continue
        merged = dict(prev)
        texts = any(f in r for f in _WEB_TEXTS[name])
        if r.get("lc") != prev.get("lc") and texts:
            for f in _WEB_TEXTS[name]:
                merged.pop(f, None)
        for f, v in r.items():
            if f == "lc" and not texts and any(t in prev for t in _WEB_TEXTS[name]):
                continue  # the texts kept from the earlier record are still in its language
            if f in _WEB_COUNTS[name] and isinstance(prev.get(f), dict):
                merged[f] = _max_counts(prev[f], v)
            elif f in _WEB_FACTS[name] and isinstance(prev.get(f), dict):
                merged[f] = {**prev[f], **v}
            else:
                merged[f] = v
        out[key] = merged
    return out


def _max_counts(a: dict, b: dict) -> dict:
    """Per key the larger count; nested count tables (km: objective -> npc -> count) per inner key."""
    out = dict(a)
    for k, v in b.items():
        w = out.get(k)
        if isinstance(v, dict):
            out[k] = _max_counts(w if isinstance(w, dict) else {}, v)
        else:
            out[k] = max(v, w) if isinstance(w, int) else v
    return out


def _overlay(state: dict, delta: dict) -> dict:
    """A delta's records replace the same records of the state they build on (whole records, not sums:
    each one holds that installation's lifetime totals)."""
    out = dict(state)
    out["rev"], out["base"] = max(state["rev"], delta["rev"]), None
    for field in ("src", "vd", "rc", "np", "tr", "sl", "is", "it"):
        merged = dict(state.get(field) or {})
        merged.update(delta.get(field) or {})
        out[field] = merged
    for field, nf in _NAMED.items():
        for key, r in (delta.get(field) or {}).items():
            old = (state.get(field) or {}).get(key)
            texts = any(r.get(f) is not None and r[f] != old.get(f) for f in _RECORD_TEXTS.get(field, ())) if old else False
            if old and not texts and not r.get("lcx") and old.get("lc") and r.get(nf) == old.get(nf) \
                    and r.get("lc") != old["lc"]:
                # the same name as before a language switch: still the language it was saved in
                out[field][key] = {**r, "lc": old["lc"], **({"lcx": True} if old.get("lcx") else {})}
    out["markets"] = _lay_prices(state["markets"], delta)
    for name in _WEB_CLEAN:
        out[name] = _lay_web(state.get(name) or {}, delta.get(name) or {}, name)
    out["lc"] = delta.get("lc") or state.get("lc")
    return out


def _keep_earlier(state: dict | None, full: dict) -> dict:
    """A full upload replaces the installation's state, but its website-only records are laid over the earlier
    ones (dropped from the saved file after an upload, _lay_web) and its prices change only its own market
    (_lay_prices)."""
    state = state or {"markets": {}}
    out = {field: v for field, v in full.items() if field not in ("ah", "ahd", "rl", "fc")}
    for name in _WEB_CLEAN:
        out[name] = _lay_web(state.get(name) or {}, full.get(name) or {}, name)
    out["markets"] = _lay_prices(state["markets"], full)
    return out


def compose(snaps: list[dict]) -> tuple[dict[str, dict], list[str]]:
    """One snapshot per installation id. A full upload holds the installation's lifetime totals and
    replaces older ones (highest rev wins). A delta (`base` set) holds the records changed after
    revision `base`; it is laid over the newest state of the same id when that state has at least
    revision `base` (any later upload already contains everything from before `base`). A delta whose
    base is missing is skipped and reported. An upload's `ah`/`ahd`/`rl`/`fc` become the state's `markets`:
    prices are kept per market, an upload changes only its own (_lay_prices). Daily prices accumulate over
    every upload of a market, website-only records over every upload (_lay_web)."""
    by_uid: dict[str, list[dict]] = {}
    for s in snaps:
        by_uid.setdefault(s["uid"], []).append(s)
    latest: dict[str, dict] = {}
    notes: list[str] = []
    for uid, uploads in by_uid.items():
        uploads.sort(key=lambda s: _upload_order(s["rev"], s.get("base")))
        state = None
        for s in uploads:
            state, note = _lay_upload(state, s)
            notes += [note] if note else []
        if state is not None:
            latest[uid] = state
    return latest, notes


def _upload_order(rev: int, base: int | None) -> tuple[int, bool]:
    """An installation's uploads by revision; on a tie the full upload first, so a delta of the same revision still
    applies."""
    return rev, base is not None


def _lay_upload(state: dict | None, s: dict) -> tuple[dict | None, str | None]:
    """An installation's state after its next upload, and a note when that upload had to be skipped."""
    s = {field: v for field, v in s.items() if field != "until"}
    if s.get("base") is None:
        return _keep_earlier(state, s), None
    if state is None or state["rev"] < s["base"]:
        return state, f"{s['uid']}: changes after rev {s['base']} skipped, the upload they build on is missing"
    return _overlay(state, s), None


# --------------------------------------------------------------------------- saved states


STATE_INDEX = "index.json"


class _PlainUnpickler(pickle.Unpickler):
    """Saved states are plain dicts, lists, strings and numbers: nothing else is ever loaded."""

    def find_class(self, module, name):
        raise pickle.UnpicklingError(f"unexpected {module}.{name}")


def _pack(value: Any) -> bytes:
    return zlib.compress(pickle.dumps(value, 5), 1)


def _unpack(raw: bytes) -> Any:
    return _PlainUnpickler(io.BytesIO(zlib.decompress(raw))).load()


def _rules() -> str:
    """Identifies the code that built a state. Any change of this file may change the rules, so it makes every saved
    state worthless."""
    return hashlib.sha256(Path(__file__).read_bytes() + repr(sys.version_info[:2]).encode()).hexdigest()


def _replace_file(path: Path, raw: bytes) -> None:
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_bytes(raw)
    os.replace(tmp, path)


def _read_index(folder: Path | None) -> dict:
    """The index of the saved states: files = {digest: {uploads: [[uid, rev, base]], problems, until}} for every input
    file read so far, states = {uid: {file, steps: [[digest, position]], notes}}, steps = the uploads laid into the
    state, in order. Empty when there is none, or when other rules wrote it."""
    try:
        index = json.loads((folder / STATE_INDEX).read_text(encoding="utf-8")) if folder else {}
        if index.get("rules") == _rules():
            return {"files": dict(index["files"]), "states": dict(index["states"])}
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        pass
    return {"files": {}, "states": {}}


def _load_state(folder: Path | None, saved: dict) -> tuple[bool, dict | None]:
    """(whether the saved state could be read, the state)."""
    try:
        return True, _unpack((folder / saved["file"]).read_bytes())
    except Exception:  # missing or damaged: it is built again from the uploads
        return False, None


def load_states(paths: list[Path], folder: Path | None = None, rebuild: bool = False) -> tuple[dict, list, list, dict]:
    """(state per installation, skipped uploads, notes, counts): what compose() makes of load_inputs(), without having
    every upload in memory at once.

    With `folder` the states are kept there between runs. Uploads never change and are laid over each other in order of
    their revision, so an installation's next state only needs its last one and the new uploads. A state is built
    again from all of its uploads when that does not hold: the uploads it was built from are not the first ones of
    the installation any more (one was removed, or arrived out of order), its file is missing or damaged, this script
    changed (_rules), or a price that was dropped because it lay in the future no longer does (`until`). Files are
    known by their content, not by their name.

    `rebuild` builds every state again and compares it with the saved one: counts["differing"] lists installations
    whose saved state was wrong (never expected)."""
    if folder:
        folder.mkdir(parents=True, exist_ok=True)
        for left in folder.glob("uploads-*"):  # of a run that was killed
            shutil.rmtree(left, ignore_errors=True)
    before = _read_index(folder)
    now = time.time()
    known = {} if rebuild else {d: e for d, e in before["files"].items() if e.get("until") is None or now < e["until"]}
    files: dict[str, dict] = {}
    where: dict[str, Path] = {}
    order: dict[str, list] = {}  # uid -> [(rev, delta?), digest, position in the file]
    problems: list[str] = []
    counts = {"uploads": 0, "read": 0, "installations": 0, "updated": 0, "compared": 0, "differing": []}

    with tempfile.TemporaryDirectory(prefix="uploads-", dir=folder) as tmp:
        spilled: dict[str, list[Path]] = {}  # cleaned uploads wait on disk: in memory each takes about 40 MB

        def read(digest: str, f: Path, raw: bytes) -> dict:
            text = raw.decode("utf-8", "replace").replace("\r\n", "\n").replace("\r", "\n")
            snaps, skipped = _read_uploads(f.suffix, text)
            spilled[digest] = [Path(tmp) / f"{digest}-{i}" for i in range(len(snaps))]
            for path, snap in zip(spilled[digest], snaps):
                path.write_bytes(_pack(snap))
            counts["read"] += len(snaps)
            return {
                "uploads": [[s["uid"], s["rev"], s["base"]] for s in snaps],
                "problems": [list(p) for p in skipped],  # as the index reads back
                "until": min((s["until"] for s in snaps if "until" in s), default=None),
            }

        for f in _input_files(paths):
            raw = f.read_bytes()
            digest = hashlib.sha256(f.suffix.encode() + b"\0" + raw).hexdigest()
            if digest not in files:
                files[digest] = known.get(digest) or read(digest, f, raw)
                where[digest] = f
            problems += _problem_lines(f, files[digest]["problems"])
            for i, (uid, rev, base) in enumerate(files[digest]["uploads"]):
                order.setdefault(uid, []).append((_upload_order(rev, base), digest, i))
                counts["uploads"] += 1

        latest: dict[str, dict] = {}
        notes: list[str] = []
        states: dict[str, dict] = {}
        for uid, uploads in order.items():
            uploads.sort(key=lambda u: u[0])
            steps = [[digest, i] for _order, digest, i in uploads]
            saved = before["states"].get(uid)
            usable = bool(saved) and steps[: len(saved["steps"])] == saved["steps"] \
                and all(before["files"].get(d) == files[d] for d, _i in saved["steps"])
            found, saved_state = _load_state(folder, saved) if usable else (False, None)
            state, done, own_notes = None, 0, []
            if found and not rebuild:
                state, done, own_notes = saved_state, len(saved["steps"]), list(saved["notes"])
            for n, (digest, i) in enumerate(steps[done:], done + 1):
                if digest not in spilled:
                    read(digest, where[digest], where[digest].read_bytes())
                state, note = _lay_upload(state, _unpack(spilled[digest][i].read_bytes()))
                own_notes += [note] if note else []
                if found and rebuild and n == len(saved["steps"]):
                    counts["compared"] += 1
                    if state != saved_state:
                        counts["differing"].append(uid)
            if done < len(steps):
                counts["updated"] += 1
                name = f"{uid}-{hashlib.sha256(json.dumps(steps).encode()).hexdigest()[:16]}.state"
                if folder:
                    _replace_file(folder / name, _pack(state))
                saved = {"file": name, "steps": steps, "notes": own_notes}
            states[uid] = saved
            notes += own_notes
            if state is not None:
                latest[uid] = state
        counts["installations"] = len(order)

    if folder:
        # the index last: until then it names the earlier states, whose files are still there
        index = {"rules": _rules(), "files": files, "states": states}
        _replace_file(folder / STATE_INDEX, json.dumps(index).encode("utf-8"))
        current = {e["file"] for e in states.values()}
        for path in folder.glob("*.state"):
            if path.name not in current:
                path.unlink()
    return latest, problems, notes, counts


def _cannot_skin(item: dict) -> bool:
    """Loot of the mob itself: junk, consumables, weapons, armour, cloth and meat."""
    cl = item.get("cl")
    return item.get("ql") == 0 or cl in (0, 2, 4) or (cl == 7 and item.get("sc") in (5, 8))


def _cannot_disenchant(item: dict) -> bool:
    """Everything but enchanting materials (trade goods, subclass 12)."""
    return item.get("cl") is not None and (item["cl"], item.get("sc")) != (7, 12)


_FOREIGN_LOOT = {"skin": _cannot_skin, "disenchant": _cannot_disenchant}


def _drop_foreign_loot(src: dict, items: dict) -> tuple[dict, list[str]]:
    """Addon versions up to 1.4.0 booked any loot within 6 s of a skinning or disenchanting cast as its result.
    Takes that loot out of one upload's sources: coin (neither gives any), items the kind cannot give, and at
    least as many attempts as the coin or the most frequent such item shows. Items of unknown class stay."""
    out, notes = {}, []
    for key, x in src.items():
        foreign = _FOREIGN_LOOT.get(x["k"])
        if not foreign:
            out[key] = x
            continue
        wrong = {i for i in x["l"] if foreign(items.get(i) or {})}
        coins = x["cm"][0] if x.get("cm") else 0
        if wrong or coins or x["m"]:
            loot = {i: e for i, e in x["l"].items() if i not in wrong}
            bad = max([coins] + [x["l"][i][0] for i in wrong])
            n = max([x["n"] - bad] + [e[0] for e in loot.values()])
            if bad:
                notes.append(f"{key}: {x['n'] - n if loot else x['n']} of {x['n']} attempts were other loot")
            if n <= 0 or (bad and not loot):  # both kinds always give something: nothing left was theirs
                continue
            bases = {i: min(qn, n) for i, qn in x["qb"].items() if i not in wrong}
            x = {**x, "n": n, "m": 0, "cm": None, "l": loot, "qb": bases}
        out[key] = x
    return out, notes


def _keep_choices(s: dict) -> None:
    """Choice flags only of rewards that are still in the source's loot."""
    s["ch"] = {i: True for i in s["ch"] if i in s["l"]}
    if not s["ch"]:
        del s["ch"]


def _sorted_keys(keys) -> list:
    return sorted(keys, key=lambda k: (isinstance(k, str), k))


def _source_outlier(ups: dict, items, sample, z_limit: float) -> tuple[float, Any, Any, str]:
    """The contribution to one source that differs most from the others: (z, uid, item id, text), z = 0 when none
    is over the limit. ups = {uid: record}. An item needs three uploads with enough attempts: of two that
    disagree nobody can tell which one is wrong."""
    worst = (0.0, None, None, "")
    for item_id in items:
        counts = {}
        for uid, x in ups.items():
            n = sample(x, item_id)
            if n is not None and n >= MIN_SAMPLE:
                counts[uid] = (min(x["l"].get(item_id, [0])[0], n), n)
        if len(counts) < 3:
            continue
        all_d, all_n = (sum(c[i] for c in counts.values()) for i in (0, 1))
        for uid, (d, n) in counts.items():
            rest_d, rest_n = all_d - d, all_n - n
            z = outlier_z(d, n, rest_d, rest_n)
            if z > z_limit and z > worst[0]:
                worst = (z, uid, item_id, f"({d}/{n} vs pooled {rest_d / rest_n:.3f})")
    return worst


def _find_outliers(latest: dict, sample, z_limit: float) -> tuple[dict, dict, list[str]]:
    """Contributions that cannot come from the same drop rates as everybody else's: ({uid: {source keys}},
    {(uid, source key): {items}}, notes). Only the worst contribution of a source is taken out, then the rest is
    tested again: tested all at once, one large wrong upload makes every honest one look wrong. An item
    nobody else ever saw there costs only that item, not the upload's other counts."""
    by_source: dict[Any, dict] = {}
    for uid, s in latest.items():
        for key, x in s["src"].items():
            by_source.setdefault(key, {})[uid] = x
    refused: dict[str, set] = {}
    refused_items: dict[tuple, set] = {}
    notes = []
    for key, ups in by_source.items():
        ups = dict(ups)
        while len(ups) >= 3:
            items = {i for x in ups.values() for i in x["l"]}
            z, uid, item_id, text = _source_outlier(ups, items, lambda x, i: sample(key, x, i), z_limit)
            if not z:
                break
            notes.append(f"{uid}: source {key} item {item_id} {text}")
            if any(x["l"].get(item_id, [0])[0] for other, x in ups.items() if other != uid):
                refused.setdefault(uid, set()).add(key)
                del ups[uid]
            else:
                refused_items.setdefault((uid, key), set()).add(item_id)
                ups[uid] = {**ups[uid], "l": {i: v for i, v in ups[uid]["l"].items() if i != item_id}}
    return refused, refused_items, notes


def _add_facts(o: dict, x: dict) -> None:
    """What an upload says about a source apart from its counts: level, votes, choices, reputation, coin."""
    if x.get("lv"):
        lo, hi = x["lv"]
        o["lv"] = [lo, hi] if not o["lv"] else [min(o["lv"][0], lo), max(o["lv"][1], hi)]
    _count(o["cl"], x.get("cl"))
    _count(o["qg"], x.get("qg"))
    _count(o["qt"], x.get("qt"))
    _count(o["si"], x.get("si"))
    if x.get("rq"):
        _count(o["rq"], json.dumps(sorted(x["rq"].items())))
    o["ch"] |= set(x.get("ch") or ())
    o["rp"] = o["rp"] or x.get("rp")
    for fid, (n, v) in (x.get("rg") or {}).items():
        acc = o.setdefault("rg", {}).setdefault(fid, [0, 0])
        acc[0] += n
        acc[1] += v
    if x.get("cm"):
        c = o.setdefault("cm", [0, 0, None, None])
        c[0] += x["cm"][0]
        c[1] += x["cm"][1]
        for i, f in ((2, min), (3, max)):
            if x["cm"][i] is not None:
                c[i] = x["cm"][i] if c[i] is None else f(c[i], x["cm"][i])


def _add_source_counts(o: dict, x: dict, counts) -> None:
    """Attempts, drops, spots and zones; counts(itemId) = whether the upload's drops of the item count."""
    o["n"] += x["n"]
    o["m"] += x["m"]
    for item_id, qn in (x.get("qb") or {}).items():
        o["qb"][item_id] = o["qb"].get(item_id, 0) + qn
    for item_id, (d, q, *rest) in x["l"].items():
        if not counts(item_id):
            continue
        cur = o["l"].setdefault(item_id, [0, 0, {}])
        cur[0] += d
        cur[1] += q
        for size, cnt in (rest[0] if rest else {}).items():
            cur[2][size] = cur[2].get(size, 0) + cnt
    for m, cells in x["sp"].items():
        om = o["sp"].setdefault(m, {})
        for c, cnt in cells.items():
            om[c] = om.get(c, 0) + cnt
    for m, cnt in (x.get("zn") or {}).items():
        o["zn"][m] = o["zn"].get(m, 0) + cnt


def _finish_source(o: dict, nm, kind: str, max_cells: int, min_d: int) -> dict:
    """The dataset's record of a source from its tallies."""
    sp = {}
    for m, cells in o["sp"].items():
        top = sorted(cells.items(), key=lambda kv: -kv[1])[:max_cells]
        sp[m] = dict(top)
    loot = {i: (v if v[2] else v[:2]) for i, v in o["l"].items()}
    out = {"nm": nm, "k": kind, "n": o["n"], "m": int(o["m"]), "l": loot, "sp": sp}
    if o["zn"]:
        out["zn"] = dict(sorted(o["zn"].items()))
    if o["ch"]:
        out["ch"] = {i: True for i in sorted(o["ch"])}
    if o["rp"]:
        out["rp"] = o["rp"]
    if o.get("rg"):
        out["rg"] = dict(sorted(o["rg"].items()))  # {factionId: [changes, sum]}
    if o.get("cm"):
        out["cm"] = o["cm"]  # [coin drops, looted attempts, min copper, max copper]
    if o["lv"]:
        out["lv"] = o["lv"]
    for field in ("cl", "qg", "qt", "si"):
        if o[field]:
            out[field] = _vote(o[field])
    if o["rq"]:
        out["rq"] = {int(i): n for i, n in json.loads(_vote(o["rq"]))}
    if min_d > 1:
        out["l"] = {i: v for i, v in out["l"].items() if v[0] >= min_d}
    if "ch" in out:
        _keep_choices(out)
    bases = {i: n for i, n in sorted(o["qb"].items()) if i in out["l"]}
    if bases:
        out["qb"] = bases
    return out


def merge(snaps: list[dict], z_limit: float = 5.0, max_cells: int = 32, min_n: int = 1,
          min_d: int = 1) -> tuple[dict, list[str]]:
    return merge_states(*compose(snaps), z_limit=z_limit, max_cells=max_cells, min_n=min_n, min_d=min_d)


def merge_states(latest: dict[str, dict], notes: list[str], z_limit: float = 5.0, max_cells: int = 32, min_n: int = 1,
                 min_d: int = 1, corrections: list[dict] | None = None) -> tuple[dict, list[str]]:
    """The dataset from one state per installation (compose, load_states), which it changes in place."""
    rejected = list(notes)
    rejected += _guess_locales(list(latest.values()))
    # after the guesses: the admin saw their result
    _correct_locales(list(latest.values()), corrections or [])
    items = _merge_items(latest.values())
    removed = {}  # uid -> source keys of the upload that are not in the dataset
    cleaned: dict[str, dict] = {}  # uid -> source key -> the counts that are left of a source cleaned in part
    for uid, s in latest.items():
        src, notes = _drop_foreign_loot(s["src"], items)
        removed[uid] = set(s["src"]) - set(src)
        cleaned[uid] = {k: {f: x[f] for f in ("n", "l", "qb") if x[f]} for k, x in src.items()
                        if (x["n"], x["l"]) != (s["src"][k]["n"], s["src"][k]["l"])}
        latest[uid] = {**s, "src": src}
        rejected += [f"{uid}: {note}" for note in notes]

    # Quest items: attempts are counted per item, only while the quest was active (qb). As soon as
    # one upload has such a count, uploads without it (no quest, or older addon versions) say nothing
    # about that item's rate at that source.
    counted: dict[Any, set] = {}
    for s in latest.values():
        for key, x in s["src"].items():
            counted.setdefault(key, set()).update(x.get("qb") or {})

    def sample(key, x, item_id) -> int | None:
        """Attempts of this upload that count for the item, None = the upload says nothing about it."""
        if item_id in counted[key]:
            return (x.get("qb") or {}).get(item_id)
        return x["n"]

    refused, refused_items, notes = _find_outliers(latest, sample, z_limit)
    rejected += notes
    for uid, keys in removed.items():
        refused.setdefault(uid, set()).update(keys)
    cleaned = {uid: {k: x for k, x in kept.items() if k not in refused.get(uid, ())} for uid, kept in cleaned.items()}

    out: dict[Any, dict] = {}
    names: dict[Any, dict] = {}
    locale_names: dict[Any, dict] = {}  # key -> locale -> name -> weight
    for uid, s in latest.items():
        for key, x in s["src"].items():
            if key in refused.get(uid, ()):
                continue
            fabricated = refused_items.get((uid, key), ())
            o = out.setdefault(key, {"n": 0, "m": 0, "l": {}, "qb": {}, "sp": {}, "zn": {}, "ch": set(), "rp": None,
                                     "lv": None, "cl": {}, "qg": {}, "qt": {}, "si": {}, "rq": {}})
            _add_facts(o, x)
            _add_source_counts(o, x, lambda item_id: item_id not in fabricated
                               and sample(key, x, item_id) is not None)
            nm = names.setdefault(key, {})
            label = (x["nm"], x["k"])
            nm[label] = nm.get(label, 0) + x["n"]
            if x.get("nm"):
                loc = x.get("lc") or s.get("lc") or "?"
                _count(locale_names.setdefault(key, {}).setdefault(loc, {}), x["nm"], x["n"])

    sources = {}
    for key, o in out.items():
        if o["n"] < min_n:
            continue
        nm, kind = max(names[key].items(), key=lambda kv: kv[1])[0]
        sources[key] = _finish_source(o, nm, kind, max_cells, min_d)

    vendors, vendor_names = _merge_vendors(latest.values(), max_cells)
    npcs, npc_names = _merge_npcs(latest.values(), max_cells)
    trainers, trainer_names = _merge_trainers(latest.values())
    recipes, spells = _merge_recipes(latest.values()), _merge_spells(latest.values())
    board = _board(latest)
    dataset = {
        "version": 1,
        "schema": SCHEMA,
        "generated": int(time.time()),
        # rev of each contributor's merged upload (the addon only needs the key to be present)
        "contributors": {uid: int(s["rev"]) for uid, s in latest.items()},
        # sources of a contributor that are not part of the counts below: the addon must not take them out again
        "rejected": {uid: _sorted_keys(keys) for uid, keys in sorted(refused.items()) if keys},
        # what the counts below hold of a contributor's source when only a part of it was taken out (_drop_foreign_loot):
        # the addon takes out this much instead of its own counts
        "cleaned": {uid: kept for uid, kept in sorted(cleaned.items()) if kept},
        "sources": sources,
        "vendors": vendors,
        "recipes": recipes,
        # which recipe each recipe item teaches: {itemId: [recipe spell ids]}
        "recipeItems": _recipe_items(recipes, items, spells),
        "trainers": trainers,
        "npcs": npcs,
        "names": _localized_names(sources, locale_names, vendors, vendor_names, npcs, npc_names,
                                  trainers, trainer_names),
        # addon only (not written to the JSON): what each contributor uploaded, per Codex category
        "board": board,
        # in the addon's Lua file in a reduced form (write_lua: _lua_prices, _lua_items)
        "prices": _merge_prices(latest.values()),
        "items": items,
        # in the addon's Lua file without names and texts (write_lua: _lua_sets)
        "sets": _merge_sets(latest.values(), items),
        # website only (not written to the addon's Lua file)
        "spells": spells,
        "currencies": _merge_currencies(latest.values()),
        **_merge_web(latest.values()),
    }
    return dataset, rejected


def _board(latest: dict[str, dict]) -> dict[str, dict]:
    """What each contributor's upload holds per category of the addon's Codex (Progress.lua counts the
    same for the player and ranks them among the contributors): o = kills and attempts (sum of n), cr =
    creatures (mob sources), qu = quests, ga = every other source except pooled `kind:` ones, it =
    items that dropped, vd vendors, tr trainers, rc recipes, sl spells, np NPCs with a role. Sources
    count with n > 0, as in the addon."""
    board = {}
    for uid, s in latest.items():
        e = {"o": 0, "cr": 0, "qu": 0, "ga": 0}
        items = set()
        for key, x in s["src"].items():
            n = x.get("n") or 0
            e["o"] += n
            if n > 0 and not (isinstance(key, str) and key.startswith("kind:")):
                kind = x.get("k")
                e["cr" if kind == "mob" else "qu" if kind == "quest" else "ga"] += 1
            items.update(i for i, v in (x.get("l") or {}).items() if v and v[0] > 0)
        e["it"] = len(items)
        for field in ("vd", "tr", "rc", "sl"):
            e[field] = len(s.get(field) or {})
        e["np"] = sum(1 for r in (s.get("np") or {}).values() if isinstance(r, dict) and r.get("f"))
        board[uid] = {k: int(v) for k, v in e.items()}
    return board


def _with_scan_days(ah: dict, ahd: dict) -> dict:
    """An installation's daily rollups of one market plus, per item, its latest scan as the rollup of the scan's
    day when no rollup covers that day (share strings of older addon versions carry no history: each player's
    latest scan is then still one day of the item's price)."""
    out = {item_id: dict(days) for item_id, days in ahd.items()}
    for item_id, last in ah.items():
        if last.get("md") is None or not last.get("t"):
            continue
        day = int(last["t"]) // 86400
        days = out.setdefault(item_id, {})
        if day not in days:
            days[day] = {**{f: last[f] for f in _PRICE_FIELDS if last.get(f) is not None}, "c": 1}
    return out


def _merge_day(rollups: list[dict]) -> dict:
    """One day of an item's price from several installations' rollups of it. A field only some of them have
    counts for those only."""
    if len(rollups) == 1:
        return dict(rollups[0])
    out = {"c": sum(max(1, d.get("c", 1)) for d in rollups)}
    for f in ("md", "mn", "q"):
        have = [(d[f], max(1, d.get("c", 1))) for d in rollups if f in d]
        if have:
            out[f] = round(sum(v * c for v, c in have) / sum(c for _v, c in have))
    for f, pick in (("mi", min), ("mx", max)):
        have = [d[f] for d in rollups if f in d]
        if have:
            out[f] = pick(have)
    return out


def _merge_prices(snaps) -> dict:
    """prices["<realm>|<faction>"][itemId] = {"last": newest scan, "days": {day: rollup}}. Days seen by
    several installations: medians and averages weighted by the number of scans, min of mins, max of maxes. An
    installation's latest scan in a market counts as a day of its own when it has no rollup there for that day
    (_with_scan_days). `snaps` are composed states: `markets` holds every market of the installation, without
    uploads that name no realm and faction (_lay_prices)."""
    out: dict[str, dict] = {}
    for (realm, faction), own in (kv for s in snaps for kv in s["markets"].items()):
        market = out.setdefault(f"{realm}|{faction}", {})
        for item_id, last in own["ah"].items():
            e = market.setdefault(item_id, {"last": None, "days": {}})
            if e["last"] is None or last["t"] > e["last"]["t"]:
                e["last"] = last
        for item_id, days in _with_scan_days(own["ah"], own["ahd"]).items():
            e = market.setdefault(item_id, {"last": None, "days": {}})
            for day, d in days.items():
                e["days"].setdefault(day, []).append(d)
    for market in out.values():  # after every installation: a later one may still bring the item's scan
        for e in market.values():
            if e["last"] is None:
                del e["last"]
            e["days"] = {day: _merge_day(rollups) for day, rollups in e["days"].items()}
    return out


def _merge_items(snaps) -> dict:
    """Item facts by vote; names per locale: items[id]["n"] is the English name when known and
    items[id]["names"] = {locale: name} holds every language that was uploaded."""
    acc: dict[int, dict] = {}
    for s in snaps:
        for item_id, e in (s.get("it") or {}).items():
            loc = e.get("lc") or s.get("lc") or "?"
            a = acc.setdefault(item_id, {f: {} for f in _ITEM_FIELDS + _ITEM_DETAILS} | {"names": {}})
            for f in _ITEM_FIELDS + tuple(f for f, _ in _ITEM_DETAIL_NUMBERS):
                if f != "n" and e.get(f) is not None:
                    _count(a[f], e[f])
            for f in ("st", "wd"):
                if e.get(f):
                    _count(a[f], json.dumps(e[f], sort_keys=True))
            if e.get("fx"):
                _count(a["fx"].setdefault(loc, {}), json.dumps(e["fx"]))
            _count(a["names"].setdefault(loc, {}), e["n"])
    out = {}
    for item_id, a in acc.items():
        entry = {f: _vote(a[f]) for f in _ITEM_FIELDS + tuple(f for f, _ in _ITEM_DETAIL_NUMBERS) if f != "n" and a[f]}
        for f in ("st", "wd"):
            if a[f]:
                entry[f] = json.loads(_vote(a[f]))
        effects = {loc: json.loads(_vote(c)) for loc, c in a["fx"].items() if loc != "?"}
        if effects:
            entry["fx"] = effects  # {locale: [[trigger, text], ...]}
        names = {loc: _vote(c) for loc, c in a["names"].items() if loc != "?"}
        en = _preferred_name(a["names"])
        entry["n"] = en
        if names:
            entry["names"] = names
        out[item_id] = entry
    return out


def _merge_npcs(snaps, max_cells: int) -> tuple[dict, dict]:
    """Locations summed per cell (busiest cells kept), level range widened, roles united,
    classification / reaction / name / creature type / family by vote, abilities, objective kills and rare
    sightings summed, last seen = the latest."""
    acc: dict[Any, dict] = {}
    for s in snaps:
        for key, r in (s.get("np") or {}).items():
            a = acc.setdefault(key, {"nm": {}, "sp": {}, "lv": None, "cl": {}, "r": {}, "f": set(), "loc": {},
                                     "ct": {}, "cf": {}, "ab": {}, "ko": {}, "ls": None, "rz": {}})
            if r.get("nm"):
                _count(a["nm"], r["nm"])
                _count(a["loc"].setdefault(r.get("lc") or s.get("lc") or "?", {}), r["nm"])
            for m, cells in r.get("sp", {}).items():
                am = a["sp"].setdefault(m, {})
                for c, n in cells.items():
                    am[c] = am.get(c, 0) + n
            if r.get("lv"):
                lo, hi = r["lv"]
                a["lv"] = [lo, hi] if not a["lv"] else [min(a["lv"][0], lo), max(a["lv"][1], hi)]
            _count(a["cl"], r.get("cl"))
            _count(a["r"], r.get("r"))
            a["f"] |= set(r.get("f") or ())
            _count(a["ct"], r.get("ct"))
            _count(a["cf"], r.get("cf"))
            _add_counts(a["ab"], r.get("ab") or {})
            _add_counts(a["rz"], r.get("rz") or {})
            for quest_id, per in (r.get("ko") or {}).items():
                _add_counts(a["ko"].setdefault(quest_id, {}), per)
            if r.get("ls"):
                a["ls"] = max(a["ls"] or 0, r["ls"])
    npcs, names = {}, {}
    for key, a in acc.items():
        entry = {"nm": _vote(a["nm"]),
                 "sp": {m: dict(sorted(c.items(), key=lambda kv: -kv[1])[:max_cells]) for m, c in a["sp"].items()}}
        if a["lv"]:
            entry["lv"] = a["lv"]
        for field in ("cl", "r"):
            if a[field]:
                entry[field] = _vote(a[field])
        if a["f"]:
            entry["f"] = {role: True for role in sorted(a["f"])}
        for field in ("ct", "cf"):
            if a[field]:
                entry[field] = _vote(a[field])
        for field in ("ab", "ko", "rz"):
            if a[field]:
                entry[field] = dict(sorted(a[field].items()))
        if a["ls"]:
            entry["ls"] = a["ls"]
        npcs[key] = entry
        names[key] = a["loc"]
    return npcs, names


def _merge_vendors(snaps, max_cells: int) -> tuple[dict, dict]:
    """Union of everything each vendor was seen selling. Price: the highest seen (reputation
    discounts only lower it); stack: most common; limited if anyone saw a limit."""
    acc: dict[int, dict] = {}
    for s in snaps:
        for npc, v in (s.get("vd") or {}).items():
            a = acc.setdefault(npc, {"nm": {}, "sp": {}, "i": {}, "loc": {}})
            if v.get("nm"):
                _count(a["nm"], v["nm"])
                _count(a["loc"].setdefault(v.get("lc") or s.get("lc") or "?", {}), v["nm"])
            for m, cells in v.get("sp", {}).items():
                am = a["sp"].setdefault(m, {})
                for c, n in cells.items():
                    am[c] = am.get(c, 0) + n
            for item_id, e in v["i"].items():
                ai = a["i"].setdefault(item_id, {"p": -1, "st": {}, "lim": False, "x": None, "cu": None, "c": 0})
                if e["p"] > ai["p"]:  # the costs belong to this price
                    ai["p"], ai["x"], ai["cu"] = e["p"], e.get("x"), e.get("cu")
                elif e["p"] == ai["p"]:
                    ai["p"], ai["x"], ai["cu"] = e["p"], e.get("x") or ai["x"], e.get("cu") or ai["cu"]
                _count(ai["st"], e.get("st", 1))
                ai["lim"] = ai["lim"] or bool(e.get("lim"))
                ai["c"] += 1
    vendors, names = {}, {}
    for npc, a in acc.items():
        items = {}
        for item_id, ai in a["i"].items():
            entry = {"p": ai["p"], "st": _vote(ai["st"]), "c": ai["c"]}
            if ai["lim"]:
                entry["lim"] = True
            for field in ("x", "cu"):
                if ai[field]:
                    entry[field] = ai[field]
            items[item_id] = entry
        sp = {m: dict(sorted(cells.items(), key=lambda kv: -kv[1])[:max_cells]) for m, cells in a["sp"].items()}
        vendors[npc] = {"nm": _vote(a["nm"]), "sp": sp, "i": items}
        names[npc] = a["loc"]
    return vendors, names


def _merge_recipes(snaps) -> dict:
    """Most common reagent set per product (recipes can differ slightly between uploads when a
    window was read half loaded); made-count range widened over all uploads."""
    acc: dict[Any, dict] = {}
    for s in snaps:
        for key, r in (s.get("rc") or {}).items():
            a = acc.setdefault(key, {"pf": {}, "r": {}, "mn": None, "mx": None, "sid": {}})
            _count(a["pf"], r["pf"])
            _count(a["sid"], r.get("sid"))
            _count(a["r"], json.dumps(sorted(r["r"].items())))
            a["mn"] = r["mn"] if a["mn"] is None else min(a["mn"], r["mn"])
            a["mx"] = r["mx"] if a["mx"] is None else max(a["mx"], r["mx"])
    out = {}
    for key, a in acc.items():
        out[key] = {"pf": _vote(a["pf"]), "mn": a["mn"], "mx": a["mx"], "r": {int(i): n for i, n in json.loads(_vote(a["r"]))}}
        if a["sid"]:
            out[key]["sid"] = _vote(a["sid"])  # the recipe's spell id
    return out


_RECIPE_CLASS = 9  # item class of recipe items
# Item subclass of recipe items -> profession key (RecipeItems.lua SUBCLASS_PROFESSION)
_RECIPE_SUBCLASS = {1: "leatherworking", 2: "tailoring", 3: "engineering", 4: "blacksmithing", 5: "cooking",
                    6: "alchemy", 7: "firstaid", 8: "enchanting", 10: "jewelcrafting", 11: "inscription"}


def _comparable(name: str) -> str:
    """Letters and digits only: "Recipe: Transmute Iron to Gold" teaches "Transmute: Iron to Gold"."""
    return "".join(c for c in name.lower() if c.isalnum())


def _recipe_items(recipes: dict, items: dict, spells: dict) -> dict:
    """recipeItems[itemId] = [recipe spell ids]: the recipe a recipe item teaches. The client does not tell (all
    recipe items have the same use spell), so by name: "<kind>: <recipe or product>" in every language, compared
    within each language, with the item's profession (subclass) as a check. Several ids when the game has more
    than one recipe of that name and profession (as RecipeItems.lua, which does the same for its own items)."""
    by_name: dict[tuple, dict] = {}
    for product, r in recipes.items():
        sid = r.get("sid") or (int(product[8:]) if str(product).startswith("enchant:") else None)
        if not sid:
            continue
        for rec in (spells.get(sid), items.get(product)):
            for loc, name in ((rec or {}).get("names") or {}).items():
                by_name.setdefault((loc, _comparable(name)), {})[sid] = r["pf"]
    out = {}
    for item_id, e in items.items():
        if e.get("cl") != _RECIPE_CLASS:
            continue
        profession = _RECIPE_SUBCLASS.get(e.get("sc"))
        found = set()
        for loc, name in (e.get("names") or {}).items():
            taught = by_name.get((loc, _comparable(name.partition(":")[2]))) or {}
            found |= {sid for sid, pf in taught.items() if profession in (None, pf)}
        if found:
            out[item_id] = sorted(found)
    return out


def _merge_currencies(snaps) -> dict:
    """currencies[id] = {"n": English name when known, "names": {locale: name}, "ic": icon}: the currencies vendor
    offers cost (Offer cu), named by vote over the vendor records of the uploads (vd[npc].cy)."""
    acc: dict[int, dict] = {}
    for s in snaps:
        for v in (s.get("vd") or {}).values():
            for cid, c in (v.get("cy") or {}).items():
                a = acc.setdefault(cid, {"names": {}, "ic": {}})
                _count(a["names"].setdefault(c.get("lc") or s.get("lc") or "?", {}), c["n"])
                if c.get("ic"):
                    _count(a["ic"], c["ic"])
    out = {}
    for cid, a in acc.items():
        entry = {"n": _preferred_name(a["names"])}
        names = {loc: _vote(c) for loc, c in a["names"].items() if loc != "?"}
        if names:
            entry["names"] = names
        if a["ic"]:
            entry["ic"] = _vote(a["ic"])
        out[cid] = entry
    return out


def _merge_spells(snaps) -> dict:
    """spells[id] = {"n": English name when known, "names": {locale: name}, "rk": {locale: rank},
    "ds": {locale: description}, "ic": icon}, each by vote over the uploads of that language."""
    acc: dict[int, dict] = {}
    for s in snaps:
        for spell_id, r in (s.get("sl") or {}).items():
            loc = r.get("lc") or s.get("lc") or "?"
            a = acc.setdefault(spell_id, {"names": {}, "rk": {}, "ds": {}, "ic": {}})
            _count(a["names"].setdefault(loc, {}), r["n"])
            if r.get("rk"):
                _count(a["rk"].setdefault(loc, {}), r["rk"])
            if r.get("ds"):
                _count(a["ds"].setdefault(loc, {}), r["ds"])
            _count(a["ic"], r.get("ic"))
    out = {}
    for spell_id, a in acc.items():
        names = {loc: _vote(c) for loc, c in a["names"].items() if loc != "?"}
        en = _preferred_name(a["names"])
        entry = {"n": en}
        if names:
            entry["names"] = names
        for f in ("rk", "ds"):
            per = {loc: _vote(c) for loc, c in a[f].items() if loc != "?"}
            if per:
                entry[f] = per
        if a["ic"]:
            entry["ic"] = _vote(a["ic"])
        out[spell_id] = entry
    return out


def _add_counts(into: dict, counts: dict) -> None:
    for k, n in counts.items():
        into[k] = into.get(k, 0) + n


def _web_texts(per_locale: dict) -> dict:
    """{locale: {field: counter}} -> {locale: {field: most common}}; "ob" holds JSON lists."""
    out = {}
    for loc, fields in per_locale.items():
        if loc == "?":
            continue
        t = {f: (json.loads(_vote(c)) if f == "ob" else _vote(c)) for f, c in fields.items() if c}
        if t:
            out[loc] = t
    return out


def _objective_kills(s: dict) -> dict:
    """An upload's objective kills as the website's questinfo km: {questId: {objective: {npcId: n}}}, from its NPC
    records (np ko, since the addon shows them) and, for uploads of older versions, from wq km; per
    installation the larger count (the addon moved its wq km into the NPC records)."""
    km: dict = {}
    for npc, r in (s.get("np") or {}).items():
        for qid, per in (r.get("ko") or {}).items():
            for i, n in per.items():
                km.setdefault(qid, {}).setdefault(i, {})[npc] = n
    for qid, r in (s.get("wq") or {}).items():
        if r.get("km"):
            km[qid] = _max_counts(km.get(qid) or {}, r["km"])
    return km


def _count_quest_facts(a: dict, lg: dict) -> None:
    """One installation's quest log facts into questinfo's tallies: a vote per field, start spots summed (xp is
    ranked with the turn-in XP)."""
    for f, v in lg.items():
        if f == "sp":
            for m, cells in v.items():
                _add_counts(a["sp"].setdefault(m, {}), cells)
        elif f != "xp":
            _count(a["lg"].setdefault(f, {}), json.dumps(v, sort_keys=True))


def _merge_web_quests(snaps) -> dict:
    acc: dict = {}
    for s in snaps:
        for qid, per in _objective_kills(s).items():
            a = acc.setdefault(qid, {"ob": {}, "km": {}, "xp": None, "tx": {}, "lg": {}, "sp": {}})
            for i, kills in per.items():
                _add_counts(a["km"].setdefault(i, {}), kills)
        for qid, r in (s.get("wq") or {}).items():
            a = acc.setdefault(qid, {"ob": {}, "km": {}, "xp": None, "tx": {}, "lg": {}, "sp": {}})
            texts = a["tx"].setdefault(r.get("lc") or "?", {})
            for f in ("nm", "hd"):
                _count(texts.setdefault(f, {}), r.get(f))
            lg = r.get("lg") or {}
            _count_quest_facts(a, lg)
            if r.get("ob"):
                _count(a["ob"], json.dumps([[o.get("t"), o.get("n")] for o in r["ob"]]))
                _count(texts.setdefault("ob", {}), json.dumps([o.get("tx") for o in r["ob"]]))
            for f, text in (r.get("tx") or {}).items():
                _count(texts.setdefault(f, {}), text)
            for xp in (r.get("xp"), lg.get("xp")):  # at the turn-in, from the quest log
                # the reward at the lowest player level is the full one; the largest XP on a tie
                rank = (xp[1] if xp[1] is not None else 101, -xp[0]) if xp else None
                if rank and (a["xp"] is None or rank < a["xp"][0]):
                    a["xp"] = (rank, list(xp))
    out = {}
    for qid, a in acc.items():
        e = {}
        if a["ob"]:
            e["ob"] = [{"t": t, "n": n} for t, n in json.loads(_vote(a["ob"]))]
        if a["km"]:
            e["km"] = a["km"]
        if a["xp"]:
            e["xp"] = a["xp"][1]
        if tx := _web_texts(a["tx"]):
            e["tx"] = tx
        lg = {f: json.loads(_vote(c)) for f, c in a["lg"].items() if c}
        if a["sp"]:
            lg["sp"] = a["sp"]
        if lg:
            e["lg"] = lg
        if e:
            out[qid] = e
    return out


def _merge_web_mobs(snaps) -> dict:
    """mobinfo from the NPC records (np ct, cf, ab) and, for uploads of older versions, wm; per installation
    the larger ability count (the addon moved its wm records into the NPC records)."""
    acc: dict = {}
    for s in snaps:
        wm, np = s.get("wm") or {}, s.get("np") or {}
        for npc in set(wm) | {k for k, r in np.items() if any(r.get(f) for f in ("ct", "cf", "ab"))}:
            r, old = np.get(npc) or {}, wm.get(npc) or {}
            a = acc.setdefault(npc, {"ct": {}, "cf": {}, "ab": {}})
            _count(a["ct"], r.get("ct") or old.get("ct"))
            _count(a["cf"], r.get("cf") or old.get("cf"))
            _add_counts(a["ab"], _max_counts(old.get("ab") or {}, r.get("ab") or {}))
    out = {}
    for npc, a in acc.items():
        e = {f: _vote(a[f]) for f in ("ct", "cf") if a[f]}
        if a["ab"]:
            e["ab"] = a["ab"]
        if e:
            out[npc] = e
    return out


def _merge_web_items(snaps) -> dict:
    acc: dict = {}
    for s in snaps:
        for item_id, r in (s.get("wi") or {}).items():
            a = acc.setdefault(item_id, {"sx": {}, "ur": {}, "sn": {}})
            loc = r.get("lc") or "?"
            _add_counts(a["sx"], r.get("sx") or {})
            if r.get("ur"):
                _count(a["ur"].setdefault(loc, {}), json.dumps(r["ur"]))
            for suffix, name in (r.get("sn") or {}).items():
                _count(a["sn"].setdefault(loc, {}).setdefault(suffix, {}), name)
    out = {}
    for item_id, a in acc.items():
        e = {"sx": a["sx"]} if a["sx"] else {}
        if ur := {loc: json.loads(_vote(c)) for loc, c in a["ur"].items() if loc != "?"}:
            e["ur"] = ur
        if sn := {loc: {k: _vote(c) for k, c in per.items()} for loc, per in a["sn"].items() if loc != "?"}:
            e["sn"] = sn
        if e:
            out[item_id] = e
    return out


def _merge_web(snaps) -> dict:
    """Website-only data of every upload (wq, wm, wi; docs/interface.md §6.13):
    questinfo[questId] = {"ob": [{"t", "n"}], "km": {objective: {npcId: n}}, "xp": [xp, playerLevel],
                          "tx": {locale: {"nm", "hd", "d", "o", "p", "c", "ob": [objective texts]}},
                          "lg": {field: value by vote, "sp": {mapId: {cell: n}} summed}}
    mobinfo[npcId] = {"ct", "cf", "ab": {spellId: casts}}
    iteminfo[itemId] = {"sx": {suffixId: drops}, "ur": {locale: [lines]}, "sn": {locale: {suffixId: name}}}
    Texts, types and families by vote (texts per language), counts summed over the uploads."""
    snaps = list(snaps)
    return {"questinfo": _merge_web_quests(snaps), "mobinfo": _merge_web_mobs(snaps), "iteminfo": _merge_web_items(snaps)}


def _merge_sets(snaps, items: dict) -> dict:
    """sets[id] = {"n": English name when known, "names": {locale: name}, "il": item level, "i": pieces (the
    loot journal's and every merged item with that set id), "b": [{"p": pieces, "s": spell id, "tx": {locale:
    text}}]}. The bonus list (pieces and spells) is the most common one; its texts per language come from the
    uploads with that list."""
    acc: dict[int, dict] = {}

    def entry(set_id):
        return acc.setdefault(set_id, {"names": {}, "il": {}, "i": set(), "b": {}, "tx": {}})

    for s in snaps:
        for set_id, r in (s.get("is") or {}).items():
            loc = r.get("lc") or s.get("lc") or "?"
            a = entry(set_id)
            _count(a["names"].setdefault(loc, {}), r.get("n"))
            _count(a["il"], r.get("il"))
            a["i"].update(r.get("i") or [])
            bonuses = r.get("b") or []
            if bonuses:
                shape = json.dumps([[b.get("p"), b.get("s")] for b in bonuses])
                _count(a["b"], shape)
                _count(a["tx"].setdefault(shape, {}).setdefault(loc, {}), json.dumps([b.get("tx") for b in bonuses]))
    for item_id, e in items.items():
        set_id = e.get("set")
        if isinstance(set_id, int) and set_id > 0:
            entry(set_id)["i"].add(item_id)
    out = {}
    for set_id, a in sorted(acc.items()):
        rec: dict = {}
        names = {loc: _vote(c) for loc, c in a["names"].items() if loc != "?" and c}
        if any(a["names"].values()):
            rec["n"] = _preferred_name(a["names"])
        if names:
            rec["names"] = names
        if a["il"]:
            rec["il"] = _vote(a["il"])
        if a["i"]:
            rec["i"] = sorted(a["i"])
        if a["b"]:
            shape = _vote(a["b"])
            texts = {loc: json.loads(_vote(c)) for loc, c in a["tx"][shape].items() if loc != "?"}
            bonuses = []
            for n, (p, spell) in enumerate(json.loads(shape)):
                b = {k: v for k, v in (("p", p), ("s", spell)) if v}
                tx = {loc: t[n] for loc, t in texts.items() if t[n]}
                if tx:
                    b["tx"] = tx
                bonuses.append(b)
            rec["b"] = bonuses
        out[set_id] = rec
    return out


def _lua_sets(sets: dict) -> dict:
    """Sets in the addon's file: item level, pieces and bonuses without names or texts (the addon reads set
    names (C_Item.GetItemSetInfo, which names every set by its id, also those the loot journal does not list)
    and spell descriptions in its own language from the client)."""
    out = {}
    for set_id, r in sets.items():
        rec = {k: r[k] for k in ("il", "i") if r.get(k)}
        bonuses = [{k: b[k] for k in ("p", "s") if b.get(k)} for b in r.get("b") or []]
        if bonuses:
            rec["b"] = bonuses
        out[set_id] = rec
    return out


def _merge_trainers(snaps) -> tuple[dict, dict]:
    """Union of every service each trainer was seen teaching. Names (trainer and service): the English
    one when known (_preferred_name), every language in the record's "names" (_set_names; also the
    trainer's names per language, returned for the section "names"). Kind, profession and class by vote (a
    class or profession beats "general", which a window without a readable title gives); cost: the
    highest seen (reputation discounts only lower it); required level and skill: the highest seen."""
    acc: dict[int, dict] = {}
    for s in snaps:
        for npc, r in (s.get("tr") or {}).items():
            loc = r.get("lc") or s.get("lc") or "?"
            a = acc.setdefault(npc, {"nm": {}, "tt": {}, "pf": {}, "cls": {}, "s": {}})
            if r.get("nm"):
                _count(a["nm"].setdefault(loc, {}), r["nm"])
            _count(a["tt"], r["tt"])
            _count(a["pf"], r.get("pf"))
            _count(a["cls"], r.get("cls"))
            for key, e in r["s"].items():
                ae = a["s"].setdefault(key, {"it": {}, "nm": {}})
                for f in ("c", "lv", "sk"):
                    if e.get(f) is not None:
                        ae[f] = max(ae.get(f, e[f]), e[f])
                _count(ae["it"], e.get("it"))
                _count(ae["nm"].setdefault(e.get("lc") or s.get("lc") or "?", {}), e.get("nm"))
    out = {}
    for npc, a in acc.items():
        specific = {k: n for k, n in a["tt"].items() if k != "general"}
        kind = _vote(specific or a["tt"])
        services = {}
        for key, ae in a["s"].items():
            entry = {f: ae[f] for f in ("c", "lv", "sk") if f in ae}
            if ae["it"]:
                entry["it"] = _vote(ae["it"])
            name = _preferred_name(ae["nm"])
            if name:
                entry["nm"] = name
            _set_names(entry, ae["nm"])
            services[key] = entry
        entry = {"tt": kind, "s": services}
        name = _preferred_name(a["nm"])
        if name:
            entry["nm"] = name
        _set_names(entry, a["nm"])
        if kind == "profession" and a["pf"]:
            entry["pf"] = _vote(a["pf"])
        if kind == "class" and a["cls"]:
            entry["cls"] = _vote(a["cls"])
        out[npc] = entry
    return out, {npc: a["nm"] for npc, a in acc.items()}


def _set_names(rec: dict, per_locale: dict) -> None:
    """rec["names"] = {locale: name} for every language a name was uploaded in (JSON only, like the
    items' and spells' names; the addon's Lua file has the section "names" instead)."""
    names = {loc: _vote(c) for loc, c in per_locale.items() if loc != "?" and c}
    if names:
        rec["names"] = names


def _localized_names(sources: dict, locale_names: dict, vendors: dict, vendor_names: dict,
                     npcs: dict | None = None, npc_names: dict | None = None,
                     trainers: dict | None = None, trainer_names: dict | None = None) -> dict:
    """names[locale][key] for every name that differs from the default `nm` (the enUS name when one
    exists). Vendors use the key "vendor:<npc>"; NPCs and trainers share the npc id with mob sources
    (the first of source, NPC, trainer that has the key names it). Also sets each record's own "names" =
    {locale: name} with every language, also those where the name is the same (_set_names)."""
    out: dict[str, dict] = {}

    def add(key, default, per_locale, store_key):
        for loc, counter in per_locale.items():
            if loc == "?":
                continue
            name = _vote(counter)
            if name and name != default:
                out.setdefault(loc, {})[store_key] = name

    for key, per_locale in locale_names.items():
        if key not in sources:
            continue
        en = per_locale.get("enUS") or per_locale.get("enGB")
        if en:
            sources[key]["nm"] = _vote(en)
        _set_names(sources[key], per_locale)
        add(key, sources[key]["nm"], per_locale, key)
    for npc, per_locale in vendor_names.items():
        en = per_locale.get("enUS") or per_locale.get("enGB")
        if en:
            vendors[npc]["nm"] = _vote(en)
        _set_names(vendors[npc], per_locale)
        add(npc, vendors[npc]["nm"], per_locale, f"vendor:{npc}")
    for key, per_locale in (npc_names or {}).items():
        en = per_locale.get("enUS") or per_locale.get("enGB")
        if en:
            npcs[key]["nm"] = _vote(en)
        _set_names(npcs[key], per_locale)
        if key not in sources:  # a mob's localized name is already listed under the same key
            add(key, npcs[key]["nm"], per_locale, key)
    for key, per_locale in (trainer_names or {}).items():
        # trainers already carry their names (_merge_trainers); an NPC or mob of the same id names it first
        if key not in sources and not (npc_names or {}).get(key) and trainers[key].get("nm"):
            add(key, trainers[key]["nm"], per_locale, key)
    return out


# --------------------------------------------------------------------------- output


def _lua_key(k: Any) -> str:
    if isinstance(k, bool):
        raise TypeError("bool key")
    if isinstance(k, (int, float)):
        return f"[{k}]"
    if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", k) and k not in {"and", "end", "nil", "true", "false", "for", "if", "in", "or", "not", "do", "then", "else", "elseif", "while", "repeat", "until", "local", "function", "return", "break", "goto"}:
        return k
    return "[" + _lua_str(k) + "]"


_LUA_CONTROL = re.compile(r"[\x00-\x1f\x7f]")


def _lua_str(s: str) -> str:
    """A Lua string literal. Control characters (a \r in an effect text broke a generated file) are
    written as three-digit decimal escapes, which Lua 5.1 reads back as the same byte."""
    s = s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
    return '"' + _LUA_CONTROL.sub(lambda m: "\\%03d" % ord(m.group()), s) + '"'


def to_lua(value: Any, indent: int = 0) -> str:
    pad = "    " * indent
    if value is None:
        return "nil"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return repr(value)
    if isinstance(value, str):
        return _lua_str(value)
    if isinstance(value, list):
        return "{ " + ", ".join(to_lua(v, indent + 1) for v in value) + " }"
    if isinstance(value, dict):
        if not value:
            return "{}"
        items = sorted(value.items(), key=lambda kv: (isinstance(kv[0], str), kv[0]))
        inner = ",\n".join(f"{pad}    {_lua_key(k)} = {to_lua(v, indent + 1)}" for k, v in items)
        return "{\n" + inner + ",\n" + pad + "}"
    raise TypeError(f"cannot serialize {type(value)}")


def _lua_compact(value: Any) -> str:
    """Same as to_lua without any whitespace (the shipped file; one record per line, see write_lua)."""
    if value is None:
        return "nil"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return repr(value)
    if isinstance(value, str):
        return _lua_str(value)
    if isinstance(value, list):
        return "{" + ",".join(_lua_compact(v) for v in value) + "}"
    if isinstance(value, dict):
        return "{" + ",".join(f"{_lua_key(k)}={_lua_compact(v)}" for k, v in _sorted(value)) + "}"
    raise TypeError(f"cannot serialize {type(value)}")


def _ser(value: Any) -> str:
    """Codec.Serialize in Python (the addon's safe serializer, read back by Codec.Deserialize and _parse_ser).
    Lists become Lua arrays (keys 1..n); None entries are left out, as Lua drops nil."""
    if isinstance(value, bool):
        return "T" if value else "F"
    if isinstance(value, int):
        return f"n{value};"
    if isinstance(value, float):
        return f"n{int(value)};" if value.is_integer() else f"n{value:.6g};"
    if isinstance(value, str):
        return f"s{len(value.encode('utf-8'))}:{value}"
    if isinstance(value, list):
        return "{" + "".join(f"n{i};{_ser(v)}" for i, v in enumerate(value, 1) if v is not None) + "}"
    if isinstance(value, dict):
        return "{" + "".join(_ser(k) + _ser(v) for k, v in _sorted(value) if v is not None) + "}"
    raise TypeError(f"cannot serialize {type(value)}")


# Source fields the addon reads for every source (lists, names, sample sizes) stay plain Lua values; all
# others are packed into one string "_" that the addon decodes only when a page or tooltip needs the record
# (Store.Community). One string per record instead of a table per loot entry: about a seventh of the memory.
_SOURCE_PLAIN = ("nm", "k", "n", "m")


def _pack_source(rec: dict) -> dict:
    out = {k: rec[k] for k in _SOURCE_PLAIN if k in rec}
    body = {k: v for k, v in rec.items() if k not in _SOURCE_PLAIN}
    if body:
        out["_"] = _ser(body)
    return out


def _unpack_source(rec: dict) -> dict:
    if not isinstance(rec, dict) or "_" not in rec:
        return rec
    out = {k: v for k, v in rec.items() if k != "_"}
    body, _end = _parse_ser(rec["_"].encode("utf-8"))
    out.update(body)
    return out


def prune(dataset: dict, min_n: int = 1, min_d: int = 1) -> dict:
    """A copy of the dataset without sources below min_n and source/item pairs below min_d (merge()
    already applied its own, usually lower, limits). Used for the addon's file, while the website's JSON
    keeps the long tail."""
    if min_n <= 1 and min_d <= 1:
        return dataset
    sources = {}
    for key, s in dataset["sources"].items():
        if s["n"] < min_n:
            continue
        s = dict(s)
        if min_d > 1:  # quest items that never dropped (d = 0) stay otherwise, their attempts count
            s["l"] = {i: v for i, v in s["l"].items() if v[0] >= min_d}
        if s.get("ch"):
            _keep_choices(s)
        if s.get("qb"):
            s["qb"] = {i: n for i, n in s["qb"].items() if i in s["l"]}
            if not s["qb"]:
                del s["qb"]
        sources[key] = s
    keep = set(sources) | set(dataset.get("npcs") or {}) | {f"vendor:{v}" for v in dataset.get("vendors") or {}} \
        | set(dataset.get("trainers") or {})
    names = {loc: {k: v for k, v in t.items() if k in keep} for loc, t in (dataset.get("names") or {}).items()}
    return {**dataset, "sources": sources, "names": {loc: t for loc, t in names.items() if t}}


def _item_index(sources: dict) -> tuple[dict, dict]:
    """ix[itemId] = serialized list of the source keys that drop it, qi = items with quest sample sizes: the
    addon's item index (Store.RebuildIndex) and quest test (Store.IsGated) without decoding every record."""
    by_item: dict[Any, list] = {}
    quest: dict[Any, bool] = {}
    for key, s in _sorted(sources):
        for item_id in s.get("l") or {}:
            by_item.setdefault(item_id, []).append(key)
        for item_id in s.get("qb") or {}:
            quest[item_id] = True
    return {i: _ser(keys) for i, keys in by_item.items()}, quest


def _key_index(sources: dict, field: str) -> dict:
    """{id: serialized list of source keys} over the keys of each source's `field` map: zx (field "sp" and "zn":
    zones, for the zone pages) and rx (field "rg": factions, for the faction pages), so the addon finds a
    zone's or faction's sources without decoding every packed record (Lookup.ZoneKeys, Factions.Sources)."""
    by_id: dict[Any, list] = {}
    for key, s in _sorted(sources):
        ids = set()
        for f in (("sp", "zn") if field == "zones" else (field,)):
            ids.update(i for i in (s.get(f) or {}) if isinstance(i, int) and not isinstance(i, bool))
        for i in ids:
            by_id.setdefault(i, []).append(key)
    return {i: _ser(keys) for i, keys in sorted(by_id.items())}


# Items in the addon's file: the facts every list, search and sort reads stay plain fields, the rest
# (vendor price, stats and other details) is packed into "_" like a source. Names other than the
# default (English) one go to the Lua-only section inames[locale][itemId]. Class, subclass, equip slot,
# icon and inventory type are left out: the client gives them for every item, also one it has not loaded
# (C_Item.GetItemInfoInstant, GetItemInventoryTypeByID; Store.ItemFact). Durability, uniqueness and effect texts
# are left out too: only the page of one item shows them, and the client loads that item; so are stack size and use
# spell, which the addon reads from the client only. Stats must stay, the advanced search filters by them. This is
# only about what the addon's file needs: everything is still collected, uploaded and in the website's JSON.
_ITEM_PLAIN = ("n", "ql", "il", "rq")
_ITEM_FROM_CLIENT = ("cl", "sc", "eq", "ic", "iv", "du", "un", "fx", "sk", "us")
LUA_PRICE_DAYS = 14  # default of --lua-price-days
LUA_PRICE_MIN_DAYS = 2  # default of --lua-price-min-days


def _lua_items(items: dict) -> tuple[dict, dict, list]:
    """(items, inames, statKeys) for the Lua file from the dataset's items. Stat names are long and repeat on every
    item: the file lists them once (statKeys) and an item's `st` has their 1-based positions in that list as keys;
    the addon puts the names back when it unpacks the item (Store.lua Body). Binding 0 (none) is left out."""
    stat_keys = sorted({name for e in items.values() for name in e.get("st") or {}})
    position = {name: i for i, name in enumerate(stat_keys, 1)}
    out: dict = {}
    names: dict[str, dict] = {}
    for item_id, e in items.items():
        rec = {k: e[k] for k in _ITEM_PLAIN if e.get(k) is not None}
        body = {k: v for k, v in e.items()
                if k not in _ITEM_PLAIN and k not in _ITEM_FROM_CLIENT and k != "names" and v is not None}
        if body.get("bd") == 0:
            del body["bd"]
        if body.get("st"):
            body["st"] = {position[name]: v for name, v in body["st"].items()}
        if body:
            rec["_"] = _ser(body)
        out[item_id] = rec
        for loc, name in (e.get("names") or {}).items():
            if name and name != e.get("n"):
                names.setdefault(loc, {})[item_id] = name
    return out, names, stat_keys


def _lua_recipes(recipes: dict) -> dict:
    """Recipes in the addon's file: reagents only for recipes without a spell id; the addon reads the others'
    reagents from the client (C_TradeSkillUI.GetRecipeSchematic answers for any recipe spell, also of
    professions the player does not have; Crafting.lua FillReagents). Amounts made (mn, mx) of 1 are left out."""
    return {k: {f: v for f, v in r.items() if not (f == "r" and r.get("sid")) and not (f in ("mn", "mx") and v == 1)}
            for k, r in recipes.items()}


def _lua_price_time(pooled: dict) -> tuple[dict, Any]:
    """(prices, common t): the scan time most entries share is written once (head field priceTime, filled in by
    a statement after the put calls, _PRICE_TIME); only entries with another t keep their own."""
    times: dict = {}
    for e in pooled.values():
        times[e.get("t")] = times.get(e.get("t"), 0) + 1
    common = max(times, key=lambda t: (times[t], t or 0)) if times else None
    if common is None:
        return pooled, None
    return {k: ({f: v for f, v in e.items() if f != "t"} if e.get("t") == common else e)
            for k, e in pooled.items()}, common


def _median(values: list):
    """The median, of an even number the lower middle value: asking prices err upwards only, and the mean of a
    normal and an absurd one would be absurd."""
    return sorted(values)[(len(values) - 1) // 2]


ALL_MARKETS = "*"  # the Lua file's pooled prices: prices["*"] (every realm and faction together)
HARDCORE_MARKETS = "hc"  # and prices["hc"]: the same for Hardcore characters, who have their own auction houses


def _is_hardcore(market: str) -> bool:
    """Whether "<realm>|<faction>" is a market of the Hardcore ruleset (Store.lua HARDCORE_SUFFIX)."""
    return market.split("|")[0].endswith("-Hardcore")


def _price_pools(prices: dict, days: int, min_days: int) -> dict:
    """The Lua file's prices per pool: {ALL_MARKETS: _lua_prices of every normal market, HARDCORE_MARKETS: of
    the Hardcore ones}; empty pools are left out."""
    pools = {
        ALL_MARKETS: {m: p for m, p in prices.items() if not _is_hardcore(m)},
        HARDCORE_MARKETS: {m: p for m, p in prices.items() if _is_hardcore(m)},
    }
    shipped = {key: _lua_prices(markets, days, min_days) for key, markets in pools.items()}
    return {key: p for key, p in shipped.items() if p}


def _lua_prices(prices: dict, days: int = LUA_PRICE_DAYS, min_days: int = LUA_PRICE_MIN_DAYS) -> dict:
    """The Lua file's prices: {itemId: {t, mi, md, mn, mx, q, n}}, pooled over every realm and faction (the
    addon shows them only to players without an own or guild scan of the item). Points are the daily rollups
    of every market within the last `days` days before the newest day of any market (a shipped price is a
    week or more old when players get it, so a robust estimate beats the newest snapshot). md/mn/mi/mx/q =
    median of the points' median/mean/min/max/quantity, n = distinct days, t = newest scan of the item. A
    market's latest scan (`last`) counts as a point of its day when no rollup covers it. Items seen on fewer
    than `min_days` days are left out (one odd scan would stay in the file for a week); the website keeps
    everything. days <= 0 ships no prices."""
    if days <= 0:
        return {}
    points: dict = {}  # itemId -> ([(day, rollup), ...], newest scan time)
    for entries in prices.values():
        for item_id, e in entries.items():
            pts = {d: r for d, r in (e.get("days") or {}).items() if isinstance(r, dict) and r.get("md")}
            last = e.get("last")
            has_last = isinstance(last, dict) and last.get("md") and last.get("t")
            if has_last:
                pts.setdefault(int(last["t"]) // 86400, last)
            if not pts:
                continue
            newest = last["t"] if has_last else max(pts) * 86400 + 43200  # else midday of the newest rollup
            acc = points.setdefault(item_id, ([], 0))
            points[item_id] = (acc[0] + list(pts.items()), max(acc[1], int(newest)))
    if not points:
        return {}
    cutoff = max(day for pts, _ in points.values() for day, _r in pts) - days + 1
    out = {}
    for item_id, (pts, newest) in points.items():
        window = [(day, r) for day, r in pts if day >= cutoff]
        n_days = len({day for day, _r in window})
        if n_days < max(1, min_days):
            continue
        e = {"t": newest, "n": n_days}
        for f in _PRICE_FIELDS:
            vals = [r[f] for _d, r in window if r.get(f) is not None]
            if vals:
                e[f] = _median(vals)
        out[item_id] = e
    return out


CHUNK_CONSTANTS = 20000  # scalars per Lua function; LuaJIT allows 65536 constants, WoW's Lua 5.1 more
_CHUNKED = ("contributors", "rejected", "cleaned", "board", "firsts", "sources", "vendors", "recipes", "trainers", "npcs", "ix", "zx", "rx", "items",
            "sets", "recipeItems")
_PER_SUB = ("names", "inames", "prices")  # sections written per locale / market: put(section, sub, ...)
_WEB_ONLY = ("spells", "currencies", "questinfo", "mobinfo", "iteminfo")  # in the JSON for the website, not in the addon's Lua file
_ADDON_ONLY = ("board", "firsts", "rejected", "cleaned")  # in the addon's Lua file, not in the JSON
_PUT = (
    "local function put(section, sub, part)\n"
    "    local t = WorldCodex_CommunityData[section]\n"
    "    if sub then\n"
    "        t[sub] = t[sub] or {}\n"
    "        t = t[sub]\n"
    "    end\n"
    "    for k, v in pairs(part()) do\n"
    "        t[k] = v\n"
    "    end\n"
    "end\n"
)


def _scalars(value: Any) -> int:
    if isinstance(value, dict):
        return sum(1 + _scalars(v) for v in value.values())
    if isinstance(value, list):
        return sum(_scalars(v) for v in value)
    return 1


def _chunks(items: list) -> list[dict]:
    """Splits (key, value) pairs so that no chunk holds more than CHUNK_CONSTANTS scalars."""
    out, cur, size = [], {}, 0
    for k, v in items:
        n = 1 + _scalars(v)
        if cur and size + n > CHUNK_CONSTANTS:
            out.append(cur)
            cur, size = {}, 0
        cur[k] = v
        size += n
    if cur:
        out.append(cur)
    return out


def _sorted(d: dict) -> list:
    return sorted(d.items(), key=lambda kv: (isinstance(kv[0], str), kv[0]))


def _without_names(rec: dict) -> dict:
    """A record without its JSON-only names per language (the Lua file has them in "names"); a trainer's
    services lose theirs too (the addon reads service names from its own client or the service's nm)."""
    if not isinstance(rec, dict):
        return rec
    out = {k: v for k, v in rec.items() if k != "names"}
    if isinstance(out.get("s"), dict):
        out["s"] = {k: _without_names(e) for k, e in out["s"].items()}
    return out


def write_lua(dataset: dict, path: Path, min_n: int = 1, min_d: int = 1, price_days: int = LUA_PRICE_DAYS,
              price_min_days: int = LUA_PRICE_MIN_DAYS) -> None:
    """The addon's file. Sources are packed (_pack_source) and indexed by item (_item_index); min_n/min_d
    leave out what is too thin for the addon (prune). The big sections are written in chunks, each
    wrapped in its own function, because Lua limits the number of constants per function and a single
    huge table constructor would hit it. One record per line without whitespace: small, and a new
    release still diffs record by record."""
    dataset = prune(dataset, min_n, min_d)
    ix, qi = _item_index(dataset["sources"])
    data = {k: v for k, v in dataset.items() if k not in _WEB_ONLY}
    data["sources"] = {k: _pack_source(_without_names(s)) for k, s in dataset["sources"].items()}
    for section in ("vendors", "npcs", "trainers"):
        data[section] = {k: _without_names(r) for k, r in (dataset.get(section) or {}).items()}
    data["ix"], data["qi"], data["packed"] = ix, qi, 1
    data["zx"], data["rx"] = _key_index(dataset["sources"], "zones"), _key_index(dataset["sources"], "rg")
    data["pairs"] = sum(len(s["l"]) for s in dataset["sources"].values())
    data["items"], data["inames"], data["statKeys"] = _lua_items(dataset.get("items") or {})
    data["sets"] = _lua_sets(dataset.get("sets") or {})
    data["recipes"] = _lua_recipes(dataset.get("recipes") or {})
    data["prices"] = _price_pools(dataset.get("prices") or {}, price_days, price_min_days)
    pooled, price_time = _lua_price_time(data["prices"].get(ALL_MARKETS) or {})
    if pooled:
        data["prices"][ALL_MARKETS] = pooled
    if price_time is not None:
        data["priceTime"] = price_time
    head = {k: v for k, v in data.items() if k not in _CHUNKED and k not in _PER_SUB}
    for k in _CHUNKED + _PER_SUB:
        head[k] = {}
    parts = [
        "-- Generated by tools/merge.py from player uploads. Do not edit by hand.\n",
        "WorldCodex_CommunityData = " + to_lua(head) + "\n",
        _PUT,
    ]

    def emit(section, sub, items):
        label = "nil" if sub is None else _lua_str(sub)
        for chunk in _chunks(items):
            rows = ",\n".join(f"{_lua_key(k)}={_lua_compact(v)}" for k, v in chunk.items())
            parts.append(f'put("{section}", {label}, function() return {{\n{rows}\n}} end)\n')

    for section in _CHUNKED:
        emit(section, None, _sorted(data.get(section) or {}))
    for section in _PER_SUB:
        for sub, entries in sorted((data.get(section) or {}).items()):
            emit(section, sub, _sorted(entries))
    if pooled:
        if price_time is not None:
            parts.append(_PRICE_TIME)
        parts.append(_price_aliases(sorted(dataset.get("prices") or {})))
    path.write_text("".join(parts), encoding="utf-8")


# Gives the price entries without t the file's common scan time (_lua_price_time) at load, so every addon
# version reads t as before.
_PRICE_TIME = (
    "-- price entries without t were scanned at the common time\n"
    "do local c = WorldCodex_CommunityData for _, p in pairs(c.prices[\"*\"]) do "
    "if p.t == nil then p.t = c.priceTime end end end\n"
)


def _price_aliases(markets: list) -> str:
    """Addon versions 1.1.1 and 1.1.2 read prices["<realm>|<faction>"] of their own market: every normal market of
    the uploads gets the pooled table as well (the same table, so it costs no memory)."""
    names = ",".join(_lua_str(m) for m in markets if m != ALL_MARKETS and not _is_hardcore(m))
    return (
        "-- older addon versions read the prices of their own market\n"
        f"for _, m in ipairs({{{names}}}) do WorldCodex_CommunityData.prices[m] = "
        f"WorldCodex_CommunityData.prices[{_lua_str(ALL_MARKETS)}] end\n"
    )


def read_lua(text: str) -> dict:
    """Reads a file written by write_lua back into the dataset (used by tests and the website): packed
    sources and items come back unpacked (stats with their names, recipes with mn/mx), item names per locale back in items[id]["names"], prices as
    {"median": the shipped medians} (the Lua file has no daily history, _lua_prices; t filled in from priceTime),
    the addon-only indexes (ix, zx, rx, qi, pairs, packed, inames, statKeys) are left out. What the addon reads from the
    client is not in the file and does not come back: item cl/sc/eq/ic/iv/du/un/fx/sk/us, set names, reagents of recipes with
    a spell id; nor does an item's bd when it is 0."""
    dataset = _read_lua_raw(text)
    if dataset.get("packed"):
        dataset["sources"] = {k: _unpack_source(s) for k, s in (dataset.get("sources") or {}).items()}
        dataset["items"] = {k: _unpack_source(e) for k, e in (dataset.get("items") or {}).items()}
    stat_keys = dataset.get("statKeys") or {}  # a Lua array reads back as {1: ..}
    for e in dataset.get("items", {}).values():
        if stat_keys and e.get("st"):
            e["st"] = {stat_keys[i]: v for i, v in e["st"].items()}
    for r in dataset.get("recipes", {}).values():
        r.setdefault("mn", 1)
        r.setdefault("mx", 1)
    for loc, names in (dataset.get("inames") or {}).items():
        for item_id, name in names.items():
            if item_id in dataset["items"]:
                dataset["items"][item_id].setdefault("names", {})[loc] = name
    price_time = dataset.pop("priceTime", None)
    if "prices" in dataset:
        if price_time is not None:
            for t in dataset["prices"].values():
                for p in t.values():
                    p.setdefault("t", price_time)
        dataset["prices"] = {m: {i: {"median": p} for i, p in t.items()} for m, t in dataset["prices"].items()}
    for k in ("ix", "zx", "rx", "qi", "pairs", "packed", "inames", "statKeys"):
        dataset.pop(k, None)
    return dataset


def _read_lua_raw(text: str) -> dict:
    split = text.find(_PUT)
    p = _Parser(text if split < 0 else text[:split])
    p.take("name", "WorldCodex_CommunityData")
    p.take("sym", "=")
    dataset = p.value()
    put = re.compile(r'put\("(\w+)", (?:nil|"([^"]+)"), function\(\) return ')
    pos = 0
    rest = "" if split < 0 else text[split + len(_PUT):]
    while True:
        m = put.search(rest, pos)
        if not m:
            break
        end = rest.index(" end)\n", m.end())
        part = _Parser(rest[m.end():end]).value()
        target = dataset.setdefault(m.group(1), {})
        if m.group(2):
            target = target.setdefault(m.group(2), {})
        target.update(part)
        pos = end
    return dataset


def check_lua(text: str) -> None:
    """Raises ValueError unless the text is nothing but what write_lua writes: literal tables handed to `put`, and
    its two fixed statements. The release workflow asks this before it runs or ships a downloaded file."""
    head, found, rest = text.partition(_PUT)
    p = _Parser(head)
    if not found or list(p.assignments()) != ["WorldCodex_CommunityData"]:
        raise ValueError("not a dataset written by merge.py")
    put = re.compile(r'put\("\w+", (?:nil|"[^"\\\n]+"), function\(\) return ')
    pos = 0
    while m := put.match(rest, pos):
        end = rest.find(" end)\n", m.end())
        p = _Parser(rest[m.end():end])
        p.value()
        if end < 0 or p.peek()[0] != "eof":
            raise ValueError(f"unexpected code after line {rest.count(chr(10), 0, pos)}")
        pos = end + len(" end)\n")
    rest = rest[pos:].removeprefix(_PRICE_TIME)
    markets = re.search(r"in ipairs\(\{(.*)\}\) do ", rest)
    names = list(_Parser("{" + markets.group(1) + "}").value().values()) if markets else []
    if rest.strip() and rest.strip() != _price_aliases(names).strip():
        raise ValueError("unexpected code after the data")


def write_manifest(dataset: dict, lua_path: Path, path: Path, price_days: int = LUA_PRICE_DAYS,
                   price_min_days: int = LUA_PRICE_MIN_DAYS) -> dict:
    """Small summary the release workflow checks before shipping a new data file. `dataset` is the one the Lua
    file was written from (after prune), so the counts describe the shipped file, except `markets` and `spells`:
    markets of the website's JSON (the Lua file pools them) and spells (JSON only)."""
    raw = lua_path.read_bytes()
    manifest = {
        "schema": dataset.get("schema", 1),
        "generated": dataset["generated"],
        "sha256": hashlib.sha256(raw).hexdigest(),
        "bytes": len(raw),
        "contributors": len(dataset["contributors"]),
        "sources": len(dataset["sources"]),
        "pairs": sum(len(s["l"]) for s in dataset["sources"].values()),
        "vendors": len(dataset.get("vendors") or {}),
        "recipes": len(dataset.get("recipes") or {}),
        "trainers": len(dataset.get("trainers") or {}),
        "npcs": len(dataset.get("npcs") or {}),
        "items": len(dataset.get("items") or {}),
        "prices": sum(len(p) for p in _price_pools(dataset.get("prices") or {}, price_days, price_min_days).values()),
        "markets": len(dataset.get("prices") or {}),
        "spells": len(dataset.get("spells") or {}),
        "sets": len(dataset.get("sets") or {}),
    }
    path.write_text(json.dumps(manifest, indent=1, sort_keys=True) + "\n", encoding="utf-8")
    return manifest


def load_firsts(path: Path, contributors: dict) -> dict:
    """The website's first finds per installation, {uid: {it, cr, np}} (counts of items, creatures and NPCs it was
    the first to upload; a JSON file the website writes). Only contributors of this dataset and counts above 0."""
    data = json.loads(path.read_text(encoding="utf-8"))
    out = {}
    for uid, e in data.items():
        if uid not in contributors or not isinstance(e, dict):
            continue
        counts = {f: e[f] for f in ("it", "cr", "np") if type(e.get(f)) is int and e[f] > 0}
        if counts:
            out[uid] = counts
    return out


def write_json(dataset: dict, path: Path) -> None:
    def keys_to_str(v):
        if isinstance(v, dict):
            return {str(k): keys_to_str(x) for k, x in v.items()}
        if isinstance(v, list):
            return [keys_to_str(x) for x in v]
        return v
    data = {k: v for k, v in dataset.items() if k not in _ADDON_ONLY}
    path.write_text(json.dumps(keys_to_str(data), indent=1, sort_keys=True), encoding="utf-8")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("inputs", nargs="+", type=Path, help="SavedVariables files, share-string files or directories")
    ap.add_argument("--out", type=Path, default=Path("Data/Community.lua"))
    ap.add_argument("--json", type=Path, help="also write the dataset as JSON")
    ap.add_argument("--z", type=float, default=5.0, help="outlier threshold in standard deviations")
    ap.add_argument("--min-n", type=int, default=1, help="drop sources with fewer attempts in total")
    ap.add_argument("--min-d", type=int, default=1, help="drop source/item pairs seen fewer times (size control)")
    ap.add_argument("--lua-min-n", type=int, help="like --min-n, only for the addon's Lua file (default: --min-n)")
    ap.add_argument("--lua-min-d", type=int, help="like --min-d, only for the addon's Lua file (default: --min-d)")
    ap.add_argument("--lua-price-days", type=int, default=LUA_PRICE_DAYS,
                    help="auction prices in the addon's Lua file: medians over the daily summaries of this many "
                         "days before the newest scan of any market (0 = no prices in the Lua file)")
    ap.add_argument("--lua-price-min-days", type=int, default=LUA_PRICE_MIN_DAYS,
                    help="leave out of the Lua file items whose price was seen on fewer days in that window")
    ap.add_argument("--firsts", type=Path,
                    help="JSON {uid: {it, cr, np}}: first finds the website confirmed, for the addon's KPI page")
    ap.add_argument("--manifest", type=Path, help="also write a manifest (sha256, counts) for the release workflow")
    ap.add_argument("--states", type=Path,
                    help="folder that keeps the state of every installation between runs: only new uploads are read")
    ap.add_argument("--rebuild-states", action="store_true",
                    help="with --states: build every state again from all uploads and report saved ones that differ")
    ap.add_argument("--corrections", type=Path,
                    help="JSON list of {type, key, from, name, to}: names the website's admins moved to another language")
    args = ap.parse_args(argv)

    latest, problems, notes, counts = load_states(args.inputs, args.states, args.rebuild_states)
    for p in problems:
        print("skipped:", p, file=sys.stderr)
    if not counts["uploads"]:
        print("no valid uploads found", file=sys.stderr)
        return 1
    if args.states:
        print(f"states: {counts['read']} of {counts['uploads']} uploads read, "
              f"{counts['updated']} of {counts['installations']} installations updated")
        if args.rebuild_states:
            print(f"states: {counts['compared']} saved states compared, {len(counts['differing'])} differed")
        for uid in counts["differing"]:
            print(f"states: the saved state of {uid} was wrong and has been replaced", file=sys.stderr)
    dataset, rejected = merge_states(latest, notes, z_limit=args.z, min_n=args.min_n, min_d=args.min_d,
                                     corrections=load_corrections(args.corrections) if args.corrections else None)
    for r in rejected:
        print("rejected:", r, file=sys.stderr)
    if args.firsts:
        dataset["firsts"] = load_firsts(args.firsts, dataset["contributors"])
    lua_n = args.min_n if args.lua_min_n is None else args.lua_min_n
    lua_d = args.min_d if args.lua_min_d is None else args.lua_min_d
    write_lua(dataset, args.out, min_n=lua_n, min_d=lua_d, price_days=args.lua_price_days,
              price_min_days=args.lua_price_min_days)
    if args.json:
        write_json(dataset, args.json)
    if args.manifest:
        write_manifest(prune(dataset, lua_n, lua_d), args.out, args.manifest, args.lua_price_days,
                       args.lua_price_min_days)
    pairs = sum(len(s["l"]) for s in dataset["sources"].values())
    print(f"{len(dataset['contributors'])} contributors, {len(dataset['sources'])} sources, {pairs} source/item pairs -> {args.json or args.out}")
    if (lua_n, lua_d) != (args.min_n, args.min_d):
        shipped = prune(dataset, lua_n, lua_d)
        lua_pairs = sum(len(s["l"]) for s in shipped["sources"].values())
        print(f"addon file: {len(shipped['sources'])} sources, {lua_pairs} source/item pairs -> {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
