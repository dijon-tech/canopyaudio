import pytest
import requests

from conftest import FakeResponse, FakeSession, LIST_URL, api_release


@pytest.fixture
def U(extracted):
    import updates
    return updates


@pytest.mark.parametrize("a,b", [("3.4.0-test.1", "3.4.0-test.2"), ("3.4.0-test.9", "3.4.0"),
                                 ("3.4.0", "3.4.1"), ("3.4.9", "3.4.10"), ("3.9.0", "3.10.0"),
                                 ("3.4.0", "4.0.0"), ("3.4.0-test.9", "3.4.0-test.10"),
                                 ("3.4.1", "26.12.0701"), ("26.12.0701", "26.12.0702"),
                                 ("26.12.0702", "26.12.1501"), ("26.12.1501", "27.01.0301"),
                                 ("26.12.1501-test.1", "26.12.1501"),
                                 ("3.4.0-beta.1", "3.4.0-beta.2"), ("3.4.0-beta.9", "3.4.0"),
                                 ("26.12.1001-test.1", "26.12.1301-beta.1"), ("26.12.1301-beta.1", "26.12.1301")])
def test_ordering(U, a, b):
    assert U.parse_version(a) < U.parse_version(b) and U.is_newer(b, a) and not U.is_newer(a, b)


@pytest.mark.parametrize("bad", ["3.4", "3.4.0-beta", "3.4.0-alpha.1", "3.4.0-beta.", "3.04.0x", "", "3.4.0;rm -rf /", "v", "3.4.0\n", "3.4.0-test."])
def test_rejects_bad(U, bad):
    with pytest.raises(ValueError):
        U.parse_version(bad)


def test_leading_v_is_accepted(U):
    assert U.parse_version("v3.4.0") == U.parse_version("3.4.0")


def test_unknown_installed_is_oldest(U):
    assert U.is_newer("3.4.0", "unknown") and U.is_newer("0.0.1", "")


def test_stable_never_offers_prerelease(U, api_items):
    rs = U.releases_from_api(api_items)
    assert U.pick_update(rs, "3.4.0", "stable") is None
    assert U.pick_update(rs, "3.4.0", "test").version == "3.4.1-test.1"
    assert U.pick_update(rs, "3.3.0", "stable").version == "3.4.0"


def test_pick_ignores_older_and_same(U, api_items):
    assert U.pick_update(U.releases_from_api(api_items), "3.4.1-test.1", "test") is None


def test_beta_channel_offers_prereleases(U, api_items):
    rs = U.releases_from_api(api_items)
    assert U.pick_update(rs, "3.4.0", "beta").version == "3.4.1-test.1"


def test_skips_drafts_and_missing_assets(U, api_items_broken):   # Review Focus 1
    assert [r.version for r in U.releases_from_api(api_items_broken)] == ["3.4.0"]


def test_release_fields(U):
    r = U.releases_from_api([api_release("3.4.1", body="hello")])[0]
    assert (r.version, r.tag, r.prerelease, r.notes, r.published) == ("3.4.1", "v3.4.1", False, "hello", "2026-12-07T12:00:00Z")
    assert r.installer_url.endswith("/v3.4.1/install-canopy.sh") and r.sha_url.endswith("/install-canopy.sh.sha256")


def test_notes_truncated(U, api_items_huge_notes):
    assert len(U.releases_from_api(api_items_huge_notes)[0].notes) == 4000


def test_null_body_is_empty_notes(U):
    assert U.releases_from_api([{**api_release("3.4.0"), "body": None}])[0].notes == ""


def test_fetch_rate_limited_raises(U, fake_session_403_ratelimit):
    with pytest.raises(U.UpdateCheckError):
        U.fetch_releases("dijon-tech/canopyaudio", "3.4.0", fake_session_403_ratelimit)


def test_fetch_network_error_raises(U):
    s = FakeSession({LIST_URL: requests.ConnectionError("down")})
    with pytest.raises(U.UpdateCheckError):
        U.fetch_releases("dijon-tech/canopyaudio", "3.4.0", s)


def test_fetch_non_json_raises(U):
    s = FakeSession({LIST_URL: FakeResponse(200, None)})
    with pytest.raises(U.UpdateCheckError):
        U.fetch_releases("dijon-tech/canopyaudio", "3.4.0", s)


def test_fetch_sends_user_agent(U, fake_session_ok):
    rs = U.fetch_releases("dijon-tech/canopyaudio", "3.4.0", fake_session_ok)
    assert fake_session_ok.last_headers["User-Agent"] == "CanopyAudio/3.4.0"
    assert fake_session_ok.last_url == LIST_URL
    assert {r.version for r in rs} == {"3.4.0", "3.4.1-test.1", "3.3.9"}


def test_find_release_by_tag(U):
    url = "https://api.github.com/repos/dijon-tech/canopyaudio/releases/tags/v3.4.1"
    s = FakeSession({url: FakeResponse(200, api_release("3.4.1"))})
    assert U.find_release("dijon-tech/canopyaudio", "3.4.0", "3.4.1", s).version == "3.4.1"


def test_find_release_missing_or_incomplete(U):
    url = "https://api.github.com/repos/dijon-tech/canopyaudio/releases/tags/v3.4.1"
    with pytest.raises(U.UpdateCheckError):
        U.find_release("dijon-tech/canopyaudio", "3.4.0", "3.4.1", FakeSession({}))
    s = FakeSession({url: FakeResponse(200, api_release("3.4.1", assets=("install-canopy.sh",)))})
    with pytest.raises(U.UpdateCheckError):
        U.find_release("dijon-tech/canopyaudio", "3.4.0", "3.4.1", s)


# --------------------------------------------------------------------------- going back to stable from a beta
def _rs(U, *specs):
    from conftest import api_release
    return U.releases_from_api([api_release(v, prerelease=p) for v, p in specs])


def test_rollback_offers_newest_stable_even_if_older(U):
    rs = _rs(U, ("3.4.1", False), ("3.4.0", False), ("26.12.1301-beta.1", True), ("26.12.1301-beta.2", True))
    rel, rollback = U.pick_offer(rs, "26.12.1301-beta.1", "stable")
    assert (rel.version, rollback) == ("3.4.1", True)


def test_newer_stable_is_a_normal_update(U):
    rs = _rs(U, ("26.12.1501", False), ("3.4.1", False))
    rel, rollback = U.pick_offer(rs, "26.12.1301-beta.1", "stable")
    assert (rel.version, rollback) == ("26.12.1501", False)


@pytest.mark.parametrize("installed,channel", [("26.12.1301-beta.1", "beta"), ("26.12.1301-beta.1", "test"),
                                               ("3.4.1", "stable"), ("26.12.1501", "stable")])
def test_no_rollback_on_beta_channel_or_stable_box(U, installed, channel):
    rs = _rs(U, ("3.4.1", False), ("3.4.0", False))
    assert U.pick_rollback(rs, installed, channel) is None


def test_no_rollback_without_a_finished_release(U):
    assert U.pick_offer(_rs(U, ("26.12.1301-beta.2", True)), "26.12.1301-beta.1", "stable") == (None, False)


@pytest.mark.parametrize("v,pre", [("26.12.1301-beta.1", True), ("3.4.0-test.2", True), ("3.4.1", False),
                                   ("unknown", False)])
def test_is_prerelease(U, v, pre):
    assert U.is_prerelease(v) is pre
