import json

from murmur import store, voices

X, Y = [1.0, 0.0], [0.0, 1.0]


def test_enroll_into_empty_store(murmur_home):
    (murmur_home / "config.json").write_text(json.dumps({"me": "Alex"}))
    db = store.connect()
    assert voices.enroll(db, "Alex", [X, X], "rec-1", "S1") == (2, 0)
    assert voices.people(db) == {"Alex": [X, X]}
    assert db.execute("select is_me from people where name='Alex'").fetchone()[0] == 1
    voices.enroll(db, "Taylor", [Y], "rec-1", "S2")
    assert db.execute("select is_me from people where name='Taylor'").fetchone()[0] == 0
    row = db.execute("select recording_id, label from voice_examples where person='Taylor'").fetchone()
    assert tuple(row) == ("rec-1", "S2")


def test_vectors_closer_to_someone_else_are_skipped(murmur_home):
    db = store.connect()
    voices.enroll(db, "Alex", [X], "r", "S1")
    voices.enroll(db, "Sam", [Y], "r", "S2")
    assert voices.enroll(db, "Sam", [Y, X], "r2", "S1") == (1, 1)    # X 更像 Alex，不收
    assert voices.people(db)["Sam"] == [Y, Y]


def test_import_json_counts(murmur_home, tmp_path):
    (murmur_home / "config.json").write_text(json.dumps({"me": "Alex"}))
    f = tmp_path / "voiceprints.json"
    f.write_text(json.dumps({"schema": 2, "people": {"Alex": {"embeddings": [X, X, X]},
                                                      "Sam": {"embeddings": [Y]}}}))
    db = store.connect()
    assert voices.import_json(db, f) == {"Alex": 3, "Sam": 1}
    assert {n: len(v) for n, v in voices.people(db).items()} == {"Alex": 3, "Sam": 1}
    assert db.execute("select is_me from people where name='Alex'").fetchone()[0] == 1


def test_forget_cascades(murmur_home):
    db = store.connect()
    voices.enroll(db, "Sam", [Y, Y], "r", "S2")
    voices.forget(db, "Sam")
    assert voices.people(db) == {}
    assert db.execute("select count(*) from voice_examples").fetchone()[0] == 0


def test_set_me_moves_the_flag_and_remembers_it_in_config(murmur_home):
    import json as _json
    from murmur import paths
    db = store.connect()
    voices.enroll(db, "Alex", [X], None, None)
    voices.enroll(db, "Taylor", [Y], None, None)
    voices.set_me(db, "Taylor")
    flags = {r[0]: r[1] for r in db.execute("select name, is_me from people")}
    assert flags == {"Alex": 0, "Taylor": 1}
    assert _json.loads((paths.home() / "config.json").read_text())["me"] == "Taylor"
    voices.enroll(db, "Sam", [[0.6, 0.8]], None, None)
    assert db.execute("select is_me from people where name='Sam'").fetchone()[0] == 0   # 新登记的人按新的「我」算


def test_set_me_rejects_unknown_person(murmur_home):
    import pytest
    with pytest.raises(ValueError):
        voices.set_me(store.connect(), "没有这个人")
