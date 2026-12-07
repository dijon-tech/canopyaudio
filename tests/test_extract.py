def test_extracts_known_files(extracted):
    for t in ["/opt/streamer/engine.py", "/opt/streamer/ui.py", "/usr/local/sbin/canopy-net",
              "/opt/streamer/templates/base.html"]:
        assert t in extracted


def test_python_files_compile(extracted):
    for t, p in extracted.items():
        if t.endswith(".py") or t == "/usr/local/sbin/canopy-net":
            compile(p.read_text(), t, "exec")


def test_ui_imports(extracted, app_env):
    import ui
    assert ui.app.name
