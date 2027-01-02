"""Put the room survey back from a backup written by scripts/demo_reset.sh.

    cd backend && .venv/bin/python -m scripts.restore_fps ~/dhyaan-demo-backup/fingerprints-<stamp>.json

Zones in the backup replace the same zones in Mongo; other zones are untouched.
"""

import asyncio
import json
import sys

from app import db as dbmod


async def restore(path: str) -> list[str]:
    with open(path) as f:
        fps = json.load(f)
    # Check the whole file before the first write, so a bad one changes nothing.
    if not isinstance(fps, list) or not fps or not all(
        isinstance(f, dict) and f.get("resident_id") and f.get("zone") for f in fps
    ):
        raise ValueError(f"{path} is not a room survey backup")
    for f in fps:
        f.pop("_id", None)
        await dbmod.db().fingerprints.update_one(
            {"resident_id": f["resident_id"], "zone": f["zone"]}, {"$set": f}, upsert=True)
    return sorted(f["zone"] for f in fps)


async def main(path: str):
    await dbmod.connect()
    try:
        zones = await restore(path)
        print(f"restored {len(zones)} zone(s): {', '.join(zones)}")
    finally:
        await dbmod.close()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    try:
        asyncio.run(main(sys.argv[1]))
    except (OSError, ValueError) as e:
        raise SystemExit(f"nothing restored: {e}")
