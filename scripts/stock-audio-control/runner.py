#!/usr/bin/env python3
"""Build only by default. GUI execution requires --run-on-disposable-mac."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import subprocess
import sys
import time
import urllib.request

BASE = Path(__file__).resolve().parent
INPUT_NAMES = ("StockAudioControl.swift", "runner.py", "run-stock-audio-control.sh",
               "suggested-workflow.yml", "README.md")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def reap(child, timeout):
    """Always reap the actual child; preserve its actual exit/signal status."""
    timed_out = False
    termination = "none"
    try:
        result = child.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        timed_out = True
        termination = "terminate"
        child.terminate()
        try:
            result = child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            termination = "kill"
            child.kill()
            result = child.wait(timeout=5)
    return {"pid": child.pid, "returncode": result, "timedOut": timed_out,
            "termination": termination, "reaped": child.poll() is not None}


def default_fixture():
    for parent in BASE.parents:
        candidate = parent / "scripts/EaselLiveMediaFixture.py"
        if candidate.is_file():
            return candidate
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--build-only", action="store_true", help="compile/sign only; default")
    modes.add_argument("--run-on-disposable-mac", action="store_true",
                       help="explicitly launch the stock GUI child on a disposable Mac")
    parser.add_argument("--fixture", type=Path, default=default_fixture(),
                        help="unmodified owned loopback fixture script")
    parser.add_argument("--output", type=Path,
                        help="new artifact directory under this control's directory")
    parser.add_argument("--sdk", type=Path,
                        help="explicit SDK for compilation; otherwise selected Xcode SDK")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("macOS with Xcode command line tools is required")
    fixture = args.fixture.resolve() if args.fixture else None
    if fixture is None or not fixture.is_file():
        parser.error("provide --fixture pointing to scripts/EaselLiveMediaFixture.py")
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
    output = (args.output or BASE / "artifacts" / stamp).resolve()
    if not output.is_relative_to(BASE) or output == BASE or output.exists():
        parser.error("--output must be a new subdirectory of this control's directory")
    output.mkdir(parents=True)
    receipt_path = output / "receipt.json"
    paths = [BASE / name for name in INPUT_NAMES] + [fixture]
    receipt = {
        "schema": 1, "startedUTC": stamp,
        "mode": "runOnDisposableMac" if args.run_on_disposable_mac else "buildOnly",
        "driver": "Direct source-built stock AppKit/WKWebView child owns NSApplication.run; actual child exit status reaped.",
        "architecture": platform.machine(), "os": platform.platform(),
        "python": sys.version, "guiLaunched": False,
        "inputs": {str(path): digest(path) for path in paths},
        "commands": [], "sourceCommit": None, "fixtureProcess": None,
        "appProcess": None, "observationsComplete": False,
        "playbackSemanticsVerdict": "notAssigned",
    }
    try:
        commit = subprocess.run(["git", "-C", str(BASE), "rev-parse", "HEAD"],
                                capture_output=True, text=True, timeout=10)
        if commit.returncode == 0:
            receipt["sourceCommit"] = commit.stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        pass

    def persist():
        receipt["inputsUnchanged"] = all(path.is_file() and digest(path) == receipt["inputs"][str(path)] for path in paths)
        receipt_path.write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n")

    def command(argv, name, timeout=90, required=True):
        path = output / (name + ".log")
        with path.open("wb") as log:
            child = subprocess.Popen(argv, stdout=log, stderr=subprocess.STDOUT)
            result = reap(child, timeout)
        receipt["commands"].append({"argv": argv, "log": path.name, **result})
        persist()
        if required and (result["returncode"] != 0 or result["timedOut"]):
            raise RuntimeError(f"{name} failed; see {path}")
        return path.read_text(errors="replace").strip()

    server = None
    server_log = None
    app_child = None
    status = 1
    try:
        selected_sdk = command(["xcrun", "--show-sdk-path"], "sdk-path", 15)
        sdk = str(args.sdk.resolve()) if args.sdk else selected_sdk
        receipt["selectedSDK"] = selected_sdk
        receipt["compileSDK"] = sdk
        receipt["swiftVersion"] = command(["xcrun", "swiftc", "--version"], "swift-version", 15)
        receipt["xcodeVersion"] = command(["xcodebuild", "-version"], "xcode-version", 15, required=False)
        app = output / "Stock Audio Control.app"
        binary = app / "Contents/MacOS/StockAudioControl"
        binary.parent.mkdir(parents=True)
        info = app / "Contents/Info.plist"
        info.write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "dev.owned-qa.stock-audio-control",
            "CFBundleExecutable": "StockAudioControl", "CFBundleName": "Stock Audio Control",
            "CFBundlePackageType": "APPL", "CFBundleVersion": "1",
            "CFBundleShortVersionString": "1", "LSMinimumSystemVersion": "14.0",
            "NSHighResolutionCapable": True, "NSPrincipalClass": "NSApplication",
        }, sort_keys=True))
        cache = (BASE / "artifacts/module-cache").resolve()
        cache.mkdir(exist_ok=True, parents=True)
        command(["xcrun", "swiftc", "-sdk", sdk, "-target", platform.machine() + "-apple-macosx14.0",
                 "-module-cache-path", str(cache), "-parse-as-library", "-swift-version", "6",
                 "-warnings-as-errors", "-framework", "AppKit", "-framework", "WebKit",
                 str(BASE / "StockAudioControl.swift"), "-o", str(binary)], "compile")
        command(["codesign", "--force", "--sign", "-", str(app)], "adhoc-sign", 15)
        command(["codesign", "--verify", "--strict", str(app)], "verify-signature", 15)
        receipt["binarySHA256"] = digest(binary)
        receipt["infoPlistSHA256"] = digest(info)
        receipt["buildComplete"] = True
        persist()
        if not args.run_on_disposable_mac:
            receipt["status"] = "buildOnlyComplete"
            status = 0
        else:
            port_file = output / "fixture.port"
            server_log = (output / "fixture.log").open("wb")
            server = subprocess.Popen([sys.executable, str(fixture), str(port_file)],
                                      stdout=server_log, stderr=subprocess.STDOUT)
            receipt["fixtureProcess"] = {"pid": server.pid, "argv": [sys.executable, str(fixture), str(port_file)]}
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                if server.poll() is not None:
                    raise RuntimeError("Owned loopback server exited before publishing a port")
                if port_file.is_file() and port_file.read_text().strip():
                    break
                time.sleep(0.02)
            port = int(port_file.read_text().strip())
            if not 1 <= port <= 65535:
                raise RuntimeError("Invalid owned loopback port")
            url = f"http://127.0.0.1:{port}/"
            # Disable proxies: only the locally spawned server supplies page/audio.
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            fetched = {}
            for route, filename in (("", "served-page.html"), ("tone.wav", "served-tone.wav")):
                with opener.open(url + route, timeout=5) as response:
                    if response.geturl() != url + route or response.status != 200:
                        raise RuntimeError("Owned fixture unexpectedly redirected or failed")
                    payload = response.read()
                    (output / filename).write_bytes(payload)
                    fetched[route or "/"] = {"sha256": hashlib.sha256(payload).hexdigest(),
                                               "bytes": len(payload), "contentType": response.headers.get("Content-Type")}
            receipt["servedInputs"] = fetched
            receipt["fixtureURL"] = url
            log_path = output / "observations.jsonl"
            environment = {**os.environ, "STOCK_AUDIO_CONTROL_URL": url}
            with log_path.open("wb") as log:
                child = subprocess.Popen([str(binary)], env=environment, stdout=log, stderr=subprocess.STDOUT)
                app_child = child
                receipt["guiLaunched"] = True
                receipt["appProcess"] = {"pid": child.pid, "argv": [str(binary)]}
                persist()
                receipt["appProcess"].update(reap(child, 180))
            # Preserve the complete raw output, including any WebKit/AppKit diagnostics.
            records = []
            non_json_lines = 0
            for line in log_path.read_text(errors="replace").splitlines():
                try:
                    record = json.loads(line)
                    if isinstance(record, dict) and "kind" in record:
                        records.append(record)
                    else:
                        non_json_lines += 1
                except json.JSONDecodeError:
                    non_json_lines += 1
            summaries = [record for record in records if record.get("kind") == "summary"]
            summary = summaries[-1] if len(summaries) == 1 else None
            receipt["summary"] = summary
            receipt["nonJSONDiagnosticLines"] = non_json_lines
            receipt["recordCount"] = len(records)
            receipt["observationsSHA256"] = digest(log_path)
            receipt["observationsComplete"] = bool(
                receipt["appProcess"]["returncode"] == 0 and not receipt["appProcess"]["timedOut"]
                and summary and summary.get("completedCases") == 4
                and summary.get("setupFailures") == 0 and summary.get("observationFailures") == 0
                and len([record for record in records if record.get("kind") == "caseComplete"]) == 4)
            receipt["status"] = "observationsComplete" if receipt["observationsComplete"] else "setupOrObservationFailure"
            status = 0 if receipt["observationsComplete"] else 1
    except Exception as error:
        receipt["status"] = "driverSetupFailure"
        receipt["error"] = str(error)
        print(str(error), file=sys.stderr)
        status = 1
    finally:
        if app_child is not None and not receipt["appProcess"].get("reaped"):
            if app_child.poll() is None:
                app_child.terminate()
            receipt["appProcess"].update(reap(app_child, 5))
        if server is not None:
            already_exited = server.poll() is not None
            if not already_exited:
                server.terminate()
            result = reap(server, 5)
            receipt["fixtureProcess"].update(result)
            receipt["fixtureProcess"]["shutdownRequestedByDriver"] = not already_exited
            if server_log is not None:
                server_log.close()
        persist()
        if not receipt["inputsUnchanged"]:
            receipt["status"] = "inputMutationFailure"
            status = 1
            persist()
        print(json.dumps({"receipt": str(receipt_path), "status": receipt["status"],
                          "guiLaunched": receipt["guiLaunched"], "exit": status}, sort_keys=True))
    return status


if __name__ == "__main__":
    sys.exit(main())
