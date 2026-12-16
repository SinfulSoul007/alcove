#!/usr/bin/env python3
"""Opt-in shared compilation for complete manual Browser fixture invocations.

Unsupported invocations execute the original command. This caches a compiler
artifact, never a test result; every fixture still compiles and links afresh.
"""
from __future__ import annotations

import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


class BaselineRequired(Exception):
    pass


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def file_identity(path: Path) -> dict:
    resolved = path.resolve(strict=True)
    if not resolved.is_file():
        raise BaselineRequired(f"not a regular dependency: {path}")
    return {"path": str(resolved), "sha256": digest(resolved.read_bytes())}


def dependency_tree(path: Path) -> list[dict]:
    """Hash recursively visible modules/headers and complete framework contents."""
    path = path.resolve(strict=True)
    if not path.is_dir():
        raise BaselineRequired(f"missing dependency search directory: {path}")
    result, visited = [], set()
    for directory, directories, names in os.walk(path, followlinks=True):
        real = str(Path(directory).resolve())
        if real in visited:
            directories[:] = []
            continue
        visited.add(real)
        for name in directories + names:
            entry = Path(directory) / name
            if entry.is_symlink():
                result.append(dict(lookup_path=str(entry), symlink=str(entry.resolve(strict=True))))
        in_framework = any(part.endswith(".framework") for part in Path(directory).parts)
        in_module = any(part.endswith(".swiftmodule") for part in Path(directory).parts)
        for name in sorted(names):
            item = Path(directory) / name
            if in_framework or in_module or item.suffix in {".h", ".hpp", ".modulemap", ".pcm", ".swiftinterface", ".swiftmodule"}:
                result.append(dict(lookup_path=str(item), **file_identity(item)))
    return sorted(result, key=lambda item: item["lookup_path"])


def parse(command: list[str], root: Path) -> dict:
    if len(command) < 3 or Path(command[0]).name != "xcrun" or command[1] != "swiftc":
        raise BaselineRequired("only xcrun swiftc is supported")
    flags, inputs, includes, frameworks, libraries, library_names = [], [], [], [], [], []
    output = sdk = target = None
    args = command[2:]
    single = {"-parse-as-library", "-warnings-as-errors", "-whole-module-optimization", "-Onone"}
    paired = {"-sdk", "-target", "-module-cache-path", "-I", "-F", "-L", "-D", "-o"}
    index = 0
    while index < len(args):
        arg = args[index]
        if arg in single:
            flags.append(arg)
        elif arg in paired:
            if index + 1 == len(args):
                raise BaselineRequired(f"missing value for {arg}")
            value = args[index + 1]
            index += 1
            if arg == "-o":
                if output is not None:
                    raise BaselineRequired("multiple outputs")
                output = value
            else:
                flags.extend([arg, value])
                if arg == "-sdk": sdk = value
                elif arg == "-target": target = value
                elif arg == "-I": includes.append(value)
                elif arg == "-F": frameworks.append(value)
                elif arg == "-L": libraries.append(value)
        elif arg == "-Xlinker":
            # Only the existing rpath form is safe for both library and fixture.
            if args[index:index + 4:2] != ["-Xlinker", "-Xlinker"] or index + 3 >= len(args) or args[index + 1] != "-rpath":
                raise BaselineRequired("unsupported linker option")
            flags.extend(args[index:index + 4]); index += 3
        elif arg.startswith("-l") and len(arg) > 2:
            library_names.append(arg[2:]); flags.append(arg)
        elif arg.startswith("-D") and len(arg) > 2:
            flags.append(arg)
        elif not arg.startswith("-") and arg.endswith(".swift"):
            inputs.append(arg)
        else:
            raise BaselineRequired(f"unsupported argument: {arg}")
        index += 1
    if not (output and sdk and target and "-parse-as-library" in flags):
        raise BaselineRequired("not a supported native fixture executable")
    expected = sorted((root / "Sources/Browser").glob("*.swift"))
    expected = [p.resolve() for p in expected if p.name != "main.swift"]
    if not expected or len(inputs) != len(set(inputs)):
        raise BaselineRequired("missing browser sources or duplicate input")
    resolved = [Path(p).resolve(strict=True) for p in inputs]
    browser = [p for p in resolved if p.parent == (root / "Sources/Browser").resolve()]
    if sorted(browser) != expected or len(set(resolved)) != len(resolved):
        raise BaselineRequired("input is not the exact complete Browser source group")
    fixtures = [(arg, path) for arg, path in zip(inputs, resolved) if path not in expected]
    if not fixtures:
        raise BaselineRequired("no fixture sources")
    if any(b"@testable import BrowserFixtureSupport" in path.read_bytes() for _, path in fixtures):
        raise BaselineRequired("fixture already imports the support module")
    return dict(flags=flags, browser=[(arg, path) for arg, path in zip(inputs, resolved) if path in expected], fixtures=fixtures,
                includes=includes, frameworks=frameworks, libraries=libraries, library_names=library_names,
                output=output, sdk=sdk, target=target)


def sdk_content_identity(sdk: Path, cache: Path) -> str:
    """Hash SDK bytes; reuse file digests only while inode/change stamps match."""
    cache.mkdir(parents=True, exist_ok=True)
    path = cache / (digest(str(sdk).encode()) + ".json")
    with path.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            previous = json.loads(path.read_text())
            if not isinstance(previous, dict): previous = {}
        except (OSError, ValueError):
            previous = {}
        current, links, visited = {}, {}, set()
        for directory, directories, names in os.walk(sdk, followlinks=True):
            real = str(Path(directory).resolve())
            if real in visited:
                directories[:] = []
                continue
            visited.add(real)
            for name in directories + names:
                entry = Path(directory) / name
                if entry.is_symlink(): links[str(entry.relative_to(sdk))] = str(entry.resolve(strict=True))
            for name in names:
                entry = (Path(directory) / name).resolve(strict=True)
                if not entry.is_file():
                    raise BaselineRequired(f"unsupported SDK filesystem entry: {entry}")
                name = str(entry)
                if name in current: continue
                stat = entry.stat()
                stamp = [stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns]
                old = previous.get(name, {})
                sha = old.get("sha256") if old.get("stamp") == stamp else digest(entry.read_bytes())
                after = entry.stat()
                if [after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns] != stamp:
                    raise BaselineRequired("SDK changed while its identity was read")
                current[name] = dict(stamp=stamp, sha256=sha)
        temporary = path.with_suffix(".new")
        temporary.write_text(json.dumps(current, sort_keys=True))
        os.replace(temporary, path)
        return digest(json.dumps(dict(files={name: item["sha256"] for name, item in current.items()}, links=links), sort_keys=True).encode())


def plan(command: list[str], root: Path) -> tuple[dict, dict, dict[str, bytes]]:
    parsed = parse(command, root)
    compiler = subprocess.check_output([command[0], "--find", "swiftc"], text=True).strip()
    compiler_path = Path(compiler).resolve(strict=True)
    version = subprocess.check_output([command[0], "swiftc", "--version"], stderr=subprocess.STDOUT)
    sdk = Path(parsed["sdk"]).resolve(strict=True)
    settings = [p for p in [sdk / "SDKSettings.json", sdk / "SDKSettings.plist"] if p.is_file()]
    if not settings:
        raise BaselineRequired("SDK has no identity settings")
    # All SDK bytes and symlink visibility enter the identity. File digests are
    # memoized using inode, size, mtime and ctime, then the complete tree is checked.
    sdk_stat = sdk.stat()
    identity = dict(schema=1, wrapper=digest(Path(__file__).read_bytes()), cwd=str(root),
                    compiler=file_identity(compiler_path), compiler_version=version.decode(),
                    sdk=dict(path=str(sdk), content_sha256=sdk_content_identity(sdk, root / ".build/browser-fixture-support/sdk-identities"), settings=[file_identity(p) for p in settings],
                             dev=sdk_stat.st_dev, inode=sdk_stat.st_ino, mtime_ns=sdk_stat.st_mtime_ns, ctime_ns=sdk_stat.st_ctime_ns),
                    flags=parsed["flags"], dependencies=[], sources={})
    frontend = compiler_path.parent / "swift-frontend"
    if frontend.exists(): identity["frontend"] = file_identity(frontend)
    for name in parsed["includes"] + parsed["frameworks"] + parsed["libraries"]:
        if any((Path(name) / artifact).exists() for artifact in ["BrowserFixtureSupport.swiftmodule", "BrowserFixtureSupport.framework", "libBrowserFixtureSupport.dylib", "libBrowserFixtureSupport.a", "libBrowserFixtureSupport.so"]):
            raise BaselineRequired("existing support artifact shadows the isolated cache")
    for name in parsed["includes"] + parsed["frameworks"]:
        identity["dependencies"].append(dict(search_path=name, visible=dependency_tree(Path(name))))
    for name in parsed["library_names"]:
        found = None
        for directory in parsed["libraries"]:
            for filename in [f"lib{name}.dylib", f"lib{name}.a", f"lib{name}.so"]:
                candidate = Path(directory) / filename
                if candidate.is_file(): found = candidate; break
            if found: break
        if found is None:
            raise BaselineRequired(f"cannot resolve linked library {name}")
        identity["dependencies"].append(dict(library=name, file=file_identity(found)))
    # Environment affecting SDK/import lookup requires a separate variant.
    identity["environment"] = {name: os.environ.get(name) for name in ["DEVELOPER_DIR", "TOOLCHAINS", "SDKROOT"]}
    for name in ["SWIFT_EXEC", "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC", "CPATH", "C_INCLUDE_PATH", "CPLUS_INCLUDE_PATH", "LIBRARY_PATH", "DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH"]:
        if os.environ.get(name):
            raise BaselineRequired(f"ambient compiler override requires baseline: {name}")
    frozen = {}
    for original, path in parsed["browser"]:
        data = path.read_bytes(); frozen[original] = data
        identity["sources"][original] = dict(path=str(path), sha256=digest(data))
    return parsed, identity, frozen


def source_copy(destination: Path, original: str, data: bytes, imported: bool) -> None:
    # Swift's public #sourceLocation restores diagnostics and #filePath/#line.
    prefix = b"@testable import BrowserFixtureSupport\n" if imported else b""
    location = f"#sourceLocation(file: {json.dumps(original, ensure_ascii=False)}, line: 1)\n".encode()
    destination.write_bytes(prefix + location + data)


def compile_modular(command: list[str], root: Path) -> int:
    parsed, identity, frozen = plan(command, root)
    key = digest(json.dumps(identity, sort_keys=True, separators=(",", ":")).encode())
    cache = root / ".build/browser-fixture-support"
    cache.mkdir(parents=True, exist_ok=True)
    entry = cache / key
    with (cache / (key + ".lock")).open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        valid = False
        if (entry / "receipt.json").is_file():
            try:
                receipt = json.loads((entry / "receipt.json").read_text())
                products = receipt.get("products", {}) if isinstance(receipt, dict) else {}
                required = {"BrowserFixtureSupport.swiftmodule", "libBrowserFixtureSupport.dylib"}
                valid = isinstance(products, dict) and required.issubset(products) and receipt.get("identity") == identity and all(Path(name).name == name and digest((entry / name).read_bytes()) == sha for name, sha in products.items())
            except (OSError, ValueError, KeyError): pass
        if not valid:
            if entry.exists(): shutil.rmtree(entry)
            with tempfile.TemporaryDirectory(prefix="prepare-", dir=cache) as directory:
                build = Path(directory); sources = []
                for index, (original, _) in enumerate(parsed["browser"]):
                    path = build / (f"{index:04d}-" + Path(original).name)
                    source_copy(path, original, frozen[original], False); sources.append(str(path))
                product = build / "libBrowserFixtureSupport.dylib"
                library_command = command[:2] + parsed["flags"] + ["-enable-testing", "-emit-module", "-emit-library", "-module-name", "BrowserFixtureSupport"] + sources + ["-Xlinker", "-install_name", "-Xlinker", "@rpath/libBrowserFixtureSupport.dylib", "-o", str(product), "-emit-module-path", str(build / "BrowserFixtureSupport.swiftmodule")]
                result = subprocess.run(library_command)
                if result.returncode < 0: return result.returncode
                if result.returncode:
                    raise BaselineRequired("support module compilation failed; executing original compile")
                # The source bytes were frozen before compilation. Recompute the
                # entire key before publication to reject concurrent dependencies.
                _, current, _ = plan(command, root)
                if current != identity:
                    raise BaselineRequired("compiler inputs changed during support compilation")
                products = {p.name: digest(p.read_bytes()) for p in build.iterdir() if p.is_file() and not p.name.endswith(".swift")}
                if "BrowserFixtureSupport.swiftmodule" not in products or "libBrowserFixtureSupport.dylib" not in products:
                    raise BaselineRequired("support compiler did not emit required products")
                (build / "receipt.json").write_text(json.dumps(dict(identity=identity, command=library_command, products=products), indent=2) + "\n")
                entry.mkdir()
                for name in [*products, "receipt.json"]: shutil.copy2(build / name, entry / name)
    # A fresh compiler invocation builds the unchanged real fixture entry point.
    with tempfile.TemporaryDirectory(prefix="fixture-", dir=cache) as directory:
        fixture_sources = []
        for index, (original, path) in enumerate(parsed["fixtures"]):
            copy = Path(directory) / (f"{index:04d}-" + path.name)
            source_copy(copy, original, path.read_bytes(), True); fixture_sources.append(str(copy))
        module_command = command[:2] + parsed["flags"] + ["-I", str(entry), "-L", str(entry), "-lBrowserFixtureSupport", "-Xlinker", "-rpath", "-Xlinker", str(entry)] + fixture_sources + ["-o", parsed["output"]]
        print(f"[browser-fixture-compile] support {key[:12]}; compiling {len(fixture_sources)} original fixture/helper sources", file=sys.stderr)
        result = subprocess.run(module_command)
        if result.returncode < 0: return result.returncode
        if result.returncode:
            raise BaselineRequired("modular fixture compilation failed; executing original compile")
        return result.returncode


def main() -> int:
    command = sys.argv[1:]
    if command[:1] == ["--"]: command = command[1:]
    if not command: raise SystemExit("usage: swift-browser-fixture-compile.py -- xcrun swiftc ...")
    if os.environ.get("ALCOVE_MODULAR_FIXTURE_TESTS") != "1":
        os.execvp(command[0], command)
    try:
        return compile_modular(command, Path.cwd().resolve())
    except (BaselineRequired, OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"[browser-fixture-compile] baseline fallback: {error}", file=sys.stderr)
        os.execvp(command[0], command)


if __name__ == "__main__":
    status = main()
    if status < 0:
        import signal
        signal.signal(-status, signal.SIG_DFL)
        os.kill(os.getpid(), -status)
    raise SystemExit(status)
