# WorldCodex addon ↔ website — interface specification (next version)

Contract of the data interfaces as the addon after version 1.1.0 implements them. The version number is not
fixed yet (this file's name). Previous contracts: `interface_102.md` (tag `v1.0.2`) and `interface_110.md`
(version 1.1.0, tag `v1.1.2`); [§10](#10-compatibility) says what this version keeps compatible with them and
[Appendix A](#appendix-a--changes-since-interface_110md) lists the changes.

**The addon is the master.** This document describes what the addon and `tools/merge.py` (this repository)
produce and read. The website (`../php/WorldCodex`) and the desktop app (`../cpp/WorldCodex-App`) follow it;
what they still have to change is in [Appendix B](#appendix-b--follow-ups-for-the-website-and-the-app).

Code references: addon `Codec.lua`, `Store.lua`, `Report.lua`, `Export.lua`, `Sync.lua`, `Core.lua`,
`AH/History.lua`, `UI/Windows.lua`; `tools/merge.py`; `.github/workflows/data.yml`.

---

## 1. Scope, topology, roles

```
EXPORT (addon → website)                          IMPORT (website → addon)
──────────────────────────                        ─────────────────────────
addon: /worldcodex export → share string           website runs tools/merge.py over the stored uploads:
desktop app: SavedVariables → share string               Community.lua + manifest.json  (§7, §8)
     │                                                   dataset.json → website database (§6)
     ▼                                                         │
website: /upload page or POST /api/v1/uploads                  ▼  GET /dataset/{Community.lua|manifest.json}
     stores the raw upload per installation (uid)      data.yml (2x weekly): verify, test, commit
                                                       Data/Community.lua, tag, package → CurseForge / Wago
                                                               │
                                                               ▼
                                                       addon loads the global WorldCodex_CommunityData
```

- The addon **cannot use the network**. Export is copy and paste; the community file reaches players only
  with an addon update. Guild members tell each other when a newer file exists (`G:<generated>`, §7.3),
  and guild and group members tell each other their addon version (`A:<a.b.c>`, `Sync.OnVersion`; not
  with `settings.updateNotice` off), so players with an older version learn that a newer one exists.
- Producers of share strings: the addon (`Report.ExportString`) and the desktop app (built from the
  SavedVariables file, §4). Consumers: the website (header check, storage), `tools/merge.py` (full
  validation and merge), the addon's `/worldcodex import` (`Store.ValidateSnapshot`/`Store.ImportPeer`).
- Producer of `Community.lua`: `tools/merge.py write_lua`, run by the website. Consumer: the addon.
- The website's read API `/api/v1/*` is for browsers, the app and third parties; the addon never calls it.

### Reading conventions

- `Type` uses Lua types as they appear after decoding: `int`, `num`, `str`, `bool`, `table`, `array`
  (a table with keys `1..n`), `map` (arbitrary keys). In JSON numeric keys become strings.
- **Optional** fields may be absent or `nil`/`null`; consumers treat every non-id field as nullable and
  ignore unknown fields (forward compatibility).
- `Req` = required for the producer to include / the consumer to accept.

## 2. Shared conventions

| Convention | Definition | Code |
|---|---|---|
| Money | Copper. 1 gold = 10,000 copper. Fields `m`, `p`, `c`, `mi/md/mn/mx` | |
| Spawn cell | `cell = cx*100 + cy`, `cx = floor(x*100)`, `cy = floor(y*100)`, each clamped to 0..99, x/y ∈ 0..1 → cell ∈ 0..9999 | `Store.CellKey` |
| Map id | Game map id (e.g. 1429). **Negative** = instance without a map id (`-389` = instance 389; on WoW Forever instances give addons neither coordinates nor a map id) | `Store.AddZone`, `ns.InstanceZone` |
| Day | `floor(unixTime / 86400)` | `Prices.Day` |
| Weapon speed | Milliseconds (1900 = 1.90 s) | `wd[3]` |
| Locale | WoW client locale, 4 letters (`^%a%a%a%a$`): `enUS enGB deDE frFR esES …` | `LOCALE_OK` |
| Faction | `"Alliance"` \| `"Horde"` | |
| Realm | Normalized realm name, 1–40 chars, no `\|`: `GetNormalizedRealmName()`, else `GetRealmName()` without spaces, `-` and `\|`, else `"Forever"` (`Store.FOREVER_REALM`; WoW Forever has no realms, one market per faction). On a Hardcore character (`C_GameRules.IsHardcoreActive()`) `-Hardcore` is added: `"Forever-Hardcore"`; realm names themselves never contain `-` | `RealmName` in `Store.lua` |
| Market key | `"<realm>\|<faction>"` (e.g. `"Forever\|Horde"`); `"*"` = every normal market pooled, `"hc"` = every Hardcore market pooled (Lua file only, §7.3) | `Store.CommunityMarket`, merge.py `ALL_MARKETS` |
| Installation id `uid` | Random, no character or account names: `NewUid()` = 16 hex chars (`%08x%08x`) | `Store.lua` |
| Revision `rev` | Counter of the installation's changes (`DB.meta.rev`); a revision is *sealed* when a share string is built or the SavedVariables file is written at logout (`Store.Seal`), the next change opens a new one. Every record carries `rv`, the revision of its last change (never exported) | `Store.Mark`, `Store.Seal` |
| Source key | `int` npc id (> 0), or string ≤ 80: `go:<objectId>`, `skin/herb/mine/salvage/pickpocket/lockpick:<npcId>` (gathering on a mob's corpse, pickpocketing), `de/mill/prospect:<inputItemId>` (disenchant/mill/prospect with a known input), `fish:<mapId>`, `item:<containerItemId>`, `quest:<questId>`, `kind:<kind>` (pooled, no specific origin), `name:<name>` (mob without an id), also `<gather>:name:<name>` | `Collector.ResolveSource`, `Quests.lua` |
| Npc key (`qg`, `qt`, `np` keys) | npc id (`0 < id < 1e8`, integer) or `"go:<digits>"` (≤ 20 chars; merge.py: ≤ 9 digits) | `NpcKey` in `Store.lua`, merge.py `_npc_key` |
| Source kind `k` | `mob herb mine skin fish pickpocket lockpick object container quest disenchant mill prospect salvage other` | `ns.KIND_ORDER` |
| Classification `cl` | `elite` \| `rare` \| `rareelite` \| `worldboss` | |
| Reaction `r` | `hostile` \| `neutral` \| `friendly` | |
| Npc role `f` | subset of `gossip vendor quest trainer taxi banker` | |
| Quest repeat `rp` | `"daily"` \| `"weekly"` | |
| Trainer kind `tt` | `class` \| `profession` \| `pet` \| `general` | |
| Profession key `pf` | language-independent, letters and digits, 1–24 chars (addon `^%w+$`): recipes `alchemy blacksmithing enchanting engineering leatherworking tailoring cooking firstaid smelting jewelcrafting inscription poisons`; trainers also `herbalism mining skinning fishing` (`mining` is the trainer's skill, its recipes are `smelting`) | `Crafting.lua`, `Trainers.lua` |
| Effect trigger | `use` \| `equip` \| `proc` \| `learn` | |
| Equip slot `eq` | `INVTYPE_…` token, `^INVTYPE_[A-Z_]+$` | |
| Strings | UTF-8; `\|` is stripped by receivers; names ≤ 80 chars, descriptions ≤ 1000, effect texts ≤ 250 | `Str()` |

Privacy: uploads contain the random `uid`, no character or account names. Prices carry the realm and faction
they were scanned on.

---

# 3. EXPORT — share string

Produced by `Store.Snapshot(opts)`, built in a background job by `Report.ExportString` /
`Report.ExportStringAsync`, serialized by `Codec.Encode`. The same snapshot shape is used for guild sync
(§3.5.8) and `/worldcodex import`, so the website, merge.py, guild members and the addon read one format.

## 3.1 Transport (HTTP, website)

| | Web page | API |
|---|---|---|
| Route | `GET /upload` (Livewire `SubmitShareString`) | `POST /api/v1/uploads` |
| Body | form field `shareString` | JSON `{"share_string": "WCX1:…"}` |
| Limits | ≤ 5,000,000 chars; ≤ 50,000,000 bytes after inflate | same |
| Rate limit | 20/h per user and per IP | 20/h per token user, else per IP |
| Auth | session, guests allowed | optional bearer token with ability `uploads_create`; invalid → `401`, missing ability → `403` |

The addon points players to `ns.UPLOAD_URL = "https://worldcodex.net/upload"` (export window, tutorial badges,
`/worldcodex upload`, options). API answer (the page shows `message`):

```json
{ "data": { "outcome": "created|replaced|delta_stored|unchanged|outdated|missing_base|foreign_installation",
            "message": "…",
            "snapshot": { "uid": "…", "rev": 42, "base": null, "locale": "deDE", "realm": "Forever",
                          "faction": "Horde", "taken_at": "ISO-8601",
                          "counts": {"sources":0,"vendors":0,"recipes":0,"trainers":0,"spells":0,"npcs":0,
                                     "items":0,"prices":0} } } }
```

| outcome | HTTP | Meaning | Client action |
|---|---|---|---|
| `created` | 201 | first upload of this `uid` | done |
| `replaced` | 200 | newer full upload | done |
| `delta_stored` | 200 | delta stored next to the upload it builds on | done |
| `unchanged` | 200 | this `rev` already stored | nothing |
| `outdated` | 200 | newer data already stored; ignored | nothing |
| `missing_base` | 422 | delta, but no stored upload reaches `base` | player unticks "Only what is new…" and uploads the **full** string |
| `foreign_installation` | 409 | `uid` owned by another account | log in / send that account's token |
| — | 422 | malformed string (`errors.share_string`) | show message |

Storage requirements (website, §3.7).

## 3.2 Envelope

```
WCX1:<mode>:<base64>
  mode "Z" → base64( raw-DEFLATE(serialized) )   raw DEFLATE, wbits −15 — NOT zlib (0x78…) or gzip (0x1f…)
  mode "R" → base64( serialized )                 only when no compressor is available
```

- Legacy prefix `IDB1:` (before the rename) is accepted by every receiver and read as `WCX1:`.
- Whitespace inside the string is stripped before decoding (`Codec.Decode`, merge.py `decode_share_string`,
  website `ShareStringDecoder::normalize`).
- Compression: the client's `C_EncodingUtil.CompressString` when a one-time self-check confirms raw DEFLATE
  (first-byte block header 1..5, round trip, LibDeflate cross-check when present), else LibDeflate level 5.
  LibDeflate is not bundled (`## OptionalDeps`): only when another addon provides it. Without either, `R`.
  Receivers: PHP `gzinflate`, merge.py `zlib.decompress(raw, -15)`.

## 3.3 Serializer grammar (`Codec.Serialize`; receivers `Codec.Deserialize`, merge.py `_parse_ser`, PHP `ShareStringDecoder::parse`)

```
value   := number | string | bool | table
number  := "n" <number> ";"        integers with |v| < 1e14 print exactly (tostring), else integers
                                    within 2^53 via "%d", else "%.6g"; NaN/±inf serialize as "n0;"
string  := "s" <byteLength> ":" <bytes>      (length in bytes, not characters)
bool    := "T" | "F"
table   := "{" (key value)* "}"     keys: number or string only; other keys, and function/userdata/thread
                                    values, are skipped
array   := table with keys 1..n without gaps
```

- A root value of an unsupported type serializes as `F`.
- Nesting: **12** table levels in the addon (error at `depth >= 12`); merge.py and the PHP decoder reject
  only `depth > 12`. Producers never exceed 12.
- Trailing data after the root value, empty input and a string length beyond the input are errors.
- Numbers decode to integers when integral (merge.py `float.is_integer()`, PHP `floor(v) == v`).

## 3.4 Root object — the snapshot

Header-checked by the website, validated record by record by merge.py `validate()` and by the addon
(`Store.ValidateSnapshot`, imports). Both validators rebuild every record from known fields only.

| Field | Type | Req | Constraints | Meaning |
|---|---|---|---|---|
| `v` | int | yes | `1` full; `2` delta (§3.6), needs `base`. Anything else is rejected by every receiver | snapshot kind |
| `base` | int | delta only | > 0, ≤ 1e12 | `rev` of the upload the delta builds on |
| `uid` | str | yes | merge.py and website `^[0-9a-zA-Z]{4,40}$`, else rejected. Addon import: any string, cut to 80, `"?"` when missing | installation id |
| `rev` | int | yes | > 0 (else 0) | revision when the snapshot was built |
| `t` | int | yes | unix time | when the snapshot was taken |
| `lc` | str | no | locale | client locale (`GetLocale()`) |
| `rl` | str | no | 1–40 chars, no `\|` (addon import also accepts 0) | realm of the prices; sent whenever prices are requested (every share string and guild sync), also with an empty `ah` |
| `fc` | str | no | `Alliance` \| `Horde` | faction of the prices; sent with `rl` |
| `src` | map | **yes** | addon import: > 20,000 entries rejects the snapshot | drop sources (§3.5.1) |
| `ah` | map | no | merge.py ≤ 50,000 entries | latest auction scan per item (§3.5.9) |
| `ahd` | map | no | merge.py ≤ 50,000 items, ≤ 90 days each | daily price history per item (§3.5.10); share strings only, not kept on import |
| `vd` | map | no | ≤ 5,000 | vendors (§3.5.2) |
| `rc` | map | no | ≤ 5,000 | recipes (§3.5.3) |
| `np` | map | no | ≤ 20,000 | NPCs (§3.5.4) |
| `tr` | map | no | ≤ 5,000 | trainers (§3.5.5) |
| `sl` | map | no | ≤ 20,000 | spells (§3.5.6); website only, not kept on import |
| `is` | map | no | ≤ 5,000 | item sets (§3.5.11); not kept on import |
| `it` | map | no | ≤ 50,000 | item facts (§3.5.7); not kept on import |
| `wq`, `wi` | map | no | ≤ 50,000 each | website-only data of quests and items (§3.5.12); share strings only, not kept on import. `wm` (mobs) is sent by older versions only: its facts are in `np` now (§3.5.4) |

## 3.5 Datatypes

Producer shaping of the share string (`Report.ExportString`: `Store.Snapshot{ minN = 1, cells = 16, ah,
ahMaxAge = 30 days, ahHistory = 14, ahSince, vendors, recipes, npcs, trainers, spells, sets, items, web,
questBases, since }`): sources with `n ≥ 1`; the 16 busiest spawn cells per map for sources, 4 for vendors, 8 for NPCs;
latest scans ≤ 30 days old; 14 days of price history; quest-item sample sizes also for items that never
dropped (`questBases`). Receiver caps are named per field; where the addon and merge.py differ, both are given.

**Record languages.** Named records (`src`, `vd`, `np`, `tr` and its `n:` services, `sl`, `is`, `it`) carry `lc` only
when their name was saved in another client language than the snapshot's `lc` (the player switched the game
language: the addon stamps older names with the old language at the first login in the new one and clears the
stamp when a name is read again). Receivers count every name under its record's language; the addon's import
drops a record `lc` equal to the snapshot's.

### 3.5.1 Source — `src[key]`

| Field | Type | Req | Constraints (receiver) | Meaning |
|---|---|---|---|---|
| `nm` | str | no | ≤ 80, `\|` stripped | name in the uploader's language |
| `lc` | str | no | locale | language of `nm` (see above) |
| `k` | str | no | missing → `other` | kind (§2) |
| `n` | int | **yes** | 0 < n ≤ 1e7, else the record is dropped | sample size: mobs = corpses looted or confirmed empty (kills never looted are excluded), quests = turn-ins, everything else = attempts |
| `m` | int | no | 0..1e12, default 0 | coin in copper, summed over `n` |
| `l` | map | no | see LootEntry | `{ itemId: [d, q, hist?] }` |
| `qb` | map | no | ≤ 500 entries, `qb[itemId] ≤ n`, 0 allowed | sample size of quest items: only attempts made while a quest in the log still needed the item; `qb[itemId] = n` for quest items that turned out to drop without the quest; 0 = known to drop, no attempt with the quest yet |
| `sp` | map | no | cell 0..9999, count ≤ 1e7; addon import ≤ 64 cells per map | `{ mapId: { cell: count } }` |
| `zn` | map | no | ≤ 16 entries; integer map ≠ 0, \|map\| < 1e7; count 1..1e7 | zones without a position (negative = instance); the merge moves 1415 to -3039 (Krol'dok) and 1416 to -2959 (City of Dalaran), the maps older addons counted for those dungeons |
| `ch` | map | no | keys in `l`, value `true` | quest choice rewards |
| `rp` | str | no | `daily` \| `weekly` | repeatable quest |
| `cm` | array | no | `[mc, ca, lo, hi]`, mc ≤ ca ≤ 1e7 (merge.py ca > 0), lo/hi ≤ 1e9 | `[coin drops, attempts since coin tracking began, min copper, max copper]` |
| `lv` | array | no | `[a, b]`, 1 ≤ a ≤ b ≤ 100 | mob level range; for quests the quest level (a = b) |
| `cl` | str | no | classification | |
| `qg`, `qt` | npc key | no | | quest giver / turn-in |
| `rq` | map | no | ≤ 20 entries, count 1..1000 | items the quest requires |
| `si` | int | no | > 0 | item that starts the quest |
| `rg` | map | no | ≤ 20 factions; `{ factionId: [n, v] }`, id 1..1e6, 1 ≤ n ≤ 1e7, v integer, \|v\| ≤ 1e9 | reputation: `n` = kills/turn-ins that changed the standing with the faction, `v` = their summed change (negative = loss). Average change = `v / n`. Recorded from `CHAT_MSG_COMBAT_FACTION_CHANGE` (patterns from `FACTION_STANDING_INCREASED`/`DECREASED`/`…_BONUS`) or else `FACTION_STANDING_CHANGED` (difference to the known standing), each change once, given to the quest turned in within 2 s, else to the only kind of mob the player killed within the 2 s before; otherwise dropped. Not confirmed in game yet |

**LootEntry** `l[itemId] = [d, q, hist?]`: `d` = attempts the item dropped in (`d ≤ qb[itemId]` for items in
`qb`, else `d ≤ n`), `q` = total quantity, `hist` = `{ stackSize: count }` (≤ 50 sizes, size 1..10000,
dropped when its sum exceeds `d`). **Drop rate** = `d / n`, or `d / qb[itemId]` for items in `qb`. The addon
shows a 95% range (`Stats.Range`) and never a bare percentage without `n`: the binomial tails of 2.5% each, **given
that the item dropped at all** (only items that dropped are listed): `lo` solves `P(X >= d) / P(X >= 1) = 0.025` (0 for
`d = 1`), `hi` solves `P(X <= d | X >= 1) = 0.025` (1 for `d = n`); `d = 0`: `0` to `1 - 0.025^(1/n)`; with more than
20 drops and more than 20 misses the Wilson interval, which hardly differs. Example: 1 of 1 = 0-100%, 2 of 2 =
4.9-100%. The Wilson lower bound only orders sources.

### 3.5.2 Vendor — `vd[npcId]`

Key: npc id (int > 0; addon import also < 1e8). ≤ 5,000.

| Field | Type | Req | Constraints | Meaning |
|---|---|---|---|---|
| `nm` | str | no | ≤ 80 | vendor name |
| `lc` | str | no | locale | |
| `sp` | map | no | ≤ 16 cells per map | where the vendor was visited |
| `i` | map | **yes** | ≤ 300 offers | `{ itemId: Offer }` (replaced only by a complete merchant scan) |
| `cy` | map | no | ≤ 20 | `{ currencyId: { n, ic?, lc? } }` names (≤ 80) and icon file ids of the currencies its offers' `cu` cost, from the addon's `db.currencies`; export strings only, not kept by `ValidateSnapshot` (the addon names currencies through the client), merge.py → JSON-only `currencies` (§6.14) |

**Offer**: `p` int (req, ≤ 1e9) price in copper; `st` int (≤ 1000, default 1) stack per purchase; `lim` bool,
limited stock; `x` map `{ costItemId: count }` (≤ 5, count ≤ 1e6) item costs such as tokens; `cu` map
`{ currencyId: amount }` (≤ 5, amount ≤ 1e7) currency costs such as honor or marks (`GetMerchantItemCostItem`
returns a `currency:` link for them; before 1.3.0 they were dropped, so such offers had `p = 0` and no cost).

### 3.5.3 Recipe — `rc[key]`

Key: product item id (int > 0) or `"enchant:<spellId>"` (recipes without an item). ≤ 5,000.

| Field | Type | Req | Constraints | Meaning |
|---|---|---|---|---|
| `pf` | str | **yes** | profession key; merge.py `^\w{1,24}$` | profession |
| `mn`, `mx` | int | no | 1..100, default 1; stored `mx = max(mn, mx)` | items made per craft |
| `r` | map | **yes** | ≤ 12 reagents, count 1..1000 | `{ reagentItemId: count }` (required basic reagents) |
| `sid` | int | no | 1..1e8 | the recipe's spell id (for `enchant:` keys the key's own id) |

### 3.5.4 NPC — `np[key]`

Key: npc key. ≤ 20,000. Recorded when the player interacts (gossip, merchant, quest, trainer, taxi, bank
windows) or sees the NPC within about 28 yards out of combat. The position is always the player's own (addons
cannot read other units' positions), so locations come only from interactions.

| Field | Type | Req | Constraints | Meaning |
|---|---|---|---|---|
| `nm` | str | no | ≤ 80 | name |
| `lc` | str | no | locale | |
| `sp` | map | no | ≤ 8 maps, ≤ 24 cells per map (producer: 8 per map) | interaction spots; merge.py drops them for records without a role (sightings) |
| `lv` | array | no | `[a, b]`, 1 ≤ a ≤ b ≤ 100 | level range |
| `cl` | str | no | classification | |
| `r` | str | no | reaction | |
| `f` | map | no | `{ role: true }` | roles |
| `ct` | int | no | 1..1000 | creature type id (`UnitCreatureType`, 2nd return; the same in every language; names from `C_CreatureInfo.GetCreatureTypeInfo`) |
| `cf` | int | no | 1..10000 | creature family id (`UnitCreatureFamily`, beasts; `C_CreatureInfo.GetCreatureFamilyInfo`) |
| `ab` | map | no | `{ spellId: casts }`, ≤ 40, casts 1..1e7 | abilities: `UNIT_SPELLCAST_SUCCEEDED` of hostile, not player-controlled creatures (each cast once, by cast GUID); the spells are in `sl`. Hidden in instances and possibly in combat (secret values) |
| `ko` | map | no | `{ questId: { objective: kills } }`, ≤ 20 quests, objective 1..10, kills 1..1e7 | quest objectives this mob advanced: the objective's count rose while exactly one kind of mob the player killed died within 5 s before to 3 s after |
| `ls` | int | no | 1..4e9 | rare creatures (`cl` `rare`/`rareelite`): unix time it was last seen |
| `rz` | map | no | `{ mapId: sightings }`, ≤ 8 maps, integer map ≠ 0, count 1..1e7 | rare creatures: sightings per zone (at most one per creature and 10 minutes; any distance, nameplates included; never a position) |

Rare creatures are recorded at any distance (`cl`, `ls`, `rz`), other sightings only within about 28 yards.
The count fields (`ab`, `ko`, `rz`) are the installation's totals; the addon subtracts the player's own counts
from the community layer when the player is a contributor.

### 3.5.5 Trainer — `tr[npcId]`

Key: npc id (`0 < id < 1e8`). ≤ 5,000 trainers, ≤ 400 services each; trainers without a valid service are
dropped. Read from the trainer window with every filter on (also what the player knows or cannot learn yet).

| Field | Type | Req | Constraints | Meaning |
|---|---|---|---|---|
| `nm` | str | no | ≤ 80 | |
| `lc` | str | no | locale | |
| `tt` | str | no | trainer kind; missing → `general` | a class trainer is recognised by its title naming the player's class |
| `pf` | str | no | profession key, kept only with `tt = "profession"` | |
| `cls` | str | no | `^[A-Z]{1,20}$`, kept only with `tt = "class"` | class file name |
| `s` | map | **yes** | key = spell id (`0 < id < 1e8`) or `"n:<name>"` (≤ 80, name with the rank in brackets, when the client gave no spell id) | services |

**Service**: `c` int ≤ 1e9 (copper; training points at pet trainers), `lv` int ≤ 100, `sk` int ≤ 1000,
`it` int 1..1e8 (item the recipe creates); `nm` (≤ 80) and `lc` only for `n:` keys.

### 3.5.6 Spell — `sl[spellId]`

Key: spell id (`0 < id < 1e8`). ≤ 20,000. Trainer services and recipe spells as the uploader's client shows
them. Website only: the addon reads spells from its own client (`C_Spell`).

| Field | Type | Req | Constraints | Meaning |
|---|---|---|---|---|
| `n` | str | **yes** | ≤ 80, non-empty | name |
| `rk` | str | no | ≤ 80 | rank / subtext |
| `ic` | int | no | 1..1e9 | icon file id |
| `ds` | str | no | ≤ 1000 | description |
| `lc` | str | no | locale | |

### 3.5.7 Item — `it[itemId]`

Key: item id (int > 0). ≤ 50,000. Requires `n`. Item details (`iv … fx`) only for weapons, armour and items
with a use spell, read once per item from bags, equipped gear, received items, chat links, auction house
results and inspected players.

| Field | Type | Req | Constraints | Meaning |
|---|---|---|---|---|
| `n` | str | **yes** | ≤ 80 | name in the uploader's language |
| `lc` | str | no | locale | |
| `ql` | int | no | ≤ 10 | quality |
| `v` | int | no | ≤ 1e9 | vendor sell price |
| `il`, `rq` | int | no | ≤ 1000, ≤ 100 | item level, required level |
| `cl`, `sc` | int | no | ≤ 100 | class / subclass ids |
| `eq` | str | no | `^INVTYPE_[A-Z_]+$` | equip slot |
| `ic` | int or str | no | int > 0 or string ≤ 120 | icon |
| `sk` | int | no | ≤ 10000 | max stack |
| `bd` | int | no | ≤ 10 | bind type |
| `iv` | int | no | ≤ 40 | inventory type (`Enum.InventoryType`) |
| `du` | int | no | ≤ 1000 | durability |
| `set` | int | no | ≤ 1e6 | item set id |
| `un` | int | no | ≤ 100 | max equipped (unique) |
| `us` | int | no | ≤ 1e7 | use spell id |
| `st` | map | no | ≤ 40; key `^[A-Z0-9_]{1,48}$`, \|v\| < 1e6 (one decimal) | base stats as `C_Item.GetItemStats` names them (`ITEM_MOD_STRENGTH_SHORT`, `RESISTANCE0_NAME` = armour, `ITEM_MOD_DAMAGE_PER_SECOND_SHORT`, …), language-independent; random suffixes not included |
| `wd` | array | no | `[min, max, speedMs?]`, min ≤ max ≤ 1e5, speed ≤ 10000 | weapon damage and speed (from the tooltip) |
| `fx` | array | no | ≤ 8 × `[trigger, text]`, text ≤ 250 | effect lines in the uploader's language |

### 3.5.8 Guild sync snapshot

`Store.Snapshot({ minN = 3, ah = true, ahRelevant = true, cells = 8 })` (`Sync.SendSnapshot`): only `src`,
`ah` (items that drop from recorded sources or are farming goals, scans ≤ 3 days old), `rl`, `fc`. No `ahd`.
Not a website interface. Receivers read `D` messages only from the guild channel or from senders they asked (`Q`),
at most 2000 chunks each.

### 3.5.9 Price (latest scan) — `ah[itemId]`

| Field | Type | Req | Constraints | Meaning |
|---|---|---|---|---|
| `t` | int | **yes** | merge.py ≤ now + 1 day | scan time |
| `md` | int | **yes** | merge.py ≤ 1e12 | median unit price, copper |
| `mi`, `mn`, `mx`, `q` | int | no | merge.py ≤ 1e12 | min, mean (outliers trimmed, IQR), max, listed quantity |

On import the addon drops all prices when the snapshot's `rl`/`fc` differ from the player's own.

### 3.5.10 Price history — `ahd[itemId]`

The daily rollups of an item, for every item in `ah`:

```
"day:mi,md,mn,mx,q,c;day:mi,md,mn,mx,q,c;…"     days in ascending order, empty field = unknown
```

`day` per §2; `mi` lowest, `md` median, `mn` mean and `q` quantity of the day's scans (medians and means
averaged over the day's scans), `mx` highest, `c` number of scans that day. This is the string the addon
saves per item (`ah[id].hd`, `Prices.EncodeDays`); the share string carries it cut to the shared days
(`Prices.DaysSince`), so building it creates no tables in game.

- Full string: the last **14** days (`Report.AH_HISTORY_DAYS`).
- Delta: only the days from the day the base revision was sealed on (`meta.sealedAt[base]`; that day's
  rollup kept growing), at most 14; unknown seal time → 14 days. Only price records changed after `base`.
- Delta after a market switch (`meta.marketRev` > `base`, §3.6): the last 14 days of every price of the
  current market, as in a full string.
- merge.py also accepts the table form `{ itemId: { day: { mi, md, mn, mx, q, c } } }` (SavedVariables
  input, desktop app); both mean the same.
- Size guide (real data, 7,357 items): a full share string is ~0.5 MB without history; 14 days add ~1.5 MB.

### 3.5.11 Item set — `is[setId]`

Key: item set id (`0 < id < 1e6`, the `set` of §3.5.7). ≤ 5,000. Every set the client's loot journal lists
(`C_LootJournal.GetItemSets()`: name, item level; once per session) and the sets of the pieces the player's
client reads (§3.5.7). The client lists no pieces of a set (`C_LootJournal.GetItemSetItems` returns nothing on
WoW Forever, the tooltip shows "(0/0)"): the pieces are the items with that `set`, plus `i` if the journal
ever gives some. A record without any valid field is dropped.

| Field | Type | Req | Constraints | Meaning |
|---|---|---|---|---|
| `n` | str | no | ≤ 80 | name (`C_Item.GetItemSetInfo`) in the uploader's language |
| `lc` | str | no | locale | |
| `il` | int | no | 1..1000 | item level (loot journal) |
| `i` | array | no | ≤ 40 item ids 1..1e8 | pieces the loot journal lists |
| `b` | array | no | ≤ 10 bonuses | set bonuses in the tooltip's order (ascending piece count) |

**Bonus** `{ p, tx, s }`, at least one of them: `p` int 1..50 = pieces needed (from "(2) Set: …"; missing on
the line of a bonus that was active when read, "Set: …"); `tx` str ≤ 250 = the tooltip's text in the uploader's
language (missing when the client shows none: then the spell's description, `sl[s].ds`, is the text); `s` int
1..1e8 = bonus spell (`C_Item.GetSetBonusesForSpecializationByItemID` with the player's spec, else the first spec
of any class that gives spells; recorded in `sl` too). The spells are paired with the lines by position only when
there are as many as lines; otherwise the lines come first without `s`, then one `{ s }` entry per spell.

### 3.5.12 Website-only data — `wq[questId]`, `wi[itemId]` (and the legacy `wm[npcId]`)

Facts the addon itself does not show, collected for the website (`Web.lua`, saved apart in `db.web`). Keys:
quest id, npc id, item id (int 1..1e8). Share strings only (`opts.web`), never guild sync; validated by the addon
(`Web.Validate`) but not kept on import. The player can drop them from the saved file once uploaded
(`/worldcodex web drop`, options, export window after "I uploaded it"): records with `rv` ≤ the uploaded
revision = max(`contributors[uid]` of the community file, `meta.uploaded` = `rev` of the last share string the
player confirmed). **A missing record therefore says nothing**: receivers keep an installation's earlier
website records when later uploads (deltas and full ones) lack them, and a record sent again replaces the
earlier one field by field, with counts that never shrink (they start again from zero after a drop: the larger
count per key wins), and texts in another language replacing all texts of the record (merge.py `_lay_web`).
`lc` = language of a record's texts (only when it differs from the snapshot's). A record without any valid
field is dropped. Nothing here is confirmed in game yet.

**`wq[questId]`**

| Field | Type | Constraints | Meaning |
|---|---|---|---|
| `tx` | map | `d`, `o`, `p`, `c`: str ≤ 2000 | quest texts: description and objective text (accept window, `GetQuestText`/`GetObjectiveText`), progress text (hand-in window, `GetProgressText`), completion text (reward window, `GetRewardText`). Colour codes removed; the player's name replaced by `$N` |
| `ob` | array | ≤ 10 × `{ t, n, tx }` | objectives from the quest log (`C_QuestLog.GetQuestObjectives`): `t` = type (`monster`, `item`, `object`, `event`, …; letters, ≤ 20), `n` = required count (1..1e7), `tx` = text without the count (≤ 250) |
| `km` | map | `{ objective: { npcId: n } }`, objective 1..10, ≤ 20 mobs each, n 1..1e7 | legacy (versions before this one): which mob advanced a `monster` objective. Now `np[npcId].ko` (§3.5.4); the addon moves saved `km` there at login |
| `xp` | array | `[xp, level?]`, xp 1..1e7, level 1..100 | XP reward (`QUEST_TURNED_IN`) with the player's level then; the addon keeps the largest seen. Coin rewards stay in `src` `m` |
| `nm` | str | ≤ 80 | quest title (`C_QuestLog.GetTitleForQuestID`, else the log entry's title), read while the quest is in the log |
| `hd` | str | ≤ 80 | header the quest is listed under in the log (zone or category, `C_QuestLog.GetInfo` of the header entry above it); missing for quests under a collapsed header |
| `lg` | map | see below | facts known **before the turn-in**, from the quest log, the accept window and the hand-in window. Quests the player has in the log but never turned in have a `wq` record (and no `src` record): the website can show them from `nm`, `hd`, `tx`, `ob` and `lg`. A later record replaces the earlier `lg` key by key (a key missing from it keeps the earlier value) |

`lg` fields (all optional; a missing one says nothing):

| Field | Type | Constraints | Meaning |
|---|---|---|---|
| `lv` | int | 1..100 | quest level (`GetInfo().level`, else `GetQuestDifficultyLevel`) |
| `dl` | int | 1..100 | difficulty level (`C_QuestLog.GetQuestDifficultyLevel`) |
| `sg` | int | 1..40 | suggested group size (0 = none, left out) |
| `fq` | int | 1..10 | `Enum.QuestFrequency` (1 daily, 2 weekly, 3 by scheduler; 0 = normal, left out) |
| `tg`, `el` | int, `1` | tag 1..1e6 | `C_QuestLog.GetQuestTagInfo`: tag id (group, dungeon, raid, PvP, …), `el = 1` when elite |
| `ty` | int | 1..1e6 | `C_QuestLog.GetQuestType` |
| `ta` | int | 1..1e6 | time limit in seconds (`GetTimeAllowed`) |
| `rm` | int | 1..1e10 | copper the quest asks for (`GetRequiredMoney`) |
| `mo` | int | 1..1e10 | reward copper as the log shows it (`GetQuestLogRewardMoney`; can depend on the player's level) |
| `xp` | array | `[xp, level?]` | reward XP as the log shows it (`GetQuestLogRewardXP`) with the player's level then |
| `rw`, `ch` | map | ≤ 10, `{ itemId: count }`, count 1..1e4 | reward items and choice items as the log lists them (also for quests nobody turned in) |
| `cu` | map | ≤ 10, `{ currencyId: amount }` | reward currencies (`GetQuestRewardCurrencies`, total amount) |
| `rs` | array | ≤ 10 spell ids | reward spells (`C_QuestInfoSystem.GetQuestRewardSpells`) |
| `qg`, `si` | npc key, int | as `src` | giver and start item, from the accept window |
| `sp` | map | ≤ 4 maps × ≤ 4 cells, `{ mapId: { cell: n } }` | where the player accepted it (cells as `src` `sp`) |
| `qt`, `rq` | npc key, map | as `src` | turn-in NPC and required items, from the hand-in window while the quest is not done |

The log is read at login and `/reload` (`PLAYER_ENTERING_WORLD`) and on every log change, so quests already in
the log count too. The reward facts are read once per quest and session (again after 30 s while an item was not
loaded, at most 5 reads) outside
combat and while no quest frame or the world map is shown: the classic `GetQuestLog*` functions read the
selected quest, so the addon selects the quest for the read and puts the player's selection back. For quests
accepted before the addon saw the accept window, `tx` `d`/`o` come from the log (`GetQuestLogQuestText`).

**`wm[npcId]`** (legacy: sent by versions before this one; the addon now records these facts in `np` (§3.5.4) and
moves saved `web.m` there at login. Receivers still accept it.)

| Field | Type | Constraints | Meaning |
|---|---|---|---|
| `ct` | int | 1..1000 | creature type id (`UnitCreatureType`, 2nd return; the same in every language) |
| `cf` | int | 1..10000 | creature family id (`UnitCreatureFamily`, beasts) |
| `ab` | map | `{ spellId: casts }`, ≤ 40, casts 1..1e7 | abilities: `UNIT_SPELLCAST_SUCCEEDED` of hostile, not player-controlled creatures (each cast once, by cast GUID); the spells are in `sl`. Hidden in instances and possibly in combat (secret values) |

**`wi[itemId]`**

| Field | Type | Constraints | Meaning |
|---|---|---|---|
| `ur` | array | ≤ 8 str ≤ 250 | requirement lines of the tooltip (`Enum.TooltipDataLineType.UsageRequirement`: classes, races, profession skill, reputation) in the uploader's language; read with the item details (§3.5.7) |
| `sx` | map | `{ suffixId: drops }`, ≤ 40, id ≠ 0, \|id\| ≤ 1e6 | random suffixes of looted items (7th field of the item string) |
| `sn` | map | `{ suffixId: name }`, name ≤ 80 | the item's name with that suffix, in the uploader's language |

## 3.6 Delta protocol

- A full snapshot (`v = 1`) holds the installation's **lifetime totals**, so uploading again never counts
  twice: the merge keeps one state per `uid`. An older upload (lower `rev`) arriving later is ignored. Data
  imported from other players or received through guild sync is never part of an upload.
- A delta (`v = 2`, `base = R`) holds only **whole records** whose `rv > R` (records without `rv` count as
  changed), never increments; its `ahd` per §3.5.10. Records are replaced on overlay, never summed.
- R is sealed before the string is built (over several frames): a record changed meanwhile gets a newer revision
  and travels with the next delta, whether or not this string already had the change.
- Base choice: `contributors[uid]` of the shipped community file (`Store.DeltaBase`: a number,
  0 < value ≤ `DB.meta.rev`, else a full string). The player gets a full string by unticking "Only what is new
  since your upload in the community data" (e.g. after `missing_base`). The base only moves with a new
  community file, so every delta until then repeats all changes since that base.
- Receivers that do not know `v = 2` reject deltas.
- Missing base: merge.py `compose` skips and reports the delta; the website answers `missing_base`;
  `ImportPeer` refuses it unless an earlier import of the same `uid` has `rev ≥ base`.
- `ImportPeer` keeps one record per `uid` (a player's characters and imported strings share it) and refuses a
  snapshot older than the one it has.
- Deleted records (`/worldcodex prune`) cannot be expressed in a delta; they leave with the next full upload.
- Prices in a delta: a string holds one market (`rl`/`fc`), the one of the character on screen. When the player
  changed to a character of another market (`Store.UseMarket`), the addon opens a new revision and keeps it as
  `meta.marketRev` (absent = never switched; the first market is no switch). While `meta.marketRev > base`, a
  delta's `ah` holds **all** prices of its market with scans ≤ 30 days old, not only the changed ones (uploads up
  to the base carried another market), and `ahd` their full 14 days; every other section stays limited to
  changed records. Once an upload from after the switch is the base, prices are limited to changes again. The new
  revision also means that a string built after a switch never has the `rev` of the string before it.
- merge.py merges a delta's `ah` into the same market of that installation and lays its `ahd` days over the
  earlier ones; the installation's other markets stay as they were (§5). `ImportPeer` overlays `ah`, except prices of another realm/faction
  than the player's (dropped; the earlier ones stay).

## 3.7 Storage requirements (website)

- Store the raw upload per `uid`: at least the newest full upload and every delta after it (a full upload
  with a lower `rev` than one stored can be rejected, merge.py ignores it anyway). The merge can always be
  rerun from scratch. Earlier uploads should be kept: merge.py then keeps their prices of every other
  market (a newer full upload holds only one market, so without the earlier uploads the other markets' prices
  are lost) and their older price days of the same market (§5; the Lua file uses only 14 days), and their
  website-only records (§3.5.12), which players drop from their saved files once uploaded: without the earlier
  uploads that data is lost.
- A delta whose `base` no stored upload reaches → `missing_base`.
- Treat the `uid` as an id, not a proof: the first account that uploads a `uid` owns it
  (`foreign_installation` for others), uploads are rate-limited, the z-test (§5) drops implausible rates.
- `created`/`replaced`/`delta_stored`, and a name an admin moved to another language, start the merge: every
  stored payload goes to a file, then
  `python3 tools/merge.py <files> --out Community.lua --json dataset.json --manifest manifest.json` (plus the
  size options of §5), then `dataset.json` into the website database and `Community.lua` + `manifest.json`
  published at `GET /dataset/{file}` (§8), as one step: when one of them fails, all stay as they were.
- `--states <dir>` keeps the state of every installation (§5) between runs, so that only new uploads are read. The
  result is the same as without it. merge.py is still given every upload's file, and knows it by its content: an
  unchanged upload must have the same bytes in every run. It reads an installation's uploads again when one of them was
  removed or arrived out of order, when its saved state is missing or damaged, or when a price that lay in the future
  no longer does; and every upload after any change of merge.py. The folder can be deleted at any time.
- `--rebuild-states` reads every upload again and reports saved states that differ from the result (stderr
  `states: the saved state of <uid> was wrong and has been replaced`). The website runs it before the data release
  (Tuesdays and Fridays 07:00 UTC) when an upload came since the last one.
- `--corrections <file>`: the names admins moved to another language, a JSON list of
  `{type, key, from, name, to}`, the oldest first; `type` = `item`, `spell`, `npc`, `vendor`, `trainer`, `mob`, `quest`,
  `profession` or `container`, `key` = the id or source key as a string (`"10574"`, `"quest:55"`), `from`/`to` = locales.

# 4. SavedVariables as merge input (CLI, desktop app)

`WTF/Account/<account>/SavedVariables/WorldCodex.lua` (`WorldCodexDB`, or `ItemsDB` from before the rename).
merge.py reads it with `parse_saved_variables` (a Lua table parser; nothing is executed) and builds the same
snapshot with `snapshot_from_saved` (`v = 1`, `rev = meta.rev`, `t = meta.saved`, `lc = meta.locale`,
`rl`/`fc` = `meta.realm`/`meta.faction`):

- `src` from `sources` (`n` = `_base`, loot and quest sample sizes = `_shared_loot`, mirroring `Store.Base`
  and `SharedLoot`; `name kind money spawns zn choice rep ca/mc/mmin/mmax lmin/lmax cls gid tid req si lc`);
- `ah` = `ah[id].last`, `ahd` = `ah[id].hd` (string, §3.5.10) or `ah[id].days` (tables, versions ≤ 1.0.2);
  the saved file keeps **60 days** (`KEEP_DAYS`);
- `vd`, `rc`, `np`, `tr`, `sl`, `is`, `it` from `vendors`, `recipes`, `npcs`, `trainers`, `spells`, `sets`, `items`;
- `wq`, `wi` from `web.q`, `web.i` (§3.5.12), `wm` from `web.m` of older saved files; `np` from `npcs` with `ct cf ab ko ls rz`; `src` `rg` from `sources[key].rg`.

The website accepts share strings only. The desktop app reads the SavedVariables file when WoW writes it and
uploads it as a `v = 1` share string through the API. The saved file's revision is sealed at logout, so such an
upload is a valid delta base.

# 5. Merge rules (`tools/merge.py`)

- **Per installation** (`compose`): uploads sorted by `rev` (a full upload before a delta of the same `rev`); a
  full upload replaces the state except its prices and website-only records (laid over the earlier ones,
  `_keep_earlier`, `_lay_web`); a delta is laid over the state when that has `rev ≥ base` (`_overlay`), else
  skipped and reported. `contributors[uid]` = the resulting `rev`.
- **Prices per installation** (`_lay_prices`): the state keeps `ah` and `ahd` per market (`rl`, `fc`); an upload
  changes only its own market. Its `ahd` days are laid over that market's earlier days; its `ah` replaces the
  market's `ah` (full upload, also an empty one) or is merged into it (delta). Uploads without both `rl` and `fc`
  change no market.
- **Languages**: `_stamp_locales` gives every named record its language (own `lc`, else the upload's);
  `_guess_locales` relabels names of uploads from versions without record languages, one vote per uploader:
  a name others give only in another language while this language has a different name → relabelled; such
  a name labelled English that nobody else gives in English → item and spell names relabelled, NPC, vendor,
  trainer and source names only when the upload has ≥ 3 clear cases; an English-labelled name nobody else
  has, with ä/ö/ü/ß → `deDE`. A delta re-sending a record with the same name keeps that name's language.
- **Corrections** (`--corrections`, `_correct_locales`, after the guesses): every upload's record that has `name` in the
  language `from` gets the language `to`, with its other texts; all names of the record in `to` become `name`. The
  names others gave in `from` count again, so the default `nm`/`n` can change.
- **Quest items**: once any upload has `qb[itemId]` for a (source, item) pair, uploads without it are left out
  of that pair's rate (made without the quest, or by versions that counted every kill).
- **Loot booked under a profession cast**: addon versions up to 1.4.0 recorded any loot shortly after a skinning
  or disenchanting cast as its result. Before anything is summed, each upload's sources of kind `skin` and
  `disenchant` lose their coin (`m`, `cm`), the items the kind cannot give (skinning: junk, consumables, weapons,
  armour, cloth, meat; disenchanting: everything but enchanting materials; items of unknown class stay) and at
  least as many attempts as the coin or the most frequent such item shows; sources without attempts or items left go.
- **Broken uploads**: whatever goes wrong while one upload is read or validated, only that upload is skipped and
  reported. Numbers must be finite, table keys are strings or numbers, a compressed string may unpack to 128 MB.
- **Outliers** (`_find_outliers`): for every item with at least 3 uploads of ≥ 20 attempts, each upload is compared
  with all others together (two samples, pooled rate). The contribution that is furthest off, by more than `--z`
  standard deviations (default 5) and at least 5 drops, is dropped for that source; then the rest is compared
  again, until none is over the limit. An item nobody else saw there costs only that item. Two uploads that
  disagree are both kept: nobody can tell which one is wrong. Sources dropped from an upload are listed in the Lua
  file's `rejected` (§7.3).
- **Sums and votes**: `n`, `m`, `d`, `q`, histograms, coin and spawn counts are summed; level ranges widened;
  `cl`, `qg`, `qt`, `si`, `rq` take the most common value. Spawns keep the 32 busiest cells per map.
- **Vendors**: union of offers; `p` = highest price seen (reputation discounts only lower it) with its `x` and `cu`; `st`
  most common; `lim` if anyone saw it; `c` = uploads that saw the offer. **Recipes**: most common reagent set,
  `mn` lowest, `mx` highest, `sid` most common. **Trainers**: union of services; `tt` prefers `class`/
  `profession` over `general`; `pf`/`cls` voted; `c`, `lv`, `sk` highest; `it` voted. **NPCs**: locations
  summed (only records with a role), level widened, roles united, `cl`/`r` voted. **Sets**: `il` voted; pieces =
  union of every upload's `i` and every merged item with that `set`; bonuses = the most common list of
  `(p, s)` pairs, texts per language voted among the uploads with that list.
- **Names**: `nm`/`n` = the English name when one was uploaded, else the most common one. Every language goes
  to the JSON records' `names` (also trainer services of `n:` keys); sources, vendors, NPCs and trainers also
  to `names[locale][key]` where the name differs from `nm` (§6.2, §6.11).
- **Prices** (`_merge_prices`): every market of every installation, per market (`"<rl>|<fc>"`): `last` = the
  newest scan of all installations, `days` = their daily rollups; an installation's latest scan in a market
  counts as a rollup of its day when it has none there for that day (`_with_scan_days`). Days seen by several
  installations: median, mean and quantity weighted by `c` over those that have the field, min of mins, max of
  maxes, `c` (≥ 1) summed. Scans and days more than a day in the future are dropped (`validate`).
- **Size controls**: `--min-n` drops sources with few attempts in total, `--min-d` pairs seen fewer times;
  `--lua-min-n`/`--lua-min-d` the same for the Lua file only (default: the JSON's). `--lua-price-days`
  (default 14, 0 = no prices) and `--lua-price-min-days` (default 2): §7.3.

# 6. Website dataset (`merge.py --json`, schema 2)

Written by `merge.py --json` (`write_json`): the merged dataset without the Lua-only sections, as JSON with
`indent=1` and sorted keys, UTF-8. **Every key is a string**, numeric ids included (`"1429"`, cells `"4512"`,
days `"20412"`, stack sizes `"20"`). It holds everything the merge kept: `--min-n`/`--min-d` thin it out,
the `--lua-*` options do not. Consumer: the website's import into its database (`ImportDataset`). Readers
ignore unknown fields, and every field not marked as always present may be absent.

## 6.1 Root

| Field | Type | Meaning |
|---|---|---|
| `version` | int | always `1` (read by addon 1.0.x) |
| `schema` | int | `2`; bumped on incompatible changes |
| `generated` | int | unix time of the merge |
| `contributors` | map `uid → int` | merged revision per installation (§5 `compose`): the base of its next delta |
| `sources` | map `key → Source` | §6.3; key = source key (§2) |
| `vendors` | map `npcId → Vendor` | §6.4 |
| `recipes` | map `productKey → Recipe` | §6.5; item id or `"enchant:<spellId>"` |
| `recipeItems` | map `itemId → [spellId]` | §6.5 |
| `trainers` | map `npcId → Trainer` | §6.6 |
| `npcs` | map `npcKey → Npc` | §6.7 |
| `prices` | map `market → itemId → Price` | §6.8; market = `"<realm>\|<faction>"` |
| `items` | map `itemId → Item` | §6.9 |
| `spells` | map `spellId → Spell` | §6.10; JSON only |
| `currencies` | map `currencyId → Currency` | §6.14; JSON only |
| `questinfo`, `mobinfo`, `iteminfo` | map | §6.13; JSON only |
| `sets` | map `setId → Set` | §6.12; in the Lua file without names per language and texts |
| `names` | map `locale → key → str` | §6.11 |

Not in the JSON: `board`, `firsts`, `rejected` and `cleaned` (Lua file only) and the Lua file's `packed`, `ix`, `qi`, `pairs`, `inames`,
`prices["*"]`, `prices["hc"]` and market aliases (§7). The merge's report (outliers, skipped deltas) goes to stderr only.

## 6.2 Names and languages

Every named record has `nm` (items and spells: `n`) and `names`:

- **`names`** = `{ locale: name }` with **every** language a name was uploaded in, each the most common name
  of that language. A language whose name is the same as another's is kept (`{"deDE": "Frang",
  "enUS": "Frang"}`: the name is not translated, and it is known in German). Uploads whose language is
  unknown give no entry. Absent when no upload named the record.
- **`nm`/`n`** = the English name (`enUS`, else `enGB`) when one was uploaded, else the most common name of
  any language (sources: weighted by `n`). May be `null` for sources and NPCs nobody named.
- Languages per §5 (record `lc`, else the upload's `lc`, older uploads relabelled by `_guess_locales`).

## 6.3 Source — `sources[key]`

The fields of §3.5.1, summed over the contributors (outliers dropped, §5); no `lc`.

| Field | Type | Always | Meaning |
|---|---|---|---|
| `nm` | str \| null | yes | §6.2 |
| `names` | map | no | §6.2 |
| `k` | str | yes | kind of the name chosen for `nm` |
| `n` | int | yes | sample size, summed (≥ `--min-n`) |
| `m` | int | yes | coin in copper, summed |
| `l` | map `itemId → array` | yes | `[d, q]`, or `[d, q, { stackSize: count }]` when a stack histogram exists; pairs with `d < --min-d` left out |
| `qb` | map `itemId → int` | no | quest-item sample sizes, only for items in `l`; rate = `d / qb[itemId]`, else `d / n` |
| `sp` | map `mapId → cell → int` | yes | spawn counts, 32 busiest cells per map (may be `{}`) |
| `zn` | map `mapId → int` | no | zones without a position (negative = instance) |
| `ch` | map `itemId → true` | no | quest choice rewards |
| `rp` | str | no | `daily` \| `weekly` |
| `cm` | array | no | `[coin drops, attempts, min, max]`, summed; min/max `null` when unknown |
| `lv` | array | no | `[lo, hi]` widened over the uploads; quests: the quest level |
| `cl` | str | no | classification, most common |
| `qg`, `qt` | npc key | no | quest giver / turn-in, most common |
| `si` | int | no | item that starts the quest, most common |
| `rq` | map `itemId → int` | no | required items, the most common set |
| `rg` | map `factionId → [n, v]` | no | reputation changes, summed |

## 6.4 Vendor — `vendors[npcId]`

| Field | Type | Always | Meaning |
|---|---|---|---|
| `nm` | str \| null | yes | §6.2 |
| `names` | map | no | §6.2 |
| `sp` | map `mapId → cell → int` | yes | where the vendor was visited, 32 busiest cells per map |
| `i` | map `itemId → Offer` | yes | union of every upload's offers |

**Offer**: `p` int (highest price seen, copper; reputation discounts only lower it), `st` int (most common
stack), `c` int (uploads that saw the offer), `lim` `true` (someone saw limited stock; absent otherwise), `x`
map `{ costItemId: count }` (item costs of the highest price), `cu` map `{ currencyId: amount }` (currency costs of
the highest price; names in `currencies`, §6.14).

## 6.5 Recipe — `recipes[productKey]`

| Field | Type | Always | Meaning |
|---|---|---|---|
| `pf` | str | yes | profession key, most common |
| `mn`, `mx` | int | yes | lowest `mn`, highest `mx` |
| `r` | map `itemId → int` | yes | most common reagent set |
| `sid` | int | no | the recipe's spell id, most common |

**`recipeItems[itemId]`** = sorted array of recipe spell ids: the recipe a recipe item ("Pattern: Tuxedo Pants",
item class 9) teaches. Derived by merge.py (`_recipe_items`), not uploaded: the client gives every recipe item the
same use spell, so the part of its name after the colon is compared (letters and digits only) with recipe spell and
product names of the same language; the item's subclass must fit the recipe's `pf`. More than one id when the game
has several recipes of that name and profession; recipe items without a match are absent.

One recipe per product: when two recipes make the same item, the addon keeps the one it read last.

## 6.6 Trainer — `trainers[npcId]`

| Field | Type | Always | Meaning |
|---|---|---|---|
| `nm` | str | no | §6.2 |
| `names` | map | no | §6.2 |
| `tt` | str | yes | kind, most common; `class`/`profession`/`pet` beat `general` |
| `pf` | str | no | profession key (only `tt = "profession"`) |
| `cls` | str | no | class file name (only `tt = "class"`) |
| `s` | map `key → Service` | yes | union of services; key = spell id or `"n:<name>"` |

**Service**: `c` (highest cost), `lv` (highest required level), `sk` (highest required skill), `it` (most
common product item), and for `n:` keys `nm` and `names` (§6.2, per the service's own language). Services
with a spell id carry no name: their names are in `spells` (§6.10). An `n:` key contains the name in the
uploader's language, so the same service can appear under one `n:` key per language.

## 6.7 NPC — `npcs[npcKey]`

| Field | Type | Always | Meaning |
|---|---|---|---|
| `nm` | str \| null | yes | §6.2 |
| `names` | map | no | §6.2 |
| `sp` | map `mapId → cell → int` | yes | interaction spots summed, 32 busiest cells per map; `{}` for NPCs without a role |
| `lv` | array | no | `[lo, hi]`, widened |
| `cl`, `r` | str | no | classification, reaction; most common |
| `f` | map `role → true` | no | roles of every upload |
| `ct`, `cf` | int | no | creature type and family, by vote |
| `ab` | map `spellId → int` | no | casts, summed |
| `ko` | map `questId → objective → int` | no | objective kills, summed |
| `ls` | int | no | latest sighting of any upload (rare creatures) |
| `rz` | map `mapId → int` | no | rare sightings per zone, summed |

## 6.8 Price — `prices[market][itemId]`

Per market; uploads without `rl` and `fc` are left out (§5 Prices).

| Field | Type | Always | Meaning |
|---|---|---|---|
| `last` | object | no | newest scan of all uploads: `t` (scan time), `md`, and `mi`, `mn`, `mx`, `q` when known (§3.5.9); absent when the market has only day rollups for the item |
| `days` | map `day → Rollup` | yes | daily rollups (`day` per §2) of every upload: `mi`, `md`, `mn`, `mx`, `q` when known, `c` (scans) |

A day seen by several installations: `md`, `mn`, `q` weighted by `c`, min of `mi`, max of `mx`, `c` summed. Each
installation's latest scan in the market counts as a rollup of its day (`c = 1`) when it has none for that day.

## 6.9 Item — `items[itemId]`

| Field | Type | Always | Meaning |
|---|---|---|---|
| `n` | str | yes | §6.2 |
| `names` | map | no | §6.2 |
| `ql v il rq cl sc eq ic sk bd` | | no | item facts (§3.5.7), each the most common value |
| `iv du set un us` | int | no | item details (§3.5.7), each the most common value |
| `st` | map | no | base stats, the most common set |
| `wd` | array | no | `[min, max, speedMs?]`, the most common |
| `fx` | map `locale → array` | no | effect lines per language: `[[trigger, text], …]`, the most common list of that language |

## 6.10 Spell — `spells[spellId]`

| Field | Type | Always | Meaning |
|---|---|---|---|
| `n` | str | yes | §6.2 |
| `names` | map | no | §6.2 |
| `rk` | map `locale → str` | no | rank / subtext per language |
| `ds` | map `locale → str` | no | description per language |
| `ic` | int | no | icon file id, most common |

## 6.11 `names[locale][key]`

The names that **differ** from the record's `nm`, per language (a name equal to `nm` is not repeated here;
the records' own `names` have every language). Keys: a source by its key; a vendor as `"vendor:<npcId>"`; an
NPC or trainer by its npc key, unless a source (a mob of the same id) or, for trainers, an NPC record
already names that key. Items, spells and trainer services are not in this section: their names are only in
their records' `names`. The Lua file has the same section (§7.3), the records' `names` it has not.

---

## 6.12 Item set — `sets[setId]`

| Field | Type | Always | Meaning |
|---|---|---|---|
| `n` | str | no | §6.2 (sets known only from items with that `set` have no name) |
| `names` | map | no | §6.2 |
| `il` | int | no | item level, most common |
| `i` | array | no | known pieces (item ids, ascending) |
| `b` | array | no | `[{ p?, s?, tx? }]`: pieces needed, bonus spell (`spells[s]`), `tx` = `{ locale: text }` |

## 6.13 Website-only data — `questinfo`, `mobinfo`, `iteminfo`

From `wq`/`wi` (§3.5.12) and the NPC facts of `np` (§3.5.4; `wm` and `wq` `km` of older uploads count too, per
installation the larger count, because the addon moved them into `np`), every installation's records laid over
its earlier ones first (§3.5.12). The NPC facts are also in `npcs` (§6.7); `mobinfo` and `km` stay for the website. Texts per
language (record `lc`, else the upload's) by vote; counts summed over the installations.

| Section | Field | Meaning |
|---|---|---|
| `questinfo[questId]` | `ob` | `[{ t, n }]`: objective types and counts, by vote |
| | `km` | `{ objective: { npcId: n } }` mobs that advanced a `monster` objective |
| | `xp` | `[xp, level]` from the upload with the lowest player level (largest XP on a tie) |
| | `tx` | `{ locale: { nm?, hd?, d?, o?, p?, c?, ob? } }`: texts, `ob` = objective texts in order, `nm` = title, `hd` = log header |
| | `lg` | quest log facts (§3.5.12 `lg` without `xp`, which counts for `xp` above): each field by vote over the installations, `sp` summed. Present also for quests without a `sources["quest:<id>"]` record (nobody turned them in yet) |
| `mobinfo[npcId]` | `ct`, `cf` | creature type and family ids, by vote |
| | `ab` | `{ spellId: casts }` (names and descriptions in `spells`) |
| `iteminfo[itemId]` | `sx` | `{ suffixId: drops }` |
| | `ur` | `{ locale: [lines] }` requirement lines |
| | `sn` | `{ locale: { suffixId: name } }` |

## 6.14 Currency — `currencies[currencyId]`

The currencies vendor offers cost (`cu`), named from the uploads' vendor records (`vd[npc].cy`, by vote per
language). JSON only: the addon names them through the client (`C_CurrencyInfo`).

| Field | Type | Always | Meaning |
|---|---|---|---|
| `n` | str | yes | §6.2 |
| `names` | map | no | §6.2 |
| `ic` | int | no | icon file id, most common |

# 7. IMPORT — `Community.lua` reader contract

## 7.1 Distribution

| Item | Contract |
|---|---|
| Files | `Community.lua` (`text/plain; charset=utf-8`) and `manifest.json` at `GET /dataset/{file}`, public, `Cache-Control: no-cache`, 404 until the first merge |
| Shipping | committed as `Data/Community.lua` (generated, never edited by hand) and shipped in the addon package |
| Runtime | loaded like any addon file; defines the global **`WorldCodex_CommunityData`** |
| Required | `WorldCodex_CommunityData` and its `sources` are tables, else `Store.Community()` returns nil and every community feature is off |
| Sections read | `sources contributors generated packed ix zx rx qi pairs items inames prices priceTime names vendors recipes recipeItems trainers npcs sets board firsts rejected cleaned`; each optional except `sources`; unknown sections are ignored |
| Not read | `version` (always 1), `schema` (2) |
| `useCommunity` | `Store.Community()` does not check the setting; every reader for display does (`SharedTables`, `CommunityItem`, `CommunityMarket`, `RebuildIndex`, `Layers()` of vendors/recipes/trainers/NPCs, `G.Board`, the name lookups `Store.SourceMeta`, `Npcs.Name`, `Vendors.Name`). `Store.DeltaBase` and `Store.UpdateBaseline` read the file regardless |

File shape: header comment `-- Generated by tools/merge.py from player uploads. Do not edit by hand.`, a head
table constructor, a `put(section, sub, function() return {…} end)` helper and its calls (chunks ≤ 20,000
scalars, because Lua limits constants per function), one record per line. Chunked: `contributors rejected cleaned board firsts
sources vendors recipes recipeItems trainers npcs ix zx rx items sets`; per sub-key: `names`, `inames` (per locale), `prices` (sub-key `"*"`).
All other fields, including `qi`, `priceTime` and `statKeys`, are in the head table. After the `put` calls one statement gives
the price entries without `t` the common scan time `priceTime`, and one gives the pooled prices to every market key
of the uploads (§7.3). Control characters in strings are written as `\ddd`. The
addon does not parse the text, it loads it. merge.py `read_lua()` reads it back (unpacks sources and items,
item names back into `items[id].names`, prices as `{"*": {id: {"median": …}}}`, addon-only `ix zx rx qi pairs
packed inames statKeys` left out).

## 7.2 Packing (`packed = 1`)

`sources` and `items` keep a few plain fields and pack the rest into one string `_` in the §3.3 format:

- source: plain `nm k n m`; packed `l qb sp zn cm lv cl ch rp qg qt rq si rg`;
- item: plain `n ql il rq`; packed `v bd set st wd`. The keys of `st` are 1-based positions in the head
  field `statKeys` (list of the stat names, new in every file; `Store.lua` puts the names back when it unpacks the
  item; in files without `statKeys` the keys are the names). `bd` is left out when it is 0. Durability, uniqueness
  and effect texts (`du un fx`) are not shipped: only an item's own page shows them, and the client loads that item.
  Stack size and use spell (`sk us`) are not shipped either: the addon reads them from the client only. All of them
  are still collected, uploaded (§3.5.7) and in the JSON (§6)
  (files of earlier versions have them, the addon still reads them). Class, subclass, equip slot, icon and
  inventory type (`cl sc eq ic iv`) are not shipped: the client gives them for every item, also one it has not
  loaded (`C_Item.GetItemInfoInstant`, confirmed on Forever); `Store.ItemFact` reads them from there. Files of
  earlier versions still have `cl sc eq` plain and `ic iv` packed.

`Store.Community` sets a metatable that decodes `_` on the first access of a packed field and keeps the
decoded bodies of the last 400 records. Readers must treat any non-plain field as possibly packed, must not
`pairs()` over such a record or `rawget` packed fields, and must never `loadstring` `_`.

## 7.3 Sections

- **`contributors`** `uid → rev` (number): the merged revision of each contributor; `Store.DeltaBase` uses it
  as the next delta's base, `Store.IsContributor` its key (guild peers who are contributors are skipped by
  `SharedTables`).
- **Own-upload baseline** (`Store.UpdateBaseline`, once per `generated`): when the player is a contributor with
  revision R, `DB.baseline.src[key]` = the player's counts **at revision R** for every source the file has:
  records unchanged since R give their current counts; a changed record gives the counts kept before its first
  change after the seal (`Store.Keep`, `rec.ver[seal]`, valid from the revision before that change up to the
  change); a source created after R has none; without a kept version, the current counts. Versions older than
  R are dropped then, and at login those of seals older than the last 32 (`meta.sealedAt`). `Store.Parts`,
  `Store.Compare`, `Store.QtyHist` and `Store.SourceBaseCombined` subtract the baseline from the community layer
  (clamped at 0).
- **`rejected`** `uid → [source key]`, optional: sources of a contributor's upload that are not in the file's counts
  (outliers, loot booked under a wrong cast; §5). They get no baseline.
- **`cleaned`** `uid → source key → {n, l, qb}`, optional: what the file's counts hold of a contributor's source
  when the merge took out only a part of it (loot booked under a wrong cast; §5). It is that source's baseline.
- **`sources`**: §3.5.1 meanings; packed; counts summed over contributors (outliers dropped); 32 busiest
  cells per map; `qb` only for items in `l`; sources and pairs below `--lua-min-n`/`--lua-min-d` left out.
  Rates `d / n`, or `d / qb[itemId]`; range computed in game (§3.5.1).
- **`items`**: packed; `n` = English name when uploaded; `st` keyed through `statKeys`; no `cl sc eq ic
  iv du un fx sk us` (§7.2). Read by `Store.CommunityItem`, `CommunityItemName`, `CommunityItemDetails`, `ItemFact` (own record
  first, then the client's item data for `cl sc eq ic`; plain fields with `rawget`), lists, sorting, the search
  box and the advanced search (`Store.AllItemIds`).
- **`inames`** `locale → itemId → name`: item names that differ from `n`.
- **`prices`**: `prices["*"][itemId] = { t, mi, md, mn, mx, q, n }` (merge.py `_lua_prices`), pooled over
  **every realm and faction** except the Hardcore ones, which are pooled the same way in `prices["hc"]` (their
  entries always carry `t`; a pool without items is left out): the points are the daily rollups of every market within the last
  `--lua-price-days` (14) days before the newest day of any market (a market's latest scan counts as a point of
  its day when no rollup covers it); `md mn mi mx q` = medians of the points' median, mean, min, max and
  quantity (of an even number of points the lower middle value), `n` = distinct days, `t` = newest scan. Items with fewer than `--lua-price-min-days` (2) days are
  left out. The scan time most entries share is written once as the head field `priceTime` (merge.py
  `_lua_price_time`); only entries with another `t` carry their own, and the file runs
  `do local c = WorldCodex_CommunityData for _, p in pairs(c.prices["*"]) do if p.t == nil then p.t = c.priceTime end end end`,
  so every entry has `t` once loaded (every addon version reads it unchanged). The file then runs
  `for _, m in ipairs({"Forever|Alliance", …}) do WorldCodex_CommunityData.prices[m] = WorldCodex_CommunityData.prices["*"] end`
  for every normal market of the uploads (the same table: no memory cost), so addon versions 1.1.1/1.1.2 find the
  pooled prices under their own market. The addon reads `prices["*"]`, falling back to its own market key for
  older files; a Hardcore character reads `prices["hc"]` and never the normal pool (`Store.CommunityMarket`).
  **Display order** (`Prices.Get`): the player's own latest scan (also one that found nothing listed), else
  the newest guild scan, else the community median (`origin = "community"`, `days = n`).
- **`vendors`** `npcId → { nm, sp, i = { itemId: { p, st, lim?, x?, cu?, c } } }`; **`recipes`**
  `productKey → { pf, mn?, mx?, r?, sid? }` (merge.py `_lua_recipes`: `mn`/`mx` left out when 1; `r` only for recipes without `sid`; the addon
  reads the others' reagents once per loaded file from `C_TradeSkillUI.GetRecipeSchematic(sid)`, which answers
  for every recipe spell, also of professions the player does not have: `Crafting` `FillReagents` in `Layers()`); **`trainers`** `npcId → { nm?, tt, s, pf?, cls? }`; **`npcs`**
  `npcKey → { nm, sp, lv?, cl?, r?, f?, ct?, cf?, ab?, ko?, ls?, rz? }` (`sp` only for records with roles; the
  facts of §3.5.4, read by `Npcs.Info`, counts minus the player's own when a contributor). Plain tables, read through each
  module's `Layers()`.
- **`recipeItems`** `itemId → { spellId, ... }` (§6.5): read by the addon's `RecipeItems.lua`, which links the
  recipe items missing here by name itself (own names, client language); absent in files before addon 1.4.0.
- **`names`** `locale → key → name`: names where they differ from `nm`; sources/NPCs/trainers by their key (an
  NPC's id is its mob source's key), vendors as `"vendor:<npcId>"` (§6.11). The records' JSON-only `names`
  (also those of trainer services) are left out of the Lua file.
- **`sets`** `setId → { il?, i?, b? }` with `b = [{ p?, s? }]` (merge.py `_lua_sets`): no names, no bonus
  texts; the addon reads names (`C_Item.GetItemSetInfo`, which names every set by its id, also those the loot
  journal does not list) and bonus texts (spell descriptions) from its own client. Files of earlier versions
  have `n`, still read as a fallback. Read by `Sets.Community` (honours `useCommunity`) for the item page's set section.
- **Spells** are not shipped: their ids come from community trainers (numeric service keys) and recipes (`sid`,
  `enchant:` keys); names, ranks, icons and descriptions are read from the client at run time
  (`C_Spell.GetSpellInfo/GetSpellSubtext/GetSpellDescription`, `RequestLoadSpellData`).
- **`ix`** `itemId → serialized array of source keys` and **`qi`** `itemId → true` (items with `qb`): the item
  index and quest-item test without decoding records (`Store.RebuildIndex`, `SourcesForItem`, `IsGated`).
- **`zx`** `mapId → serialized array of source keys` (sources with `sp` or `zn` on that map) and **`rx`**
  `factionId → serialized array of source keys` (sources with `rg` for it): the zone page (`Lookup.ZoneKeys`)
  and faction page (`Factions.Sources`) find community sources without decoding every record. Lua file only.
- **`firsts`** `uid → { it?, cr?, np? }` (addon 1.4.0): how many items, creatures and NPCs the website saw first from
  this installation, for the line "First finds confirmed by the website" on the KPI page. The website writes them
  as a JSON file of the same shape and passes it with `merge.py --firsts <file>`; only contributors of the
  merged data and counts above 0 are shipped. Absent without the option.
- **`board`** `uid → { o, cr, qu, ga, it, vd, tr, rc, sl, np }`: per contributor `o` = sum of `n`, `cr`/`qu`/`ga`
  = mob/quest/other sources with `n > 0` (pooled `kind:` excluded), `it` = items that dropped, `vd tr rc sl` =
  vendors, trainers, recipes, spells, `np` = NPCs with a role. The addon ranks the player among the others
  (own `uid` left out, XP per `G.Xp`). Lua file only.
- **`generated`** (data date, baseline key, guild message `G:<generated>`), **`pairs`** (source/item pairs),
  **`packed`**.

# 8. Manifest and release

`merge.py --manifest` writes `{ schema, generated, sha256, bytes, contributors, sources, pairs, vendors, recipes,
trainers, npcs, items, prices, markets, spells, sets }`. `sha256`/`bytes` are over the raw `Community.lua`; the counts
describe the shipped file (after `--lua-min-*`; `prices` = items in `prices["*"]` plus items in
`prices["hc"]`), except `markets` (markets of the JSON) and `spells` (JSON only).

`.github/workflows/data.yml` (Tuesdays and Fridays 08:17 UTC = 09:17 CET, or manual): downloads both files from `WORLDCODEX_DATA_URL`
(public, no token), then checks the sha256 against the
manifest, `schema ≤ 2`, the header comment, that `Store.lua` reads `statKeys` when the file has them,
and that `generated` is newer than the shipped file's (or `force`);
compiles the file with LuaJIT, runs the addon tests and the merge tests with it; bumps the patch version in
`WorldCodex.toc` and `Core.lua`, commits, tags and packages (CurseForge, Wago, GitHub).

# 9. Full export (JSON, addon-local)

Not an interface: no endpoint accepts it. `/worldcodex export json` (export window "JSON") writes
`Export.Collect(sections)` with `Export.Json`; sections can be unticked. Only the player's own data.

```jsonc
{ "format": 1, "addon": "<ns.VERSION>", "exported": <unix>, "uid": "…", "rev": 1234, "locale": "deDE",
  "realm": "Forever", "faction": "Horde",
  "sources":  { "<key>": Source },        // drop sources without quests
  "quests":   { "<questId>": Quest },
  "items":    { "<itemId>": Item },
  "prices":   { "<itemId>": { t, mi, md, mn, mx, q, market } },
  "history":  { "<itemId>": { "<day>": { mi, md, mn, mx, q, c } } },
  "vendors":  { "<npcId>": { nm, lc?, t, v, sp, i: { "<itemId>": { p, st, lim?, x?, cu? } } } },
  "recipes":  { "<itemId | enchant:spellId>": { pf, mn, mx, r, sid? } },
  "trainers": { "<npcId>": { nm, lc?, t, tt, pf?, cls?, s } },
  "spells":   { "<spellId>": { n, rk, ic, ds, t, lc? } },
  "sets":     { "<setId>": { n, lc?, il?, i?, b?, t } },   // §3.5.11
  "npcs":     { "<npcKey>": { nm, lc?, t, sp, lv, cl, r, f } },
  "maps":     { "<mapId>": "zone name" },          // negative = instance
  "personal": { totals, sessions, currentSession, goals, activeDays, calibration, created } }
```

- Tables with ids as keys are always objects, also when the ids happen to be `1..n`; lists (`lv`-like pairs, set
  pieces, sessions) are arrays.
- **Source**: the own record without bookkeeping (`rv`, `ver`, `qb`, `qp`, `lk`): `n` (rate denominator),
  `name`, `kind`, `lc`, `kills`, `lb` (looted or confirmed empty), `ek` (empty), `ul` (never looted), `attempts`,
  `fails`, `gk`/`ga` (in a group), `loot = { itemId: { d, q, h, g, n? } }` (for quest items `n`, `d`, `q`, `h`
  count only attempts while the quest needed the item, and `g` is left out), coin `money mc ca mmin mmax`,
  `spawns`, `zn`, `lmin lmax cls`, `streak`, `pk`/`ps` (farming pace), `first`/`last`.
- **Quest**: `title`, `lc`, `repeats`, `giver` (name), `giverKey`/`turnInKey`, `startItem`, `required`,
  `turnIns`, `money`, `lmin`/`lmax` (quest level), `zn`, `rewards = { itemId: { perTurnIn, times, total,
  choice } }`, `accepted = { map, zone, x, y }` (busiest spot, percent with one decimal), `first`/`last`;
  `inProgress` for accepted quests not turned in yet.
- **Item**: the own record (`n` in the player's language, `lc`, §3.5.7 fields, `qd`/`qx` quest-item notes) or,
  for items known only from prices, vendors or recipes, the client cache's facts.
- **Prices**: `market` from own scans only: trend of the own daily medians of the last 14 days, else the latest
  own median (`Prices.OwnMarket`). Days whose median is more than 5 times the item's usual price (weighted
  40 % quantile of all saved daily medians, half-life 14 days) are left out.

# 10. Compatibility

| | Reads this version's share strings | Reads this version's `Community.lua` |
|---|---|---|
| Addon 1.0.2 (`interface_102.md`) | yes: imports them; `ahd` and record `lc` dropped | yes: ignores `items`, `inames`, `prices`, `board` and the alias statement runs harmlessly (tested: its test suite passes with a new file) |
| Addon 1.1.0–1.1.2 (`interface_110.md`) | yes: `ahd` dropped | yes: reads the pooled prices under its own market key (newest of own, guild, community there); community recipes with `sid` have no reagents for it (skipped) and community items no class, slot or icon; the stat filter of the advanced search finds no community item (every addon version before `statKeys`) |
| merge.py of 1.1.x (website before the update) | yes: hd-string `ahd` values are skipped, no error; prices then from latest scans only | — |

This version reads everything older versions produce: `v = 1`/`v = 2` strings without `ahd`, record `lc` or
`rl`; `IDB1:` strings; SavedVariables with `days` tables; `Community.lua` files with per-market `prices` or none.
Share strings stay `v = 1`/`v = 2`; the file stays `version = 1`, `schema = 2`. A change that breaks old
readers must bump `schema` (data.yml then stops) and this document.

---

## Appendix A — changes since `interface_110.md`

| Area | 1.1.0 (`v1.1.2`) | this version |
|---|---|---|
| Share string price history | none | `ahd` hd strings, 14 days, deltas from the base's seal day (§3.5.10) |
| Seal times | not kept | `meta.sealedAt[rev]`, last 32 |
| Lua file prices | per market, newest scan per market only (in practice empty) | `prices["*"]` pooled over every realm and faction, every upload's scans and days, plus aliases per market |
| merge.py prices | `ahd` tables only; delta days ignored | tables or hd strings; delta and newer full uploads lay their days over the earlier ones; every upload's latest scan is a day |
| Price shown in game | newest of own, guild, community | own, else guild, else community (§7.3) |
| Own-upload baseline | current counts at first load | counts at the uploaded revision (`Store.Keep`) |
| `Store.QtyHist` | baseline taken from the own histogram | from the community layer |
| `useCommunity` | name lookups ignored it | honoured everywhere |
| Import record languages | only `src` cleaned | every section |
| Trainer service `lc` | dropped by merge.py | kept, names counted per service language |
| Trainer names in the JSON | trainer `nm` only | trainer and `n:` service `names = { locale: name }`; trainer names that differ from `nm` also in `names[locale][npcId]` (JSON and Lua file) |
| Manifest | — | adds `prices` |
| Export window | share string, Lua, JSON, CSV | share string and JSON (`/worldcodex export [string\|json]`) |
| Full export | guild/community `market`, no quest level, all-attempt `g` in quest loot | own `market`, `lmin`/`lmax`/`zn` on quests, `g` dropped for quest-only counts, busiest `accepted` spot |
| Docs | `dataset.md`, `export.md` | merged into this document |
| Item sets | set id on items only | `is` in share strings (§3.5.11), `sets` in the JSON (§6.12) and the Lua file, set bonus spells in `sl`, manifest `sets` |
| Website-only data | — | `wq`/`wm`/`wi` in share strings (§3.5.12; quest texts, objectives, objective mobs, XP; creature type/family, abilities; item requirement lines, random suffixes), `questinfo`/`mobinfo`/`iteminfo` in the JSON (§6.13); droppable from the saved file once uploaded, merge.py keeps dropped records from earlier uploads |
| Reputation | — | `src` `rg` (§3.5.1), `sources[key].rg` in the JSON and the Lua file (packed), Lua index `rx` |
| NPC facts | `wm` (website only), `wq` `km` | `np` `ct cf ab ko` (§3.5.4), shown by the addon and shipped in the Lua file `npcs`; `wm`/`km` legacy, still accepted; `mobinfo`/`km` still in the JSON |
| Quests in the log | only turned-in quests (`src` `quest:<id>`) | `wq` `nm`, `hd`, `lg` (§3.5.12): title, log header, level, group size, tag, rewards, giver, start spot, turn-in NPC and required items of every quest in the log, also those never turned in; `questinfo` `lg`, `tx` `nm`/`hd` (§6.13) |
| Rare creatures | — | `np` `ls`, `rz`: last seen and sightings per zone, at any distance |
| Lua zone index | — | `zx` (§7.3) |
| Lua file size | — | items without `cl sc eq ic iv du un fx sk us` and `bd` 0, stats keyed through `statKeys`, recipes with `sid` without `r`, recipes without `mn`/`mx` of 1, sets without `n`, price `t` once as `priceTime` (§7.2, §7.3): read from the client instead (`GetItemInfoInstant`, `GetRecipeSchematic`, `GetItemSetInfo`) |
| Prices per ruleset | one price table per account | `Forever-Hardcore` as realm of Hardcore characters, `prices["hc"]` (§7.3); the addon keeps the prices of each market apart (`db.ah` = current market, `db.ahm` = the others) |
| Prices of several markets per installation | merge.py kept the market of the newest upload with prices only | merge.py keeps every market (§5 `_lay_prices`); after a market switch (`meta.marketRev`) a delta holds all prices of the market (§3.6) |
| Recipe items | — | `recipeItems` in the JSON and the Lua file (§6.5): which recipe a recipe item teaches |
| First finds | — | `firsts` in the Lua file, `merge.py --firsts` (§7.3) |
| Addon messages | `V`, `Q`, `D`, `G` only with data sharing on | adds `A:<a.b.c>` (addon version; GUILD with the advertisement, group members with an older one get a reply); `A`/`G` also with data sharing off, `settings.updateNotice` |
| Outliers | any upload beyond 5 standard deviations, also with only two uploads | at least three uploads and 5 drops of difference, the worst first (§5); refused sources per contributor in `rejected` (Lua file only) |
| Bad uploads | could stop the merge | reported and skipped; non-finite numbers, bool keys, prices from the future and oversized tables are refused (§5) |
| Saved states | every run read every upload | `merge.py --states`, `--rebuild-states` (§3.7); uploads are read one at a time |
| Language corrections | only in the website's database | `merge.py --corrections` (§3.7, §5): also in the JSON and the Lua file |
| Full export | id maps could turn into arrays | always objects (§9) |

## Appendix B — follow-ups for the website and the app

Website (`../php/WorldCodex`):
1. Run this repository's `tools/merge.py` (pooled Lua prices, `ahd` strings, day overlays, manifest `prices`).
2. Keep at least the newest full upload and every later delta per `uid` (§3.7); keeping earlier uploads adds
   older price days to the JSON and keeps the prices of a player's other markets (a full upload holds one). The uncommitted change that keeps every upload fits this.
3. Import `prices[market][item].days` (now filled from share strings) into the price history.
4. The upload summary may count `ahd` items; nothing else changes in the decoder.
5. Import the trainer services' `names` (`n:` keys) and the trainers' entries in `names[locale][npcId]`
   (§6.6, §6.11).
6. Decode `is` in uploads (§3.5.11) and import `sets` (§6.12): set pages with name, item level, pieces
   (also from `items[id].set`) and bonuses (`tx` per language, else `spells[s].ds`).
7. Keep every upload of a `uid` (not only the newest full one and its deltas): players drop uploaded website
   data (§3.5.12), so later uploads lack it and merge.py takes it from the earlier ones.
8. Import `questinfo`, `mobinfo`, `iteminfo` (§6.13): quest texts and objectives, "objective of" on mob pages
   (`km`), quest XP, creature type/family, abilities (spell names from `spells`), item requirement lines and
   random suffixes. Map type/family ids to names (`ct`/`cf` follow the client's creature type/family ids).
9. Import the NPC facts of `npcs` (§6.7: `ct cf ab ko ls rz`) and `sources[key].rg` (§6.3): creature type,
   abilities, objective of, rare spawns ("last seen", zones), reputation per mob/quest; faction pages
   (faction names: Blizzard's faction ids) and zone pages if wanted.
10. Show quests from `questinfo` that have no `sources["quest:<id>"]` (in a log, never turned in): title from
   `tx[locale].nm`, level, group, tag, rewards and choices, giver and start spot from `lg` (§6.13).
11. Build `Community.lua` with this repository's `tools/merge.py` (smaller Lua file: §7.2, §7.3, Appendix A
   "Lua file size"). The JSON is unchanged. `merge.read_lua` restores price `t` but not what the addon reads
   from the client (item `cl sc eq ic iv du un fx sk us`, set names, reagents of recipes with `sid`). Deploy a merge.py
   that writes `statKeys` only once an addon version that reads it is on `master`, else the next data release ships
   an addon whose stat filter finds no community item.
12. Import `recipeItems` (§6.5): link recipe items with their recipe and product, and show on product and recipe
   pages where the recipe item comes from (its drops, vendors, quests) next to the trainers.
13. Show the messages merge.py prints for skipped and rejected uploads in the admin area. Uploads it used to accept may
   now be skipped (non-finite numbers, unknown versions, broken packing); everything the addon itself writes passes.

Desktop app (`../cpp/WorldCodex-App`):
1. Send `ahd` for the last 14 days only (today: every saved day, up to 60); tables are accepted, hd strings
   (the saved `hd` as is) are smaller.
2. Send record `lc` (and the `lc` of `n:` trainer services) as the addon does.
3. Send `rl`/`fc` from `meta` unchanged (`"Forever"` comes from the addon since 1.1.1).
4. A SavedVariables upload is a full snapshot of the revision sealed at logout; deltas are optional.
5. Send `is` from the saved `sets` (`n lc il i b`, §3.5.11), like `sl` from `spells`.
6. Send `wq`/`wi` from the saved `web.q`/`web.i` (fields per §3.5.12, `lc` as saved; merge.py
   `snapshot_from_saved` does the same); `wm` only if an old saved file still has `web.m`.
7. Send `np` `ct cf ab ko ls rz` from the saved `npcs` and `rg` from `sources[key].rg` (§3.5.1, §3.5.4).
