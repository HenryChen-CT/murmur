"""App 调用的入口：<audio_python> -I main.py <命令> …
-I 模式会忽略 PYTHONPATH，也不把脚本目录加进 sys.path，所以这里自己加（和 engines/prep.py 一样）。"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from murmur.run import main  # noqa: E402

sys.exit(main(sys.argv[1:]))
