#!/usr/bin/env python3
"""Check distribution artifacts; this is not an App Review or licensing verdict."""
import argparse
from pathlib import Path
import plistlib
import re
import subprocess


PROCESS_IMPORTS = {"_fork", "_vfork", "_execve", "_posix_spawn", "_posix_spawnp", "_system", "_ptrace"}


def validate_no_java(app):
    for path in app.rglob("*"):
        if (path.name == "DiscRuntime" or path.name.startswith("PlozzBDJ")
                or path.suffix.lower() in (".jar", ".class", ".jmod")
                or path.name in ("libjvm.dylib", "libjava.dylib")):
            raise ValueError(f"Java runtime is prohibited in distribution apps: {path.relative_to(app)}")


def java_symbols(output):
    return sorted({line.split()[-1] for line in output.splitlines() if line.split()
                   and re.match(r"_?(?:JNI_|JVM_|Java_)", line.split()[-1])})


def validate_notices(runtime):
    for notice in ("java.base", "java.desktop", "libbluray", "asm", "dejavu", "libffi"):
        if not (runtime / "legal" / notice).is_dir():
            raise ValueError(f"Missing runtime notice directory: {notice}")
    for name in ("LICENSE", "ADDITIONAL_LICENSE_INFO", "ASSEMBLY_EXCEPTION"):
        path = runtime / "legal/openjdk" / name
        if not path.is_file() or not path.read_text().strip():
            raise ValueError(f"Missing primary OpenJDK legal text: {name}")


def command(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT, timeout=60)


def process_imports(output):
    return sorted({line.split()[-1] for line in output.splitlines() if line.split()} & PROCESS_IMPORTS)


def os_version(value):
    if not re.fullmatch(r"\d+(?:\.\d+){0,2}", value):
        raise ValueError(f"Invalid minimum OS version: {value}")
    parts = tuple(map(int, value.split(".")))
    return parts + (0,) * (3 - len(parts))


def dependency_path(dependency, binary, app, executable_root=None):
    if dependency.startswith(("/System/Library/", "/usr/lib/")):
        return None
    executable_root = executable_root or app
    roots = [("@rpath/", executable_root / "Frameworks")]
    if executable_root != app:
        roots.append(("@rpath/", app / "Frameworks"))
    roots.extend((("@loader_path/", binary.parent), ("@executable_path/", executable_root)))
    matched = False
    for prefix, root in roots:
        if dependency.startswith(prefix):
            matched = True
            candidate = (root / dependency[len(prefix):]).resolve()
            if not candidate.is_relative_to(app.resolve()):
                raise ValueError(f"Native dependency escapes app: {dependency}")
            # Swift system libraries may be supplied by the device OS.
            if prefix == "@rpath/" and re.fullmatch(r"libswift[A-Za-z0-9_]+\.dylib", dependency[len(prefix):]):
                return None
            if candidate.is_file():
                return candidate
    if matched:
        raise ValueError(f"Missing native dependency: {dependency}")
    raise ValueError(f"Unbundled native dependency: {dependency}")


def bundle_executable(bundle, metadata):
    name = metadata["CFBundleExecutable"]
    if not isinstance(name, str) or not name or Path(name).name != name or name in (".", ".."):
        raise ValueError(f"Invalid bundle executable: {bundle.name}")
    binary = bundle / name
    if not binary.is_file() or not binary.resolve().is_relative_to(bundle.resolve()):
        raise ValueError(f"Invalid bundle executable: {bundle.name}")
    return binary


def bundled_binaries(app, info):
    binaries = []
    mac = info["CFBundleSupportedPlatforms"] == ["MacOSX"]
    extensions = sorted((app / "PlugIns").glob("*.appex"))
    for container in [app, *(extension / "Contents" if mac else extension for extension in extensions)]:
        metadata = info if container == app else plistlib.loads((container / "Info.plist").read_bytes())
        if metadata["CFBundleSupportedPlatforms"] != info["CFBundleSupportedPlatforms"]:
            raise ValueError(f"Wrong extension platform: {container.name}")
        if container != app and any(metadata[key] != info[key] for key in
                                    ("CFBundleVersion", "CFBundleShortVersionString")):
            raise ValueError(f"Extension version differs from app: {container.name}")
        binaries.append((bundle_executable(container / "MacOS" if mac else container, metadata), container))
        for framework in sorted((container / "Frameworks").glob("*.framework")):
            resources = framework / "Resources" if mac else framework
            framework_info = plistlib.loads((resources / "Info.plist").read_bytes())
            binary = bundle_executable(framework, framework_info)
            if (mac and container == app and framework.name == "Sparkle.framework"
                    and info["CFBundleIdentifier"] == "com.thatcube.Plozz.Direct"):
                version = framework / "Versions/B"
                binaries.append((bundle_executable(version, {"CFBundleExecutable": "Autoupdate"}), container))
                for helper in ("Updater.app", "XPCServices/Installer.xpc", "XPCServices/Downloader.xpc"):
                    root = version / helper / "Contents"
                    helper_info = plistlib.loads((root / "Info.plist").read_bytes())
                    binaries.append((bundle_executable(root / "MacOS", helper_info), root))
            if framework.name.startswith("PlozzBDJ"):
                if framework_info.get("CFBundlePackageType") != "FMWK" or binary.name != framework.stem:
                    raise ValueError(f"Invalid disc framework metadata: {framework.name}")
                if framework_info.get("CFBundleSupportedPlatforms") != info["CFBundleSupportedPlatforms"]:
                    raise ValueError(f"Wrong disc framework platform: {framework.name}")
                if os_version(framework_info["MinimumOSVersion"]) > os_version(metadata["MinimumOSVersion"]):
                    raise ValueError(f"Disc framework requires a newer OS: {framework.name}")
            binaries.append((binary, container))
        for library in sorted((container / "Frameworks").glob("*.dylib")):
            if not re.fullmatch(r"libswift[A-Za-z0-9_]+\.dylib", library.name):
                raise ValueError(f"Unwrapped dynamic library: {library.name}")
            binaries.append((library, container))
    expected = {binary.resolve() for binary, _ in binaries}
    macho_magic = {b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xcf",
                   b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",
                   b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca"}
    for resource in app.rglob("*"):
        if not resource.is_file() or resource.resolve() in expected:
            continue
        # Java class files share FAT_MAGIC. They are interpreted resources, not Mach-O.
        if resource.suffix == ".class" and resource.is_relative_to(app / "DiscRuntime/modules"):
            continue
        with resource.open("rb") as stream:
            if stream.read(4) in macho_magic:
                raise ValueError(f"Unexpected native executable: {resource.relative_to(app)}")
    return binaries


def validate(app, *, require_arch=None):
    contents = app / "Contents" if (app / "Contents/Info.plist").is_file() else app
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    supported = info["CFBundleSupportedPlatforms"]
    expected = {"MacOSX": {"1", "MACOS"}} if contents != app else {"AppleTVOS": {"3", "TVOS"}, "iPhoneOS": {"2", "IOS"}}
    if len(supported) != 1 or supported[0] not in expected:
        raise ValueError("A device distribution app is required, not a simulator app")
    validate_no_java(app)
    binaries = bundled_binaries(contents, info)
    allowed = {"arm64", "x86_64"} if contents != app else {"arm64", "arm64e"}
    failures = []
    for binary, executable_root in binaries:
        architectures = command("lipo", "-archs", str(binary)).split()
        if require_arch and require_arch not in architectures:
            failures.append(f"{binary.name}: missing {require_arch} slice")
        compatibility = contents != app and binary.name == "libswiftCompatibilitySpan.dylib"
        if not architectures or not set(architectures) <= (allowed | {"arm64e"} if compatibility else allowed):
            failures.append(f"{binary.name}: invalid device architecture")
        flags = ["-arch", "all"] if contents != app else []
        commands = command("otool", *flags, "-l", str(binary))
        slices = re.split(r"^.* \(architecture \w+\):\n", commands, flags=re.MULTILINE)
        for part in slices[1:] if len(slices) > 1 else slices:
            if contents != app:
                # A Debug package path can shadow the bundled engine after another build.
                runpaths = re.findall(r"^\s*cmd LC_RPATH\s+cmdsize \d+\s+path (.+?) \(offset \d+\)", part, re.MULTILINE)
                for path in runpaths:
                    if path.startswith("/") and not path.startswith(("/usr/lib/", "/System/Library/")):
                        failures.append(f"{binary.name}: unexpected Mac runtime search path: {path}")
            platforms = set(re.findall(r"^\s*platform\s+(\S+)", part, re.MULTILINE))
            if contents != app and "cmd LC_VERSION_MIN_MACOSX" in part:
                platforms.add("MACOS")
            # Apple's compatibility shim also carries Catalyst load commands.
            if compatibility:
                platforms -= {"6", "MACCATALYST"}
            if not platforms or not platforms <= expected[supported[0]]:
                failures.append(f"{binary.name}: invalid device platform")
        imports = process_imports(command("nm", "-u", str(binary)))
        if imports:
            failures.append(f"{binary.name}: process imports {', '.join(imports)}")
        if java_symbols(command("nm", "-g", str(binary))):
            failures.append(f"{binary.name}: Java runtime entry points are prohibited")
        for line in command("otool", "-L", str(binary)).splitlines()[1:]:
            if line.startswith(f"{binary} (architecture ") and line.endswith("):"):
                continue
            dependency = line.strip().split(" (", 1)[0]
            dependency_path(dependency, binary, contents, executable_root)
    if failures:
        raise ValueError("\n".join(failures))
    command("codesign", "--verify", "--deep", "--strict", str(app))
    return len(binaries)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--require-arch", choices=("arm64", "x86_64"))
    args = parser.parse_args()
    try:
        count = validate(args.app.resolve(), require_arch=args.require_arch)
    except (ValueError, KeyError, OSError, subprocess.SubprocessError) as error:
        raise SystemExit(f"Disc distribution artifact validation failed: {error}") from error
    print(f"Native-only disc artifact checks passed for {count} binaries. Apple review and licensing remain separate gates.")


if __name__ == "__main__":
    main()
