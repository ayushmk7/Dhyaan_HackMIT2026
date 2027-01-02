"""scripts/restore_fps.py: the way back when a demo reset loses the room survey."""

import json

import pytest

from app.location import _fingerprints_for
from scripts.restore_fps import restore


async def test_restore_brings_the_survey_back(resident, db, tmp_path):
    await db.fingerprints.delete_many({})
    await db.fingerprints.insert_one(
        {"resident_id": resident, "zone": "kitchen", "vectors": [{"u:1:1": -50.0}], "updated_at": "2026-09-20"})
    before = await _fingerprints_for(resident)
    backup = tmp_path / "fps.json"
    docs = await db.fingerprints.find({}, {"_id": 0}).to_list(10)
    backup.write_text(json.dumps(docs))

    await db.fingerprints.delete_many({})
    assert await restore(str(backup)) == ["kitchen"]
    assert await restore(str(backup)) == ["kitchen"]  # running it twice adds nothing
    assert before and await _fingerprints_for(resident) == before


async def test_restore_refuses_a_bad_file_without_writing(db, tmp_path):
    await db.fingerprints.delete_many({})
    bad = tmp_path / "bad.json"
    bad.write_text(json.dumps([{"resident_id": "r", "zone": "kitchen"}, {"nope": 1}]))
    with pytest.raises(ValueError):
        await restore(str(bad))
    assert await db.fingerprints.count_documents({}) == 0
