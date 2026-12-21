"""Install Murmur's own runtime. Never read recordings or send a test request to a provider."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile

RUNTIME_VERSION = 1
BASE = 'https://github.com/k2-fsa/sherpa-onnx/releases/download/'
SEG = 'sherpa-onnx-pyannote-segmentation-3-0'
MODELS = {
    'campplus-zh-en-advanced.onnx': ('speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx', '53cab20ba8f2eb2f6e2d89ecc18e88ef3222169b61b4419cbc13666744a4574b'),
    'silero_vad.onnx': ('asr-models/silero_vad.onnx', '9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6'),
    'pyannote-segmentation-3.0.int8.onnx': (f'speaker-segmentation-models/{SEG}.tar.bz2', 'd582f4b4c6b48205de7e0643c57df0df5615a3c176189be3fc461e9d18827b5d'),
}
REPOS = ('mlx-community/Qwen3-ASR-1.7B-8bit', 'mlx-community/Qwen3-ForcedAligner-0.6B-8bit')


def run(*args):
    subprocess.run(args, check=True)


def install_model(target, asset, digest):
    if target.exists():
        if hashlib.sha256(target.read_bytes()).hexdigest() != digest:
            raise SystemExit(f'Existing model differs; move it aside and retry: {target}')
        return
    with tempfile.TemporaryDirectory(dir=target.parent) as folder:
        src = Path(folder) / 'download'
        run('curl', '--proto', '=https', '--proto-redir', '=https', '-fsSL', '--retry', '3', '--max-time', '300', '-o', src, BASE + asset)
        if asset.endswith('.bz2'):
            if hashlib.sha256(src.read_bytes()).hexdigest() != '24615ee884c897d9d2ba09bb4d30da6bb1b15e685065962db5b02e76e4996488':
                raise SystemExit('Segmentation archive checksum mismatch')
            with tarfile.open(src, 'r:bz2') as tar:
                (target.parent / 'pyannote-LICENSE').write_bytes(tar.extractfile(SEG + '/LICENSE').read())
                data = tar.extractfile(SEG + '/model.int8.onnx').read()
            src = Path(folder) / 'model'
            src.write_bytes(data)
        if hashlib.sha256(src.read_bytes()).hexdigest() != digest:
            raise SystemExit(f'Checksum mismatch: {target.name}')
        src.replace(target)


def venv(folder, *deps):
    python = folder / 'bin/python'
    if not python.exists():
        run('uv', 'venv', '--python', '3.12', folder)
    run('uv', 'pip', 'install', '--python', python, *deps)
    return python


def configure(cfg, mode, provider, local):
    cfg.update(cleanup_provider=provider, local_asr_installed=local,
               asr_engine='assemblyai' if mode == 'cloud' else 'local',
               auto_transcribe=mode in ('local', 'both'))
    return cfg


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--asr', required=True, choices=['none', 'cloud', 'local', 'both'])
    p.add_argument('--cleanup', required=True, choices=['claude', 'deepseek'])
    args = p.parse_args()
    os.umask(0o077)
    home = Path(os.environ.get('MURMUR_HOME') or Path.home() / 'Library/Application Support/Murmur').resolve()
    config = home / 'config.json'
    original = config.read_bytes() if config.exists() else None
    cfg = json.loads(original) if original is not None else {}
    if original is not None and 'local_asr_installed' not in cfg:
        raise SystemExit('Existing unmanaged Murmur installation: use a separate MURMUR_HOME, do not overwrite.')
    ffmpeg = shutil.which('ffmpeg')
    if not ffmpeg or not shutil.which('uv'):
        raise SystemExit('Install uv and ffmpeg first.')
    models = home / 'models/audio'
    models.mkdir(parents=True, exist_ok=True)
    audio = venv(home / 'runtime/audio/venv', 'sherpa-onnx==1.13.5', 'soundfile==0.13.1', 'numpy==2.2.6')
    for name, spec in MODELS.items():
        install_model(models / name, *spec)
    with tempfile.TemporaryDirectory() as d:
        wav = Path(d) / 'test.wav'
        run(ffmpeg, '-loglevel', 'error', '-f', 'lavfi', '-i', 'anullsrc=r=16000:cl=mono', '-t', '4', wav)
        prep = Path(__file__).resolve().parents[1] / 'pipeline/engines/prep.py'
        subprocess.run([audio, '-I', prep, wav, models], stdout=subprocess.DEVNULL, check=True)
    local = cfg.get('local_asr_installed', False)
    if args.asr in ('local', 'both'):
        root = home / 'engines/qwen3-asr'
        python = venv(root / '.venv', 'mlx-audio==0.6.3', 'soundfile', 'huggingface-hub')
        for repo in REPOS:
            run(python, '-I', '-c', 'import sys; from huggingface_hub import snapshot_download; from mlx_audio.stt.utils import load_model; load_model(snapshot_download(sys.argv[1],cache_dir=sys.argv[2]))', repo, root / 'hf/hub')
        local = True
    configure(cfg, args.asr, args.cleanup, local)
    cfg['ffmpeg'] = ffmpeg
    cfg['runtime_version'] = RUNTIME_VERSION
    if args.cleanup == 'claude' and shutil.which('claude'):
        cfg['claude_binary'] = shutil.which('claude')
    with tempfile.NamedTemporaryFile('w', dir=home, delete=False) as tmp:
        json.dump(cfg, tmp, indent=2, ensure_ascii=False)
    if (config.read_bytes() if config.exists() else None) != original:
        Path(tmp.name).unlink()
        raise SystemExit('Settings changed during installation; quit Murmur and retry.')
    Path(tmp.name).replace(config)
    print('Runtime verified. Complete provider sign-in in Settings. No cloud request was sent.')


if __name__ == '__main__':
    main()
