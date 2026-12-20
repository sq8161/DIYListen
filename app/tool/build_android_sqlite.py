# 文件名：build_android_sqlite.py。功能：构建安卓SQLite动态库。用途：让手机和电脑使用相同的Dart数据库及迁移逻辑。
from pathlib import Path
import hashlib
import os
import subprocess
import sys
import tempfile
import urllib.request
import zipfile

APP = Path(__file__).resolve().parents[1]
ARCHIVE = "sqlite-amalgamation-3500400.zip"
DIGEST = "1d3049dd0f830a025a53105fc79fd2ab9431aea99e137809d064d8ee8356b032"
TARGETS = {"arm64-v8a": "aarch64-linux-android", "armeabi-v7a": "armv7a-linux-androideabi", "x86_64": "x86_64-linux-android"}


# 只解出固定摘要的SQLite单文件源码。通过NDK直接编译，避免加载设备私有系统库。
def build():
    ndk = Path(os.environ["ANDROID_HOME"]) / "ndk/28.2.13676358"
    compiler = next((ndk / "toolchains/llvm/prebuilt").glob("*/bin/clang" + (".exe" if os.name == "nt" else "")))
    with tempfile.TemporaryDirectory() as folder:
        archive = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(folder) / ARCHIVE
        if not archive.exists():
            urllib.request.urlretrieve("https://www.sqlite.org/2025/" + ARCHIVE, archive)
        if hashlib.sha256(archive.read_bytes()).hexdigest() != DIGEST:
            raise ValueError("SQLite源码校验失败")
        source = Path(folder) / "sqlite3.c"
        with zipfile.ZipFile(archive) as bundle:
            source.write_bytes(bundle.read("sqlite-amalgamation-3500400/sqlite3.c"))
        for abi, target in TARGETS.items():
            output = APP / "android/app/src/main/jniLibs" / abi / "libsqlite3.so"
            output.parent.mkdir(parents=True, exist_ok=True)
            subprocess.run([str(compiler), "--target=" + target + "24", "-O2", "-fPIC",
                            "-shared", "-DSQLITE_OMIT_LOAD_EXTENSION", "-DSQLITE_TRUSTED_SCHEMA=0",
                            "-Wl,-z,max-page-size=16384", "-Wl,-soname,libsqlite3.so",
                            str(source), "-lm", "-o", str(output)], check=True)
            print(abi, output.stat().st_size, flush=True)


if __name__ == "__main__":
    build()
