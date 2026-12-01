# WorldCodex community dataset

This file describes the data exchanged between the addon, `tools/merge.py` and the WorldCodex website.
The merge logic exists only once, in `tools/merge.py`. The website runs it; it does not reimplement it.

## Flow

```
player (in game)                       website (Laravel, own server)             this repository
------------------                     ------------------------------           ----------------
SavedVariables/WorldCodex.lua  ─┐
/worldcodex export string      ─┴─ upload ─> store raw upload per uid
                                          queued job: python3 tools/merge.py uploads/
                                              --out Community.lua --json dataset.json
                                              --manifest manifest.json
                                          dataset.json   -> website database / pages
                                          Community.lua + manifest.json  ─────────> data.yml (weekly):
                                                                                   verify, test, commit
                                                                                   Data/Community.lua,
                                                                                   tag, package ->
                                                                                   CurseForge / Wago
```

Addons cannot access the network, so players get new data with an addon update through CurseForge or Wago.
Guild members tell each other when a newer dataset exists: an addon message `G:<generated>` is sent with the
regular sync advertisement.

## Uploads

The website accepts two formats. `merge.py` parses both.

| Format | Where it comes from | Parser |
|---|---|---|
| SavedVariables file | `WTF/Account/<account>/SavedVariables/WorldCodex.lua` | `parse_saved_variables` + `snapshot_from_saved` |
| Share string `WCX1:R:…` / `WCX1:Z:…` | `/worldcodex export` (the default "Share string" view) | `decode_share_string` |

Every upload is checked with `validate()`. Anything that fails is skipped, and nothing is ever executed.

Privacy: an upload contains a random installation id (`meta.uid`) and no character or account names.
Auction prices carry the realm and faction they belong to.

### Uploading twice never counts twice

An upload is not a list of new kills. It holds the lifetime totals of one installation (one
SavedVariables file), plus the installation id `uid` and a revision `rev` that goes up with every
recorded event. Because of that:

- Uploading the same data twice, a minute or a week apart, in either format: the merge keeps one
  upload per `uid` (the highest `rev`). One kill stays one kill.
- Uploading again after playing: the newer totals replace the older ones. Nothing is added up.
- An older file uploaded after a newer one: it has a lower `rev` and is ignored.
- Data you imported from friends or got through guild sync is not part of your upload. Uploads only
  contain what the uploading installation recorded itself.
- When your own upload is in the shipped community data, the addon subtracts it in game
  (`contributors[uid]`), so it is not counted twice on your own screen either.

### Delta uploads

Once the shipped community data contains an installation's upload (`contributors[uid] = rev`), its share
string only carries what changed after that revision: a snapshot with `v = 2` and `base = <rev>`. It holds
whole records (lifetime totals of each changed source, vendor, NPC, recipe, item and price), never
increments. The addon knows what changed from the revision stored on each record (`rv`); a revision is
closed once a share string was built or the SavedVariables file written, so "changed after revision R" is
exact.

`merge.py` lays a delta over the newest state of the same `uid` whose `rev` is at least `base`: its records
replace the earlier ones, everything else is kept. Any later full upload works as the base too, because it
contains everything from before `base`. A delta whose base is missing is skipped and reported. Prices of a
delta from another realm or faction replace the earlier prices instead of adding to them. Deleted records
(`/worldcodex prune`) cannot be expressed in a delta; they leave with the next full upload.

Readers that only know `v = 1` (older addon versions, older `merge.py`) reject deltas instead of mistaking
them for full uploads. Update `merge.py` on the website before releasing an addon version that writes them.
`/worldcodex import` applies a delta on top of an earlier import from the same player and refuses it
otherwise.

What the website should do:

- Store the raw upload per `uid`. Keep the newest full upload and every delta that arrived after it; older
  uploads can go. A full upload with a lower `rev` than one already stored can be rejected (`merge.py`
  ignores it anyway). The merge can then always be rerun from scratch.
- If a delta arrives and no upload of that `uid` is stored at all, ask for a full upload (the export
  window has an option for it).
- Treat the `uid` as an id, not a proof. Someone could invent new ids to count fake data
  repeatedly. The z-test drops contributions far from everyone else's rates, but a plausible-looking
  fake can only be limited:
  - require a website login for uploads and remember which account uploaded which uid;
  - rate-limit uploads per account and IP;
  - show the number of contributors next to each rate, and hide pairs that only one contributor
    reported until a second one confirms them.

## Dataset (JSON, `schema` 2)

`merge.py --json` writes this structure. Numeric Lua keys become strings in JSON. The Lua file contains
the same data with numeric keys.

```jsonc
{
  "version": 1,               // read by old addon versions; always 1
  "schema": 2,                // format of this document; bumped on incompatible changes
  "generated": 1763600000,    // unix time of the merge
  "contributors": { "<uid>": <rev> },   // rev of each contributor's merged upload
  "sources": { "<key>": Source },
  "vendors": { "<npcId>": Vendor },
  "recipes": { "<productKey>": Recipe },
  "trainers": { "<npcId>": Trainer },
  "npcs":    { "<npcId | go:objectId>": Npc },
  "prices":  { "<realm>|<faction>": { "<itemId>": { "last": Price, "days": { "<day>": Day } } } },  // Lua: latest scan only
  "items":   { "<itemId>": Item },                                                             // Lua: packed
  "spells":  { "<spellId>": Spell },                                                           // JSON only
  "names":   { "<locale>": { "<key>": "localized name" } }
}
```

### Source keys

| Key | Meaning |
|---|---|
| `1234` | Mob (npc id). Mobs without an id use `name:<name>` |
| `skin:1234`, `herb:1234`, `mine:1234`, `salvage:1234`, `pickpocket:1234` | Gathering on a mob's corpse, and pickpocketing |
| `go:1617` | Game object: herb, ore vein, chest |
| `fish:<mapId>` | Fishing in a zone |
| `item:<containerItemId>` | Opening a container item (lockbox, clam, bag) |
| `quest:<questId>` | Quest rewards |
| `kind:<kind>` | Pooled sources without a specific origin (e.g. `kind:disenchant`) |

### Source

| Field | Type | Meaning |
|---|---|---|
| `nm` | string | Default name. The English name if anyone uploaded one, otherwise the most common name |
| `k` | string | Kind: `mob herb mine skin fish pickpocket lockpick object container quest disenchant mill prospect salvage other` |
| `n` | int | Sample size. Mobs: corpses looted or confirmed empty (kills never looted are excluded). Everything else: attempts. Quests: turn-ins |
| `m` | int | Coin in copper, summed over all `n` |
| `l` | `{ itemId: [d, q, hist?] }` | `d` = attempts the item dropped in, `q` = total quantity, `hist` = `{stackSize: count}` |
| `qb` | `{ itemId: attempts }` | Sample size of quest items, in place of `n`: only attempts made while a quest in the log still needed the item (quest items drop at no other time). 0 = known to drop, no rate yet |
| `sp` | `{ mapId: { cell: count } }` | Spawn positions on a 1% grid: `cell = floor(x*100)*100 + floor(y*100)` |
| `zn` | `{ mapId: count }` | Zones where the source was recorded without a position. Instances give addons no coordinates and on WoW Forever not even a map id: there the key is the negative instance id (`-389` = instance 389). Summed in the merge |
| `cm` | `[coinDrops, attempts, min, max]` | How often coin dropped, the attempts since coin tracking began, and the smallest and largest amounts |
| `ch` | `{ itemId: true }` | Quest choice rewards |
| `rp` | `"daily"`/`"weekly"` | Repeatable quest |
| `lv` | `[min, max]` | Mob level range; for quests the quest level (min = max) |
| `cl` | string | `elite rare rareelite worldboss` |
| `qg`, `qt` | npc id or `"go:<id>"` | Quest giver and turn-in |
| `rq` | `{ itemId: count }` | Items the quest requires |
| `si` | int | Item that starts the quest |

Drop rate = `d / n`, for items listed in `qb` `d / qb[itemId]`. The addon shows a 95% Wilson interval and never a bare percentage without `n`.

### Vendor

```jsonc
{ "nm": "Innkeeper Farley", "sp": { "1429": { "4040": 3 } },
  "i": { "<itemId>": { "p": 25, "st": 1, "lim": true, "x": { "<costItemId>": 2 }, "c": 4 } } }
```

| Field | Meaning |
|---|---|
| `p` | Price in copper. The highest price seen, because reputation discounts only lower it |
| `st` | Stack size per purchase |
| `lim` | Limited stock |
| `x` | Item costs, e.g. tokens |
| `c` | Number of uploads that saw the item |

### Recipe

Key: the created item id, or `enchant:<spellId>` for recipes that create no item.

```jsonc
{ "pf": "tailoring", "mn": 1, "mx": 1, "r": { "<reagentItemId>": 2 }, "sid": 7623 }
```

`sid` is the recipe's spell id (missing in uploads of older addon versions; for `enchant:` keys it is
the key's own id).

`pf` is a profession key that does not depend on the client language: `alchemy blacksmithing enchanting
engineering leatherworking tailoring cooking firstaid smelting jewelcrafting inscription poisons`. The
reagents are the set most uploads agree on.

### Trainer

What a trainer teaches, read from the trainer window with every filter on (so also what the player
already knows or cannot learn yet). Services are keyed by spell id, or `n:<name>` (name in the
uploader's language, with the rank in brackets) when the client gave no spell id.

```jsonc
{ "nm": "Frang", "tt": "class", "cls": "WARRIOR",
  "s": { "<spellId | n:name>": { "c": 100, "lv": 6, "sk": 30, "it": 2996, "nm": "only for n: keys" } } }
```

| Field | Meaning |
|---|---|
| `tt` | Kind: `class` (class trainer of `cls`), `profession` (profession `pf`), `pet` (pet trainer), `general` (riding, weapons, portals, ...). A class trainer is recognised by its title naming the player's class; the merge prefers `class`/`profession` over `general` |
| `pf` | Profession key: the recipe keys above plus `herbalism mining skinning fishing` (`mining` is the trainer's skill; its recipes are `smelting`) |
| `cls` | Class file name: `WARRIOR MAGE PALADIN ...` |
| `c` | Cost in copper, the highest seen (reputation discounts only lower it); training points at pet trainers |
| `lv`, `sk` | Required level and profession skill, the highest seen |
| `it` | Item the recipe creates |

### Npc

Where NPCs (and quest objects) stand, also those that drop nothing: vendors, trainers, quest givers,
guards. Recorded when the player talks to them (exact) or sees them within about 28 yards out of combat.
The position is always the player's, because addons cannot read other units' positions.

```jsonc
{ "nm": "Innkeeper Allison", "sp": { "1429": { "5050": 3 } }, "lv": [30, 30], "cl": "elite",
  "r": "friendly", "f": { "vendor": true, "gossip": true } }
```

| Field | Meaning |
|---|---|
| `sp` | Locations, same grid as sources (at most 24 cells per NPC from one player, the busiest 32 per map after the merge). Only from interactions: records without a role (`f`) are sightings and their locations are dropped by the merge |
| `lv`, `cl` | Level range and classification |
| `r` | `hostile`, `neutral` or `friendly` |
| `f` | Roles: `gossip vendor quest trainer taxi banker` |

### Spell (website only)

Spells trainers teach and recipe spells, as the uploaders' clients show them. The addon
reads its own client's spells and does not need them in its Lua file.

```jsonc
{ "n": "Rend", "names": { "enUS": "Rend", "deDE": "Verwunden" }, "rk": { "deDE": "Rang 2" },
  "ds": { "enUS": "Wounds the target ..." }, "ic": 132155 }
```

`n` is the English name when one was uploaded; `rk` (rank), `ds` (description) and `names` are per locale.

### Prices and items

Both are in the JSON in full and in the addon's Lua file in a reduced form (see [Lua file](#lua-file-datacommunitylua)).
The addon uses them for items the player has not seen (names, facts and details of items its client has not
cached, the item and auction lists, search) and for prices of the player's realm and faction it has not scanned
itself. The Lua file carries 14-day medians, not the newest scan; the addon shows their age and prefers any
newer own or guild scan.

- **Prices** are kept per realm and faction. Uploads that don't say where their prices come from are left out.
  The realm is the client's realm name without spaces and dashes, or `Forever` when the client gives none:
  WoW Forever has no realms, so all its players share one market per faction (`Forever|Horde`,
  `Forever|Alliance`). Before that fallback, Forever uploads carried no realm and their prices were left out.
  - `last`: the newest scan, `{t, mi, md, mn, mx, q}`.
  - `days`: daily rollups `{mi, md, mn, mx, q, c}`. When several uploads cover the same day, medians and
    averages are weighted by the number of scans `c`; the minimum and maximum are the extremes.
  - The daily history comes only from SavedVariables uploads. Share strings carry the latest scan. The
    addon saves it per item as one string `ah[id].hd = "day:mi,md,mn,mx,q,c;..."`; saved files of older
    versions have `ah[id].days[day]` tables. `merge.py` reads both.
- **Items:** `{n, names: {locale: name}, ql, v, il, rq, cl, sc, eq, ic, sk, bd, iv, du, set, un, us, st, wd,
  fx: {locale: [[trigger, text], ...]}}`. `n` is the English name when one was uploaded. The other fields take
  the most common value (`st` and `wd` as a whole); effect texts are kept per language (see
  [export.md](export.md) for the details fields).

### Names

Uploads carry the client locale (`lc`). Named records (`src`, `vd`, `np`, `tr` and its `n:` services,
`sl`, `it`) carry their own `lc` when their name was saved in another client language than the upload's
(the player switched the game language: the addon stamps the older names with the old language at the
first login in the new one and clears the stamp when a name is read again). The merge counts every name
under its record's language, so a delta of another language does not relabel the records it builds on.
A delta that re-sends a record with the same name keeps the language that name had (a German name saved
before a switch to English stays German). Uploads from addon versions without record languages can still
hold such names under the wrong language; `_guess_locales` relabels them and reports it:

- a name other uploaders give only in another language, while the labelled language has a different name:
  relabelled;
- such a name labelled English that nobody else gives in English: item and spell names are relabelled
  (they are always translated); NPC, vendor, trainer and source names often are not ("Hogger"), so they are
  relabelled only when the upload has at least 3 clear cases;
- a name labelled English that nobody else has and that contains ä, ö, ü or ß: relabelled `deDE`.

English is the main language: `nm` / `n` is the English name, another language's only when no English one
was uploaded. In the JSON every named record (sources, vendors, trainers, NPCs, items, spells) also has
`names` = `{locale: name}` with every language, English included; the Lua file has no per-record `names`.
`names[locale][key]` holds a name only where it differs from
`nm`. Vendors use the key `vendor:<npcId>`. NPCs use their npc id, which is the same key as the mob source. Item names are not in `names`: they
belong to `items` (`items[id].names` in the JSON, `inames` in the Lua file).

## Merge rules

- Quest items: uploads carry `qb[itemId]` for every quest item they know at a source, also for items
  that never dropped there. Once any upload has it for a (source, item) pair, uploads without it are left
  out of that pair's rate: they were made without the quest, or with an older addon version that counted
  every kill. Quest items that turned out to drop without a quest carry `qb[itemId] = n`.
- The newest upload per uid wins (highest `rev`). Deltas are laid over the upload they build on first
  (see [Delta uploads](#delta-uploads)).
- Outliers: a contribution whose rate for any item differs from everyone else's pooled rate by more
  than `--z` standard deviations (default 5) is dropped for that source. This only applies when the
  others have at least 20 attempts.
- Counts (`n`, `m`, `d`, `q`, histograms, coin) are summed.
- Level ranges are widened. Classification, quest npcs, start item and required items take the
  most common value.
- Size controls:
  - `--min-n` drops sources with few attempts in total.
  - `--min-d` drops source/item pairs seen fewer times.
  - `--lua-min-n` / `--lua-min-d` do the same only for the addon's Lua file (default: `--min-n` / `--min-d`).
    The website's JSON keeps the long tail, the addon ships what is statistically useful. The manifest
    describes the Lua file.
  - `--lua-price-days` (default 14, 0 = none) and `--lua-price-min-days` (default 2): the window of the
    shipped price medians and the days an item needs in it. The JSON keeps every price and the daily history.
  - Spawns keep the 32 busiest cells per map.

## Lua file (`Data/Community.lua`)

```lua
WorldCodex_CommunityData = { version = 1, schema = 2, generated = …, packed = 1, pairs = …,
                          contributors = {}, board = {}, sources = {}, vendors = {}, recipes = {}, trainers = {}, npcs = {},
                          names = {}, ix = {}, qi = {}, items = {}, inames = {}, prices = {} }
local function put(section, sub, part) … end
put("sources", nil, function() return {
[1234]={_="{s1:l{n100;{n1;n20;n2;n25;}}s2:sp{…}}",k="mob",m=0,n=100,nm="Kobold"},
…
} end)
put("ix", nil, function() return {
[100]="{n1;n1234;n2;s6:go:1617}",
…
} end)
put("items", nil, function() return {
[2589]={_="{s1:vn13;s2:icn132889;}",il=5,n="Linen Cloth",ql=1},
…
} end)
put("names", "deDE", function() return { … } end)
put("inames", "deDE", function() return { [2589]="Leinenstoff", … } end)
put("prices", "Forever|Horde", function() return {
[2589]={md=95,mi=80,mn=97,mx=120,n=9,q=340,t=1795848877},
…
} end)
```

The file holds the same data as the JSON (without `spells`, with `items` and `prices` reduced, plus the
addon-only `board`, `inames`, `ix` and `qi`), in a form that keeps the addon's memory small:

- **Packed sources** (`packed = 1`). A source keeps `nm`, `k`, `n` and `m` as plain fields, which every
  list and name lookup reads. All other fields (`l`, `qb`, `sp`, `zn`, `cm`, `lv`, `cl`, `ch`, `rp`, `qg`,
  `qt`, `rq`, `si`) are one string `_` in the addon's serializer format (`Codec.Serialize`: `n<number>;`,
  `s<len>:<bytes>`, `T`, `F`, `{ key value … }`; arrays have the keys 1..n). The addon decodes a record
  the first time one of these fields is read (`Store.Community` sets a metatable) and keeps the
  decoded form for the last few hundred records only.
- **Item index** `ix[itemId]`: the serialized list of source keys that drop the item, so the addon finds
  the sources of an item without decoding every record. `qi` = items that have quest sample sizes
  (`qb`) somewhere, `pairs` = number of source/item pairs.
- **Items** `items[itemId]`: packed like sources. `n` (default name), `ql`, `il`, `rq`, `cl`, `sc` and `eq`
  are plain, because lists, sorting and search read them for thousands of items; everything else (`v`, `ic`,
  `sk`, `bd`, `iv`, `du`, `set`, `un`, `us`, `st`, `wd`, `fx` = `{locale: effects}`) is in `_`. Names in
  other languages are in `inames[locale][itemId]` (only where they differ from `n`; Lua file only).
- **Prices** `prices["<realm>|<faction>"][itemId] = {t, mi, md, mn, mx, q, n}`: no daily history but
  medians over the daily rollups of the last `--lua-price-days` days (default 14, 0 = no prices) before the
  newest scan of the same market. `md`, `mn`, `mi`, `mx` and `q` are the medians of the days' median, mean,
  minimum, maximum and quantity, `n` the number of days, `t` the item's newest scan. The latest scan counts
  as a day of its own when no rollup covers it (share strings carry no history). Items seen on fewer than
  `--lua-price-min-days` days (default 2) are left out. A shipped price is a week or more old when players
  get it, so a robust estimate is worth more than the newest snapshot, and one odd scan cannot stay in the
  file for a week.
- Vendors, recipes, trainers, NPCs and names are plain Lua tables.
- **Board** `board[uid] = { o, cr, qu, ga, it, vd, tr, rc, sl, np }`: what each contributor's merged
  upload holds per category of the addon's Codex (KPI page), so a player sees their rank among the
  contributors. `o` = kills and attempts (sum of `n`), `cr` = mob sources, `qu` = quest sources, `ga` =
  every other source except pooled `kind:` ones (sources count with `n > 0`), `it` = items that dropped,
  `vd`/`tr`/`rc`/`sl` = vendors, trainers, recipes and spells, `np` = NPCs with a role. The addon computes
  each contributor's experience points from these counts the same way as the player's, and leaves out
  its own `uid`. Only in the Lua file, not in the JSON.
- One record per line, no indentation: small, and a new release still diffs record by record.

Every section is split into functions of at most about 20,000 values each, because Lua limits the
number of constants per function: LuaJIT allows 65,536 and Lua 5.1 more. `names`, `inames` and `prices`
are written per locale or market (`put("prices", "<realm>|<faction>", ...)`). `merge.read_lua()` reads the
file back and unpacks the sources and items (item names return to `items[id].names`, prices come back as
`{"median": shipped medians}`; the addon-only `ix`, `qi`, `pairs`, `packed` and `inames` are left out). Control
characters in strings are written as decimal escapes (`\013`).

As a rough guide, a synthetic dataset with 5,000 mobs × 40 items (200,000 pairs, 64 spawn cells each)
is 11 MB on disk and, under LuaJIT, loads in about 30 ms and uses about 12 MB of memory; decoding one
record takes about 0.03 ms. Items and prices of one market from one contributor with about 7,000 items each
add about 1.2 MB on disk and 5 MB of memory (LuaJIT). The same data as plain Lua tables used 41 MB (more in WoW's own Lua, whose
tables are larger than LuaJIT's).

## Manifest

`--manifest manifest.json` writes `{schema, generated, sha256, bytes, contributors, sources, pairs,
vendors, recipes, trainers, npcs, items, markets, spells}`. The release workflow (`.github/workflows/data.yml`) downloads `Community.lua`
and `manifest.json` from the website and checks four things before it publishes anything:
- the sha256 of the file matches the manifest;
- the schema is known;
- the dataset is newer than the one shipped;
- the addon tests pass with the file loaded.

## Compatibility

- Full snapshots stay `v = 1`. New fields are optional. Old addon versions drop unknown fields when they
  validate a snapshot, and old snapshots without the new fields merge fine.
- Deltas are `v = 2` with `base`, so readers that do not know them reject them.
- Old addon versions read `version`, `contributors` and `sources` and ignore everything else (also
  `board`; an addon without `board` in its file shows no ranking). That includes `items`, `inames` and
  `prices`: they only cost older versions the memory, so `schema` stayed 2.
- A Lua file without `items`/`prices` (written before they were shipped) works with the current addon: it
  then knows only its own and its guild's items and prices.
- If a change would break old readers, bump `schema` and update this document.
