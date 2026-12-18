# 文件名：build_msi.py。功能：构建当前用户范围的Windows安装包。用途：只发布已知运行组件，通过Windows Installer管理快捷方式与卸载。
from pathlib import Path
import re
import sys
import uuid
import msilib
from msilib import schema, sequence

APP = Path(__file__).resolve().parents[1]
RUNTIME = APP / "build/windows/x64/runner/Release"
UPGRADE = uuid.UUID("15665ee5-7b8c-4e43-94c1-72d343ce8881")
ASSETS = "data/flutter_assets/"
FILES = {
    "LICENSE", "THIRD_PARTY_NOTICES.md", "THIRD_PARTY_LICENSES.txt",
    "diylisten.exe", "flutter_windows.dll", "libmpv-2.dll",
    "media_kit_libs_windows_audio_plugin.dll", "native_assets.json",
    "data/app.so", "data/icudtl.dat",
    *(ASSETS + name for name in (
        "AssetManifest.bin", "FontManifest.json", "NativeAssetsManifest.json",
        "NOTICES.Z", "fonts/MaterialIcons-Regular.otf",
        "shaders/ink_sparkle.frag", "shaders/stretch_effect.frag",
        "packages/material_ui/shaders/ink_sparkle.frag",
        "packages/media_kit/assets/web/hls1.4.10.js")),
}


# 同一路径在多个版本中沿用组件标识，安装包版本变更时只更换产品标识。
def identifier(name):
    return "{" + str(uuid.uuid5(UPGRADE, name)).upper() + "}"


# 使用当前用户的本地应用目录，不写入系统程序目录，不注册任何媒体文件为卸载对象。
def build(destination):
    if not msilib.AMD64 or destination.exists() or destination.suffix.lower() != ".msi":
        raise ValueError("请使用64位Python 3.12及尚不存在的MSI输出路径")
    if {p.relative_to(RUNTIME).as_posix() for p in RUNTIME.rglob("*") if p.is_file()} != FILES:
        raise ValueError("发布目录与运行文件白名单不一致")
    version = re.search(r"(?m)^version: (\d+\.\d+\.\d+)", (APP / "pubspec.yaml").read_text(encoding="utf8"))[1]
    db = msilib.init_database(str(destination), schema, "DIYListen", identifier(version), version, "sq8161")
    summary = db.GetSummaryInformation(1)
    summary.SetProperty(msilib.PID_WORDCOUNT, 10)
    summary.Persist()
    # 采用Windows Installer的基础界面，排除模板中没有对应资源的自定义结束对话框。
    for table in sequence.tables:
        msilib.add_data(db, table, [row for row in getattr(sequence, table) if row[2] > 0])
    family = "{" + str(UPGRADE).upper() + "}"
    msilib.add_data(db, "Property", [
        ("UpgradeCode", family), ("SecureCustomProperties", "OLDVERSION;NEWERVERSION"),
        ("ARPNOMODIFY", "1"), ("ARPURLINFOABOUT", "https://github.com/sq8161/DIYListen")])
    msilib.add_data(db, "Upgrade", [
        (family, None, version, None, 1, None, "OLDVERSION"),
        (family, version, None, None, 2, None, "NEWERVERSION")])
    # 先识别新版再阻止降级，旧版移除在安装事务内执行，安装失败由MSI回滚。
    for table in ("InstallUISequence", "InstallExecuteSequence"):
        db.OpenView(f"UPDATE {table} SET Sequence=250 WHERE Action='LaunchConditions'").Execute(None)
    db.OpenView("UPDATE InstallExecuteSequence SET Sequence=1550 WHERE Action='RemoveExistingProducts'").Execute(None)
    msilib.add_data(db, "LaunchCondition", [
        ("Installed OR NOT NEWERVERSION", "A newer version of DIYListen is already installed.")])
    cab = msilib.CAB("runtime.cab")
    feature = msilib.Feature(db, "Player", "DIYListen", "DIYListen", 1)
    root = msilib.Directory(db, cab, None, str(RUNTIME), "TARGETDIR", "SourceDir")
    local = msilib.Directory(db, cab, root, "", "LocalAppDataFolder", ".")
    project = msilib.Directory(db, cab, local, "", "PROJECT", "DIYLIST~1|DIYListen")
    windows = msilib.Directory(db, cab, project, "", "RUNTIME", "Windows")
    msilib.Directory(db, cab, root, "", "ProgramMenuFolder", ".")
    for name in ("music", "lyric", "cover"):
        folder = msilib.Directory(db, cab, project, "", "Folder_" + name, name)
        folder.start_component(feature=feature, flags=0, uuid=identifier(name))
        msilib.add_data(db, "CreateFolder", [(folder.logical, folder.component)])
    directories = {Path("."): windows}
    for index, relative in enumerate(sorted(FILES)):
        file = Path(relative)
        parent = Path(".")
        for part in file.parent.parts:
            child = parent / part
            if child not in directories:
                directories[child] = msilib.Directory(
                    db, cab, directories[parent], part, "RuntimeDir" + str(len(directories)),
                    directories[parent].make_short(part) + "|" + part)
            parent = child
        folder = directories[parent]
        folder.start_component("AppFile" + str(index), feature, 0, file.name, identifier(relative))
        key = folder.add_file(file.name)
        if relative == "diylisten.exe":
            msilib.add_data(db, "Shortcut", [
                ("LaunchPlayer", "ProgramMenuFolder", "DIYLIST~1|DIYListen", folder.component,
                 "[#" + key + "]", None, "DIYListen", None, None, None, 1, "PROJECT"),
                ("OpenLibrary", "ProgramMenuFolder", "DIYLIB~1|DIYListen Library", folder.component,
                 "[PROJECT]", None, "DIYListen Library", None, None, None, 1, "PROJECT")])
    cab.commit(db)
    print(version, destination.name, len(FILES))


# 构建脚本只接受一个明确的输出文件，避免覆盖已发布的安装包。
if __name__ == "__main__":
    build(Path(sys.argv[1]).resolve())
