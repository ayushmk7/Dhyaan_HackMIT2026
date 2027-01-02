#!/usr/bin/env bash
# Reset Dhyaan to a clean demo state between judges. ~15 seconds.
#   ./scripts/demo_reset.sh
# What it does: acks every open alert (stops any ringing), reseeds the demo
# day (Asha + TEST_PHONE_E164 + band_unoq01), and PRESERVES the localization
# fingerprints so room tracking survives the wipe. Boards are untouched —
# they notice the quiet backend on their next poll and go idle.
#
# The fingerprints are the room survey. They cannot be regenerated without
# walking the rooms again, so every step that could lose them refuses to
# continue instead: the wipe does not run unless a verified backup exists,
# and the script exits non-zero if the restore does not put back what it took.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

[ -f .env ] && { set -a; . ./.env; set +a; }
API="${API:-http://localhost:8000}"
PY="backend/.venv/bin/python"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="${DHYAAN_BACKUP_DIR:-$HOME/dhyaan-demo-backup}"
mkdir -p "$BACKUP_DIR"

# --- 0. the API has to be up, or nothing below means anything ---------------
if ! curl -s -m 5 "$API/health" | grep -q '"ok":true'; then
  echo "   API is DOWN at $API — start it first (./dev.sh). Nothing was changed." >&2
  exit 1
fi

echo "==> silencing any open alerts"
curl -s -m 10 "$API/v1/alerts?state=open" | $PY -c "
import json, subprocess, sys
raw = sys.stdin.read().strip()
if not raw:
    print('   no response from the API — skipping (nothing was changed)'); raise SystemExit(1)
alerts = json.loads(raw)
failed = 0
for a in alerts:
    r = subprocess.run(['curl','-s','-m','10','-X','POST','$API/demo/force_ack',
                        '-H','Content-Type: application/json',
                        '-d', json.dumps({'alert_id': a['id'], 'by': 'judge_reset'})],
                       capture_output=True)
    if r.returncode != 0:
        failed += 1
print(f'   acked {len(alerts) - failed} of {len(alerts)} open alert(s)')
if failed:
    print(f'   WARNING: {failed} ack(s) did not go through — check the phone is not still ringing')
"

# --- 1. back the survey up BEFORE anything destructive ----------------------
echo "==> backing up the room survey"
FP_JSON="$BACKUP_DIR/fingerprints-$STAMP.json"
$PY - "$FP_JSON" <<'EOF'
import asyncio, json, sys
from motor.motor_asyncio import AsyncIOMotorClient
async def m():
    db = AsyncIOMotorClient("mongodb://localhost:27017")["dhyaan"]
    fps = await db.fingerprints.find({}).to_list(500)
    if not fps:
        print("   NO FINGERPRINTS FOUND — refusing to wipe.", file=sys.stderr)
        print("   Either the survey was never run, or a previous reset lost it.", file=sys.stderr)
        print("   Recover: cd backend && .venv/bin/python -m scripts.restore_fps <backup.json>", file=sys.stderr)
        print("   or re-walk the rooms in the app. Nothing was changed.", file=sys.stderr)
        raise SystemExit(2)
    # Server-side clone first: no JSON type round-trip, so datetimes stay
    # datetimes. The file is the off-box copy, for when mongo itself is the
    # thing that went wrong.
    await db.fingerprints.aggregate([{"$out": "fingerprints_safe"}]).to_list(1)
    json.dump([{k: v for k, v in f.items() if k != "_id"} for f in fps],
              open(sys.argv[1], "w"), default=str)
    print(f"   {len(fps)} fingerprint(s) -> fingerprints_safe + {sys.argv[1]}")
asyncio.run(m())
EOF

echo "==> reseeding (fingerprints preserved)"
(cd backend && .venv/bin/python -m scripts.seed --wipe >/dev/null)

# --- 2. put the survey back, and prove it ------------------------------------
$PY - <<'EOF'
import asyncio, sys
from motor.motor_asyncio import AsyncIOMotorClient
async def m():
    db = AsyncIOMotorClient("mongodb://localhost:27017")["dhyaan"]
    saved = await db.fingerprints_safe.find({}).to_list(500)
    for f in saved:
        f.pop("_id", None)
        await db.fingerprints.update_one(
            {"resident_id": f["resident_id"], "zone": f["zone"]}, {"$set": f}, upsert=True)
    back = await db.fingerprints.count_documents({})
    if back < len(saved):
        print(f"   RESTORE FAILED: {back} of {len(saved)} fingerprint(s) back.", file=sys.stderr)
        print("   The survey is still in the 'fingerprints_safe' collection "
              "and in ~/dhyaan-demo-backup/. Do NOT re-run this script.", file=sys.stderr)
        raise SystemExit(3)
    zones = sorted(f["zone"] for f in saved)
    r = await db.residents.find_one({}, {"display_name": 1, "phone_e164": 1})
    print(f"   seeded {r['display_name']} ({r['phone_e164']})")
    print(f"   survey restored: {back} zone(s) — {', '.join(zones)}")
asyncio.run(m())
EOF

echo "==> pre-judge checklist"
curl -s -m 5 "$API/health" | grep -q '"ok":true' && echo "   API: ok" || echo "   API: DOWN — start it"
LOC=$(curl -s -m 5 "$API/v1/residents/res_eleanor/location" || true)
echo "   room right now: ${LOC:-<no answer>}"
echo "   [ ] band heartbeat in the last 60s (watch the API log)"
echo "   [ ] box idle screen shows NO offline dot"
echo "   [ ] demo phone: ringer ON, Focus OFF"
echo "   [ ] vision worker running if the drink beat is in this run"
echo "==> clean. Run the beat sheet in DEMO_RUNBOOK.md."
