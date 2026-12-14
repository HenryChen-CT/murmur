from pathlib import Path
import runpy
import pytest

setup = runpy.run_path(str(Path(__file__).resolve().parents[2] / "scripts/setup.py"))


@pytest.mark.parametrize("mode", ["none", "cloud", "local", "both"])
@pytest.mark.parametrize("provider", ["claude", "deepseek"])
def test_install_choices_never_grant_cloud_consent(mode, provider):
    local = mode in ("local", "both")
    cfg = setup["configure"]({"me": "Sam"}, mode, provider, local)
    assert cfg == dict(me="Sam", cleanup_provider=provider, local_asr_installed=local,
                       asr_engine="assemblyai" if mode == "cloud" else "local", auto_transcribe=local)


def test_existing_mismatched_model_is_not_replaced(tmp_path):
    path = tmp_path / "model"
    path.write_bytes(b"existing")
    with pytest.raises(SystemExit, match="differs"):
        setup["install_model"](path, "unused", "wrong")
    assert path.read_bytes() == b"existing"
