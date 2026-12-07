def test_footer_shows_version(admin_client, version_file):
    assert 'class="ver">3.4.0<' in admin_client.get("/settings").text


def test_garbled_version_file_shows_unknown(admin_client_with_version_text):   # Review Focus 4
    c = admin_client_with_version_text("3.4\x00junk")
    assert 'class="ver">unknown<' in c.get("/settings").text


def test_missing_version_file_is_unknown(ui_mod, tmp_path):
    assert ui_mod.read_version(str(tmp_path / "nope")) == "unknown"
