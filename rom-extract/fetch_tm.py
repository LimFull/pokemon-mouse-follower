#!/usr/bin/env python3
"""
Fetch the Gen 4 TM list (TM01-TM92) and per-species TM compatibility for the
Gen 1-2 species from PokeAPI, and write ../gamedata/tm.json.

- TM number -> move: from the item endpoints (tm01..tm92), preferring the
  heartgold-soulsilver machine entry, falling back to platinum / diamond-pearl
  (the Gen 4 TM list is identical across the three anyway).
- Species compatibility: pokemon/<dex> moves learned by the "machine" method
  in any Gen 4 version group. HM moves drop out automatically (they never map
  to a TM item).
- Move names are matched to gamedata/moves.json EoS move_ids by lowercase
  alphanumeric normalization ("solar-beam" == "SolarBeam").
"""
from __future__ import annotations

import json
import os
import re
import urllib.request

DEST = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "gamedata"))
G4 = ["heartgold-soulsilver", "platinum", "diamond-pearl"]


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "pokemon-mouse-follower/1.0"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.load(r)


def norm(name):
    return re.sub(r"[^a-z0-9]", "", name.lower())


def main():
    moves = json.load(open(os.path.join(DEST, "moves.json"), encoding="utf-8"))
    by_name = {norm(v["names"]["e"]): v["move_id"] for v in moves.values() if v["names"].get("e")}

    # TM number -> EoS move_id
    tms = {}
    for n in range(1, 93):
        item = get(f"https://pokeapi.co/api/v2/item/tm{n:02d}/")
        entry = None
        for vg in G4:
            entry = next((m for m in item["machines"] if m["version_group"]["name"] == vg), None)
            if entry:
                break
        if not entry:
            print(f"  TM{n:02d}: no Gen 4 machine entry, skipped")
            continue
        move_name = get(entry["machine"]["url"])["move"]["name"]
        move_id = by_name.get(norm(move_name))
        if move_id is None:
            print(f"  TM{n:02d}: move '{move_name}' not in moves.json, skipped")
            continue
        tms[str(n)] = move_id
        if n % 20 == 0:
            print(f"  ...TM{n:02d}/92")

    move_to_tm = {mid: int(n) for n, mid in tms.items()}

    # dex -> sorted TM numbers learnable by machine in Gen 4
    learnsets = {}
    for dex in range(1, 252):
        d = get(f"https://pokeapi.co/api/v2/pokemon/{dex}/")
        nums = set()
        for m in d["moves"]:
            if not any(v["move_learn_method"]["name"] == "machine"
                       and v["version_group"]["name"] in G4
                       for v in m["version_group_details"]):
                continue
            mid = by_name.get(norm(m["move"]["name"]))
            if mid in move_to_tm:
                nums.add(move_to_tm[mid])
        learnsets[str(dex)] = sorted(nums)
        if dex % 50 == 0:
            print(f"  ...{dex}/251")

    out = {"tms": tms, "learnsets": learnsets}
    with open(os.path.join(DEST, "tm.json"), "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    print(f"wrote tm.json: {len(tms)} TMs, {len(learnsets)} species "
          f"(e.g. #25 learns {len(learnsets['25'])} TMs)")


if __name__ == "__main__":
    main()
