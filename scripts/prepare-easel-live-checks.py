#!/usr/bin/env python3
"""Compile the real focused fixtures once; each still runs in its own process.

Only the @main attribute is removed from each copied fixture. Its original main,
assertions and exit status remain unchanged. This avoids recompiling the entire
browser separately for every capture/storage/export regression.
"""
from pathlib import Path
import hashlib
import json
import re
import sys

destination = Path(sys.argv[1])
destination.mkdir(parents=True, exist_ok=True)
cases, receipt = [], {}
for name in sys.argv[2:]:
    if not re.fullmatch(r"[A-Za-z][A-Za-z0-9]*Checks", name):
        raise SystemExit("Invalid fixture name")
    source = Path("scripts") / (name + ".swift")
    data = source.read_bytes()
    text = data.decode()
    if len(re.findall(r"@main\s+struct\s+" + name + r"\b", text)) != 1:
        raise SystemExit("Expected exactly one fixture entry point: " + name)
    signature = re.search(r"static func main\(\)\s*([^\{]*)\{", text)
    if not signature:
        raise SystemExit("Unsupported fixture entry point: " + name)
    modifiers = signature.group(1).split()
    if any(word not in {"async", "throws"} for word in modifiers):
        raise SystemExit("Unsupported main signature: " + name)
    call = ("try " if "throws" in modifiers else "") + ("await " if "async" in modifiers else "")
    cases.append('        case "' + name + '": ' + call + name + '.main()')
    (destination / source.name).write_text(re.sub(r"@main(?=\s+struct\s+" + name + r"\b)", "", text, count=1))
    receipt[str(source)] = hashlib.sha256(data).hexdigest()

(destination / "RunFocusedEaselChecks.swift").write_text("""import AppKit
@main struct RunFocusedEaselChecks {
    @MainActor static func main() {
        let application = NSApplication.shared
        setbuf(stdout, nil)
        Task { @MainActor in
            do { try await runSelectedFixture(); exit(0) }
            catch { print("FAIL: Focused Easel fixture:", error); exit(1) }
        }
        application.run()
        print("FAIL: Native event loop ended before the focused fixture completed")
        exit(1)
    }
    @MainActor static func runSelectedFixture() async throws {
        switch CommandLine.arguments.dropFirst().first {
""" + "\n".join(cases) + """
        default: fatalError("Select a focused Easel fixture")
        }
    }
}
""")
(destination / "original-fixture-sha256.json").write_text(json.dumps(receipt, indent=2) + "\n")
