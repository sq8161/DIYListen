# 文件名：build_sources.py。功能：核验并汇集应用和依赖源码。用途：发布与签名提交对应的源码附件。
import argparse
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[2]
PUBLIC_FILES = {
    "LICENSE", "THIRD_PARTY_NOTICES.md", "THIRD_PARTY_LICENSES.txt",
    "README.md", ".gitignore", ".gitattributes",
}


# 从提交内的锁文件获取版本和摘要，避免使用工作区中尚未提交的依赖。
def dependencies(project):
    manifest = json.loads(project.read("app/tool/native_sources.json"))
    for name, entry in manifest.items():
        if not re.fullmatch(r"[\w.-]+\.tar\.(gz|xz)", name):
            raise ValueError(name)
        yield name, "native/" + name, entry["sha256"]
    yield "sqlite-amalgamation-3500400.zip", "native/sqlite-amalgamation-3500400.zip", "1d3049dd0f830a025a53105fc79fd2ab9431aea99e137809d064d8ee8356b032"
    # 二维码扫描组件与安卓构建使用同一组固定版本。
    for archive, digest in (
        ("core-3.5.3-sources.jar", "f983454400d73652ad5236413ba7eba48072e042982a84b10e1468506f4b28ae"),
        ("zxing-android-embedded-4.3.0-sources.jar", "44b968f9b3a4eab3a463c36eac7a80fc5457695f55fc37a95e4975b7da2c3b54"),
    ):
        yield archive, "native/" + archive, digest
    # Windows的git archive可能输出CRLF，统一逻辑行后再核对版本与摘要。
    lock = project.read("app/pubspec.lock").decode().replace("\r\n", "\n")
    entries = re.findall(
        r'^  (\w+):\n    dependency: [^\n]+\n    description:\n'
        r'      name: \w+\n      sha256: "?([a-f0-9]{64})"?\n'
        r'      url: "https://pub.dev"\n    source: hosted\n    version: "([\w.+-]+)"',
        lock, re.M)
    if not entries or len(entries) != lock.count("source: hosted"):
        raise ValueError("锁文件中存在未识别的依赖")
    for name, digest, version in entries:
        filename = f"pub/{name}-{version}.tar.gz"
        yield filename, filename, digest


# 仅处理清单中的归档，防止把同一缓存目录的测试库、令牌或构建日志打入附件。
def build(cache, output):
    revision = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    archive = subprocess.check_output(
        ["git", "archive", "--format=zip", revision], cwd=ROOT)
    checksums = []
    with zipfile.ZipFile(io.BytesIO(archive)) as project:
        assets = list(dependencies(project))
        for relative, _, expected in assets:
            if hashlib.sha256((cache / relative).read_bytes()).hexdigest() != expected:
                raise ValueError(f"源码校验失败：{relative}")
        with zipfile.ZipFile(output, "x") as bundle:
            for name in sorted(project.namelist()):
                if name.endswith("/") or (name not in PUBLIC_FILES and not name.startswith("app/")):
                    continue
                bundle.writestr("DIYListen/" + name, project.read(name), zipfile.ZIP_DEFLATED)
            for relative, name, expected in assets:
                bundle.write(cache / relative, name)
                checksums.append(f"{expected}  {name}")
            bundle.writestr("REVISION.txt", revision + "\n")
            bundle.writestr("SHA256SUMS", "\n".join(checksums) + "\n")
    # 压缩完成后重新读取归档，也能识别打包期间被替换的依赖。
    with zipfile.ZipFile(output) as bundle:
        if bundle.testzip() is not None:
            raise ValueError("源码压缩包损坏")
        for _, name, expected in assets:
            if hashlib.sha256(bundle.read(name)).hexdigest() != expected:
                raise ValueError(f"归档内容不符：{name}")
    print(revision, len(assets), output.name)


# 缓存根目录保存原生归档，pub子目录保存与锁文件匹配的原始压缩包。
if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("cache", type=Path)
    parser.add_argument("output", type=Path)
    arguments = parser.parse_args()
    build(arguments.cache, arguments.output)
