"""Build widget-only tables from the shared catalog before extension signing."""

import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile


def widget_keys(objects: Path, architectures: list[str]) -> set[str]:
    keys = set()
    for arch in architectures:
        file_list, = (objects / arch).glob("*.SwiftFileList")
        for source in shlex.split(file_list.read_text()):
            data = file_list.with_name(Path(source).stem + ".stringsdata")
            tables = json.loads(data.read_text())["tables"]
            keys.update(entry["key"] for entry in tables.get("Localizable", []))
    if not keys:
        raise ValueError("No widget strings extracted. Check SWIFT_EMIT_LOC_STRINGS.")
    return keys


def main():
    keys = widget_keys(Path(os.environ["OBJECT_FILE_DIR_normal"]), os.environ["ARCHS"].split())
    source = Path(os.environ["SRCROOT"]) / "App/Resources/Localizable.xcstrings"
    catalog = json.loads(source.read_text())
    catalog["strings"] = {key: value for key, value in catalog["strings"].items() if key in keys}
    for key in sorted(keys - catalog["strings"].keys()):
        print(f"warning: Widget string missing from app catalog: {key}")

    resources = Path(os.environ["TARGET_BUILD_DIR"]) / os.environ["UNLOCALIZED_RESOURCES_FOLDER_PATH"]
    with tempfile.TemporaryDirectory(dir=os.environ["TARGET_TEMP_DIR"]) as directory:
        subset = Path(directory) / source.name
        subset.write_text(json.dumps(catalog, ensure_ascii=False))
        subprocess.run(["xcrun", "xcstringstool", "compile", str(subset), "--serialization-format",
                        "binary", "--output-directory", directory], check=True)
        compiled = list(Path(directory).glob("*.lproj/Localizable.strings*"))
        if not compiled:
            raise ValueError("Widget catalog produced no localization tables")
        # An incremental build can still contain full tables or a now-unused plural table.
        for table in resources.glob("*.lproj/Localizable.strings*"):
            if not (Path(directory) / table.relative_to(resources)).exists():
                table.unlink()
        for table in compiled:
            destination = resources / table.relative_to(directory)
            destination.parent.mkdir(parents=True, exist_ok=True)
            if not destination.exists() or destination.read_bytes() != table.read_bytes():
                shutil.copyfile(table, destination)


if __name__ == "__main__":
    main()
