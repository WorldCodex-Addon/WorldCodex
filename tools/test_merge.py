"""Tests for tools/merge.py: `python3 -m unittest discover -s tools`."""
import base64
import contextlib
import io
import json
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
import zlib
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parent))
import merge  # noqa: E402

# Produced by the addon (Report.ExportString) - keeps the Lua and Python codecs in sync.
SHARE = (
    "IDB1:R:e3MzOnVpZHMxNjphYmMxMjNkZWY0NTY3ODkwczE6dm4xO3MxOnRuMTcwMDAwMTAwMDtzMzpzcmN7czc6Z286MTYxN3tzMjpzcHt9"
    "czE6a3M0OmhlcmJzMTpubjEyO3MxOmx7bjc2NTt7bjE7bjEyO24yO24zMDt9fXMyOm5tczEwOlNpbHZlcmxlYWZzMTptbjA7fW4xMjM0O3tz"
    "MjpzcHtuMTQyOTt7bjQxNjE7bjE7fX1zMTprczM6bW9iczE6bm40MDtzMTpse24xMDA7e24xO24xMDtuMjtuMTU7fX1zMjpubXM2OktvYm9s"
    "ZHMxOm1uODAwO319czM6cmV2bjA7fQ=="
)

SAVED = """
ItemsDB = {
	["meta"] = {
		["uid"] = "fff000aaa111bbb2",
		["rev"] = 7,
	},
	["sources"] = {
		[1234] = {
			["name"] = "Kobold \\"Tunnel\\" Rat",
			["kind"] = "mob",
			["kills"] = 60,
			["attempts"] = 58,
			["money"] = 1200,
			["loot"] = {
				[100] = {
					["d"] = 15,
					["q"] = 20,
				},
			},
			["spawns"] = {
				[1429] = {
					[4161] = 3,
				},
			},
			["streak"] = {
			},
		},
		["go:1617"] = {
			["name"] = "Silverleaf",
			["kind"] = "herb",
			["kills"] = 0,
			["attempts"] = 5,
			["loot"] = {
				[765] = { ["d"] = 5, ["q"] = 11 }, -- comment
			},
		},
	},
	["list"] = {
		"a", -- [1]
		"b", -- [2]
	},
}
MobLootDB = nil
"""


class ParseTests(unittest.TestCase):
    def test_saved_variables(self):
        parsed = merge.parse_saved_variables(SAVED)
        db = parsed["ItemsDB"]
        self.assertIsNone(parsed["MobLootDB"])
        self.assertEqual(db["sources"][1234]["name"], 'Kobold "Tunnel" Rat')
        self.assertEqual(db["sources"]["go:1617"]["loot"][765]["q"], 11)
        self.assertEqual(db["list"], {1: "a", 2: "b"})

    def test_share_string_from_addon(self):
        snap = merge.validate(merge.decode_share_string(SHARE))
        self.assertEqual(snap["uid"], "abc123def4567890")
        self.assertEqual(snap["src"][1234]["l"][100][:2], [10, 15])
        self.assertEqual(snap["src"]["go:1617"]["k"], "herb")
        self.assertEqual(snap["src"][1234]["sp"][1429][4161], 1)

    def test_rejects_garbage(self):
        with self.assertRaises(ValueError):
            merge.decode_share_string("hello")
        self.assertIsNone(merge.validate({"v": 1, "uid": "x", "src": {}}))  # uid too short


class HostileInputTests(unittest.TestCase):
    """Uploads are untrusted: a broken or forged one must not take anybody else's data with it."""

    UID = "bbbb000000000001"

    def upload(self, uid="aaaa000000000001", **fields):
        src = {1234: {"nm": "Kobold", "k": "mob", "n": 100, "m": 0, "l": {100: {1: 20, 2: 20}}}}
        return {"v": 1, "uid": uid, "rev": 1, "t": 1, "lc": "enUS", "src": src, **fields}

    def share(self, value) -> str:
        raw = value if isinstance(value, bytes) else merge._ser(value).encode()
        return "WCX1:R:" + base64.b64encode(raw).decode()

    def load(self, *lines):
        with tempfile.TemporaryDirectory() as tmp:
            f = Path(tmp) / "u.txt"
            f.write_text("\n".join(lines))
            return merge.load_inputs([f])

    def test_broken_uploads_are_skipped(self):
        def source(**fields):
            up = self.upload(self.UID)
            up["src"][1234].update(fields)
            return self.share(up)

        ser = merge._ser(self.upload(self.UID))
        bomb = zlib.compressobj(9, zlib.DEFLATED, -15)
        cases = {
            "prefix only": "WCX1:",
            "mode only": "WCX1:Z",
            "table as key": self.share(b"{{}n1;}"),
            "true as key": self.share(b"{Tn1;}"),
            "infinite revision": self.share(ser.replace("s3:revn1;", "s3:revninf;").encode()),
            "nan": self.share(ser.replace("s3:revn1;", "s3:revnnan;").encode()),
            "infinite base": self.share(ser.replace("s1:vn1;", "s1:vn2;s4:basen1e999;").encode()),
            "truncated deflate": "WCX1:Z:" + base64.b64encode(bomb.compress(ser.encode()) + bomb.flush(zlib.Z_FULL_FLUSH)).decode(),
        }
        for name, line in cases.items():
            with self.subTest(name):
                snaps, problems = self.load(self.share(self.upload()), line)
                self.assertEqual([s["uid"] for s in snaps], ["aaaa000000000001"])
                self.assertEqual(len(problems), 1)
        for field in ("l", "sp", "zn", "ch", "rp", "cm", "lv", "cl", "qg", "rq", "si", "rg", "qb", "k", "nm"):
            for value in ("x", 5, True, {1: {1: 1}}, {"a": "b"}):
                with self.subTest(field=field, value=value):
                    snaps, _ = self.load(self.share(self.upload()), source(**{field: value}))
                    data, _ = merge.merge(snaps)
                    merge.to_lua(data["sources"])
                    self.assertEqual(len(snaps), 2)
        for field in ("vd", "rc", "np", "tr", "sl", "is", "it", "ah", "ahd", "wq", "wm", "wi", "rl", "fc", "lc"):
            for value in ("x", 5, True, {5: "x"}, {5: {k: "x" for k in ("i", "sp", "f", "s", "r", "lv", "tx", "km", "lg", "cl")}},
                          {5: {k: {1: {1: 1}} for k in ("i", "sp", "f", "s", "r", "cl", "tt", "pf", "fx", "b", "ob", "sn")}}):
                with self.subTest(field=field, value=value):
                    snaps, _ = self.load(self.share(self.upload(self.UID, **{field: value})))
                    data, _ = merge.merge(snaps)
                    merge.to_lua(data["vendors"])
                    self.assertEqual(len(snaps), 1)

    def test_unpacked_size_is_limited(self):
        limit, merge.MAX_UNPACKED = merge.MAX_UNPACKED, 1000
        try:
            c = zlib.compressobj(9, zlib.DEFLATED, -15)
            with self.assertRaisesRegex(ValueError, "too large"):
                merge.decode_share_string("WCX1:Z:" + base64.b64encode(c.compress(b"a" * 5000) + c.flush()).decode())
        finally:
            merge.MAX_UNPACKED = limit

    def test_bool_is_no_number(self):
        up = self.upload()
        up["src"][True] = up["src"][1234]
        self.assertEqual(list(merge.validate(up)["src"]), [1234])
        self.assertIsNone(merge.validate(self.upload(v=True)))
        self.assertIsNone(merge.validate(self.upload(v=2, base=0.5)))

    def rated(self, *counts):
        ups = []
        for i, (n, loot) in enumerate(counts):
            up = self.upload(f"{i:016d}")
            up["src"][1234].update(n=n, l={item: {1: d, 2: d} for item, d in loot.items()})
            ups.append(merge.validate(up))
        return merge.merge(ups)

    def test_a_large_wrong_upload_takes_no_honest_one_with_it(self):
        for honest in (2, 3, 10, 50):
            for n in (100, 1000, 100000):
                with self.subTest(honest=honest, n=n):
                    data, notes = self.rated(*[(200, {100: 40})] * honest, (n, {100: int(n * 0.95)}))
                    self.assertEqual(data["sources"][1234]["n"], 200 * honest)
                    self.assertEqual(data["sources"][1234]["l"][100], [40 * honest, 40 * honest])
                    self.assertEqual(data["rejected"], {f"{honest:016d}": [1234]})
                    self.assertEqual(len(notes), 1)

    def test_two_that_disagree_are_both_kept(self):
        data, _ = self.rated((1000, {100: 200}), (1000, {100: 900}))
        self.assertEqual(data["sources"][1234]["n"], 2000)

    def test_an_item_nobody_else_saw_costs_only_the_item(self):
        data, notes = self.rated(*[(200, {100: 40})] * 3, (1000, {100: 200, 999: 1000}))
        self.assertEqual(data["sources"][1234]["n"], 1600)
        self.assertEqual(set(data["sources"][1234]["l"]), {100})
        self.assertEqual(len(notes), 1)
        data, _ = self.rated(*[(200, {100: 40})] * 3, (200, {100: 40, 999: 2}))
        self.assertIn(999, data["sources"][1234]["l"], "a rare drop")

    def test_rejected_is_in_the_lua_file_only(self):
        data, _ = self.rated(*[(200, {100: 40})] * 3, (1000, {100: 950}))
        with tempfile.TemporaryDirectory() as tmp:
            lua, js = Path(tmp) / "C.lua", Path(tmp) / "d.json"
            merge.write_lua(data, lua)
            merge.write_json(data, js)
            self.assertEqual(merge.read_lua(lua.read_text())["rejected"], {"0" * 15 + "3": {1: 1234}})
            self.assertNotIn("rejected", json.loads(js.read_text()))

    def test_only_data_passes_the_release_check(self):
        now = int(time.time())
        up = self.upload(rl='It"s \\ here', fc="Horde", ah={100: {"t": now, "md": 6}},
                         ahd={100: f"{now // 86400 - 1}:5,6,6,9,3,1"})
        data, _ = merge.merge([merge.validate(up)])
        with tempfile.TemporaryDirectory() as tmp:
            lua = Path(tmp) / "C.lua"
            merge.write_lua(data, lua)
            text = lua.read_text()
        self.assertIn("ipairs", text)
        merge.check_lua(text)
        i = text.index('put("')
        for bad in ("", "os.execute('x')\n" + text, text + "os.execute('x')\n", text[:i] + "print(1)\n" + text[i:],
                    text.replace("return {", "return print(1) or {", 1), text.replace("n=100", "n=(100)", 1),
                    "-- a\rprint(1)\n" + text, "--[=[ a ]=] print(1)\n" + text, "--[[ a\n" + text,
                    text.replace("do WorldCodex", "do print(1) WorldCodex", 1)):
            self.assertNotEqual(bad, text)
            with self.assertRaises(ValueError):
                merge.check_lua(bad)

    def test_one_wrong_clock_does_not_move_the_price_window(self):
        now = int(time.time())
        day = now // 86400

        def prices(uid, item, shift):
            return merge.validate(self.upload(
                uid, rl="Forever", fc="Horde", ah={item: {"t": now + shift * 86400, "md": 6}},
                ahd={item: f"{day + shift}:5,6,6,9,3,1;{day + shift - 1}:5,6,6,9,3,1"}))

        data, _ = merge.merge([prices("aaaa000000000001", 100, 0), prices(self.UID, 555, 400)])
        self.assertEqual(set(merge._lua_prices(data["prices"])), {100})


class MergeDetailTests(unittest.TestCase):
    def merge(self, *uploads, **options):
        base = {"v": 1, "rev": 1, "lc": "enUS", "src": {}}
        ups = [merge.validate({**base, "uid": f"{i:016d}", **up}) for i, up in enumerate(uploads)]
        return merge.merge(ups, **options)[0]

    def test_a_vendor_cost_belongs_to_its_price(self):
        def offer(**e):
            return {"vd": {5: {"nm": "V", "i": {9: e}}}}
        for order in (1, -1):
            data = self.merge(*[offer(p=0, x={77: 3}), offer(p=500)][::order])
            self.assertEqual(data["vendors"][5]["i"][9], {"p": 500, "st": 1, "c": 2})
        data = self.merge(offer(p=0, x={77: 3}), offer(p=0))
        self.assertEqual(data["vendors"][5]["i"][9]["x"], {77: 3})

    def test_a_day_seen_by_several_installations(self):
        def day(**d):
            return {"rl": "F", "fc": "Horde", "ahd": {100: {20000: d}}}
        data = self.merge(day(md=5, c=1), day(md=9, mn=7, q=3, c=3))
        self.assertEqual(data["prices"]["F|Horde"][100]["days"][20000], {"md": 8, "mn": 7, "q": 3, "c": 4})
        data = self.merge(day(md=5, c=0.5), day(md=5, c=0.5))
        self.assertEqual(data["prices"]["F|Horde"][100]["days"][20000]["c"], 2)

    def test_prune_keeps_what_belongs_to_the_rest(self):
        src = {"src": {
            1234: {"nm": "K", "k": "mob", "n": 100, "l": {100: {1: 0, 2: 0}, 101: {1: 5, 2: 5}}, "qb": {100: 40}},
            "quest:1": {"nm": "Q", "k": "quest", "n": 5, "l": {100: {1: 1, 2: 1}, 101: {1: 5, 2: 5}}, "ch": {100: True, 101: True}}}}
        trainer = {"nm": "Robert", "tt": "profession", "pf": "tailoring", "s": {7623: {"c": 5}}}
        data = self.merge({**src, "tr": {777: {**trainer, "nm": "Bob"}}}, {"lc": "deDE", "tr": {777: trainer}})
        thin = merge.prune(data, 2, 1)
        self.assertEqual(thin["names"]["deDE"], {777: "Robert"})
        self.assertEqual(thin["sources"][1234]["qb"], {100: 40})
        self.assertEqual(merge.prune(data, 1, 2)["sources"]["quest:1"]["ch"], {101: True})

    def test_texts_keep_their_language(self):
        old = {5: {"lc": "deDE", "nm": "Titel"}}
        self.assertEqual(merge._lay_web(old, {5: {"lc": "enUS", "xp": [5, 1]}}, "wq")[5]["lc"], "deDE")
        self.assertEqual(merge._lay_web(old, {5: {"lc": "enUS", "nm": "Title"}}, "wq")[5], {"lc": "enUS", "nm": "Title"})

        def item(rev, lc, text, **more):
            return merge.validate({"v": 1, "uid": "a" * 16, "rev": rev, "src": {}, "lc": lc,
                                   "it": {5: {"n": "Thunderfury", "fx": {1: {1: "use", 2: text}}}}, **more})
        for text, lc in (("Schaden", "deDE"), ("Damage", "enUS")):
            state, _ = merge.compose([item(1, "deDE", "Schaden"), item(2, "enUS", text, v=2, base=1)])
            self.assertEqual(state["a" * 16]["it"][5]["lc"], lc)

    def test_an_empty_database_is_not_replaced_by_the_old_one(self):
        self.assertEqual(merge._snapshot_from_file("WorldCodexDB = {}\nItemsDB = { meta = { uid = \"x\" } }")["uid"], None)

    def test_waiting_attempts_of_quest_items(self):
        rec = {"kind": "mob", "loot": {100: {"d": 0, "q": 0}}, "qp": {"Feather": 7}}
        self.assertEqual(merge._shared_loot(rec, 50, {100: {"n": "Feather", "qd": "Feather"}})[1], {100: 7})


class BaseTests(unittest.TestCase):
    def test_mob_base_uses_looted_corpses(self):
        self.assertEqual(merge._base({"kind": "mob", "kills": 30, "lb": 25, "attempts": 24}), 25)
        self.assertEqual(merge._base({"kind": "mob", "kills": 30, "attempts": 24}), 30, "old data: kills")
        self.assertEqual(merge._base({"kind": "mine", "kills": 0, "attempts": 12}), 12)


class MergeTests(unittest.TestCase):
    def snap(self, uid, n, d, rev=1, key=1234):
        return {"uid": uid, "rev": rev, "src": {key: {"nm": "Kobold", "k": "mob", "n": n, "m": 0, "l": {100: [d, d]}, "sp": {}}}}

    def test_sums_and_dedupes_by_uid(self):
        data, rejected = merge.merge([
            self.snap("aaaa0001", 100, 10, rev=1),
            self.snap("aaaa0001", 150, 15, rev=2),
            self.snap("bbbb0002", 100, 12),
        ])
        self.assertEqual(rejected, [])
        self.assertEqual(data["sources"][1234]["n"], 250)
        self.assertEqual(data["sources"][1234]["l"][100][:2], [27, 27])
        self.assertEqual(set(data["contributors"]), {"aaaa0001", "bbbb0002"})

    def test_outlier_rejected(self):
        honest = [self.snap(f"hhhh{i:04d}", 200, 20) for i in range(5)]
        cheat = self.snap("cccc9999", 100, 90)
        data, rejected = merge.merge(honest + [cheat])
        self.assertEqual(len(rejected), 1)
        self.assertIn("cccc9999", rejected[0])
        self.assertEqual(data["sources"][1234]["n"], 1000)

    def test_quest_items_count_only_attempts_with_the_quest(self):
        def up(uid, n, l, qb=None):
            return merge.validate({"v": 1, "uid": uid, "rev": 1, "src": {
                3255: {"nm": "Screecher", "k": "mob", "n": n, "l": l, "qb": qb or {}}}})

        data, rejected = merge.merge([
            up("aaaa0001", 100, {5165: [30, 30, {1: 30}], 100: [10, 10]}, {5165: 60}),
            up("bbbb0002", 50, {100: [5, 5]}, {5165: 4}),  # had the quest, nothing dropped
            up("cccc0003", 400, {100: [40, 40]}),          # never had the quest
            up("dddd0004", 500, {5165: [30, 30], 100: [50, 50]}),         # old addon version: every kill counted
            up("eeee0005", 20, {5165: [0, 0]}, {5165: 0, 999: 10}),
        ])
        self.assertEqual(rejected, [])
        s = data["sources"][3255]
        self.assertEqual(s["n"], 1070)
        self.assertEqual(s["l"][5165][:2], [30, 30])
        self.assertEqual(s["qb"], {5165: 64}, "items that never drop here are left out")
        self.assertEqual(s["l"][100][:2], [105, 105])
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "C.lua"
            merge.write_lua(data, out)
            self.assertEqual(merge.read_lua(out.read_text())["sources"][3255]["qb"], {5165: 64})

    def test_quest_items_from_saved_variables(self):
        db = {"meta": {"uid": "fff000aaa111bbb2", "rev": 1},
              "items": {5165: {"n": "Sunscale Feather", "qd": "Sunscale Feather"},
                        5075: {"n": "Blood Shard", "qd": "Blood Shard", "qx": 2}, 100: {"n": "Linen"},
                        5086: {"n": "Zhevra Hooves", "qd": "Zhevra Hooves"}},
              "sources": {3255: {"kind": "mob", "lb": 50, "kills": 50,
                                 "loot": {5165: {"d": 9, "q": 9}, 5075: {"d": 2, "q": 2}, 100: {"d": 20, "q": 30}},
                                 "qb": {5165: {"n": 12, "d": 5, "q": 5, "h": {1: 5}}, 5086: {"n": 7, "d": 0, "q": 0}}}}}
        s = merge.validate(merge.snapshot_from_saved(db))["src"][3255]
        self.assertEqual(s["l"][5165], [5, 5, {1: 5}])
        self.assertEqual(s["qb"], {5165: 12, 5075: 50, 5086: 7})
        self.assertEqual(s["l"][100][:2], [20, 30])

    def test_lua_output_roundtrip(self):
        snaps = [merge.validate(merge.snapshot_from_saved(merge.parse_saved_variables(SAVED)["ItemsDB"])),
                 merge.validate(merge.decode_share_string(SHARE))]
        data, _ = merge.merge(snaps)
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "Community.lua"
            merge.write_lua(data, out)
            back = merge.read_lua(out.read_text())
        src = back["sources"][1234]
        self.assertEqual(src["n"], 100)
        self.assertEqual(src["l"][100][1], 25)
        self.assertEqual(src["l"][100][2], 35)
        self.assertEqual(back["sources"]["go:1617"]["n"], 17)

    def test_quest_flags_survive_merge(self):
        a = self.snap("aaaa0001", 1, 1, key="quest:155")
        a["src"]["quest:155"].update({"k": "quest", "ch": {100}, "rp": "daily"})
        b = self.snap("bbbb0002", 1, 1, key="quest:155")
        data, _ = merge.merge([a, b])
        src = data["sources"]["quest:155"]
        self.assertEqual(src["n"], 2)
        self.assertEqual(src["ch"], {100: True})
        self.assertEqual(src["rp"], "daily")

    def test_coin_stats_merge(self):
        a = self.snap("aaaa0001", 10, 2)
        a["src"][1234]["cm"] = [4, 10, 15, 90]
        b = self.snap("bbbb0002", 10, 2)
        b["src"][1234]["cm"] = [6, 10, 5, 60]
        data, _ = merge.merge([merge.validate({**a, "v": 1}), merge.validate({**b, "v": 1})])
        self.assertEqual(data["sources"][1234]["cm"], [10, 20, 5, 90])

    def test_stack_histograms_merge(self):
        a = self.snap("aaaa0001", 10, 4)
        a["src"][1234]["l"][100] = [4, 7, {1: 2, 2: 1, 3: 1}]
        b = self.snap("bbbb0002", 10, 3)
        b["src"][1234]["l"][100] = [3, 5, {1: 1, 2: 2}]
        bad = self.snap("cccc0003", 10, 2)
        bad["src"][1234]["l"][100] = [2, 2, {1: 99}]
        snaps = [merge.validate({**x, "v": 1}) for x in (a, b, bad)]
        self.assertEqual(snaps[2]["src"][1234]["l"][100][2], {}, "histogram larger than drops is dropped")
        data, _ = merge.merge(snaps)
        self.assertEqual(data["sources"][1234]["l"][100], [9, 14, {1: 3, 2: 3, 3: 1}])

    def test_new_fields_merge(self):
        a = self.snap("aaaa0001", 10, 2)
        a["src"][1234].update({"lv": [5, 6], "cl": "elite"})
        b = self.snap("bbbb0002", 10, 2)
        b["src"][1234].update({"lv": {1: 4, 2: 7}, "cl": "elite"})
        q = self.snap("cccc0003", 1, 1, key="quest:155")
        q["src"]["quest:155"].update({"k": "quest", "qg": 4000, "qt": "go:4001", "rq": {765: 10}, "si": 99})
        snaps = [merge.validate({**x, "v": 1}) for x in (a, b, q)]
        data, _ = merge.merge(snaps)
        self.assertEqual(data["sources"][1234]["lv"], [4, 7])
        self.assertEqual(data["sources"][1234]["cl"], "elite")
        quest = data["sources"]["quest:155"]
        self.assertEqual((quest["qg"], quest["qt"], quest["rq"], quest["si"]), (4000, "go:4001", {765: 10}, 99))
        bad = merge.validate({**self.snap("dddd0004", 10, 2), "v": 1})
        bad_src = {**bad["src"][1234]}
        self.assertIsNone(merge.validate({"v": 1, "uid": "dddd0004", "src": {1234: {**bad_src, "lv": [9, 2]}}})["src"][1234]["lv"])

    def test_old_snapshot_without_new_fields_merges(self):
        snap = merge.validate(merge.decode_share_string(SHARE))
        self.assertEqual(snap["vd"], {})
        self.assertEqual(snap["rc"], {})
        data, _ = merge.merge([snap])
        self.assertEqual(data["vendors"], {})
        self.assertEqual(data["schema"], merge.SCHEMA)
        self.assertEqual(data["contributors"], {"abc123def4567890": 0})

    def test_vendor_union_and_caps(self):
        a = self.snap("aaaa0001", 10, 2)
        a["lc"] = "enUS"
        a["vd"] = {777: {"nm": "Innkeeper Farley", "sp": {1429: {4040: 2}},
                         "i": {100: {"p": 4, "st": 1}, 765: {"p": 40, "st": 5, "lim": True, "x": {200: 2}}}}}
        b = self.snap("bbbb0002", 10, 2)
        b["lc"] = "deDE"
        b["vd"] = {777: {"nm": "Gastwirt Farley", "sp": {}, "i": {100: {"p": 5, "st": 1}, 2320: {"p": 10}}},
                   "x": {"nm": "bad key", "i": {}}}
        snaps = [merge.validate({**x, "v": 1}) for x in (a, b)]
        self.assertNotIn("x", snaps[1]["vd"], "string vendor key rejected")
        data, _ = merge.merge(snaps)
        v = data["vendors"][777]
        self.assertEqual(set(v["i"]), {100, 765, 2320}, "union of items")
        self.assertEqual(v["i"][100]["p"], 5, "highest price")
        self.assertEqual(v["i"][100]["c"], 2, "seen by two uploads")
        self.assertTrue(v["i"][765]["lim"])
        self.assertEqual(v["i"][765]["x"], {200: 2})
        self.assertEqual(v["nm"], "Innkeeper Farley", "English name is the default")
        self.assertEqual(data["names"]["deDE"]["vendor:777"], "Gastwirt Farley")

    def test_vendor_currency_costs(self):
        a = self.snap("aaaa0001", 10, 2)
        a["lc"] = "enUS"
        a["vd"] = {777: {"nm": "Honor Quartermaster", "sp": {},
                         "i": {250978: {"p": 0, "st": 1, "cu": {1901: 1500, "bad": 3}}},
                         "cy": {1901: {"n": "Honor", "ic": 1455894}, 0: {"n": "zero"}, 7: {"ic": 1}}}}
        b = self.snap("bbbb0002", 10, 2)
        b["lc"] = "deDE"
        b["vd"] = {777: {"nm": "Ehrenrüstmeister", "sp": {},
                         "i": {250978: {"p": 0, "st": 1, "cu": {1901: 1500}}}, "cy": {1901: {"n": "Ehre"}}}}
        snaps = [merge.validate({**x, "v": 1}) for x in (a, b)]
        self.assertEqual(snaps[0]["vd"][777]["i"][250978]["cu"], {1901: 1500})
        self.assertEqual(snaps[0]["vd"][777]["cy"], {1901: {"n": "Honor", "ic": 1455894}}, "bad entries dropped")
        data, _ = merge.merge(snaps)
        self.assertEqual(data["vendors"][777]["i"][250978]["cu"], {1901: 1500})
        self.assertNotIn("cy", data["vendors"][777])
        c = data["currencies"][1901]
        self.assertEqual((c["n"], c["names"]["deDE"], c["ic"]), ("Honor", "Ehre", 1455894))
        self.assertIn("currencies", merge._WEB_ONLY)

    def test_recipe_merge(self):
        a = self.snap("aaaa0001", 10, 2)
        a["rc"] = {2996: {"pf": "tailoring", "mn": 1, "mx": 1, "r": {100: 2}}, "enchant:7418": {"pf": "enchanting", "r": {10940: 1}}}
        b = self.snap("bbbb0002", 10, 2)
        b["rc"] = {2996: {"pf": "tailoring", "mn": 1, "mx": 2, "r": {100: 2}}, "bad": {"pf": "x", "r": {1: 1}}}
        c = self.snap("cccc0003", 10, 2)
        c["rc"] = {2996: {"pf": "tailoring", "mn": 1, "mx": 1, "r": {100: 3}}}
        snaps = [merge.validate({**x, "v": 1}) for x in (a, b, c)]
        self.assertNotIn("bad", snaps[1]["rc"])
        data, _ = merge.merge(snaps)
        r = data["recipes"][2996]
        self.assertEqual(r["r"], {100: 2}, "most common reagent set")
        self.assertEqual((r["mn"], r["mx"]), (1, 2))
        self.assertEqual(data["recipes"]["enchant:7418"]["pf"], "enchanting")

    def test_trainer_merge(self):
        a = self.snap("aaaa0001", 10, 2)
        a["tr"] = {914: {"nm": "Frang", "tt": "class", "cls": "WARRIOR",
                         "s": {6673: {"c": 90, "lv": 6}, "n:Rend (Rank 1)": {"c": 10, "nm": "Rend|r"}}},
                   3004: {"tt": "profession", "pf": "tailoring", "s": {7623: {"c": 50, "sk": 30, "it": 2996}}}}
        b = self.snap("bbbb0002", 10, 2)
        b["tr"] = {914: {"nm": "Frang", "tt": "general", "s": {6673: {"c": 100, "lv": 6}, 845: {"c": 2000, "lv": 20}}},
                   "x": {"tt": "class", "s": {1: {}}}, 5: {"tt": "class", "s": {}}}
        snaps = [merge.validate({**x, "v": 1}) for x in (a, b)]
        self.assertNotIn("x", snaps[1]["tr"])
        self.assertNotIn(5, snaps[1]["tr"], "no services")
        self.assertEqual(snaps[0]["tr"][914]["s"]["n:Rend (Rank 1)"]["nm"], "Rendr")
        data, _ = merge.merge(snaps)
        t = data["trainers"][914]
        self.assertEqual(t["tt"], "class", "a class beats general")
        self.assertEqual(t["cls"], "WARRIOR")
        self.assertEqual(set(t["s"]), {6673, 845, "n:Rend (Rank 1)"}, "union of services")
        self.assertEqual(t["s"][6673]["c"], 100, "highest cost")
        p = data["trainers"][3004]
        self.assertEqual((p["pf"], p["s"][7623]["sk"], p["s"][7623]["it"]), ("tailoring", 30, 2996))
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "C.lua"
            merge.write_lua(data, out)
            back = merge.read_lua(out.read_text(encoding="utf-8"))
        self.assertEqual(back["trainers"][914]["s"][6673]["c"], 100)
        self.assertEqual(back["trainers"][914]["s"]["n:Rend (Rank 1)"]["c"], 10)

    def test_spell_merge(self):
        a = self.snap("aaaa0001", 10, 2)
        a["lc"] = "enUS"
        a["sl"] = {772: {"n": "Rend", "rk": "Rank 2", "ic": 132155, "ds": "Wounds|r the target."}}
        a["rc"] = {2996: {"pf": "tailoring", "mn": 1, "mx": 1, "r": {100: 2}, "sid": 7623}}
        b = self.snap("bbbb0002", 10, 2)
        b["lc"] = "deDE"
        b["sl"] = {772: {"n": "Verwunden", "rk": "Rang 2", "ic": 132155}, "x": {"n": "bad"}, 5: {"rk": "no name"}}
        snaps = [merge.validate({**x, "v": 1}) for x in (a, b)]
        self.assertEqual(set(snaps[1]["sl"]), {772})
        data, _ = merge.merge(snaps)
        sp = data["spells"][772]
        self.assertEqual(sp["n"], "Rend")
        self.assertEqual(sp["names"], {"enUS": "Rend", "deDE": "Verwunden"})
        self.assertEqual(sp["rk"]["deDE"], "Rang 2")
        self.assertEqual(sp["ds"], {"enUS": "Woundsr the target."})
        self.assertEqual(sp["ic"], 132155)
        self.assertEqual(data["recipes"][2996]["sid"], 7623)
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "C.lua"
            merge.write_lua(data, out)
            text = out.read_text(encoding="utf-8")
        self.assertNotIn("Verwunden", text, "spells are website only")
        self.assertNotIn("mn", merge._read_lua_raw(text)["recipes"][2996], "an amount of 1 is not written")
        back = merge.read_lua(text)["recipes"][2996]
        self.assertEqual((back["sid"], back["mn"], back["mx"]), (7623, 1, 1))
        self.assertEqual(merge._lua_recipes({1: {"sid": 5, "mn": 1, "mx": 3}})[1], {"sid": 5, "mx": 3})
        self.assertNotIn("r", back, "the addon reads the reagents of a recipe with a spell id from the client")
        self.assertEqual(merge._lua_recipes({1: {"pf": "x", "r": {100: 2}}})[1]["r"], {100: 2}, "else they stay")

    def test_recipe_items(self):
        def item(name, sc, cl=9):
            return {"n": name, "cl": cl, "sc": sc}

        a = self.snap("aaaa0001", 10, 2)
        a["lc"] = "enUS"
        a["rc"] = {10035: {"pf": "tailoring", "mn": 1, "mx": 1, "r": {100: 2}, "sid": 12089},
                   12695: {"pf": "blacksmithing", "mn": 1, "mx": 1, "r": {100: 2}, "sid": 23632},
                   14146: {"pf": "tailoring", "mn": 1, "mx": 1, "r": {100: 2}, "sid": 18560},
                   "enchant:7418": {"pf": "enchanting", "mn": 1, "mx": 1, "r": {10940: 1}}}
        a["sl"] = {7418: {"n": "Enchant Bracer - Minor Health"}}
        a["it"] = {10035: item("Tuxedo Pants", 1, 4), 10323: item("Pattern: Tuxedo Pants", 2),
                   12695: item("Radiant Gloves", 4, 4), 14146: item("Radiant Gloves", 1, 4),
                   254106: item("Pattern: Radiant Gloves", 2), 555: item("Note: Tuxedo Pants", 0, 12),
                   556: item("Pattern: Unknown", 2)}
        b = self.snap("bbbb0002", 10, 2)
        b["lc"] = "deDE"
        b["sl"] = {7418: {"n": "Armschiene - Schwache Gesundheit"}}
        b["it"] = {38679: item("Formel: Armschiene - Schwache Gesundheit", 8)}
        data, _ = merge.merge([merge.validate({**x, "v": 1}) for x in (a, b)])
        self.assertEqual(data["recipeItems"], {10323: [12089], 254106: [18560], 38679: [7418]})
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "C.lua"
            merge.write_lua(data, out)
            text = out.read_text(encoding="utf-8")
        self.assertIn('put("recipeItems", nil', text)
        self.assertEqual(set(merge.read_lua(text)["recipeItems"]), {10323, 254106, 38679})

    def test_set_merge(self):
        bonuses_en = {1: {"p": 2, "s": 1300970, "tx": "Increases Defense by 7."}, 2: {"p": 4, "s": 1301096}}
        a = self.snap("aaaa0001", 10, 2)
        a["lc"] = "enUS"
        a["is"] = {540: {"n": "Battleplate of Glory", "il": 66, "b": bonuses_en, "i": {1: 273950}}}
        a["it"] = {273951: {"n": "Helm of Glory", "set": 540}}
        b = self.snap("bbbb0002", 10, 2)
        b["lc"] = "deDE"
        b["is"] = {
            540: {"n": "Schlachtrüstung des Ruhms", "b": [{"p": 2, "s": 1300970, "tx": "Erhöht Verteidigung um 7."},
                                                          {"p": 4, "s": 1301096}]},
            "x": {"n": "bad key"},
            7: {"b": [{"p": 99, "s": -1}]},  # nothing valid left
        }
        snaps = [merge.validate({**x, "v": 1}) for x in (a, b)]
        self.assertEqual(set(snaps[1]["is"]), {540})
        data, _ = merge.merge(snaps)
        st = data["sets"][540]
        self.assertEqual(st["n"], "Battleplate of Glory")
        self.assertEqual(st["names"]["deDE"], "Schlachtrüstung des Ruhms")
        self.assertEqual(st["il"], 66)
        self.assertEqual(st["i"], [273950, 273951], "journal pieces and items with the set id")
        self.assertEqual(st["b"][0], {"p": 2, "s": 1300970, "tx": {"enUS": "Increases Defense by 7.",
                                                                    "deDE": "Erhöht Verteidigung um 7."}})
        self.assertEqual(st["b"][1], {"p": 4, "s": 1301096}, "an empty bonus text stays out")
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "C.lua"
            merge.write_lua(data, out)
            text = out.read_text(encoding="utf-8")
            manifest = merge.write_manifest(data, out, Path(tmp) / "m.json")
        self.assertNotIn("Verteidigung", text, "bonus texts are website only")
        lua = merge.read_lua(text)["sets"][540]  # Lua arrays read back as {1: ..} maps
        self.assertNotIn("n", lua, "the addon reads set names from the client")
        self.assertEqual((lua["il"], merge._arr(lua["i"])), (66, [273950, 273951]))
        self.assertEqual(merge._arr(lua["b"]), [{"p": 2, "s": 1300970}, {"p": 4, "s": 1301096}])
        self.assertEqual(manifest["sets"], 1)
        # a later delta replaces the set record
        delta = {**a, "v": 2, "rev": 2, "base": 1, "is": {540: {"n": "Battleplate of Glory", "il": 70}}}
        latest, _ = merge.compose([merge.validate({**a, "v": 1}), merge.validate(delta)])
        self.assertEqual(latest["aaaa0001"]["is"][540]["il"], 70)

    def test_locale_names(self):
        en = self.snap("aaaa0001", 10, 2)
        en["lc"] = "enUS"
        de1 = self.snap("bbbb0002", 30, 6)
        de1["lc"] = "deDE"
        de1["src"][1234]["nm"] = "Kobold-Tunnelratte"
        de2 = self.snap("cccc0003", 30, 6)
        de2["lc"] = "deDE"
        de2["src"][1234]["nm"] = "Kobold-Tunnelratte"
        data, _ = merge.merge([merge.validate({**x, "v": 1}) for x in (en, de1, de2)])
        self.assertEqual(data["sources"][1234]["nm"], "Kobold", "English name wins although fewer kills")
        self.assertEqual(data["names"]["deDE"][1234], "Kobold-Tunnelratte")
        self.assertNotIn("enUS", data["names"], "same as default: not repeated")

    def test_npc_locations_merge(self):
        a = self.snap("aaaa0001", 10, 2)
        a["lc"] = "enUS"
        a["np"] = {6740: {"nm": "Innkeeper Allison", "sp": {1429: {5050: 2}}, "lv": [30, 30], "r": "friendly",
                          "f": {"vendor": True}},
                   "go:4001": {"nm": "Wanted Poster", "sp": {12: {101: 1}}, "f": {"quest": True}}}
        b = self.snap("bbbb0002", 10, 2)
        b["lc"] = "deDE"
        b["np"] = {6740: {"nm": "Gastwirtin Allison", "sp": {1429: {5050: 1, 5051: 4}}, "lv": {1: 29, 2: 31},
                          "r": "friendly", "f": {1: "x", "gossip": True, "evil": True}},
                   "bad key": {"nm": "x"},
                   9998: {"nm": "Stormwind Patrol", "sp": {1453: {2222: 9}}, "r": "friendly"}}
        snaps = [merge.validate({**x, "v": 1}) for x in (a, b)]
        self.assertNotIn("bad key", snaps[1]["np"])
        data, _ = merge.merge(snaps)
        n = data["npcs"][6740]
        self.assertEqual(n["sp"][1429], {5051: 4, 5050: 3})
        self.assertEqual(n["lv"], [29, 31])
        self.assertEqual(n["f"], {"gossip": True, "vendor": True}, "unknown roles dropped")
        self.assertEqual(n["nm"], "Innkeeper Allison")
        self.assertEqual(data["names"]["deDE"][6740], "Gastwirtin Allison")
        self.assertIn("go:4001", data["npcs"])
        self.assertEqual(data["npcs"][9998]["sp"], {}, "sighting locations (no role) are dropped")
        self.assertEqual(data["npcs"][9998]["nm"], "Stormwind Patrol")
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "C.lua"
            merge.write_lua(data, out)
            self.assertEqual(merge._arr(merge.read_lua(out.read_text())["npcs"][6740]["lv"]), [29, 31])

    def test_prices_merge_per_realm_and_faction(self):
        def with_prices(uid, realm, faction, md, days):
            x = self.snap(uid, 10, 2)
            x.update({"rl": realm, "fc": faction, "ah": {100: {"t": 1700000000 + md, "mi": md - 1, "md": md, "mx": md + 5, "q": 3}},
                      "ahd": {100: days}})
            return merge.validate({**x, "v": 1})
        a = with_prices("aaaa0001", "TestRealm", "Alliance", 10, {19700: {"mi": 8, "md": 10, "mn": 11, "mx": 20, "q": 4, "c": 1}})
        b = with_prices("bbbb0002", "TestRealm", "Alliance", 13, {19700: {"mi": 9, "md": 13, "mn": 14, "mx": 30, "q": 2, "c": 2},
                                                                    19701: {"md": 12, "c": 1}})
        c = with_prices("cccc0003", "TestRealm", "Horde", 50, {19700: {"md": 50, "c": 1}})
        d = with_prices("dddd0004", None, None, 99, {})
        self.assertIsNone(d["rl"])
        data, _ = merge.merge([a, b, c, d])
        ally = data["prices"]["TestRealm|Alliance"][100]
        self.assertEqual(ally["last"]["md"], 13, "newest scan")
        day = ally["days"][19700]
        self.assertEqual((day["md"], day["mi"], day["mx"], day["c"]), (12, 8, 30, 3), "weighted by scans")
        self.assertIn(19701, ally["days"])
        scan_day = 1700000010 // 86400
        self.assertEqual(ally["days"][scan_day]["c"], 2, "each upload's latest scan is a day of its own")
        self.assertEqual(data["prices"]["TestRealm|Horde"][100]["last"]["md"], 50, "factions kept apart")
        self.assertEqual(len(data["prices"]), 2, "prices without realm are left out")
        with tempfile.TemporaryDirectory() as tmp:
            merge.write_lua(data, Path(tmp) / "C.lua")
            lua = merge._read_lua_raw((Path(tmp) / "C.lua").read_text())
            self.assertEqual(set(lua["prices"]), {"*"}, "one pooled price table")
            shipped = lua["prices"]["*"][100]
            self.assertEqual(shipped["n"], 2, "two days in the window; the latest scans are older than it")
            self.assertEqual(shipped["md"], 12, "median over the days of every realm and faction")
            self.assertNotIn("t", shipped, "the common scan time is written once")
            self.assertEqual(lua["priceTime"], 1700000050)
            back = merge.read_lua((Path(tmp) / "C.lua").read_text())
            self.assertEqual(back["prices"]["*"][100], {"median": {**shipped, "t": 1700000050}})
            luajit = shutil.which("luajit") or shutil.which("lua5.1")
            if luajit:  # loading the file gives every entry its t again, also under the market aliases
                script = Path(tmp) / "check.lua"
                script.write_text("dofile(arg[1]); local p = WorldCodex_CommunityData.prices; "
                                  "assert(p['*'][100].t == 1700000050 and p['TestRealm|Horde'][100].t == 1700000050)")
                res = subprocess.run([luajit, str(script), str(Path(tmp) / "C.lua")], capture_output=True, text=True)
                self.assertEqual(res.returncode, 0, res.stderr)
            merge.write_lua(data, Path(tmp) / "C.lua", price_days=0)
            self.assertEqual(merge._read_lua_raw((Path(tmp) / "C.lua").read_text())["prices"], {}, "0 = no prices")
            merge.write_json(data, Path(tmp) / "d.json")
            self.assertIn("TestRealm|Alliance", (Path(tmp) / "d.json").read_text())

    def test_lua_prices_are_medians_of_recent_days(self):
        day = 20000
        prices = {"F|Horde": {
            # five days, one absurd outlier: the median ignores it
            1: {"last": {"t": (day + 4) * 86400 + 600, "md": 5000, "mi": 1, "mx": 9999, "q": 1},
                "days": {day + i: {"md": md, "mi": md - 1, "mx": md + 5, "mn": md, "q": 10} for i, md in
                         enumerate([100, 110, 90, 105])}},
            # only the latest scan (share string) on one day: too little to ship
            2: {"last": {"t": (day + 4) * 86400, "md": 7}},
            # history outside the 14-day window
            3: {"days": {day - 30: {"md": 1}, day - 29: {"md": 2}}},
        }}
        out = merge._lua_prices(prices, 14, 2)
        self.assertEqual(set(out), {1})
        self.assertEqual(out[1]["n"], 5, "four rollups plus the latest scan's own day")
        self.assertEqual(out[1]["md"], 105, "median, not the outlier of the latest scan")
        self.assertEqual(out[1]["t"], (day + 4) * 86400 + 600, "time of the newest scan")
        self.assertEqual(out[1]["q"], 10)
        self.assertEqual(set(merge._lua_prices(prices, 14, 1)), {1, 2}, "min days 1 ships single scans")
        self.assertEqual(set(merge._lua_prices(prices, 60, 2)), {1, 3}, "a wider window")
        self.assertEqual(merge._lua_prices(prices, 0, 2), {})
        # the other faction's market: its days count for the same pooled price
        prices["F|Alliance"] = {2: {"days": {day + 1: {"md": 9}}}, 1: {"days": {day + 2: {"md": 300}}}}
        pooled = merge._lua_prices(prices, 14, 2)
        self.assertEqual(pooled[2]["n"], 2, "a day of each faction")
        self.assertEqual(pooled[2]["md"], 7, "of two points the cheaper one")
        self.assertEqual(pooled[1]["n"], 5, "the same day in two markets is one day")
        self.assertEqual(pooled[1]["md"], 105, "but two points of the median: the lower one")

    def test_items_merge_with_names_per_language(self):
        en = self.snap("aaaa0001", 10, 2)
        en.update({"lc": "enUS", "it": {2589: {"n": "Linen Cloth", "ql": 1, "v": 13, "ic": 132889, "sk": 20, "eq": "INVTYPE_X1"}}})
        de = self.snap("bbbb0002", 10, 2)
        de.update({"lc": "deDE", "it": {2589: {"n": "Leinenstoff", "ql": 1, "v": 13, "ic": 132889}, -5: {"n": "bad"}}})
        snaps = [merge.validate({**x, "v": 1}) for x in (en, de)]
        self.assertNotIn(-5, snaps[1]["it"])
        self.assertNotIn("eq", snaps[0]["it"][2589], "invalid slot token dropped")
        data, _ = merge.merge(snaps)
        item = data["items"][2589]
        self.assertEqual(item["n"], "Linen Cloth")
        self.assertEqual(item["names"], {"enUS": "Linen Cloth", "deDE": "Leinenstoff"})
        self.assertEqual((item["ql"], item["v"], item["ic"], item["sk"]), (1, 13, 132889, 20))

    def test_items_ship_in_the_lua_file(self):
        en = self.snap("aaaa0001", 10, 2)
        en.update({"lc": "enUS", "it": {2589: {"n": "Linen Cloth", "ql": 1, "v": 13, "ic": 132889, "il": 5, "bd": 0},
                                        3000: {"n": "Gnoll\r\nSword", "ql": 2, "cl": 2, "du": 45, "un": 1, "bd": 2, "sk": 5, "us": 439,
                                               "wd": [5, 10, 2600], "fx": [["use", "Use: x"]],
                                               "st": {"RESISTANCE0_NAME": 7, "ITEM_MOD_STAMINA_SHORT": 3}}}})
        de = self.snap("bbbb0002", 10, 2)
        de.update({"lc": "deDE", "it": {2589: {"n": "Leinenstoff", "ql": 1, "v": 13}}})
        data, _ = merge.merge([merge.validate({**x, "v": 1}) for x in (en, de)])
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "C.lua"
            merge.write_lua(data, out)
            text = out.read_text()
            raw = merge._read_lua_raw(text)
            self.assertEqual(set(raw["items"][2589]), {"n", "ql", "il", "_"}, "list facts plain, the rest packed")
            self.assertNotIn("cl", raw["items"][3000], "class, subclass, slot and icon come from the client")
            self.assertEqual(raw["items"][2589]["n"], "Linen Cloth")
            self.assertEqual(raw["inames"], {"deDE": {2589: "Leinenstoff"}}, "other names per locale")
            back = merge.read_lua(text)
            self.assertEqual(back["items"][2589]["names"], {"deDE": "Leinenstoff"})
            self.assertEqual(back["items"][2589]["v"], 13)
            self.assertNotIn("ic", back["items"][2589])
            sword = back["items"][3000]
            self.assertEqual(sword["n"], data["items"][3000]["n"], "control characters survive the Lua file")
            self.assertEqual(raw["statKeys"], {1: "ITEM_MOD_STAMINA_SHORT", 2: "RESISTANCE0_NAME"})
            self.assertIn("s2:st{n1;n3;n2;n7;}", raw["items"][3000]["_"], "stats by their position in statKeys")
            self.assertEqual(sword["st"], {"RESISTANCE0_NAME": 7, "ITEM_MOD_STAMINA_SHORT": 3})
            self.assertEqual(merge._arr(sword["wd"]), [5, 10, 2600], "weapon damage ships")
            self.assertFalse({"fx", "du", "un", "sk", "us"} & set(sword), "the addon does not need them from the file")
            kept = data["items"][3000]
            self.assertEqual([kept[f] for f in ("du", "un", "sk", "us")], [45, 1, 5, 439], "the website's JSON keeps them")
            self.assertEqual(kept["fx"]["enUS"], [["use", "Use: x"]])
            self.assertEqual(data["items"][2589]["bd"], 0)
            self.assertEqual(sword["bd"], 2)
            self.assertNotIn("bd", back["items"][2589], "no binding is not written")
            self.assertNotIn("statKeys", back)
            merge.check_lua(text)
            self.assertNotIn("inames", back)
            luajit = shutil.which("luajit") or shutil.which("lua5.1")
            if luajit:
                check = ("dofile(arg[1]); local c = WorldCodex_CommunityData; "
                         "assert(c.items[2589].n == 'Linen Cloth'); assert(c.inames.deDE[2589] == 'Leinenstoff'); "
                         "assert(c.statKeys[2] == 'RESISTANCE0_NAME')")
                script = Path(tmp) / "check.lua"
                script.write_text(check)
                res = subprocess.run([luajit, str(script), str(out)], capture_output=True, text=True)
                self.assertEqual(res.returncode, 0, res.stderr)

    def test_saved_variables_carry_prices_items_and_realm(self):
        db = merge.parse_saved_variables(SAVED)["ItemsDB"]
        db["meta"].update({"realm": "TestRealm", "faction": "Horde", "locale": "deDE"})
        db["ah"] = {100: {"last": {"t": 1700000000, "mi": 5, "md": 7, "mx": 9, "q": 2},
                          "days": {19675: {"mi": 5, "md": 7, "mn": 7, "mx": 9, "q": 2, "c": 1}}}}
        db["items"] = {100: {"n": "Leinenstoff", "ql": 1, "v": 13, "src": {1234: True}}}
        snap = merge.validate(merge.snapshot_from_saved(db))
        self.assertEqual((snap["rl"], snap["fc"], snap["lc"]), ("TestRealm", "Horde", "deDE"))
        self.assertEqual(snap["ah"][100]["md"], 7)
        self.assertEqual(snap["ahd"][100][19675]["c"], 1)
        # newer saved files keep the history as one string per item (Prices.EncodeDays)
        db["ah"][100] = {"last": db["ah"][100]["last"], "hd": "19674:4,6.5,6,8,3,2;19675:5,7,7,9,2,1;x:1;19676:,,"}
        hist = merge.validate(merge.snapshot_from_saved(db))["ahd"][100]
        self.assertEqual(set(hist), {19674, 19675}, "broken entries are skipped")
        self.assertEqual(hist[19674], {"mi": 4, "md": 6, "mn": 6, "mx": 8, "q": 3, "c": 2}, "whole copper after validation")
        self.assertEqual(snap["it"][100], {"n": "Leinenstoff", "ql": 1, "v": 13, "lc": "deDE"})

    def test_min_d_prunes_rare_pairs(self):
        a = self.snap("aaaa0001", 100, 1)
        a["src"][1234]["l"][200] = [5, 5]
        data, _ = merge.merge([merge.validate({**a, "v": 1})], min_d=2)
        self.assertEqual(set(data["sources"][1234]["l"]), {200})

    def test_large_dataset_is_chunked_and_loads_in_lua(self):
        snap = {"v": 1, "uid": "bigbig0001", "rev": 3, "lc": "enUS", "src": {}}
        for k in range(1, 3501):
            snap["src"][k] = {"nm": f"Mob {k}", "k": "mob", "n": 100 + k, "m": 1000 + k,
                              "l": {10000 + (k * 7) % 5000: [k % 50 + 1, k % 50 + 1], 20000 + k: [1, 2]}, "sp": {}}
        data, _ = merge.merge([merge.validate(snap)])
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "Community.lua"
            merge.write_lua(data, out)
            text = out.read_text()
            self.assertGreater(text.count('put("sources"'), 1, "sources split into chunks")
            back = merge.read_lua(text)
            self.assertEqual(len(back["sources"]), 3500)
            self.assertEqual(back["sources"][3500]["n"], 3600)
            manifest = merge.write_manifest(data, out, Path(tmp) / "m.json")
            self.assertEqual(manifest["sources"], 3500)
            self.assertEqual(manifest["bytes"], len(out.read_bytes()))
            luajit = shutil.which("luajit") or shutil.which("lua5.1")
            if luajit:
                check = ("dofile(arg[1]); local n = 0; for _ in pairs(WorldCodex_CommunityData.sources) do n = n + 1 end; "
                         "assert(n == 3500, n); assert(WorldCodex_CommunityData.sources[3500].n == 3600)")
                script = Path(tmp) / "check.lua"
                script.write_text(check)
                res = subprocess.run([luajit, str(script), str(out)], capture_output=True, text=True)
                self.assertEqual(res.returncode, 0, res.stderr)

    def test_the_same_kill_uploaded_twice_counts_once(self):
        """Uploads carry lifetime totals and the installation id: uploading again (share string and
        SavedVariables file, minutes apart) replaces the earlier upload instead of adding to it."""
        db = merge.parse_saved_variables(SAVED)["ItemsDB"]
        first = merge.validate(merge.snapshot_from_saved(db))
        again = merge.validate(merge.snapshot_from_saved(db))
        data, _ = merge.merge([first, again])
        self.assertEqual(data["sources"][1234]["n"], 60, "one upload's worth of kills, not two")
        self.assertEqual(data["sources"][1234]["l"][100][0], 15)
        # one more kill later: the newer upload (higher rev) replaces the older one, also when the
        # older file arrives last
        db2 = merge.parse_saved_variables(SAVED)["ItemsDB"]
        db2["meta"]["rev"] = 8
        db2["sources"][1234]["kills"] = 61
        db2["sources"][1234]["attempts"] = 59
        newer = merge.validate(merge.snapshot_from_saved(db2))
        data, _ = merge.merge([newer, first])
        self.assertEqual(data["sources"][1234]["n"], 61, "the newer upload, not both")
        self.assertEqual(data["contributors"], {"fff000aaa111bbb2": 8})

    def delta(self, uid, base, rev, src, **extra):
        return merge.validate({"v": 2, "uid": uid, "base": base, "rev": rev, "src": src, **extra})

    def mob(self, n, d, name="Kobold"):
        return {"nm": name, "k": "mob", "n": n, "m": 0, "l": {100: [d, d]}, "sp": {}}

    def test_delta_is_laid_over_the_upload_it_builds_on(self):
        full = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 10,
                               "src": {1234: self.mob(50, 5), 5678: self.mob(20, 2, "Murloc")}})
        changes = self.delta("aaaa0001", 10, 15, {1234: self.mob(60, 7)})
        self.assertEqual(changes["base"], 10)
        data, notes = merge.merge([changes, full])
        self.assertEqual(notes, [])
        self.assertEqual(data["sources"][1234]["n"], 60, "changed record replaced, not added")
        self.assertEqual(data["sources"][1234]["l"][100][0], 7)
        self.assertEqual(data["sources"][5678]["n"], 20, "unchanged record kept from the earlier upload")
        self.assertEqual(data["contributors"], {"aaaa0001": 15})

    def test_delta_of_another_language_keeps_older_names_in_theirs(self):
        full = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 10, "lc": "deDE",
                               "src": {1234: self.mob(50, 5, "Kobold-Tunnelratte"), 5678: self.mob(20, 2, "Murlocjäger")}})
        changes = self.delta("aaaa0001", 10, 15, {1234: self.mob(60, 7, "Kobold Tunnel Rat")}, lc="enUS")
        data, _ = merge.merge([full, changes])
        self.assertEqual(data["sources"][1234]["nm"], "Kobold Tunnel Rat")
        self.assertEqual(data["sources"][5678]["nm"], "Murlocjäger")
        self.assertEqual(data["names"].get("deDE"), None, "the default name is the only one")
        self.assertNotIn("enUS", data["names"], "the German name was not relabelled English")

    def test_delta_after_a_language_switch_keeps_unchanged_names_in_their_language(self):
        full = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 10, "lc": "deDE",
                               "src": {1234: self.mob(50, 5, "Kobold-Tunnelratte")},
                               "it": {100: {"n": "Leinenstoff"}}})
        # switched to English: the addon re-sends the record with the name it saved in German
        changes = self.delta("aaaa0001", 10, 15, {1234: self.mob(60, 7, "Kobold-Tunnelratte")}, lc="enUS",
                             it={100: {"n": "Leinenstoff"}, 101: {"n": "Wool Cloth"}})
        english = merge.validate({"v": 1, "uid": "bbbb0002", "rev": 1, "lc": "enUS",
                                  "src": {1234: self.mob(10, 1, "Kobold Tunnel Rat")}})
        data, _ = merge.merge([full, changes, english])
        self.assertEqual(data["sources"][1234]["nm"], "Kobold Tunnel Rat")
        self.assertEqual(data["sources"][1234]["n"], 70, "the delta's counts still apply")
        self.assertEqual(data["names"]["deDE"][1234], "Kobold-Tunnelratte")
        self.assertNotIn("enUS", data["names"])
        self.assertEqual(data["items"][100]["names"], {"deDE": "Leinenstoff"})
        self.assertEqual(data["items"][101]["names"], {"enUS": "Wool Cloth"}, "new records take the new language")

    def web(self, uid, rev, base=None, lc="enUS", **sections):
        return merge.validate({"v": 2 if base else 1, "uid": uid, "rev": rev, "base": base, "lc": lc,
                               "src": {1234: self.mob(50, 5)}, **sections})

    def test_website_data_is_cleaned_and_merged(self):
        a = self.web("aaaa0001", 10, wq={155: {"tx": {"d": "Hello $N", "x": "dropped", "c": 5},
                                               "ob": {1: {"t": "monster", "n": 10, "tx": "Kobold slain"}},
                                               "km": {1: {1234: 3, -1: 2}}, "xp": [1200, 12]}},
                     wm={1234: {"ct": 7, "ab": {9053: 4, 0: 1}}},
                     wi={300: {"ur": ["Classes: Mage"], "sx": {-12: 2}, "sn": {-12: "Robe of the Bear"}}})
        self.assertEqual(a["wq"][155]["tx"], {"d": "Hello $N"})
        self.assertEqual(a["wq"][155]["km"], {1: {1234: 3, -1: 2}})
        self.assertEqual(a["wm"][1234]["ab"], {9053: 4}, "spell id 0 dropped")
        self.assertEqual(a["wq"][155]["lc"], "enUS", "the upload's language")
        b = self.web("bbbb0002", 5, lc="deDE", wq={155: {"tx": {"d": "Hallo $N"}, "km": {1: {1234: 1}}, "xp": [1500, 8],
                                                          "ob": [{"t": "monster", "n": 10, "tx": "Kobold getötet"}]}},
                     wm={1234: {"ct": 7, "cf": 2, "ab": {9053: 1, 133: 1}}})
        data, _ = merge.merge([a, b])
        q = data["questinfo"][155]
        self.assertEqual(q["tx"], {"enUS": {"d": "Hello $N", "ob": ["Kobold slain"]},
                                   "deDE": {"d": "Hallo $N", "ob": ["Kobold getötet"]}})
        self.assertEqual(q["ob"], [{"t": "monster", "n": 10}])
        self.assertEqual(q["km"], {1: {1234: 4, -1: 2}})
        self.assertEqual(q["xp"], [1500, 8], "the reward at the lowest player level")
        self.assertEqual(data["mobinfo"][1234], {"ct": 7, "cf": 2, "ab": {9053: 5, 133: 1}})
        self.assertEqual(data["iteminfo"][300], {"sx": {-12: 2}, "ur": {"enUS": ["Classes: Mage"]},
                                                 "sn": {"enUS": {-12: "Robe of the Bear"}}})
        with tempfile.TemporaryDirectory() as tmp:
            merge.write_lua(data, Path(tmp) / "C.lua")
            merge.write_json(data, Path(tmp) / "d.json")
            self.assertNotIn("mobinfo", (Path(tmp) / "C.lua").read_text(), "website only")
            self.assertIn('"mobinfo"', (Path(tmp) / "d.json").read_text())

    def test_creature_facts_and_reputation_merge(self):
        a = self.web("aaaa0001", 10, np={1234: {"nm": "Kobold", "ct": 7, "ab": {9053: 4, 0: 1}, "ko": {200: {1: 3}},
                                                "ls": 1000, "rz": {1429: 2, -36: 1}, "cl": "rare"}})
        a["src"][1234]["rg"] = {72: [4, 100]}
        a["src"][1234]["sp"] = {1429: {4040: 2}}
        b = self.web("bbbb0002", 5, np={1234: {"ct": 7, "cf": 2, "ab": {9053: 1}, "ko": {200: {1: 1}, "x": {1: 1}},
                                             "ls": 2000, "rz": {1429: 1}}})
        b["src"][1234]["rg"] = {72: [1, 25], 73: [2, -20]}
        bad = merge.validate({"v": 1, "uid": "cccc0003", "rev": 1, "src": {1234: {"n": 5, "rg": {72: [0, 5], 74: [1, 1.5]}}},
                              "np": {1234: {"ab": {9053: -1}, "ko": {200: {11: 1}}, "ls": "x"}}})
        self.assertNotIn("rg", {k: v for k, v in bad["src"][1234].items() if v})
        self.assertEqual({k for k, v in bad["np"][1234].items() if v}, set(), "every bad fact dropped")
        self.assertEqual(a["np"][1234]["ab"], {9053: 4}, "spell id 0 dropped")
        data, _ = merge.merge([a, b])
        n = data["npcs"][1234]
        self.assertEqual(n["ct"], 7)
        self.assertEqual(n["cf"], 2)
        self.assertEqual(n["ab"], {9053: 5})
        self.assertEqual(n["ko"], {200: {1: 4}})
        self.assertEqual(n["ls"], 2000, "the latest sighting")
        self.assertEqual(n["rz"], {1429: 3, -36: 1})
        self.assertEqual(data["sources"][1234]["rg"], {72: [5, 125], 73: [2, -20]})
        # the website keeps its mobinfo / questinfo km, now from the NPC records
        self.assertEqual(data["mobinfo"][1234], {"ct": 7, "cf": 2, "ab": {9053: 5}})
        self.assertEqual(data["questinfo"][200]["km"], {1: {1234: 4}})
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "C.lua"
            merge.write_lua(data, out)
            raw = merge._read_lua_raw(out.read_text())
            self.assertEqual(merge._parse_ser(raw["zx"][1429].encode())[0], {1: 1234}, "zone index")
            self.assertEqual(merge._parse_ser(raw["rx"][73].encode())[0], {1: 1234}, "faction index")
            back = merge.read_lua(out.read_text())
            self.assertNotIn("zx", back)
            self.assertEqual(back["npcs"][1234]["ko"], {200: {1: 4}})
            self.assertEqual(back["sources"][1234]["rg"][72], {1: 5, 2: 125})

    def test_older_uploads_with_mobs_in_website_data_count_once(self):
        old = self.web("aaaa0001", 10, wm={1234: {"ct": 7, "ab": {9053: 4}}}, wq={200: {"km": {1: {1234: 3}}}})
        # the same installation after the update: the addon moved its website data into the NPC record
        new = self.web("aaaa0001", 20, np={1234: {"ct": 7, "ab": {9053: 5}, "ko": {200: {1: 3}}}})
        data, _ = merge.merge([old, new])
        self.assertEqual(data["mobinfo"][1234]["ab"], {9053: 5}, "the larger count of one installation, not the sum")
        self.assertEqual(data["questinfo"][200]["km"], {1: {1234: 3}})

    def test_creature_facts_from_saved_variables(self):
        snap = merge.snapshot_from_saved({"meta": {"uid": "aaaa0001", "rev": 3},
                                          "sources": {"quest:5": {"kind": "quest", "attempts": 2, "loot": {},
                                                                  "rg": {72: {1: 2, 2: 500}}}},
                                          "npcs": {1234: {"nm": "Kobold", "ct": 7, "ab": {9053: 2}}}})
        clean = merge.validate(snap)
        self.assertEqual(clean["np"][1234]["ab"], {9053: 2})
        self.assertEqual(clean["src"]["quest:5"]["rg"], {72: [2, 500]})

    def test_website_data_dropped_by_the_addon_is_kept_from_earlier_uploads(self):
        full = self.web("aaaa0001", 10, wq={155: {"tx": {"d": "Hello"}, "xp": [1200, 12]}},
                        wm={1234: {"ct": 7, "ab": {9053: 5}}, 5678: {"ct": 1}})
        # the player dropped the uploaded website data; the mob was seen casting again afterwards
        delta = self.web("aaaa0001", 20, base=10, wm={1234: {"ct": 7, "ab": {9053: 2, 133: 1}}})
        newer_full = self.web("aaaa0001", 30, wi={300: {"sx": {-12: 1}}})
        data, notes = merge.merge([newer_full, delta, full])
        self.assertEqual(notes, [])
        self.assertEqual(data["questinfo"][155]["tx"], {"enUS": {"d": "Hello"}}, "not in the later uploads: kept")
        self.assertEqual(data["mobinfo"][1234]["ab"], {9053: 5, 133: 1}, "counts that start again never shrink")
        self.assertEqual(data["mobinfo"][5678], {"ct": 1})
        self.assertEqual(data["iteminfo"][300]["sx"], {-12: 1})
        # texts in another language replace the record's texts
        german = self.web("aaaa0001", 40, base=30, lc="deDE", wq={155: {"tx": {"c": "Gut gemacht"}}})
        data, _ = merge.merge([full, delta, newer_full, german])
        self.assertEqual(data["questinfo"][155]["tx"], {"deDE": {"c": "Gut gemacht"}})
        self.assertEqual(data["questinfo"][155]["xp"], [1200, 12])

    def test_quests_in_the_log_reach_the_website(self):
        lg = {"lv": 18, "sg": 3, "tg": 1, "el": 1, "rw": {2000: 1, -5: 1}, "mo": 250, "xp": [1450, 20],
              "qg": 4000, "qt": "go:77", "rq": {2001: 4}, "sp": {1429: {4263: 1}}, "rs": [133, "x"], "lv2": 5}
        a = self.web("aaaa0001", 10, wq={200: {"nm": "The Candles", "hd": "Westfall", "lg": lg}})
        self.assertEqual(a["wq"][200]["lg"], {"lv": 18, "sg": 3, "tg": 1, "el": 1, "rw": {2000: 1}, "mo": 250,
                                              "xp": [1450, 20], "qg": 4000, "qt": "go:77", "rq": {2001: 4},
                                              "sp": {1429: {4263: 1}}, "rs": [133]}, "bad values and fields dropped")
        # the same installation after dropping its website data: a later read without the turn-in NPC keeps it
        later = self.web("aaaa0001", 20, base=10, wq={200: {"lg": {"lv": 18, "sg": 3, "mo": 300}}})
        b = self.web("bbbb0002", 5, lc="deDE", wq={200: {"nm": "Die Kerzen", "lg": {"lv": 18, "sg": 2, "mo": 300,
                                                                                   "xp": [900, 12],
                                                                                   "sp": {1429: {4263: 2}}}}})
        data, _ = merge.merge([a, later, b])
        q = data["questinfo"][200]
        self.assertEqual(q["tx"], {"enUS": {"nm": "The Candles", "hd": "Westfall"}, "deDE": {"nm": "Die Kerzen"}})
        self.assertEqual(q["lg"]["qt"], "go:77", "kept from the earlier upload")
        self.assertEqual(q["lg"]["mo"], 300)
        self.assertEqual(q["lg"]["sp"], {1429: {4263: 3}}, "start spots summed")
        self.assertEqual(q["xp"], [900, 12], "log XP at the lowest player level")
        self.assertNotIn("xp", q["lg"])
        self.assertNotIn("quest:200", data["sources"], "no source before a turn-in")

    def test_website_data_from_saved_variables(self):
        snap = merge.snapshot_from_saved({"meta": {"uid": "aaaa0001", "rev": 3, "locale": "deDE"},
                                          "web": {"q": {155: {"lc": "deDE", "tx": {"d": "Hallo"}, "rv": 3}},
                                                  "m": {1234: {"ct": 7, "rv": 2}}, "i": {}}})
        clean = merge.validate(snap)
        self.assertEqual(clean["wq"][155], {"tx": {"d": "Hallo"}, "lc": "deDE"})
        self.assertEqual(clean["wm"][1234], {"ct": 7, "lc": "deDE"})

    def test_trainer_names_prefer_english(self):
        de = self.snap("aaaa0001", 10, 2)
        de.update({"lc": "deDE", "tr": {914: {"nm": "Frang", "tt": "class", "s": {"n:Verwunden": {"nm": "Verwunden"}}}}})
        de2 = self.snap("cccc0003", 10, 2)
        de2.update({"lc": "deDE", "tr": {914: {"nm": "Frang", "tt": "class", "s": {"n:Verwunden": {"nm": "Verwunden"}}},
                                         915: {"nm": "Lehrerin", "tt": "general", "s": {1: {}}}}})
        en = self.snap("bbbb0002", 10, 2)
        en.update({"lc": "enUS", "tr": {914: {"nm": "Frang", "tt": "class", "s": {"n:Verwunden": {"nm": "Rend"}}}}})
        data, _ = merge.merge([merge.validate({**x, "v": 1}) for x in (de, de2, en)])
        self.assertEqual(data["trainers"][914]["s"]["n:Verwunden"]["nm"], "Rend", "English beats a German majority")
        self.assertEqual(data["trainers"][915]["nm"], "Lehrerin", "no English name: another language as fallback")
        self.assertEqual(data["trainers"][914]["names"], {"deDE": "Frang", "enUS": "Frang"}, "untranslated NPC name kept")
        with tempfile.TemporaryDirectory() as tmp:
            merge.write_lua(data, Path(tmp) / "C.lua")
            back = merge.read_lua((Path(tmp) / "C.lua").read_text(encoding="utf-8"))
        self.assertNotIn("names", back["trainers"][914], "names per record are for the website only")
        self.assertNotIn("names", back["trainers"][914]["s"]["n:Verwunden"], "service names too")

    def test_trainer_names_per_language(self):
        de = self.snap("aaaa0001", 10, 2)
        de.update({"lc": "deDE", "tr": {914: {"nm": "Lehrer", "tt": "class",
                                              "s": {"n:Verwunden": {"nm": "Verwunden"}, "n:Rend": {"nm": "Rend"}}},
                                        916: {"nm": "Frang", "tt": "general", "s": {1: {}}}}})
        en = self.snap("bbbb0002", 10, 2)
        en.update({"lc": "enUS", "tr": {914: {"nm": "Trainer", "tt": "class",
                                              "s": {"n:Verwunden": {"nm": "Rend"}, "n:Rend": {"nm": "Rend"}}},
                                        916: {"nm": "Frang", "tt": "general", "s": {1: {}}}},
                   "np": {916: {"nm": "Frang", "f": {"trainer": True}}}})
        data, _ = merge.merge([merge.validate({**x, "v": 1}) for x in (de, en)])
        s = data["trainers"][914]["s"]
        self.assertEqual(s["n:Verwunden"]["names"], {"deDE": "Verwunden", "enUS": "Rend"})
        self.assertEqual(s["n:Rend"]["names"], {"deDE": "Rend", "enUS": "Rend"}, "the same name in two languages is kept")
        self.assertNotIn("names", data["trainers"][916]["s"][1], "no name, no names")
        self.assertEqual(data["trainers"][914]["names"], {"deDE": "Lehrer", "enUS": "Trainer"})
        self.assertEqual(data["names"]["deDE"][914], "Lehrer", "a trainer's other names like an NPC's")
        self.assertNotIn(916, data["names"].get("deDE", {}), "the same name in another language is not repeated")
        self.assertNotIn("enUS", data["names"])
        with tempfile.TemporaryDirectory() as tmp:
            merge.write_json(data, Path(tmp) / "d.json")
            js = json.loads((Path(tmp) / "d.json").read_text(encoding="utf-8"))
        self.assertEqual(js["trainers"]["914"]["s"]["n:Rend"]["names"], {"deDE": "Rend", "enUS": "Rend"})

    def test_record_language_wins_over_the_upload_language(self):
        snap = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 1, "lc": "enUS", "src": {
            1234: self.mob(10, 1, "Kobold Tunnel Rat"),
            5678: {**self.mob(10, 1, "Murlocjäger"), "lc": "deDE"},
        }, "vd": {77: {"nm": "Händlerin", "lc": "deDE", "sp": {}, "i": {}}},
           "it": {100: {"n": "Leinenstoff", "lc": "deDE"}}, "sl": {133: {"n": "Feuerball", "lc": "deDE"}}})
        self.assertEqual((snap["src"][1234]["lc"], snap["src"][5678]["lc"]), ("enUS", "deDE"))
        other = merge.validate({"v": 1, "uid": "bbbb0002", "rev": 1, "lc": "enUS",
                                "src": {5678: self.mob(10, 1, "Murloc Hunter")},
                                "vd": {77: {"nm": "Trader", "sp": {}, "i": {}}}})
        data, _ = merge.merge([snap, other])
        self.assertEqual(data["sources"][5678]["nm"], "Murloc Hunter")
        self.assertEqual(data["vendors"][77]["nm"], "Trader")
        self.assertEqual(data["names"]["deDE"][5678], "Murlocjäger")
        self.assertNotIn(5678, data["names"].get("enUS", {}))
        self.assertEqual(data["names"]["deDE"]["vendor:77"], "Händlerin")
        self.assertEqual(data["items"][100]["names"], {"deDE": "Leinenstoff"})
        self.assertEqual(data["spells"][133]["names"], {"deDE": "Feuerball"})
        # saved files: the record's lc comes along
        db = merge.parse_saved_variables(SAVED)["ItemsDB"]
        db["meta"]["locale"] = "enUS"
        db["sources"][1234]["lc"] = "deDE"
        snap = merge.validate(merge.snapshot_from_saved(db))
        self.assertEqual((snap["src"][1234]["lc"], snap["src"]["go:1617"]["lc"]), ("deDE", "enUS"))

    def test_old_uploads_with_names_of_another_language_are_relabelled(self):
        def up(uid, lc, names):
            return merge.validate({"v": 1, "uid": uid, "rev": 1, "lc": lc,
                                   "src": {k: self.mob(10, 1, nm) for k, nm in names.items()}})
        en = up("aaaa0001", "enUS", {1: "Wolf", 2: "Bear", 3: "Boar", 4: "Hogger"})
        de = up("bbbb0002", "deDE", {1: "Wolf", 2: "Bär", 3: "Eber", 4: "Hogger", 5: "Spinne", 6: "Wegelagerer"})
        # played in German, switched to English, uploaded with an older addon: every name says enUS
        mixed = up("cccc0003", "enUS", {1: "Wolf", 2: "Bär", 3: "Eber", 4: "Hogger", 5: "Spinne", 7: "Mine"})
        mixed["src"][2]["n"] = mixed["src"][3]["n"] = 500  # would outvote the English name
        data, notes = merge.merge([en, de, mixed])
        self.assertEqual(data["sources"][2]["nm"], "Bear", "another uploader's English name wins")
        self.assertEqual(data["sources"][3]["nm"], "Boar")
        self.assertEqual(data["names"]["deDE"][2], "Bär")
        self.assertEqual(data["sources"][1]["nm"], "Wolf", "the same name in both languages stays")
        self.assertEqual(mixed["src"][1]["lc"], "enUS")
        self.assertEqual(mixed["src"][4]["lc"], "enUS")
        self.assertEqual(mixed["src"][7]["lc"], "enUS", "nobody else knows it: left as it is")
        self.assertEqual(mixed["src"][2]["lc"], "deDE")
        # only German elsewhere, no other English name: an NPC name may be untranslated, it stays
        self.assertEqual(mixed["src"][5]["lc"], "enUS")
        self.assertTrue(any("cccc0003" in n for n in notes))
        self.assertFalse(any("aaaa0001" in n or "bbbb0002" in n for n in notes))
        # a third clear case makes the upload evidently mixed: the unclear name moves too
        en = up("aaaa0001", "enUS", {1: "Wolf", 2: "Bear", 3: "Boar", 4: "Hogger", 6: "Bandit"})
        mixed = up("cccc0003", "enUS", {2: "Bär", 3: "Eber", 5: "Spinne", 6: "Wegelagerer"})
        data, _ = merge.merge([en, de, mixed])
        self.assertEqual(mixed["src"][5]["lc"], "deDE")
        self.assertEqual(data["sources"][5]["nm"], "Spinne", "no English name: the German one is the fallback")
        self.assertEqual(data["sources"][5]["names"], {"deDE": "Spinne"})
        self.assertEqual(data["sources"][2]["names"], {"enUS": "Bear", "deDE": "Bär"})
        # items are always translated: a single unclear item name is not kept as English
        de_item = merge.validate({"v": 1, "uid": "bbbb0002", "rev": 1, "lc": "deDE", "src": {},
                                  "it": {2589: {"n": "Leinenstoff"}}})
        lone = merge.validate({"v": 1, "uid": "eeee0005", "rev": 1, "lc": "enUS", "src": {},
                               "it": {2589: {"n": "Leinenstoff"}}})
        data, _ = merge.merge([de_item, lone])
        self.assertEqual(lone["it"][2589]["lc"], "deDE")
        self.assertEqual(data["items"][2589]["names"], {"deDE": "Leinenstoff"})
        # nobody else has it: German letters in an English-labelled name give it away
        alone = up("ffff0006", "enUS", {8: "Höhlenbär", 9: "Cave Bear"})
        data, _ = merge.merge([alone])
        self.assertEqual((alone["src"][8]["lc"], alone["src"][9]["lc"]), ("deDE", "enUS"))
        self.assertNotIn("enUS", data["names"])
        # a record's own lc is trusted
        own = merge.validate({"v": 1, "uid": "dddd0004", "rev": 1, "lc": "enUS",
                              "src": {2: {**self.mob(10, 1, "Bär"), "lc": "enUS"}}})
        merge.merge([en, de, own])
        self.assertEqual(own["src"][2]["lc"], "enUS")

    def test_deltas_chain_and_apply_on_newer_full_uploads(self):
        full = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 10, "src": {1234: self.mob(50, 5)}})
        newer_full = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 12,
                                     "src": {1234: self.mob(52, 5), 5678: self.mob(3, 1, "Murloc")}})
        # both deltas build on rev 10 (what the shipped community file had); the second one has
        # everything the first one had and more
        d1 = self.delta("aaaa0001", 10, 14, {1234: self.mob(55, 6)})
        d2 = self.delta("aaaa0001", 10, 20, {1234: self.mob(70, 8), 5678: self.mob(9, 2, "Murloc")})
        data, notes = merge.merge([d2, newer_full, d1, full])
        self.assertEqual(notes, [])
        self.assertEqual(data["sources"][1234]["n"], 70)
        self.assertEqual(data["sources"][5678]["n"], 9)
        self.assertEqual(data["contributors"]["aaaa0001"], 20)

    def test_delta_without_its_base_is_skipped(self):
        other = self.snap("bbbb0002", 40, 4)
        orphan = self.delta("aaaa0001", 10, 15, {1234: self.mob(60, 7)})
        data, notes = merge.merge([merge.validate({**other, "v": 1}), orphan])
        self.assertEqual(data["sources"][1234]["n"], 40, "only the other player's data")
        self.assertNotIn("aaaa0001", data["contributors"])
        self.assertTrue(any("aaaa0001" in n and "missing" in n for n in notes))
        older = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 8, "src": {1234: self.mob(30, 3)}})
        data, notes = merge.merge([older, orphan])
        self.assertEqual(data["sources"][1234]["n"], 30, "an upload older than the base is not enough")
        self.assertEqual(len(notes), 1)

    def test_delta_needs_a_base(self):
        self.assertIsNone(merge.validate({"v": 2, "uid": "aaaa0001", "rev": 3, "src": {}}))
        self.assertIsNone(merge.validate({"v": 3, "uid": "aaaa0001", "rev": 3, "base": 1, "src": {}}))

    def test_delta_prices_overlay_per_market(self):
        def price(md):
            return {"t": 1700000000 + md, "mi": md, "md": md, "mx": md, "q": 1}
        full = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 10, "src": {}, "rl": "R", "fc": "Horde",
                               "ah": {100: price(10), 200: price(20)}})
        same = self.delta("aaaa0001", 10, 12, {}, rl="R", fc="Horde", ah={200: price(25)})
        data, _ = merge.merge([full, same])
        market = data["prices"]["R|Horde"]
        self.assertEqual((market[100]["last"]["md"], market[200]["last"]["md"]), (10, 25))
        moved = self.delta("aaaa0001", 10, 12, {}, rl="Other", fc="Horde", ah={300: price(30)})
        data, _ = merge.merge([full, moved])
        self.assertEqual({m: set(p) for m, p in data["prices"].items()}, {"R|Horde": {100, 200}, "Other|Horde": {300}},
                         "a delta from another market leaves the first one alone")
        data, _ = merge.merge([full, moved, self.delta("aaaa0001", 10, 13, {}, rl="R", fc="Alliance")])
        self.assertEqual(set(data["prices"]), {"R|Horde", "Other|Horde"}, "a delta without prices changes no market")

    def test_share_string_price_history(self):
        """Share strings carry the addon's saved day string (hd) per item; SavedVariables and the desktop app day
        tables. Both mean the same days."""
        hd = "20000:8,10,11,20,4,1;20001:9,12,12,21,3,2"
        as_string = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 1, "src": {}, "ahd": {100: hd, 200: "junk"}})
        as_table = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 1, "src": {},
                                   "ahd": {100: {20000: {"mi": 8, "md": 10, "mn": 11, "mx": 20, "q": 4, "c": 1},
                                                 20001: {"mi": 9, "md": 12, "mn": 12, "mx": 21, "q": 3, "c": 2}}}})
        self.assertEqual(as_string["ahd"], as_table["ahd"])
        self.assertNotIn(200, as_string["ahd"], "no day in the string")

    def test_delta_price_days_are_laid_over_earlier_ones(self):
        price = {"t": 20002 * 86400, "md": 30}
        full = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 10, "src": {}, "rl": "R", "fc": "Horde",
                               "ah": {100: {"t": 20001 * 86400, "md": 12}},
                               "ahd": {100: "20000:,10,,,,1;20001:,12,,,,1"}})
        delta = self.delta("aaaa0001", 10, 12, {}, rl="R", fc="Horde", ah={100: price},
                           ahd={100: "20001:,20,,,,3;20002:,30,,,,1"})
        data, _ = merge.merge([full, delta])
        days = data["prices"]["R|Horde"][100]["days"]
        self.assertEqual({d: r["md"] for d, r in days.items()}, {20000: 10, 20001: 20, 20002: 30},
                         "older days kept, the delta's days replace the same days")

    def test_a_newer_full_upload_keeps_earlier_price_days(self):
        def full(rev, hd, realm="R"):
            return merge.validate({"v": 1, "uid": "aaaa0001", "rev": rev, "src": {}, "rl": realm, "fc": "Horde",
                                   "ah": {100: {"t": 20003 * 86400, "md": 1}}, "ahd": {100: hd}})
        data, _ = merge.merge([full(10, "20000:,10,,,,1;20001:,11,,,,1"), full(12, "20001:,15,,,,2;20002:,20,,,,1")])
        days = data["prices"]["R|Horde"][100]["days"]
        self.assertEqual({d: r["md"] for d, r in days.items() if d < 20003}, {20000: 10, 20001: 15, 20002: 20})
        data, _ = merge.merge([full(10, "20000:,10,,,,1"), full(12, "20002:,20,,,,1", realm="Other")])
        self.assertNotIn(20000, data["prices"]["Other|Horde"][100]["days"], "no days of another market")
        self.assertIn(20000, data["prices"]["R|Horde"][100]["days"], "the earlier market keeps its own")

    def market_upload(self, rev, realm, day, md, uid="aaaa0001", **extra):
        """A full upload with one scan of item 100 on `day` and its rollup."""
        return merge.validate({"v": 1, "uid": uid, "rev": rev, "src": {}, "rl": realm, "fc": "Horde",
                               "ah": {100: {"t": day * 86400 + 60, "md": md}},
                               "ahd": {100: f"{day}:,{md},,,,1"}, **extra})

    def price_days(self, data, market):
        return {day: r["md"] for day, r in data["prices"][market][100]["days"].items()}

    def test_one_installation_keeps_every_market(self):
        horde = self.market_upload(10, "Forever", 20000, 10)
        hardcore = self.market_upload(20, "Forever-Hardcore", 20001, 500)
        data, _ = merge.merge([horde, hardcore])
        self.assertEqual(self.price_days(data, "Forever|Horde"), {20000: 10})
        self.assertEqual(self.price_days(data, "Forever-Hardcore|Horde"), {20001: 500})
        self.assertEqual(data["contributors"], {"aaaa0001": 20})
        pools = merge._price_pools(data["prices"], 14, 1)
        self.assertEqual((pools["*"][100]["md"], pools["hc"][100]["md"]), (10, 500))
        # back to the first market: its days add up, the other market stays
        data, _ = merge.merge([horde, hardcore, self.market_upload(30, "Forever", 20002, 12)])
        self.assertEqual(self.price_days(data, "Forever|Horde"), {20000: 10, 20002: 12})
        self.assertEqual(data["prices"]["Forever|Horde"][100]["last"]["md"], 12)
        self.assertEqual(self.price_days(data, "Forever-Hardcore|Horde"), {20001: 500})

    def test_uploads_without_prices_keep_the_other_markets(self):
        horde = self.market_upload(10, "Forever", 20000, 10)
        nowhere = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 20, "src": {}})
        data, _ = merge.merge([horde, nowhere])
        self.assertEqual(self.price_days(data, "Forever|Horde"), {20000: 10}, "no market named: nothing changes")
        other = self.market_upload(20, "Forever-Hardcore", 20001, 500, ah={}, ahd={})
        data, _ = merge.merge([horde, other])
        self.assertEqual(data["prices"]["Forever|Horde"][100]["last"]["md"], 10)
        # a full upload without scans replaces its own market's scans, the days stay
        data, _ = merge.merge([horde, self.market_upload(20, "Forever", 20001, 1, ah={}, ahd={})])
        self.assertNotIn("last", data["prices"]["Forever|Horde"][100])
        self.assertEqual(self.price_days(data, "Forever|Horde"), {20000: 10})

    def test_delta_from_another_market(self):
        horde = self.market_upload(10, "Forever", 20000, 10)
        hardcore = self.delta("aaaa0001", 10, 20, {}, rl="Forever-Hardcore", fc="Horde",
                              ah={100: {"t": 20001 * 86400, "md": 500}}, ahd={100: "20001:,500,,,,1"})
        back = self.delta("aaaa0001", 20, 30, {}, rl="Forever", fc="Horde",
                          ah={200: {"t": 20002 * 86400, "md": 7}}, ahd={100: "20002:,12,,,,1"})
        data, notes = merge.merge([horde, hardcore, back])
        self.assertEqual(notes, [])
        self.assertEqual(self.price_days(data, "Forever|Horde"), {20000: 10, 20002: 12})
        self.assertEqual(set(data["prices"]["Forever|Horde"]), {100, 200})
        self.assertEqual(self.price_days(data, "Forever-Hardcore|Horde"), {20001: 500})

    def test_two_installations_with_different_markets(self):
        data, _ = merge.merge([
            self.market_upload(10, "Forever", 20000, 10), self.market_upload(20, "Forever-Hardcore", 20001, 500),
            self.market_upload(5, "Forever-Hardcore", 20001, 700, uid="bbbb0002"),
            self.market_upload(6, "Other", 20000, 30, uid="bbbb0002")])
        self.assertEqual(set(data["prices"]), {"Forever|Horde", "Forever-Hardcore|Horde", "Other|Horde"})
        self.assertEqual(self.price_days(data, "Forever|Horde"), {20000: 10})
        self.assertEqual(self.price_days(data, "Forever-Hardcore|Horde"), {20001: 600}, "both installations' scans")
        self.assertEqual(self.price_days(data, "Other|Horde"), {20000: 30})

    def test_days_without_a_scan_then_another_installations_scan(self):
        """The first installation has only days of the item (its newer upload has no scan any more): the next
        one's scan still counts (raised a KeyError)."""
        data, _ = merge.merge([
            self.market_upload(10, "Forever", 20000, 10), self.market_upload(20, "Forever", 20001, 1, ah={}, ahd={}),
            self.market_upload(5, "Forever", 20002, 14, uid="bbbb0002")])
        self.assertEqual(data["prices"]["Forever|Horde"][100]["last"]["md"], 14)
        self.assertEqual(self.price_days(data, "Forever|Horde"), {20000: 10, 20002: 14})

    def test_pooled_prices_reach_older_addon_versions(self):
        def upload(uid, faction, md, day):
            return merge.validate({"v": 1, "uid": uid, "rev": 1, "src": {}, "rl": "Forever", "fc": faction,
                                   "ah": {100: {"t": day * 86400 + 60, "md": md}}})
        data, _ = merge.merge([upload("aaaa0001", "Horde", 10, 20000), upload("bbbb0002", "Alliance", 14, 20001)])
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "C.lua"
            merge.write_lua(data, out)
            raw = merge._read_lua_raw(out.read_text())
            self.assertEqual(raw["prices"]["*"][100]["n"], 2, "two players' latest scans: two days")
            self.assertEqual(raw["prices"]["*"][100]["md"], 10)
            manifest = merge.write_manifest(data, out, Path(tmp) / "m.json")
            self.assertEqual((manifest["prices"], manifest["markets"]), (1, 2))
            luajit = shutil.which("luajit") or shutil.which("lua5.1")
            if luajit:  # addon 1.1.1/1.1.2 read prices[realm .. "|" .. faction]
                check = ("dofile(arg[1]); local p = WorldCodex_CommunityData.prices; "
                         "assert(p['Forever|Horde'] == p['*'] and p['Forever|Alliance'] == p['*']); "
                         "assert(p['*'][100].md == 10)")
                script = Path(tmp) / "check.lua"
                script.write_text(check)
                res = subprocess.run([luajit, str(script), str(out)], capture_output=True, text=True)
                self.assertEqual(res.returncode, 0, res.stderr)

    def test_hardcore_prices_stay_apart(self):
        def upload(uid, realm, md, day):
            return merge.validate({"v": 1, "uid": uid, "rev": 1, "src": {}, "rl": realm, "fc": "Horde",
                                   "ah": {100: {"t": day * 86400 + 60, "md": md}}})
        data, _ = merge.merge([upload("aaaa0001", "Forever", 10, 20000), upload("bbbb0002", "Forever", 14, 20001),
                               upload("cccc0003", "Forever-Hardcore", 500, 20000),
                               upload("dddd0004", "Forever-Hardcore", 700, 20001)])
        self.assertEqual(set(data["prices"]), {"Forever|Horde", "Forever-Hardcore|Horde"})
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "C.lua"
            merge.write_lua(data, out)
            raw = merge._read_lua_raw(out.read_text())
            self.assertEqual(raw["prices"]["*"][100]["md"], 10)
            self.assertEqual(raw["prices"]["hc"][100]["md"], 500)
            self.assertNotIn("Forever-Hardcore|Horde", out.read_text(), "no alias to the normal prices")
            self.assertEqual(merge.write_manifest(data, out, Path(tmp) / "m.json")["prices"], 2)

    def test_firsts_reach_the_addon_file_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "in.txt").write_text(SHARE + "\n")
            merge.main([str(tmp / "in.txt"), "--out", str(tmp / "C.lua")])
            uid = next(iter(merge._read_lua_raw((tmp / "C.lua").read_text())["contributors"]))
            (tmp / "f.json").write_text(json.dumps({uid: {"it": 3, "cr": 0, "np": True, "x": 1}, "stranger": {"it": 9}}))
            merge.main([str(tmp / "in.txt"), "--out", str(tmp / "C.lua"), "--json", str(tmp / "d.json"),
                        "--firsts", str(tmp / "f.json")])
            self.assertEqual(merge._read_lua_raw((tmp / "C.lua").read_text())["firsts"], {uid: {"it": 3}})
            self.assertNotIn("firsts", json.loads((tmp / "d.json").read_text()))

    def test_trainer_service_keeps_its_language(self):
        a = self.snap("aaaa0001", 10, 2)
        a.update({"lc": "enUS", "tr": {914: {"nm": "Frang", "tt": "class",
                                              "s": {"n:Verwunden": {"nm": "Verwunden", "lc": "deDE"}}}}})
        snap = merge.validate({**a, "v": 1})
        self.assertEqual(snap["tr"][914]["s"]["n:Verwunden"]["lc"], "deDE")
        data, _ = merge.merge([snap])
        self.assertNotIn("enUS", data["trainers"][914]["s"]["n:Verwunden"].get("names", {}))
        self.assertEqual(data["trainers"][914]["s"]["n:Verwunden"]["nm"], "Verwunden")

    def test_truncated_string_is_an_error(self):
        with self.assertRaises(ValueError):
            merge._parse_ser(b"s5:abcd")
        self.assertEqual(merge._parse_ser(b"s4:abcd"), ("abcd", 7))

    def test_zones_without_position_merge(self):
        a = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 1,
                            "src": {11320: {**self.mob(4, 2, "Earthborer"), "zn": {213: 3, "x": 1, 99: 0}}}})
        b = merge.validate({"v": 1, "uid": "bbbb0002", "rev": 1, "src": {11320: {**self.mob(2, 1, "Earthborer"), "zn": {213: 2}}}})
        self.assertEqual(a["src"][11320]["zn"], {213: 3}, "bad zones dropped")
        inst = merge.validate({"v": 1, "uid": "cccc0003", "rev": 1, "src": {11320: {**self.mob(1, 1, "Earthborer"), "zn": {-389: 2}}}})
        self.assertEqual(inst["src"][11320]["zn"], {-389: 2}, "negative instance ids are zones too")
        dungeon = merge.validate({"v": 1, "uid": "dddd0004", "rev": 1,
                                  "src": {258042: {**self.mob(3, 1, "Twilight Grunt"), "zn": {1415: 13, -3039: 2}},
                                          246664: {**self.mob(3, 1, "Fragmented Sentry"), "zn": {1416: 9}}}})
        self.assertEqual(dungeon["src"][258042]["zn"], {-3039: 15}, "Krol'dok, from addons before ns.PlayerZone")
        self.assertEqual(dungeon["src"][246664]["zn"], {-2959: 9}, "City of Dalaran")
        data, _ = merge.merge([a, b])
        self.assertEqual(data["sources"][11320]["zn"], {213: 5})
        with tempfile.TemporaryDirectory() as tmp:
            merge.write_lua(data, Path(tmp) / "C.lua")
            back = merge.read_lua((Path(tmp) / "C.lua").read_text())
            self.assertEqual(back["sources"][11320]["zn"], {213: 5})

    def test_saved_variables_under_the_new_name(self):
        text = SAVED.replace("ItemsDB = {", "WorldCodexDB = {")
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "WorldCodex.lua").write_text(text)
            (Path(tmp) / "s.txt").write_text(SHARE.replace("IDB1:", "WCX1:"))
            snaps, problems = merge.load_inputs([Path(tmp)])
        self.assertEqual(problems, [])
        self.assertEqual(len(snaps), 2, "new SavedVariables name and new share-string prefix")

    def test_cli(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "in").mkdir()
            (tmp / "in" / "WorldCodex.lua").write_text(SAVED)
            (tmp / "in" / "strings.txt").write_text("from discord: " + SHARE + "\n")
            rc = merge.main([str(tmp / "in"), "--out", str(tmp / "C.lua"), "--json", str(tmp / "d.json"),
                             "--manifest", str(tmp / "m.json")])
            self.assertEqual(rc, 0)
            self.assertIn('"sha256"', (tmp / "m.json").read_text())
            self.assertIn("WorldCodex_CommunityData", (tmp / "C.lua").read_text())
            self.assertIn('"1234"', (tmp / "d.json").read_text())

    def test_item_details_merge(self):
        sword = {"n": "Gnoll Sword", "cl": 2, "iv": 13, "du": 45, "un": 1,
                 "st": {"ITEM_MOD_STRENGTH_SHORT": 3, "ITEM_MOD_DAMAGE_PER_SECOND_SHORT": 5.8, "bad key": 1},
                 "wd": {1: 5, 2: 10, 3: 2600}, "fx": {1: {1: "equip", 2: "Equip: +10 attack power."}, 2: {1: "x", 2: "y"}}}
        de = {**sword, "n": "Gnollschwert", "wd": [5, 10, 2600], "fx": [["equip", "Anlegen: +10 Angriffskraft."]]}
        odd = {**sword, "wd": [5, 11], "du": "x"}
        snaps = [merge.validate({"v": 1, "uid": u, "rev": 1, "lc": lc, "src": {}, "it": {3000: e}})
                 for u, lc, e in (("aaaa0001", "enUS", sword), ("bbbb0002", "deDE", de), ("cccc0003", "enUS", odd))]
        self.assertEqual(snaps[0]["it"][3000]["wd"], [5, 10, 2600])
        self.assertNotIn("bad key", snaps[0]["it"][3000]["st"])
        self.assertEqual(snaps[0]["it"][3000]["fx"], [["equip", "Equip: +10 attack power."]], "unknown trigger dropped")
        self.assertNotIn("du", snaps[2]["it"][3000])
        item = merge.merge(snaps)[0]["items"][3000]
        self.assertEqual(item["n"], "Gnoll Sword")
        self.assertEqual((item["iv"], item["du"], item["un"]), (13, 45, 1))
        self.assertEqual(item["wd"], [5, 10, 2600], "most common weapon damage")
        self.assertEqual(item["st"], {"ITEM_MOD_STRENGTH_SHORT": 3, "ITEM_MOD_DAMAGE_PER_SECOND_SHORT": 5.8})
        self.assertEqual(item["fx"]["deDE"], [["equip", "Anlegen: +10 Angriffskraft."]], "effects per language")
        self.assertEqual(item["fx"]["enUS"], [["equip", "Equip: +10 attack power."]])
        saved = merge.parse_saved_variables(
            'WorldCodexDB = { meta = { uid = "dddd0004", rev = 2 }, sources = {}, items = { [3000] = '
            '{ n = "Gnoll Sword", dv = 1, wd = { 5, 10, 2600 }, st = { ITEM_MOD_STRENGTH_SHORT = 3 }, '
            'fx = { { "equip", "Equip: x" } } } } }')["WorldCodexDB"]
        snap = merge.validate(merge.snapshot_from_saved(saved))
        self.assertEqual(snap["it"][3000]["wd"], [5, 10, 2600], "details from SavedVariables uploads")
        self.assertEqual(snap["it"][3000]["fx"], [["equip", "Equip: x"]])

    def test_lua_file_is_packed_and_reads_back(self):
        a = self.snap("aaaa0001", 100, 20)
        a["src"][1234].update({"l": {100: [20, 31, {1: 15, 2: 3}], 555: [3, 3]}, "qb": {555: 40},
                               "lv": [5, 6], "cl": "rare", "zn": {-389: 2}, "nm": "Gnoll «Ä»"})
        data, _ = merge.merge([merge.validate({**a, "v": 1})])
        data["sources"][1234]["cm"] = [1, 12, None, None]
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "C.lua"
            merge.write_lua(data, out)
            text = out.read_text()
            raw = merge._read_lua_raw(text)
            self.assertEqual(raw["packed"], 1)
            self.assertEqual(set(raw["sources"][1234]), {"nm", "k", "n", "m", "_"}, "only the list fields stay plain")
            self.assertEqual(merge._parse_ser(raw["ix"][555].encode())[0], {1: 1234})
            self.assertEqual(raw["qi"], {555: True})
            self.assertEqual(raw["pairs"], 2)
            self.assertNotIn("\n    ", text.split("local function put")[1].split("end\n", 3)[-1], "no indentation")
            back = merge.read_lua(text)
            s = back["sources"][1234]
            self.assertEqual(s["nm"], "Gnoll «Ä»")
            self.assertEqual(s["l"][100], {1: 20, 2: 31, 3: {1: 15, 2: 3}})
            self.assertEqual((s["qb"], s["cl"], s["zn"], s["cm"]), ({555: 40}, "rare", {-389: 2}, {1: 1, 2: 12}))
            self.assertNotIn("ix", back)
            luajit = shutil.which("luajit") or shutil.which("lua5.1")
            if luajit:  # the addon's own decoder reads what _ser wrote
                check = ("local ns = {}; assert(loadfile('Codec.lua'))('WorldCodex', ns); dofile(arg[1]); "
                         "local s = WorldCodex_CommunityData.sources[1234]; local b = ns.Codec.Deserialize(s._); "
                         "assert(b.l[100][3][1] == 15 and b.qb[555] == 40 and b.cl == 'rare' and b.cm[2] == 12)")
                script = Path(tmp) / "check.lua"
                script.write_text(check)
                res = subprocess.run([luajit, str(script), str(out)], capture_output=True, text=True,
                                     cwd=Path(__file__).resolve().parent.parent)
                self.assertEqual(res.returncode, 0, res.stderr)

    def test_addon_file_has_its_own_limits(self):
        a = self.snap("aaaa0001", 100, 20)
        a["src"][1234]["l"][200] = [1, 1]
        a["src"][1234]["qb"] = {200: 50}
        b = {"v": 1, "uid": "bbbb0002", "rev": 1, "src": {77: self.mob(3, 1, "Rat")}}
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "in").mkdir()
            for i, s in enumerate([{**a, "v": 1}, b]):
                (tmp / "in" / f"{i}.txt").write_text(
                    "WCX1:R:" + base64.b64encode(merge._ser(s).encode()).decode())
            rc = merge.main([str(tmp / "in"), "--out", str(tmp / "C.lua"), "--json", str(tmp / "d.json"),
                             "--manifest", str(tmp / "m.json"), "--lua-min-n", "10", "--lua-min-d", "2"])
            self.assertEqual(rc, 0)
            web = json.loads((tmp / "d.json").read_text())
            self.assertEqual(set(web["sources"]), {"1234", "77"}, "the website keeps everything")
            self.assertIn("200", web["sources"]["1234"]["l"])
            lua = merge.read_lua((tmp / "C.lua").read_text())
            self.assertEqual(set(lua["sources"]), {1234}, "thin sources stay out of the addon")
            self.assertEqual(set(lua["sources"][1234]["l"]), {100})
            self.assertNotIn("qb", lua["sources"][1234], "quest bases follow their pairs")
            self.assertEqual(json.loads((tmp / "m.json").read_text())["pairs"], 1, "manifest describes the addon file")

    def test_board_counts_each_contributor_for_the_addon_only(self):
        a = merge.validate({"v": 1, "uid": "aaaa0001", "rev": 3, "src": {
            1234: {"nm": "Kobold", "k": "mob", "n": 40, "l": {100: [8, 8], 101: [0, 0]}},
            "go:1617": {"nm": "Silverleaf", "k": "herb", "n": 12, "l": {765: [12, 14]}},
            "quest:155": {"nm": "The Defias", "k": "quest", "n": 1, "l": {100: [1, 5]}},
            "kind:disenchant": {"nm": "Disenchant", "k": "disenchant", "n": 3, "l": {10940: [3, 6]}},
        }, "vd": {5611: {"nm": "Barkeep", "i": {159: {"p": 25}}}},
            "np": {5611: {"nm": "Barkeep", "f": {"vendor": True}}, 99: {"nm": "Guard"}}})
        b = self.snap("bbbb0002", 10, 1)
        data, _ = merge.merge([a, b])
        self.assertEqual(data["board"]["aaaa0001"], {
            "o": 56, "cr": 1, "qu": 1, "ga": 1, "it": 3, "vd": 1, "tr": 0, "rc": 0, "sl": 0, "np": 1,
        }, "pooled kind: sources count only as kills, items only when they dropped, NPCs only with a role")
        self.assertEqual(data["board"]["bbbb0002"]["cr"], 1)
        with tempfile.TemporaryDirectory() as tmp:
            merge.write_lua(data, Path(tmp) / "C.lua")
            merge.write_json(data, Path(tmp) / "d.json")
            self.assertEqual(merge.read_lua((Path(tmp) / "C.lua").read_text())["board"], data["board"])
            self.assertNotIn("board", json.loads((Path(tmp) / "d.json").read_text()), "not for the website")

    def test_loot_booked_under_a_profession_cast_is_removed(self):
        items = {100: ("Linen", 7, 5, 1), 200: ("Leather", 7, 6, 1), 300: ("Dust", 7, 12, 1), 400: ("Clam", 7, 8, 1)}
        snap = {
            "v": 1, "uid": "aaaa0001", "rev": 1,
            "it": {i: {"n": n, "cl": cl, "sc": sc, "ql": ql} for i, (n, cl, sc, ql) in items.items()},
            "src": {
                "skin:1": {"nm": "Druid", "k": "skin", "n": 2, "m": 218, "cm": [2, 2, 31, 187], "l": {100: [1, 2, {2: 1}]}},
                "skin:2": {"nm": "Wolf", "k": "skin", "n": 11, "m": 131, "cm": [2, 11, 35, 96],
                           "l": {100: [1, 1], 200: [9, 9], 999: [1, 1]}},
                "skin:3": {"nm": "Boar", "k": "skin", "n": 5, "l": {200: [5, 5]}},
                "kind:disenchant": {"nm": "Disenchant", "k": "disenchant", "n": 4, "l": {300: [3, 6], 400: [1, 1]}},
                "skin:4": {"nm": "Raider", "k": "skin", "n": 3, "l": {100: [1, 1], 400: [1, 1]}},
                "de:7": {"nm": "Gloves", "k": "disenchant", "n": 1, "m": 36560, "cm": [0, 1], "l": {300: [1, 1]}},
                5: {"nm": "Kobold", "k": "mob", "n": 4, "m": 10, "cm": [2, 4, 5, 5], "l": {100: [2, 2]}},
            },
        }
        dataset, notes = merge.merge([merge.validate(snap)])
        src = dataset["sources"]
        self.assertNotIn("skin:1", src)
        self.assertNotIn("skin:4", src, "no leather at all: never skinned")
        self.assertEqual((src["skin:2"]["n"], src["skin:2"]["m"]), (9, 0))
        self.assertNotIn("cm", src["skin:2"])
        self.assertEqual(set(src["skin:2"]["l"]), {200, 999}, "items of unknown class stay")
        self.assertEqual(src["skin:3"]["n"], 5)
        self.assertEqual((src["kind:disenchant"]["n"], set(src["kind:disenchant"]["l"])), (3, {300}))
        self.assertEqual((src["de:7"]["n"], src["de:7"]["m"]), (1, 0))
        self.assertEqual((src[5]["n"], src[5]["m"], src[5]["l"][100][0]), (4, 10, 2), "mobs untouched")
        self.assertIn("aaaa0001: skin:1: 2 of 2 attempts were other loot", notes)
        # the addon learns what is left of its upload: nothing (rejected) or a part (cleaned)
        self.assertEqual(dataset["rejected"], {"aaaa0001": ["skin:1", "skin:4"]})
        cleaned = dataset["cleaned"]["aaaa0001"]
        self.assertEqual(set(cleaned), {"skin:2", "kind:disenchant"})
        self.assertEqual((cleaned["skin:2"]["n"], set(cleaned["skin:2"]["l"])), (9, {200, 999}))
        with tempfile.TemporaryDirectory() as tmp:
            lua, js = Path(tmp) / "C.lua", Path(tmp) / "d.json"
            merge.write_lua(dataset, lua)
            merge.write_json(dataset, js)
            merge.check_lua(lua.read_text())
            self.assertEqual(merge.read_lua(lua.read_text())["cleaned"]["aaaa0001"]["skin:2"]["n"], 9)
            self.assertNotIn("cleaned", json.loads(js.read_text()))


class CorrectionTests(unittest.TestCase):
    """merge.py --corrections: names the website's admins moved to the language they belong to."""

    def snap(self, uid, item, lc="enUS", **fields):
        return merge.validate({"v": 1, "uid": uid, "rev": 1, "lc": lc, "src": {},
                               "it": {100: {"n": item, "ql": 1, "fx": [["use", f"{item}!"]]}}, **fields})

    def merged(self, snaps, *corrections):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text(json.dumps([dict(zip(("type", "key", "from", "name", "to"), c)) for c in corrections]))
            return merge.merge_states(*merge.compose(snaps), corrections=merge.load_corrections(path))[0]

    def test_the_english_name_of_others_is_the_default_again(self):
        snaps = [self.snap("aaaa0001", "Leichentuch"), self.snap("aaaa0002", "Leichentuch"),
                 self.snap("bbbb0001", "Shroud")]
        self.assertEqual(self.merged(snaps)["items"][100]["n"], "Leichentuch")
        item = self.merged(snaps, ("item", "100", "enUS", "Leichentuch", "deDE"))["items"][100]
        self.assertEqual((item["n"], item["names"]), ("Shroud", {"enUS": "Shroud", "deDE": "Leichentuch"}))
        self.assertEqual(item["fx"]["deDE"], [["use", "Leichentuch!"]], "its texts are in the same language")

    def test_the_corrected_name_replaces_the_one_of_the_right_language(self):
        snaps = [self.snap("aaaa0001", "Leichentuch"), self.snap("bbbb0001", "Tuch", "deDE"),
                 self.snap("cccc0001", "Tuch", "deDE")]
        item = self.merged(snaps, ("item", "100", "enUS", "Leichentuch", "deDE"))["items"][100]
        self.assertEqual(item["names"], {"deDE": "Leichentuch"})

    def test_later_corrections_build_on_earlier_ones(self):
        item = self.merged([self.snap("aaaa0001", "Linceul")], ("item", "100", "enUS", "Linceul", "deDE"),
                           ("item", "100", "deDE", "Linceul", "frFR"))["items"][100]
        self.assertEqual(item["names"], {"frFR": "Linceul"})

    def test_every_type_of_record_is_corrected_and_only_the_one_meant(self):
        wrong = "Wichtel"
        snaps = [merge.validate({
            "v": 1, "uid": "aaaa0001", "rev": 1, "lc": "enUS",
            "src": {1234: {"nm": wrong, "k": "mob", "n": 3}, "quest:55": {"nm": wrong, "k": "quest", "n": 1},
                    "skin:7": {"nm": wrong, "k": "skin", "n": 1}, "go:9": {"nm": wrong, "k": "chest", "n": 1},
                    5678: {"nm": wrong, "k": "mob", "n": 3}},
            "np": {1234: {"nm": wrong, "sp": {1429: {1010: 1}}, "f": ["gossip"]}},
            "vd": {11: {"nm": wrong, "i": {25: {"p": 1}}}}, "tr": {12: {"nm": wrong, "tt": "class", "s": {772: {"c": 1}}}},
            "sl": {772: {"n": wrong}}, "wq": {55: {"nm": wrong, "hd": "Wald"}}})]
        keys = {"mob": "1234", "quest": "quest:55", "profession": "skin:7", "container": "go:9", "npc": "1234",
                "vendor": "11", "trainer": "12", "spell": "772"}
        data = self.merged(snaps, *((t, key, "enUS", wrong, "deDE") for t, key in keys.items()))
        german = {"deDE": wrong}
        for key in (1234, "quest:55", "skin:7", "go:9"):
            self.assertEqual(data["sources"][key]["names"], german)
        self.assertEqual(data["npcs"][1234]["names"], german)
        self.assertEqual(data["vendors"][11]["names"], german)
        self.assertEqual(data["trainers"][12]["names"], german)
        self.assertEqual(data["spells"][772]["names"], german)
        self.assertEqual(data["questinfo"][55]["tx"], {"deDE": {"nm": wrong, "hd": "Wald"}})
        self.assertEqual(data["sources"][5678]["names"], {"enUS": wrong})

    def test_other_names_and_senseless_entries_change_nothing(self):
        snaps = [self.snap("aaaa0001", "Shroud")]
        item = self.merged(snaps, ("item", "100", "enUS", "Leichentuch", "deDE"), ("item", "999", "enUS", "Shroud", "deDE"),
                           ("pet", "100", "enUS", "Shroud", "deDE"), ("item", 100, "enUS", "Shroud", "deDE"),
                           ("item", "100", "enUS", "Shroud", "xx"), ("item", [], None, 5, "deDE"))["items"][100]
        self.assertEqual(item["names"], {"enUS": "Shroud"})


class StateTests(unittest.TestCase):
    """merge.py --states: a run that reads only the new uploads gives what a run over all of them gives."""

    A, B = "aaaa000000000001", "bbbb000000000001"
    NOW = 1_800_000_000

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.uploads, self.states = self.tmp / "in", self.tmp / "states"
        self.uploads.mkdir()
        self.set_time(self.NOW)

    def set_time(self, now):
        clock = mock.patch.object(merge.time, "time", return_value=now)
        clock.start()
        self.addCleanup(clock.stop)

    def upload(self, name, uid, rev, base=None, n=40, d=10, item="Linen", **fields):
        snap = {"v": 1 if base is None else 2, "uid": uid, "rev": rev, "lc": "enUS", "rl": "Forever", "fc": "Horde",
                "src": {1234: {"nm": "Kobold", "k": "mob", "n": n, "m": 5, "l": {100: {1: d, 2: d}}}},
                "it": {100: {"n": item, "ql": 1}}, **fields}
        if base is not None:
            snap["base"] = base
        raw = base64.b64encode(merge._ser(snap).encode()).decode()
        (self.uploads / f"{name}.txt").write_text(f"WCX1:R:{raw}\n")

    def run_merge(self, *options):
        """(files written, stdout, stderr) of the command line."""
        paths = [self.tmp / f for f in ("C.lua", "d.json", "m.json")]
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = merge.main([str(self.uploads), "--out", str(paths[0]), "--json", str(paths[1]),
                             "--manifest", str(paths[2]), *map(str, options)])
        self.assertEqual(rc, 0, err.getvalue())
        return [p.read_text() for p in paths], out.getvalue(), err.getvalue()

    def check(self, read, *options):
        """Runs with saved states: reads `read` uploads, and writes and reports what a run without states does."""
        files, out, err = self.run_merge("--states", self.states, *options)
        expected, _out, expected_err = self.run_merge()
        self.assertEqual(files, expected)
        self.assertEqual(err, expected_err)
        self.assertIn(f"states: {read} of ", out)
        return json.loads(files[1])

    def test_only_new_uploads_are_read(self):
        day = self.NOW // 86400
        self.upload("a-1", self.A, 10, ah={100: {"t": self.NOW - 5 * 86400, "md": 20}}, ahd={100: f"{day - 9}:,18,,,,2"},
                    wq={55: {"tx": {"d": "Wolves."}, "km": {1: {1234: 6}}}})
        self.upload("b-2", self.B, 7, n=60, d=20, item="Linen Cloth")
        self.check(2)
        self.check(0)
        # a delta, a newer full upload without the website data and older price days, and a new installation
        self.upload("a-3", self.A, 12, base=10, n=50, d=11, ah={100: {"t": self.NOW, "md": 30}})
        self.assertEqual(self.check(1)["sources"]["1234"]["n"], 110)
        self.upload("a-4", self.A, 15, n=70, d=15, ah={100: {"t": self.NOW, "md": 40}})
        self.upload("c-5", "cccc000000000001", 1, item="Linen Cloth")
        data = self.check(2)
        self.assertEqual(data["sources"]["1234"]["n"], 170)
        self.assertEqual(data["questinfo"]["55"]["km"], {"1": {"1234": 6}})
        self.assertIn(str(day - 9), data["prices"]["Forever|Horde"]["100"]["days"])

    def test_names_relabelled_in_one_run_are_relabelled_again_in_the_next(self):
        # the merge changes the states' languages in place: that must not reach the saved ones
        self.upload("a-1", self.A, 1, item="Leinenstoff")
        self.upload("b-2", self.B, 1, item="Leinenstoff", lc="deDE")
        self.check(2)
        self.upload("c-3", "cccc000000000001", 1, item="Leinenstoff")
        self.check(1)

    def test_corrections_reach_every_file_but_not_the_saved_states(self):
        self.upload("a-1", self.A, 1, item="Leichentuch")
        self.upload("b-2", self.B, 1, item="Shroud")
        corrections = self.tmp / "c.json"
        corrections.write_text(json.dumps([{"type": "item", "key": "100", "from": "enUS", "name": "Leichentuch", "to": "deDE"}]))
        self.check(2)
        (lua, data, _manifest), _out, _err = self.run_merge("--states", self.states, "--corrections", corrections)
        self.assertEqual(json.loads(data)["items"]["100"]["names"], {"deDE": "Leichentuch", "enUS": "Shroud"})
        self.assertIn('[100]={n="Shroud",ql=1}', lua)
        self.assertIn('put("inames", "deDE", function() return {\n[100]="Leichentuch"', lua)
        self.check(0)

    def test_an_upload_that_arrives_out_of_order_is_laid_where_it_belongs(self):
        self.upload("a-1", self.A, 10, n=40)
        self.upload("a-2", self.A, 20, base=10, n=60)
        self.check(2)
        self.upload("a-3", self.A, 15, base=10, n=50, src={5678: {"nm": "Murloc", "k": "mob", "n": 3}})
        data = self.check(3)
        self.assertEqual({k: s["n"] for k, s in data["sources"].items()}, {"1234": 60, "5678": 3})

    def test_a_removed_or_changed_upload_leaves_no_trace(self):
        self.upload("a-1", self.A, 10, n=40)
        self.upload("a-2", self.A, 20, base=10, n=60)
        self.upload("b-3", self.B, 1, n=5, d=1)
        self.check(3)
        (self.uploads / "a-2.txt").unlink()
        self.assertEqual(self.check(1)["sources"]["1234"]["n"], 45)
        self.upload("a-1", self.A, 10, n=41)
        self.assertEqual(self.check(1)["sources"]["1234"]["n"], 46)
        (self.uploads / "b-3.txt").unlink()
        self.assertEqual(self.check(0)["contributors"], {self.A: 10})
        self.assertEqual(len(list(self.states.glob("*.state"))), 1, "states of nobody are deleted")

    def test_skipped_uploads_are_reported_by_every_run(self):
        self.upload("a-1", self.A, 10)
        self.upload("b-2", self.B, 20, base=10)
        (self.uploads / "z.txt").write_text("WCX1:R:broken\n")
        self.check(2)
        self.check(0)
        # the missing upload arrives later: now the delta counts
        self.upload("b-3", self.B, 10, n=1)
        self.assertEqual(self.check(2)["contributors"], {self.A: 10, self.B: 20})

    def test_a_price_from_the_future_counts_once_its_time_has_come(self):
        later = self.NOW + 5 * 86400
        self.upload("a-1", self.A, 1, ah={100: {"t": later, "md": 20}, 200: {"t": self.NOW, "md": 5}},
                    ahd={300: f"{later // 86400}:,7,,,,1"})
        self.assertEqual(set(self.check(1)["prices"]["Forever|Horde"]), {"200"})
        self.set_time(later - 2 * 86400)
        self.check(0)
        self.set_time(later)
        self.assertEqual(set(self.check(1)["prices"]["Forever|Horde"]), {"100", "200", "300"})
        self.check(0)

    def test_damaged_states_are_built_again(self):
        self.upload("a-1", self.A, 1)
        self.upload("b-2", self.B, 1)
        self.check(2)
        damaged, missing = sorted(self.states.glob("*.state"))
        damaged.write_bytes(damaged.read_bytes()[:-8])
        missing.unlink()
        self.check(2)
        (self.states / "index.json").write_text("{")
        self.check(2)
        self.check(0)

    def test_a_state_holds_nothing_but_plain_data(self):
        self.upload("a-1", self.A, 1)
        self.check(1)
        state, = self.states.glob("*.state")
        state.write_bytes(merge._pack(Path("x")))
        self.check(1)

    def test_a_change_of_the_script_makes_the_states_worthless(self):
        self.upload("a-1", self.A, 1)
        self.check(1)
        with mock.patch.object(merge, "_rules", return_value="other rules"):
            self.check(1)

    def test_rebuild_finds_a_wrong_state_and_replaces_it(self):
        self.upload("a-1", self.A, 1)
        self.upload("b-2", self.B, 1)
        self.check(2)
        _files, out, err = self.run_merge("--states", self.states, "--rebuild-states")
        self.assertIn("2 saved states compared, 0 differed", out)
        self.assertEqual(err, "")
        state, _other = sorted(self.states.glob("*.state"))
        wrong = merge._unpack(state.read_bytes())
        wrong["src"][1234]["n"] = 999
        state.write_bytes(merge._pack(wrong))
        _files, out, err = self.run_merge("--states", self.states, "--rebuild-states")
        self.assertIn("2 saved states compared, 1 differed", out)
        self.assertIn(f"the saved state of {self.A} was wrong", err)
        self.check(0)


if __name__ == "__main__":
    unittest.main()
