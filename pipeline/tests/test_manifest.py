import hashlib
import json
from pathlib import Path
import runpy

make_manifest = runpy.run_path(str(Path(__file__).resolve().parents[2] / "scripts/make-manifest.py"))


def test_build_manifest_hashes_pipeline_and_ignores_caches(tmp_path):
    pipe = tmp_path / "pipeline"
    (pipe / "murmur").mkdir(parents=True)
    (pipe / "murmur/__pycache__").mkdir(parents=True)
    (pipe / "main.py").write_text("print('hi')\n", encoding="utf-8")
    (pipe / "murmur/run.py").write_text("x = 1\n", encoding="utf-8")
    (pipe / "murmur/__pycache__/run.cpython-312.pyc").write_bytes(b"pyc")
    (pipe / ".DS_Store").write_bytes(b"ds")

    manifest = make_manifest["build_manifest"]("v0.2.0", "org.murmurapp.desktop", 1, pipe)

    assert manifest["version"] == "0.2.0"
    assert manifest["bundle_id"] == "org.murmurapp.desktop"
    assert manifest["runtime_version"] == 1
    assert set(manifest["pipeline"].keys()) == {"main.py", "murmur/run.py"}
    assert manifest["pipeline"]["main.py"] == hashlib.sha256(b"print('hi')\n").hexdigest()
    assert manifest["pipeline"]["murmur/run.py"] == hashlib.sha256(b"x = 1\n").hexdigest()
