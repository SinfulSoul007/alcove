#!/usr/bin/env python3
"""Inventory the installed compiler for a persistent source-only engine build."""

import argparse
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess

GIB = 1 << 30
XCODE_VERSION = "Xcode 26.5\nBuild version 17F42"
XCODE_PROFILES = {
    XCODE_VERSION: ("26.5", 0),
    "Xcode 27.2\nBuild version 27B52": ("27.2", 6),
    "Xcode 27.3\nBuild version 27C47": ("27.3", 6),
}
XCODE_CHOICES = ", ".join(key.replace("\nBuild version ", " (") + ")" for key in XCODE_PROFILES)
DEFAULT_DEVELOPER_DIR = Path("/Applications/Xcode_26.5.app/Contents/Developer")
SYSTEM_ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"}


def observe(*argv, developer=None):
    env = dict(SYSTEM_ENV)
    if developer is not None:
        env["DEVELOPER_DIR"] = str(developer)
    try:
        result = subprocess.run(argv, env=env, capture_output=True, timeout=15, check=False)
        return {
            "exit": result.returncode,
            "stdout": result.stdout.decode(errors="replace").strip()[-2048:],
            "stderr": result.stderr.decode(errors="replace").strip()[-2048:],
        }
    except (OSError, subprocess.TimeoutExpired) as error:
        return {"exit": None, "stdout": "", "stderr": str(error)}


def positive_integer(probe):
    text = probe["stdout"]
    return int(text) if probe["exit"] == 0 and text.isdecimal() and int(text) > 0 else None


def macos_26_at_least(version, minimum_minor):
    match = re.fullmatch(r"26(?:\.(\d+)(?:\.\d+)*)?", version)
    return match is not None and int(match[1] or "0") >= minimum_minor


def inspect(workspace, developer, minimum_free=64 * GIB):
    workspace = workspace.resolve(strict=True)
    if not workspace.is_dir():
        raise ValueError("The build workspace must be an existing directory")
    developer = developer.resolve()
    app = developer.parent.parent
    info = app / "Contents/Info.plist"
    try:
        bundle_id = plistlib.loads(info.read_bytes()).get("CFBundleIdentifier") if info.is_file() else None
    except (OSError, ValueError, plistlib.InvalidFileException):
        bundle_id = None
    full_xcode = (
        developer.name == "Developer" and developer.parent.name == "Contents" and app.suffix == ".app"
        and bundle_id == "com.apple.dt.Xcode" and (developer / "usr/bin/xcodebuild").is_file()
        and (developer / "Platforms/MacOSX.platform/Developer/SDKs").is_dir()
    )
    report = {
        "scope": "Read-only compiler readiness inventory",
        "system": platform.system(),
        "architecture": platform.machine(),
        "macOS": observe("/usr/bin/sw_vers", "-productVersion"),
        "workspace": str(workspace),
        "persistentWorkspaceDevice": workspace.stat().st_dev,
        "freeBytes": shutil.disk_usage(workspace).free,
        "logicalCPUs": positive_integer(observe("/usr/sbin/sysctl", "-n", "hw.ncpu")),
        "memoryBytes": positive_integer(observe("/usr/sbin/sysctl", "-n", "hw.memsize")),
        "activeDeveloperDirectory": observe("/usr/bin/xcode-select", "-p"),
        "activeSDK": observe("/usr/bin/xcrun", "--no-cache", "--sdk", "macosx", "--show-sdk-version"),
        "activeMetal": observe("/usr/bin/xcrun", "--no-cache", "--sdk", "macosx", "--find", "metal"),
        "requestedDeveloperDirectory": str(developer),
        "fullXcodeBundlePresent": bool(full_xcode),
        "metalCompileVerified": False,
        "engineSourceBuildStarted": False,
        "nativeExecution": False,
    }
    reasons = []
    operating_system = report["macOS"]
    if (report["system"] != "Darwin" or report["architecture"] != "arm64" or operating_system["exit"] != 0
            or not macos_26_at_least(operating_system["stdout"], 0)):
        reasons.append("Use an Apple silicon Mac running macOS 26, matching the reviewed compiler lane.")
    if report["freeBytes"] < minimum_free:
        reasons.append("The proposed build volume is below the required free-space budget.")
    if not full_xcode:
        reasons.append(f"Select a full Apple Xcode with its Metal Toolchain. Supported builds: {XCODE_CHOICES}.")
    else:
        report["selectedXcode"] = observe("/usr/bin/xcodebuild", "-version", developer=developer)
        for name, argument in (("selectedSDK", "--show-sdk-version"), ("selectedSDKPath", "--show-sdk-path")):
            report[name] = observe("/usr/bin/xcrun", "--no-cache", "--sdk", "macosx", argument, developer=developer)
        sdk_path = Path(report["selectedSDKPath"]["stdout"])
        sdk_base = developer / "Platforms/MacOSX.platform/Developer/SDKs"
        profile = XCODE_PROFILES.get(report["selectedXcode"]["stdout"])
        if report["selectedXcode"]["exit"] != 0 or profile is None:
            reasons.append(f"Require an exact Xcode build from: {XCODE_CHOICES}.")
        else:
            sdk_version, minimum_minor = profile
            if minimum_minor and not macos_26_at_least(operating_system["stdout"], minimum_minor):
                reasons.append(f"The selected Xcode requires macOS 26.{minimum_minor} or later on this lane.")
            if (report["selectedSDK"]["exit"] != 0 or report["selectedSDK"]["stdout"] != sdk_version
                    or report["selectedSDKPath"]["exit"] != 0 or not sdk_path.is_absolute() or not sdk_path.is_dir()
                    or not sdk_base.resolve().is_relative_to(developer)
                    or not sdk_path.resolve().is_relative_to(sdk_base.resolve())):
                reasons.append(f"The selected Xcode does not resolve its own macOS SDK {sdk_version}.")
            else:
                try:
                    settings = json.loads((sdk_path / "SDKSettings.json").read_bytes())
                    canonical = settings.get("CanonicalName") if isinstance(settings, dict) else None
                except (OSError, ValueError):
                    canonical = None
                report["selectedSDKCanonicalName"] = canonical
                if canonical != "macosx" + sdk_version:
                    reasons.append(f"The selected SDK settings do not identify macOS SDK {sdk_version}.")
        for tool in ("metal", "metallib"):
            result = observe("/usr/bin/xcrun", "--no-cache", "--sdk", "macosx", "--find", tool, developer=developer)
            report[tool] = result
            path = Path(result["stdout"])
            if result["exit"] != 0 or not path.is_absolute() or not path.is_file() or not os.access(path, os.X_OK):
                reasons.append(f"The selected full Xcode cannot resolve executable {tool}.")
    cpus, memory = report["logicalCPUs"], report["memoryBytes"]
    report["estimatedWrapperLocalJobs"] = max(2, min(cpus, (memory // GIB) * 10 // 25)) if cpus and memory else None
    report["reasons"] = reasons
    report["status"] = "blocked" if reasons else "ready-for-owned-metal-compile-and-link"
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workspace", type=Path, default=Path.cwd())
    parser.add_argument("--developer-dir", type=Path, default=DEFAULT_DEVELOPER_DIR)
    args = parser.parse_args()
    try:
        report = inspect(args.workspace, args.developer_dir)
    except (OSError, ValueError) as error:
        parser.exit(78, f"{error}\n")
    print(json.dumps(report, indent=2, sort_keys=True))
    return 78 if report["reasons"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
