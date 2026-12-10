import random

from conftest import item


def test_ads_files_filters_and_sorts(E, tmp_path):
    (tmp_path / "b.mp3").write_bytes(b"x")
    (tmp_path / "A.wav").write_bytes(b"x")
    (tmp_path / "notes.txt").write_text("x")
    assert E.ads_files(str(tmp_path)) == ["A.wav", "b.mp3"]


def test_ads_files_missing_dir(E):
    assert E.ads_files("/nonexistent/ads") == []


def test_ads_defaults(E):
    d = E.DEFAULT_CONFIG
    assert (d["ads_enabled"], d["ads_interval_minutes"], d["ads_order"], d["ads_timing"]) == (False, 15, "in_order", "song_end")
    assert (d["ads_fade_down_seconds"], d["ads_fade_up_seconds"], d["ads_gap_seconds"]) == (2, 3, 0.5)
    assert (d["ads_max_wait_seconds"], d["ads_loudness_lufs"], d["ads_items"]) == (180, -16, {})


def test_reconcile_adds_new_enabled_at_end(E):
    r = E.reconcile_ads({"a.mp3": item(pos=0)}, ["a.mp3", "z.mp3"])
    assert r["z.mp3"] == {"enabled": True, "pos": 1, "trim_db": 0, "plays": 0, "last_played": None, "fails": 0}


def test_reconcile_new_files_sorted_after_existing(E):
    r = E.reconcile_ads({"m.mp3": item(pos=0)}, ["m.mp3", "z.mp3", "b.mp3"])
    assert sorted(r, key=lambda n: r[n]["pos"]) == ["m.mp3", "b.mp3", "z.mp3"]


def test_reconcile_drops_missing_and_clamps(E):
    r = E.reconcile_ads({"gone.mp3": item(pos=0), "a.mp3": item(pos=5, trim_db=40)}, ["a.mp3"])
    assert list(r) == ["a.mp3"] and r["a.mp3"]["pos"] == 0 and r["a.mp3"]["trim_db"] == 6


def test_reconcile_clamps_low_and_renumbers_in_order(E):
    items = {"a": item(pos=7, trim_db=-40), "b": item(pos=2), "c": item(pos=4)}
    r = E.reconcile_ads(items, ["a", "b", "c"])
    assert [(n, r[n]["pos"]) for n in sorted(r, key=lambda n: r[n]["pos"])] == [("b", 0), ("c", 1), ("a", 2)]
    assert r["a"]["trim_db"] == -6


def test_reconcile_coerces_bad_types(E):
    bad = {"enabled": "yes", "pos": "x", "trim_db": "loud", "plays": -3, "last_played": "never", "fails": None}
    r = E.reconcile_ads({"a": bad, "b": "junk"}, ["a", "b"])
    for n in ("a", "b"):
        assert set(r[n]) == {"enabled", "pos", "trim_db", "plays", "last_played", "fails"}
        assert r[n]["trim_db"] == 0 and r[n]["plays"] == 0 and r[n]["last_played"] is None and r[n]["fails"] == 0
        assert isinstance(r[n]["enabled"], bool) and isinstance(r[n]["pos"], int)


def test_reconcile_keeps_valid_values_and_does_not_mutate(E):
    src = {"a": item(enabled=False, trim_db=3, plays=4, last_played=12.5, fails=2)}
    r = E.reconcile_ads(src, ["a"])
    assert r["a"] == {"enabled": False, "pos": 0, "trim_db": 3, "plays": 4, "last_played": 12.5, "fails": 2}
    assert r is not src and r["a"] is not src["a"]
    assert E.reconcile_ads(None, ["a"])["a"]["enabled"] is True


def test_in_order_wraps(E):
    items = {"a": item(pos=0), "b": item(pos=1), "c": item(pos=2)}
    p = E.AdPicker()
    assert [p.next(items, "in_order", l) for l in (None, "a", "c")] == ["a", "b", "a"]


def test_in_order_skips_disabled(E):
    items = {"a": item(pos=0), "b": item(pos=1, enabled=False), "c": item(pos=2)}
    assert E.AdPicker().next(items, "in_order", "a") == "c"


def test_in_order_last_gone_or_disabled(E):
    items = {"a": item(pos=0), "b": item(pos=1), "c": item(pos=2, enabled=False)}
    assert E.AdPicker().next(items, "in_order", "gone") == "a"
    # last is disabled but still in items: continue after its position, wrapping
    assert E.AdPicker().next(items, "in_order", "c") == "a"


def test_shuffle_plays_each_once_per_round(E):
    items = {n: item(pos=i) for i, n in enumerate("abcde")}
    p = E.AdPicker(random.Random(1))
    last, seq = None, []
    for _ in range(50):
        last = p.next(items, "shuffle", last)
        seq.append(last)
    for i in range(0, 50, 5):
        assert sorted(seq[i:i + 5]) == list("abcde")
    assert all(seq[i] != seq[i + 1] for i in range(49))


def test_shuffle_new_ad_joins_current_round(E):
    items = {n: item(pos=i) for i, n in enumerate("abc")}
    p = E.AdPicker(random.Random(2))
    first = p.next(items, "shuffle", None)
    items["d"] = item(pos=3)
    nxt, last = [], first
    for _ in range(3):
        last = p.next(items, "shuffle", last)
        nxt.append(last)
    assert "d" in nxt and first not in nxt


def test_shuffle_disabled_ad_leaves_bag(E):
    items = {n: item(pos=i) for i, n in enumerate("abc")}
    p = E.AdPicker(random.Random(3))
    first = p.next(items, "shuffle", None)
    others = [n for n in "abc" if n != first]
    items[others[0]]["enabled"] = False
    assert p.next(items, "shuffle", first) == others[1]


def test_shuffle_single_ad_repeats(E):
    assert [E.AdPicker().next({"a": item(pos=0)}, "shuffle", "a") for _ in range(3)] == ["a"] * 3
    p = E.AdPicker()
    assert [p.next({"a": item(pos=0)}, "shuffle", "a") for _ in range(3)] == ["a"] * 3


def test_no_enabled_returns_none(E):
    assert E.AdPicker().next({"a": item(pos=0, enabled=False)}, "shuffle", None) is None
    assert E.AdPicker().next({"a": item(pos=0, enabled=False)}, "in_order", None) is None
    assert E.AdPicker().next({}, "in_order", None) is None
