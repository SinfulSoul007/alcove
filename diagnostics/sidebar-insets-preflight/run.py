#!/usr/bin/env python3
"""Compile the stable inset preflight, and run only in qualified CI."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import shutil
import struct
import subprocess
import sys


DIRECTORY = Path(__file__).resolve().parent
GUARD = Path("diagnostics/sidebar-display-clock/CaptureRuntime.swift")
STYLES = ("flat", "pattern")
VIEWPORTS = ("expanded", "middle", "pinned")
MODES = ("frame", "inset")
PAIRS = {f"{style}-{viewport}" for style in STYLES for viewport in VIEWPORTS}
NAMES = {f"{name}-{mode}" for name in PAIRS for mode in MODES}
RESETS = {f"{style}-zero-reset" for style in STYLES}


def run_text(*command, cwd=None):
    return subprocess.check_output(command, cwd=cwd, text=True, timeout=20).strip()


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def got_expected_platform(environment, sdk, xcode):
    return (
        environment.get("GITHUB_ACTIONS") == "true"
        and environment.get("RUNNER_ENVIRONMENT") == "github-hosted"
        and environment.get("RUNNER_OS") == "macOS"
        and platform.system() == "Darwin"
        and platform.machine() == "arm64"
        and platform.mac_ver()[0].split(".")[0] == "26"
        and sdk == "26.5"
        and xcode.startswith("Xcode 26.5\n")
    )


def read_summary(capture):
    path = capture / "summary.json"
    if not path.is_file():
        return {}
    try:
        summary = json.loads(path.read_text())
    except (OSError, ValueError):
        return {}
    return summary if isinstance(summary, dict) else {}


def finite_number(value):
    return type(value) in (int, float) and math.isfinite(value) and value >= 0


def named_rows(summary, key, expected):
    rows = summary.get(key)
    if not isinstance(rows, list) or len(rows) != len(expected) or not all(isinstance(row, dict) for row in rows):
        raise ValueError(f"Invalid {key} rows")
    indexed = {row.get("name"): row for row in rows}
    if set(indexed) != expected:
        raise ValueError(f"Unexpected {key} case names")
    return indexed


def all_checks(row, names):
    if any(type(row.get(name)) is not bool for name in names):
        raise ValueError("A check must have a boolean result")
    return all(row[name] for name in names)


def validate(summary, capture, child_pid, native_exit):
    if summary.get("ownedProcessID") != child_pid or type(summary.get("ownedWindowID")) is not int:
        return "invalid"
    if not (summary["ownedWindowID"] > 0 and finite_number(summary.get("backingScale"))
            and summary["backingScale"] > 0 and summary.get("contentScope") == "currentProcess"
            and summary.get("permissionsRequested") is False and summary.get("screenRecordingStateUnchanged") is True
            and summary.get("animationQualified") is False):
        return "invalid"
    rows = named_rows(summary, "observations", NAMES)
    pairs = named_rows(summary, "pairs", PAIRS)
    resets = named_rows(summary, "resets", RESETS)
    if set(path.stem for path in capture.glob("*.png")) != NAMES | RESETS:
        return "invalid"
    for name, row in (rows | resets).items():
        png = capture / f"{name}.png"
        report = capture / f"{name}.json"
        if (row.get("screenshot") != png.name or row.get("screenshotSHA256") != sha(png)
                or not report.is_file()
                or json.loads(report.read_text()) != row):
            return "invalid"
    row_passes = {}
    tokens = set()
    for name, row in rows.items():
        if not finite_number(row.get("captureMilliseconds")) or not isinstance(row.get("input"), dict):
            return "invalid"
        state = row["input"].get("finalState")
        if not isinstance(state, dict) or not isinstance(state.get("token"), str) or not state["token"]:
            return "invalid"
        tokens.add(state["token"])
        row_passes[name] = all_checks(row, ("boundsShape", "stateStable", "geometryCalibrated", "pixelsAligned", "sameDocument"))
        if not all_checks(row["input"], ("webHit", "routedButton", "routedKeyboard", "routedScrollbar", "coverIntercepted")):
            row_passes[name] = False
    if len(tokens) != 1:
        return "invalid"
    checks = ("controlPassed", "candidatePassed", "layoutEquivalent", "pixelsEquivalent")
    pair_passes = []
    for name, pair in pairs.items():
        pair_passes.append(all_checks(pair, checks))
        if pair["controlPassed"] != row_passes[f"{name}-frame"] or pair["candidatePassed"] != row_passes[f"{name}-inset"]:
            return "invalid"
    reset_checks = ("nativeFrameUnchanged", "insetsCleared", "geometryCalibrated", "pixelsAligned", "sameDocument")
    reset_passes = [all_checks(reset, reset_checks) for reset in resets.values()]
    equivalent = all(pair_passes) and all(reset_passes)
    if summary.get("stableViewportEquivalent") is not equivalent or native_exit != (0 if equivalent else 1):
        return "invalid"
    if equivalent:
        return "equivalent"
    if any(not pair["controlPassed"] for pair in pairs.values()):
        return "control-red"
    return "inset-red"


def fingerprint_native_inputs(paths, checkout, commit):
    committed = {}
    for name, path in paths.items():
        try:
            relative = path.resolve().relative_to(checkout)
        except ValueError:
            return False
        data = subprocess.check_output(["git", "show", f"{commit}:{relative}"], cwd=checkout, timeout=20)
        committed[name] = hashlib.sha256(data).hexdigest()
    return all(committed[name] == sha(path) for name, path in paths.items())


def run_child(binary, capture, log_file, mode=None):
    env = {**os.environ, "ALCOVE_INSETS_PREFLIGHT_OUTPUT": str(capture)}
    if mode is not None:
        env["ALCOVE_INSETS_HELD_MODE"] = mode
    timed_out = False
    with log_file.open("wb") as log:
        child = subprocess.Popen([str(binary)], stdout=log, stderr=subprocess.STDOUT, env=env, start_new_session=True)
        try:
            code = child.wait(timeout=75)
        except subprocess.TimeoutExpired:
            timed_out = True
            child.terminate()
            try:
                code = child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                child.kill()
                code = child.wait(timeout=5)
    return child.pid, code, timed_out


def run_held(binary, output, receipt):
    import held

    captures = output / "capture"
    captures.mkdir()
    results, children = {}, {}
    for mode in held.MODES:
        capture = captures / mode
        capture.mkdir()
        log = output / f"{mode}.log"
        pid, code, timed_out = run_child(binary, capture, log, mode)
        print(log.read_text(errors="replace"), end="")
        children[mode] = {"pid": pid, "nativeExit": code, "timedOut": timed_out, "reaped": True}
        try:
            results[mode] = held.inspect(capture, mode, pid, code)
        except (OSError, ValueError, TypeError, KeyError, IndexError, struct.error) as error:
            results[mode] = {"complete": False, "gaps": [str(error)]}
        if timed_out:
            results[mode]["complete"] = False
    comparison = held.compare(results)
    receipt.update(nativeExecuted=True, children=children, heldCases=results, heldComparison=comparison)
    return comparison


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compile-only", action="store_true")
    parser.add_argument("--held-steps", action="store_true")
    parser.add_argument("--checkout", type=Path, default=DIRECTORY.parents[1])
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    checkout = args.checkout.resolve()
    output = args.output.resolve()

    sdk_name = "macosx26.5" if args.compile_only else "macosx"
    sdk_version = run_text("xcrun", "--sdk", sdk_name, "--show-sdk-version")
    sdk = run_text("xcrun", "--sdk", sdk_name, "--show-sdk-path")
    if sdk_version != "26.5":
        raise SystemExit("The selected SDK must be 26.5.")
    xcode = None
    if not args.compile_only:
        xcode = run_text("xcodebuild", "-version")
        if not got_expected_platform(os.environ, sdk_version, xcode):
            raise SystemExit("Refusing native execution outside the qualified disposable worker.")

    commit = run_text("git", "rev-parse", "HEAD", cwd=checkout)
    paths = {"run.py": DIRECTORY / "run.py", "Probe.swift": DIRECTORY / "Probe.swift",
             "page.html": DIRECTORY / "page.html", "CaptureRuntime.swift": checkout / GUARD,
             "ci.yml": checkout / ".github/workflows/ci.yml"}
    if args.held_steps:
        paths.update({name: DIRECTORY / name for name in ("HeldSteps.swift", "held.py")})
    hashes = {name: sha(path) for name, path in paths.items()}
    if not args.compile_only and not fingerprint_native_inputs(paths, checkout, commit):
        raise SystemExit("Refusing native execution because the runner inputs differ from Git.")
    output.mkdir(parents=True, exist_ok=False)
    evidence = output / "sources"
    evidence.mkdir()
    for name, path in paths.items():
        shutil.copyfile(path, evidence / name)

    app = output / "Alcove Inset Preflight.app"
    binary = app / "Contents/MacOS/InsetPreflight"
    binary.parent.mkdir(parents=True)
    info = app / "Contents/Info.plist"
    info.write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "dev.alcove.qa.inset-preflight", "CFBundleExecutable": binary.name,
        "CFBundleName": "Alcove Inset Preflight", "CFBundlePackageType": "APPL", "CFBundleVersion": "1",
        "NSHighResolutionCapable": True, "NSPrincipalClass": "NSApplication", "LSMinimumSystemVersion": "26.0",
    }))
    compile_command = [
        "xcrun", "swiftc", "-parse-as-library", "-O", "-warnings-as-errors", "-sdk", sdk,
        "-target", "arm64-apple-macosx26.0", "-module-cache-path", str(output / "cache"),
        str(evidence / "Probe.swift"), str(evidence / "CaptureRuntime.swift"), "-o", str(binary)
    ]
    if args.held_steps:
        compile_command[-2:-2] = ["-D", "ALCOVE_INSET_HELD_STEPS", str(evidence / "HeldSteps.swift")]
    with (output / "compile.log").open("wb") as log:
        built = subprocess.run(compile_command, stdout=log, stderr=subprocess.STDOUT, timeout=180)
    receipt = {
        "source": commit, "inputsSHA256": hashes, "sdk": sdk, "sdkVersion": sdk_version, "xcode": xcode,
        "compileCommand": compile_command, "compilerExit": built.returncode, "compileOnly": args.compile_only,
        "nativeExecuted": False, "animationQualified": False, "verdict": "invalid", "heldSteps": args.held_steps,
        "runtime": {"system": platform.system(), "machine": platform.machine(), "os": platform.mac_ver()[0]},
    }
    result = built.returncode
    try:
        if result != 0:
            print((output / "compile.log").read_text(), end="")
            return result
        binary_hash, info_hash = sha(binary), sha(info)
        receipt.update(binarySHA256=binary_hash, infoSHA256=info_hash)
        if args.compile_only:
            receipt["verdict"] = "compile-only"
            return 0

        shutil.copyfile(evidence / "page.html", output / "page.html")
        if args.held_steps:
            comparison = run_held(binary, output, receipt)
            inputs_match = {name: sha(path) for name, path in paths.items()} == hashes
            copies_match = {name: sha(evidence / name) for name in paths} == hashes
            build_match = sha(binary) == binary_hash and sha(info) == info_hash and sha(output / "page.html") == hashes["page.html"]
            receipt.update(inputsUnchanged=inputs_match, copiedInputsUnchanged=copies_match, buildUnchanged=build_match)
            if inputs_match and copies_match and build_match:
                receipt["verdict"] = "incomplete" if comparison == "incomplete" else "classified"
            return 0 if receipt["verdict"] == "classified" else 2
        capture = output / "capture"
        capture.mkdir()
        pid, code, timed_out = run_child(binary, capture, output / "native.log")
        print((output / "native.log").read_text(errors="replace"), end="")
        before_after = {name: sha(path) for name, path in paths.items()} == hashes
        copies_match = {name: sha(evidence / name) for name in paths} == hashes
        build_match = sha(binary) == binary_hash and sha(info) == info_hash and sha(output / "page.html") == hashes["page.html"]
        receipt.update(nativeExecuted=True, nativePID=pid, nativeExit=code, nativeReaped=True, timedOut=timed_out,
                       inputsUnchanged=before_after, copiedInputsUnchanged=copies_match, buildUnchanged=build_match,
                       imageSHA256={png.name: sha(png) for png in sorted(capture.glob("*.png"))})
        if not timed_out and before_after and copies_match and build_match:
            try:
                receipt["verdict"] = validate(read_summary(capture), capture, pid, code)
            except (OSError, ValueError, TypeError):
                receipt["verdict"] = "invalid"
        return {"equivalent": 0, "control-red": 1, "inset-red": 1, "invalid": 2}[receipt["verdict"]]
    finally:
        (output / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")
        keys = ("source", "compilerExit", "verdict", "animationQualified", "heldComparison")
        print(json.dumps({key: receipt[key] for key in keys if key in receipt}))


if __name__ == "__main__":
    sys.exit(main())
