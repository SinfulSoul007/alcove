"""Interpret owned held-step artifacts without treating a DOM read as paint."""
import hashlib
import json
import math
import struct


CASES = (("pinned", 260, 0), ("width", 130, 0), ("height", 130, 16),
         ("height-reverse", 130, 0), ("width-reverse", 260, 0))
MODES = ("stationary", "coupled")
FULL = [[8, 8], [984, 634]]


def require(test, reason):
    if not test:
        raise ValueError(reason)


def exact_pose(pose, mode, left, top):
    aperture = [[8 + left, 8], [984 - left, 634 - top]]
    host = aperture if mode == "coupled" else FULL
    child = [[-left if mode == "coupled" else 0, 0], FULL[1]]
    covers = [[[8, 8], [left, 634]], [[8 + left, 642 - top], [984 - left, top]],
              [[4 + left, 308], [4, 18]], [[910, 642 - top], [28, 4]]]
    return (pose["webGlobal"] == FULL and pose["webBounds"] == [[0, 0], FULL[1]]
            and pose["webLocal"] == child and pose["webVisible"] == host and pose["hostFrame"] == host
            and pose["publicViewport"] == aperture
            and pose["hostGlobal"] == pose["hostVisible"] == host and pose["hostBounds"] == [[0, 0], host[1]]
            and pose["clip"] is True and pose["autoresizingMask"] == 0
            and pose["insets"] == [top, left, 0, 0] and pose["coverRects"] == covers)


def anchor(index, left, top, client):
    x = 8 + left + (12 if index % 2 == 0 else client[0] - 26)
    y = 8 + top + (12 if index < 2 else client[1] - 26)
    return x, y, x + 13, y + 13


def box_matches(box, expected):
    return box[4] >= 100 and all(abs(a - b) <= 2 for a, b in zip(box[:4], expected, strict=True))


def generation(left, top):
    return 984 - left >= 800, 634 - top <= 626


def observe(pixels, left, top, client, previous=None):
    if abs(pixels.get("left", -1000) - (8 + left)) > 2 or abs(pixels.get("top", -1000) - (8 + top)) > 2:
        return "target-ruler-pending"
    if type(pixels.get("wide")) is not bool or type(pixels.get("short")) is not bool:
        return "unreadable-viewport-witness"
    rendered = pixels["wide"], pixels["short"]
    if rendered != generation(left, top):
        return ("old-viewport-paint" if previous and rendered == generation(*previous[:2])
                else "unexpected-viewport-witness")
    boxes = pixels["anchors"]
    expected = [anchor(index, left, top, client) for index in range(4)]
    if all(box_matches(box, target) for box, target in zip(boxes, expected, strict=True)):
        return "aligned"
    if previous and previous[2] is not None:
        for index, box in enumerate(boxes):
            if not box_matches(box, expected[index]) and box_matches(box, anchor(index, *previous)):
                return "current-witness-stale-anchors"
    return "missing-or-unexpected-anchor"


def clock_offset(clocks):
    require(len(clocks) == 2 and all(len(c) == 3 and all(math.isfinite(x) for x in c)
                                    and 0 < c[0] <= c[2] and c[1] >= 0 and c[2] - c[0] <= .15 for c in clocks),
            "Unusable native/DOM clock bracket")
    # Both performance.now reads belong to the same document. Retain margins
    # for a millisecond-quantized browser clock on both sides of the interval.
    earlier = max(c[0] - c[1] / 1000 for c in clocks) - .002
    later = min(c[2] - c[1] / 1000 for c in clocks) + .002
    require(earlier <= later, "Native and DOM clock brackets do not intersect")
    return earlier, later


def natural_covered(natural):
    unknown = ("unreadable-viewport-witness", "unexpected-viewport-witness")
    return (any(row["sinceCompletedMs"] <= 50 and row["state"] not in unknown + ("target-ruler-pending",)
                for row in natural) and not any(row["state"] in unknown for row in natural))


def inspect(capture, mode, pid, native_exit):
    report_path = capture / "held.json"
    require(report_path.is_file() and 0 < report_path.stat().st_size <= 1_000_000, "Held report is absent or oversized")
    report = json.loads(report_path.read_bytes())
    require(native_exit == 0 and report["mode"] == mode and report["ownedProcessID"] == pid
            and type(report["ownedWindowID"]) is int and report["ownedWindowID"] > 0
            and report["scope"] == "controlled AppKit isolation" and report["contentScope"] == "currentProcess"
            and report["permissionsRequested"] is False and report["animationQualified"] is False,
            "Wrong launched diagnostic or capture owner")
    frames = report["frames"]
    document = report.get("document") or {}
    require(len(frames) <= 96 and len(document.get("rows", [])) <= 900, "Held evidence exceeded measured bounds")
    images, last = {}, 0
    for index, row in enumerate(frames):
        name = f"held-{index:03d}.png"
        require(row["file"] == name and last < row["pts"] <= row["callback"] < math.inf, "Invalid frame identity or clock")
        last = row["pts"]
        png = capture / name
        require(png.is_file() and png.stat().st_size <= 4_000_000, "Missing or oversized PNG")
        data = png.read_bytes()
        require(data.startswith(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR")
                and struct.unpack(">II", data[16:24]) == (1000, 650)
                and hashlib.sha256(data).hexdigest() == row["sha256"], "PNG does not match its recorded frame")
        boxes = row["pixels"]["anchors"]
        require(len(boxes) == 4 and all(len(box) == 5 for box in boxes), "Expected four document pixel witnesses")
        images[name] = row["sha256"]
    require(set(images) == {p.name for p in capture.glob("*.png")}, "Unexpected PNG inventory")
    gaps = []
    if (report["ownershipValid"] is not True or report["screenRecordingStateUnchanged"] is not True
            or report["sameDocumentAndDraft"] is not True or report["invalidComplete"] != 0 or report["streamErrors"]
            or document.get("dropped") != 0 or report["backingScale"] <= 0 or report.get("nativeError")
            or report["captureWindowRect"][1] != report["windowRect"][1] or report["windowRect"][1] != [1000, 650]):
        gaps.append("ownership, exact capture geometry, permissions, identity or collection")
    steps = report["steps"]
    if len(steps) != len(CASES):
        gaps.append("incomplete held sequence")
    setter_log = report["setters"]
    size = [event for event in setter_log if event["operation"] == "size"]
    if (report["droppedSetters"] != 0 or len(size) != 1 or size[0]["before"][1] != [0, 0]
            or size[0]["requested"][1] != FULL[1] or size[0]["after"][1] != FULL[1]
            or not 0 < size[0]["start"] <= size[0]["end"] < report["markerLoadRequested"]):
        gaps.append("fixed frame from before marker load")
    if not document or not steps:
        return {"complete": False, "gaps": gaps + ["missing document or held states"], "reportedPNGsha256": images}
    lower, upper = clock_offset((report["installClock"], report["collectClock"]))
    rows = document["rows"]
    later_writes = [event for event in setter_log if event["start"] >= report["markerLoadRequested"]]
    expected_writes = 2 if mode == "coupled" else 0
    if len(later_writes) != expected_writes or any(event["operation"] != "origin" for event in later_writes):
        gaps.append("unexpected live native size or origin changes")
    results = []
    previous_end = 0
    for step, (name, left, top) in zip(steps, CASES):
        require(step["viewport"] == {"name": name, "left": left, "top": top}, "Unexpected held target")
        first, second = step["pulses"]
        start, end, complete = step["started"], step["ended"], step["completed"]
        require(previous_end <= start <= complete < first < second < end, "Held chronology differs")
        previous_end = end
        prior = CASES[max(0, len(results) - 1)][1:]
        prior_state = (*prior, results[-1].get("client")) if results else None
        pose_matches = (exact_pose(step["before"], mode, *prior)
                        and exact_pose(step["after"], mode, left, top) and step["after"] == step["stable"])
        if complete + .549 > first or not pose_matches:
            gaps.append(name + " native pose or hold")
        requested = step.get("insetWrite")
        if (name == "pinned" and requested is not None
                or name != "pinned" and (not requested or len(requested) != 2
                                         or not start <= requested[0] <= requested[1] <= complete)):
            gaps.append(name + " inset write evidence")
        in_step = [event for event in later_writes if start <= event["start"] <= complete]
        count = int(mode == "coupled" and prior[0] != left)
        if len(in_step) != count or any(event["before"] != step["before"]["webLocal"]
                                       or event["requested"] != step["after"]["webLocal"]
                                       or event["after"] != step["after"]["webLocal"] or event["end"] > complete
                                       for event in in_step):
            gaps.append(name + " local origin write evidence")
        during = [row for row in rows if complete <= lower + row["started"] / 1000
                  and upper + row["finished"] / 1000 < end]
        identity = all(row["token"] == report["token"] and row["draft"] == "Actual unsaved draft"
                       and row["scroll"] == [0, 0] and row["visual"][2:] == [0, 0, 1] for row in during)
        calibrated = [row for row in during if row["inner"] == [984 - left, 634 - top]
                      and all(0 <= a - b <= 30 for a, b in zip(row["inner"], row["client"], strict=True))]
        if not calibrated or not identity:
            gaps.append(name + " DOM geometry or identity")
            results.append({"step": name, "naturalFrames": [], "settled": []})
            continue
        client = calibrated[-1]["client"]
        natural = []
        for row in frames:
            if complete < row["pts"] < first:
                state = observe(row["pixels"], left, top, client, prior_state)
                prior_dom = [r for r in during if upper + r["finished"] / 1000 < row["pts"]]
                natural.append({"file": row["file"], "pts": row["pts"], "sinceCompletedMs": (row["pts"] - complete) * 1000,
                                "state": state,
                                "lastEarlierDOM": prior_dom[-1] if prior_dom else None})
        settled = []
        for pulse, (past, until) in enumerate(((first, second), (second, end))):
            alive = [row for row in frames if past <= row["pts"] < until and row["pixels"].get("pulse") == pulse]
            color_pass = all(observe(row["pixels"], left, top, client) == "aligned" for row in alive)
            clients_before = [[r["client"] for r in calibrated if upper + r["finished"] / 1000 < row["pts"]]
                              for row in alive]
            if not alive or not color_pass or not all(values and values[-1] == client for values in clients_before):
                gaps.append(name + f" settled witness {pulse}")
            settled.extend(row["file"] for row in alive)
        if name != "pinned" and not natural_covered(natural):
            gaps.append(name + " temporal frame population")
        results.append({"step": name, "naturalFrames": natural, "settled": settled, "client": client})
    return {"complete": not gaps, "gaps": gaps, "steps": results, "reportedPNGsha256": images}


def compare(results):
    if set(results) != set(MODES) or not all(case["complete"] for case in results.values()):
        return "incomplete"
    stationary, coupled = (results[mode]["steps"] for mode in MODES)
    if [(step["step"], step["client"]) for step in stationary] != [(step["step"], step["client"]) for step in coupled]:
        return "incomplete"
    lag = ("old-viewport-paint", "current-witness-stale-anchors")
    states = {mode: {row["state"] for step in results[mode]["steps"] if step["step"] != "pinned" for row in step["naturalFrames"]}
              for mode in MODES}
    if states["stationary"].intersection(lag):
        return "stationary-lag-observed"
    if states["coupled"].intersection(lag):
        return "coupled-lag-observed"
    if any("missing-or-unexpected-anchor" in state for state in states.values()):
        return "unresolved-anchor-mismatch-observed"
    return "no-lag-in-sampled-held-frames"
