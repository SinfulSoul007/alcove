"""Check the persistent viewport experiment without changing the legacy verdict."""

import hashlib
import json
import math
from pathlib import Path
import re
import struct

from sidebar_motion_telemetry import finite, ordered_times, require


PHASES = ("pinned-start", "hiding", "showing")
INPUT_PHASES = ("pinned", "expanded", "repinned")
DRAFT = "Actual unsaved draft"
PIXEL_TOLERANCE = 2
NATIVE_TOLERANCE = 0.01


def read_sidecar(path, size):
    require(path.is_file() and not path.is_symlink() and path.stat().st_size <= size,
            f"missing, linked or oversized {path.name}")
    data = path.read_bytes()
    value = json.loads(data)
    require(isinstance(value, dict), f"invalid {path.name}")
    return value, hashlib.sha256(data).hexdigest()


def rect(value):
    if isinstance(value, list) and len(value) == 2 and all(isinstance(part, list) and len(part) == 2 for part in value):
        value = value[0] + value[1]
    require(isinstance(value, list) and len(value) == 4 and all(map(finite, value)), "invalid native rectangle")
    require(value[2] > 0 and value[3] > 0, "empty native rectangle")
    return value


def close(a, b, tolerance=NATIVE_TOLERANCE):
    return len(a) == len(b) and all(abs(i - j) <= tolerance for i, j in zip(a, b))


def float32(value):
    return struct.unpack("f", struct.pack("f", value))[0]


def verify_public_placement(placement, hidden=False):
    require(placement["autoresizingMask"] == 0 and placement["clipsToBounds"] is True
            and finite(placement["hostTime"]), "missing persistent clip, mask or placement time")
    host = rect(placement["hostWindowRect"])
    require(close(host, rect(placement["publicViewportWindowRect"]))
            and (hidden or close(host, rect(placement["hostVisibleWindowRect"]))),
            "declared aperture and public inset viewport differ")
    for key in ("top", "left", "bottom", "right"):
        logical, transport = placement["logicalInsets"][key], placement["transportInsets"][key]
        require(finite(logical) and transport == float32(logical)
                and placement["observedInsets"][key] == transport, f"incorrect binary32 readback for {key}")


def verify_geometry(geometry, window_id, candidate):
    ordered_times(geometry, ("readStarted", "readCompleted"))
    require(geometry["windowID"] == window_id and geometry["installed"] is candidate, "viewport ownership changed")
    aperture = rect(geometry["hostVisibleWindowRect"])
    require(close(aperture, rect(geometry["hostWindowRect"])), "unexpected native ancestor clipping")
    require(close(aperture, rect(geometry["publicViewportWindowRect"])), "public inset viewport differs from host aperture")
    require(all(map(finite, geometry["publicInsets"])), "invalid public insets")
    if candidate:
        placement = geometry["placement"]
        verify_public_placement(placement)
        require(geometry["hostClipsToBounds"] is True
                and geometry["readStarted"] <= placement["hostTime"] <= geometry["readCompleted"],
                "independent persistent clip or geometry clock missing")
        for key in ("hostWindowRect", "hostVisibleWindowRect", "webWindowRect", "publicViewportWindowRect"):
            require(close(rect(geometry[key]), rect(placement[key])), f"independent viewport readback differs for {key}")
        require(all(observed == placement["observedInsets"][key]
                    for key, observed in zip(("top", "left", "bottom", "right"), geometry["publicInsets"], strict=True)),
                "independent binary32 readback differs from controller")
    return aperture


def verify_install(report, trace, first):
    initial, final = report["install"], report["installAfterInput"]
    require(report.get("documentBound") is True and initial["documentID"] and initial["documentID"] == final["documentID"],
            "missing exact native document binding")
    for install in initial, final:
        require(install["ownedProcessID"] == report["ownedProcessID"] and install["ownedWindowID"] == report["ownedWindowID"],
                "installer identity differs from capture")
        require(install.get("invalidated") is None and install["nativeSizeChanges"] == 0
                and install["droppedEvents"] == 0 and install["droppedPlacements"] == 0, "persistent mount invalidation, resize or sample loss")
        require(finite(install["mountedHostTime"]) and install["mountedHostTime"] < report["loadRequestedHostTime"],
                "persistent mount did not precede marker load")
        reasons = [event["reason"] for event in install["events"]]
        require(reasons.count("fixed-mount-installed") == 1 and reasons.count("document-bound") == 1,
                "persistent mount or binding was absent or repeated")
        require(len(install["placements"]) >= 3 and all(close(rect(placement["webWindowRect"]), rect(install["fixedWindowRect"]))
                    for placement in install["placements"]), "raw native frame changed during persistent mounting")
        previous = install["mountedHostTime"]
        for index, placement in enumerate(install["placements"]):
            # The initial installation is read on a hidden window. The first
            # shown endpoint independently checks ancestor-visible bounds.
            verify_public_placement(placement, hidden=index == 0)
            require(previous <= placement["hostTime"] <= report["traceCompletedHostTime"], "placement chronology invalid")
            previous = placement["hostTime"]
    require(close(rect(initial["fixedWindowRect"]), rect(final["fixedWindowRect"])), "native frame changed during input")
    require(trace["ownedWindowID"] == report["ownedWindowID"] and trace["ownedProcessID"] == report["ownedProcessID"]
            and trace["dropped"] == 0 and 0 < len(trace["samples"]) < 600, "incomplete pre-mount setter trace")
    fixed_size = rect(initial["fixedWindowRect"])[2:]
    initial_changes = [row for row in trace["samples"] if row["completedHostTime"] < first]
    require(len(initial_changes) == 1, "expected exactly one pre-first-marker native size change")
    initialization = initial_changes[0]
    require(initialization["previousWidth"] == initialization["previousHeight"] == 0
            and close([initialization["actualWidth"], initialization["actualHeight"]], fixed_size)
            and close([initialization["requestedWidth"], initialization["requestedHeight"]], fixed_size)
            and initialization["completedHostTime"] < report["loadRequestedHostTime"],
            "no traced zero-to-union native size installation before load")
    require(finite(report["traceCompletedHostTime"]) and report["traceCompletedHostTime"] > first,
            "pre-mount native setter trace did not record its final proof boundary")
    for row in trace["samples"]:
        ordered_times(row, ("startedHostTime", "completedHostTime"))
        require(all(finite(row[which + axis]) for which in ("previous", "requested", "actual") for axis in ("Width", "Height")),
                "nonfinite frame-size trace")
        require(row["completedHostTime"] <= report["traceCompletedHostTime"], "setter observation exceeded its proof boundary")
        require(row["completedHostTime"] < first or all(row["previous" + axis] == row["actual" + axis] == row["requested" + axis]
                    for axis in ("Width", "Height")), "native frame size was requested or changed after first marker")


def verify_png(capture, image):
    name, digest = image["file"], image["sha256"]
    require(isinstance(name, str) and name == Path(name).name and re.fullmatch(r"persistent-[a-z0-9-]+\.png", name)
            and isinstance(digest, str) and re.fullmatch(r"[0-9a-f]{64}", digest), "invalid retained PNG record")
    path = capture / name
    require(path.is_file() and not path.is_symlink() and 0 < path.stat().st_size <= 2_000_000, "missing or oversized retained PNG")
    data = path.read_bytes()
    require(data.startswith(b"\x89PNG\r\n\x1a\n") and hashlib.sha256(data).hexdigest() == digest, "retained PNG digest mismatch")
    return struct.unpack(">II", data[16:24])


def pixel_rect(value, width, height):
    left, right, top, bottom, count = (value[key] for key in ("left", "right", "top", "bottom", "count"))
    require(all(type(x) is int for x in (left, right, top, bottom, count)) and count >= 0, "invalid raw pixel rectangle")
    if not count:
        require((left, right, top, bottom) == (-1, -1, -1, -1), "inconsistent missing pixel rectangle")
    else:
        require(0 <= left <= right < width and 0 <= top <= bottom < height
                and count <= (right - left + 1) * (bottom - top + 1), "pixel rectangle exceeds captured BGRA bounds")
    return left, top, right, bottom, count


def frame_failures(frame, report, reference):
    w, h = frame["width"], frame["height"]
    scale = w / report["windowWidth"]
    left, _, right, banner_bottom, banner_count = pixel_rect(frame["banner"], w, h)
    aperture = [left, banner_bottom + 1, right, h - 1 - round(8 * scale)]
    page = pixel_rect(frame["page"], w, h)
    problems = []
    if not banner_count:
        problems.append("banner")
    if not page[-1] or not close(aperture, page[:4], PIXEL_TOLERANCE):
        problems.append("page-coverage")
    offset, diameter = report["anchorInset"] * scale, report["anchorSize"] * scale
    right_offset, bottom_offset = [x * scale for x in reference]
    for index, marker in enumerate(frame["anchors"]):
        x0, y0, x1, y1, count = pixel_rect(marker, w, h)
        target_x = x1 if index in (1, 3) else x0
        target_y = y1 if index >= 2 else y0
        expected_x = aperture[2] - right_offset if index in (1, 3) else aperture[0] + offset
        expected_y = aperture[3] - bottom_offset if index >= 2 else aperture[1] + offset
        if (count < diameter * diameter * 0.55 or not close([target_x, target_y, x1 - x0 + 1, y1 - y0 + 1],
                [expected_x, expected_y, diameter, diameter], PIXEL_TOLERANCE)):
            problems.append(("northwest", "northeast", "southwest", "southeast")[index])
    return problems


def verify_document(report, geometry):
    document = report["document"]
    ordered_times(document, ("collectHostStarted", "collectHostCompleted"))
    require(finite(document["timeOrigin"]) and finite(document["performanceNow"]) and finite(document["start"])
            and document["dropped"] == 0 and 2 <= len(document["samples"]) < 900, "unusable passive document trace")
    previous = document["start"]
    for entry in document["samples"]:
        ordered_times(entry, ("readTime", "readCompleted"))
        require(all(finite(entry[key]) for key in ("rafTime", "innerWidth", "innerHeight", "clientWidth", "clientHeight"))
                and previous <= entry["readTime"] and entry["token"] == report["documentToken"]
                and entry["scrollX"] == 0 and entry["scrollY"] == 0 and len(entry["viewport"]) == 5
                and all(map(finite, entry["viewport"])) and entry["viewport"][2:] == [0, 0, 1],
                "passive document identity, chronology, scroll or scale changed")
        require(len(entry["anchors"]) == 4 and all(len(anchor) == 4 and all(map(finite, anchor)) for anchor in entry["anchors"]),
                "passive document anchors missing")
        previous = entry["readCompleted"]
    clocks = [document["collectHostStarted"], document["collectHostCompleted"]]
    require(clocks[1] - clocks[0] <= 0.12, "passive document readback clock bracket too wide")
    offset = sum(clocks) / 2 - document["performanceNow"] / 1000
    observed = []
    for endpoint in geometry[1:]:
        samples = [entry for entry in document["samples"]
                   if -0.12 <= offset + entry["readCompleted"] / 1000 - endpoint["readStarted"] <= 0.03]
        require(samples, f"no passive DOM observation near {endpoint['phase']}")
        observation = samples[-1]
        size = rect(endpoint["hostVisibleWindowRect"])[2:]
        inner, client = [observation["innerWidth"], observation["innerHeight"]], [observation["clientWidth"], observation["clientHeight"]]
        require(close(inner, size, PIXEL_TOLERANCE) and close(observation["viewport"][:2], client, PIXEL_TOLERANCE),
                f"reported responsive dimensions differ at {endpoint['phase']}")
        require(all(0 <= a - b <= 30 for a, b in zip(inner, client)), "unexpected scrollbar clearance")
        inset, marker = report["anchorInset"], report["anchorSize"]
        for index, anchor in enumerate(observation["anchors"]):
            x, y = (client[0] - inset - marker if index in (1, 3) else inset,
                    client[1] - inset - marker if index >= 2 else inset)
            require(close(anchor, [x, y, marker, marker], 0.5), "passive fixed CSS anchor dimensions differ")
        observed.append({"phase": endpoint["phase"], "size": inner, "client": client})
    require(observed[1]["size"][0] > observed[0]["size"][0] + 150
            and observed[1]["size"][1] < observed[0]["size"][1] - 5
            and close(observed[0]["size"], observed[2]["size"], PIXEL_TOLERANCE),
            "responsive dimensions did not expand, lose banner clearance height and return")
    return observed


def verify_input(report, candidate):
    rows = report["input"]
    require([row["phase"] for row in rows] == list(INPUT_PHASES), "incomplete native input sequence")
    for row in rows:
        verify_geometry(row["geometry"], report["ownedWindowID"], candidate)
        require(row["positiveHitWeb"] is True and row["apertureExcludesBlockedPoint"] is True and row["blockedHitPath"]
                and row["blockedHitWeb"] is False and (not candidate or row["rawContainsBlockedPoint"] is True)
                and row["stableNativeOwnerAfterBlocked"] is True and row["sameDocument"] is True, "incorrect aperture hit route")
        states = [row[name] for name in ("start", "action", "beforeBlocked", "afterBlocked", "focused", "typed", "restored")]
        start, action, before, after, focus, typed, restored = states
        counters = ("clicks", "pointerDowns", "actions", "drafts", "keys", "inputs")
        require(all(record["token"] == report["documentToken"] and record["dirty"] is True
                    and all(type(record[name]) is int and record[name] >= 0 for name in counters) for record in states),
                "invalid trusted event counters or document identity")
        require(start["draft"] == action["draft"] == before["draft"] == after["draft"] == focus["draft"] == restored["draft"] == DRAFT
                and typed["draft"] == row["expectedTypedDraft"] and typed["draft"] != DRAFT, "native input did not edit and restore original draft")
        require(action["actions"] == start["actions"] + 1 and action["clicks"] == start["clicks"] + 1
                and before["focused"] is False and before["clicks"] == action["clicks"] + 1
                and all(before[k] == after[k] for k in counters) and after["focused"] is False
                and focus["focused"] is True and focus["drafts"] == after["drafts"] + 1
                and focus["clicks"] == after["clicks"] + 1 and focus["pointerDowns"] == after["pointerDowns"] + 1
                and focus["actions"] == after["actions"] and restored["actions"] == after["actions"]
                and typed["keys"] == focus["keys"] + 1 and typed["inputs"] == focus["inputs"] + 1
                and restored["keys"] == typed["keys"] + 1 and restored["inputs"] == typed["inputs"] + 1,
                "native input trust, focus or blocked event proof incomplete")


def inspect_capture(report, motion, capture):
    sample = report["capture"]
    w, h = report["windowWidth"], report["windowHeight"]
    require(all(map(finite, (w, h))) and w > 0 and h > 0, "invalid owned capture window extent")
    require(sample["frameLimit"] == 900 and sample["imageLimit"] == 24 and sample["dropped"] == 0
            and sample["imageCopyFailures"] == 0 and 1 <= len(sample["images"]) <= 24, "companion cap, dropped frames or image-copy failure")
    frames = sample["frames"]
    require(1 < len(frames) < 900, "companion sample capacity reached or invalid")
    previous = 0
    for frame in frames:
        require(frame["phase"] in ("before-load", "first-paint", *PHASES) and frame["width"] == 600 and frame["height"] == int(600 * h / w)
                and finite(frame["presentationTime"]) and frame["presentationTime"] > previous
                and len(frame["anchors"]) == 4, "invalid complete-frame identity, dimensions or SDK PTS")
        for bounds in (frame["banner"], frame["page"], *frame["anchors"]):
            pixel_rect(bounds, frame["width"], frame["height"])
        previous = frame["presentationTime"]
    images = {}
    for image in sample["images"]:
        category, index = image["category"], image["frameIndex"]
        require(type(index) is int and 0 <= index < len(frames) and category not in images, "invalid retained-frame reference")
        frame = frames[index]
        require(image["presentationTime"] == frame["presentationTime"]
                and verify_png(capture, image) == (frame["width"], frame["height"]), "retained PNG differs from scanned frame")
        images[category] = index
    blank, first = images["blank"], images["first-marker"]
    require(blank < first and frames[blank]["phase"] == "before-load"
            and not frames[blank]["page"]["count"] and not any(a["count"] >= 8 for a in frames[blank]["anchors"])
            and frames[blank]["presentationTime"] < report["loadRequestedHostTime"] < frames[first]["presentationTime"]
            and report["captureAcknowledgedHostTime"] < report["loadRequestedHostTime"]
            and frames[first]["phase"] == "first-paint" and any(a["count"] >= 8 for a in frames[first]["anchors"])
            and not any(f["page"]["count"] or any(a["count"] >= 8 for a in f["anchors"]) for f in frames[:first]),
            "missing strict blank/load/earliest marker ordering or unmarked earlier page pixels")
    oracle = [(f["phase"], f["presentationTime"], f["pageEdge"]) for f in motion["frames"]]
    same_capture = [(f["phase"], f["presentationTime"], f["legacyEdge"]) for f in frames if f["phase"] in PHASES]
    require(len(oracle) < 600 and [(p, t) for p, t, _ in same_capture] == [(p, t) for p, t, _ in oracle]
            and all(page == legacy for (_, _, page), (_, _, legacy) in zip(same_capture, oracle)),
            "companion does not account for the unchanged legacy frame population")
    require(all(sum(f["phase"] == phase for f in frames[first:]) >= 2 for phase in PHASES), "incomplete motion capture")
    for phase in PHASES:
        phase_indices = [index for index, frame in enumerate(frames) if frame["phase"] == phase]
        require(images[phase + "-entry"] == phase_indices[0] and images[phase + "-latest"] == phase_indices[-1],
                "missing raw phase endpoint image")
    return frames, images, first


def summarize(capture, motion, pid, candidate, ordinary_reference):
    summary = {"valid": False, "stableReferenceGood": False, "visibleGood": False, "candidate": candidate}
    try:
        report, digest = read_sidecar(capture / "persistent-viewport.json", 8_000_000)
        summary["sha256"] = digest
        if "startupFailure" in report:
            summary.update(startupFailure=report["startupFailure"], error="persistent fixture did not reach the marker load")
            return summary
        trace, trace_digest = read_sidecar(capture / "persistent-frame-size.json", 500_000)
        summary["setterTraceSHA256"] = trace_digest
        require(report["schema"] == 1 and report["comparisonMode"] == ("candidate" if candidate else "control")
                and report["ownedProcessID"] == pid == motion["ownedProcessID"]
                and report["ownedWindowID"] == motion["ownedWindowID"]
                and report["screenRecordingStateUnchanged"] is True and report["streamErrors"] == []
                and report["persistentTraceAvailable"] is True
                and report["sameDocumentBeforeInput"] is True and report["sameDocumentAfterInput"] is True
                and isinstance(report["documentToken"], str) and bool(report["documentToken"])
                and (report["anchorInset"], report["anchorSize"]) == (12, 14), "companion identity, scope, or fixture invariant failed")
        require(trace["ownedWindowID"] == report["ownedWindowID"] and trace["ownedProcessID"] == pid
                and trace["dropped"] == 0, "pre-mount setter ownership or sample loss")
        frames, images, first = inspect_capture(report, motion, capture)
        reference = [report[key] for key in ("relativeMarkerRightInset", "relativeMarkerBottomInset")]
        require(all(finite(x) and 12 <= x <= 42 for x in reference), "missing literal control marker calibration")
        summary["usingOrdinaryReference"] = not candidate or ordinary_reference is not None
        if candidate and ordinary_reference is not None:
            reference = ordinary_reference
        summary["referenceCSSInsets"] = reference
        issues = {}
        geometry = report.get("geometry", [])
        try:
            all_geometry = geometry + [row["geometry"] for row in report["input"]]
            require([row["phase"] for row in geometry] == ["before-load", *PHASES]
                    and len({row["webIdentity"] for row in all_geometry}) == 1
                    and len({row["hostIdentity"] for row in all_geometry}) == 1
                    and all(row["sameDocument"] is True and row["originalDraft"] is True for row in geometry[1:]),
                    "mount identity or original motion draft changed")
            for row in geometry:
                verify_geometry(row, report["ownedWindowID"], candidate)
            require(geometry[0]["readCompleted"] <= report["loadRequestedHostTime"], "no geometry observation before load")
        except (TypeError, ValueError, KeyError, IndexError, OverflowError, struct.error) as error:
            issues["geometry"] = str(error)
        try:
            summary["responsiveEndpoints"] = verify_document(report, geometry)
        except (TypeError, ValueError, KeyError, IndexError) as error:
            issues["document"] = str(error)
        try:
            verify_input(report, candidate)
        except (TypeError, ValueError, KeyError, IndexError, OverflowError, struct.error) as error:
            issues["input"] = report.get("inputError", str(error))
        try:
            if candidate:
                verify_install(report, trace, frames[first]["presentationTime"])
            else:
                require("install" not in report and "installAfterInput" not in report, "ordinary reference installed candidate")
        except (TypeError, ValueError, KeyError, IndexError, OverflowError, struct.error) as error:
            issues["install"] = str(error)
        violations = {}
        phases = {phase: [] for phase in PHASES}
        for index in range(first, len(frames)):
            frame = frames[index]
            problems = frame_failures(frame, report, reference)
            if problems:
                violations[str(index)] = {"reasons": problems, "phase": frame["phase"], "presentationTime": frame["presentationTime"],
                                          "retainedPNG": index in images.values()}
            if frame["phase"] in phases:
                phases[frame["phase"]].append(index)
        stable = [first, *(values[-1] for values in phases.values())]
        summary["stableReferenceGood"] = not issues and all(str(index) not in violations for index in stable)
        edges = [frames[phases[phase][-1]]["banner"]["left"] for phase in PHASES]
        motion_metrics = {}
        for phase in PHASES[1:]:
            indices = phases[phase]
            low, high = min(edges[0], edges[1]) + 2, max(edges[0], edges[1]) - 2
            intermediate = [frames[index] for index in indices if low < frames[index]["banner"]["left"] < high]
            positions = {frame["banner"]["left"] for frame in intermediate}
            gaps = [(b["presentationTime"] - a["presentationTime"]) * 1000 for a, b in zip(intermediate, intermediate[1:])]
            motion_metrics[phase] = {"distinctIntermediateApertures": len(positions), "longestIntermediatePTSIntervalMs": max(gaps, default=None)}
        moves = edges[0] - edges[1] > 100 and abs(edges[0] - edges[2]) <= 2 and all(
            row["distinctIntermediateApertures"] >= 3 for row in motion_metrics.values())
        summary.update(valid=not issues, visibleGood=not issues and summary["usingOrdinaryReference"] and not violations and moves,
                       issues=issues, comparedCompleteFrames=len(frames) - first,
                       blankPresentationTime=frames[images["blank"]]["presentationTime"],
                       firstMarkerPresentationTime=frames[first]["presentationTime"],
                       violations=violations, motion=motion_metrics, endpointApertureLeft=edges)
    except (OSError, ValueError, TypeError, KeyError, IndexError, OverflowError, struct.error) as error:
        summary["error"] = str(error)
    return summary
