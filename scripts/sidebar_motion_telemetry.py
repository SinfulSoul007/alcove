#!/usr/bin/env python3
"""Validate the side-channel report against the fixture's untouched stream rows."""
import argparse
import hashlib
import json
import math
from pathlib import Path

ACTIVITIES = {1, 2, 4, 32, 64, 128}


def require(condition, description):
    if not condition:
        raise ValueError(description)


def natural(value):
    return type(value) is int and value >= 0


def finite(value):
    return type(value) in (float, int) and math.isfinite(value)


def verify(report, motion):
    require(report["schemaVersion"] == 1, "unsupported schema version")
    for key in ("ownedProcessID", "ownedWindowID"):
        require(natural(report[key]) and report[key] > 0 and report[key] == motion[key], f"invalid {key}")
    start, stop = report["startedHostTime"], report["stoppedHostTime"]
    require(finite(start) and finite(stop) and start < stop and report["observersInstalled"] == 2,
            "incomplete observer lifecycle")
    require(report["minimumIntervalSeconds"] == 0.008 and report["intervalLimit"] == 256
            and report["streamFrameLimit"] == 600, "unexpected telemetry limits")
    for name in ("observerCallbacks", "droppedIntervals", "invalidHostClockReadings",
                 "failedCPUClockReadings", "omittedStreamFrames"):
        require(natural(report[name]), f"invalid {name}")

    intervals = report["intervals"]
    limit = report["intervalLimit"]
    require(len(intervals) <= limit and (not report["droppedIntervals"] or len(intervals) == limit),
            "interval limit does not account for drops")
    require(len(intervals) + report["droppedIntervals"] < report["observerCallbacks"]
            and report["invalidHostClockReadings"] + report["failedCPUClockReadings"] <= report["observerCallbacks"],
            "observer counts do not account for intervals and clock failures")
    previous_end = start
    for interval in intervals:
        before, after = interval["start"], interval["end"]
        times = [before["hostTime"], after["hostTime"]]
        require(all(map(finite, times)) and previous_end <= times[0] < times[1] <= stop
                and times[1] - times[0] >= report["minimumIntervalSeconds"], "invalid interval host clock")
        for point in (before, after):
            require(point["activity"] in ACTIVITIES and point["observer"] in ("pre", "post"),
                    "unknown run-loop activity or observer")
        cpu = [before.get("threadCPUNanoseconds"), after.get("threadCPUNanoseconds")]
        require(all(natural(t) or (t is None and report["failedCPUClockReadings"]) for t in cpu)
                and (None in cpu or cpu[0] <= cpu[1]), "invalid CPU clock")
        previous_end = times[1]

    trace_frames, oracle_frames = report["streamFrames"], motion["frames"]
    limit = report["streamFrameLimit"]
    require(len(trace_frames) == len(oracle_frames) <= limit
            and (not report["omittedStreamFrames"] or len(trace_frames) == limit),
            "stream telemetry count does not match the oracle or limit")
    previous_callback = start
    for index, (trace, oracle) in enumerate(zip(trace_frames, oracle_frames, strict=True)):
        require(natural(trace["oracleIndex"]) and trace["oracleIndex"] == index, "invalid or duplicate oracle index")
        require(finite(trace["presentationTime"]) and trace["presentationTime"] == oracle["presentationTime"]
                and trace["phase"] == oracle["phase"], "stream trace altered the oracle phase or PTS")
        order = [trace["enteredHostTime"], trace["pixelWorkCompletedHostTime"]]
        if "geometryEnqueuedHostTime" in trace:
            order.append(trace["geometryEnqueuedHostTime"])
        order.append(trace["callbackWorkCompletedHostTime"])
        require(all(map(finite, order)) and previous_callback <= order[0] <= order[-1] <= stop
                and order == sorted(order), "invalid stream clock order")
        previous_callback = order[-1]


def ordered_times(record, fields):
    values = [record[field] for field in fields]
    require(all(map(finite, values)) and values == sorted(values), "invalid clock ordering")


def verify_dom(report):
    clock, trace = report["clock"], report["trace"]
    ordered_times(clock, ("installHostStarted", "installHostCompleted", "collectHostStarted", "collectHostCompleted"))
    for reading in (clock["documentClock"], trace):
        require(all(finite(reading[key]) for key in ("performanceNow", "timeOrigin", "dateNow")),
                "missing document clock calibration")
    samples = trace["samples"]
    require(isinstance(samples, list) and 0 < len(samples) <= 600, "invalid document sample count")
    for sample in samples:
        ordered_times(sample, ("readTime", "readCompleted"))
        require(all(finite(sample[field]) for field in ("rafTime", "innerWidth", "innerHeight")),
                "invalid document observation")
    return len(samples) == 600


def verify_setter(report, motion):
    for key in ("ownedProcessID", "ownedWindowID"):
        require(natural(report[key]) and report[key] > 0 and report[key] == motion[key], f"invalid {key}")
    samples, dropped = report["samples"], report["dropped"]
    require(isinstance(samples, list) and 0 < len(samples) <= 600 and natural(dropped)
            and (not dropped or len(samples) == 600), "invalid frame-setter sample count")
    for sample in samples:
        ordered_times(sample, ("startedHostTime", "completedHostTime"))
        require(all(finite(sample[which + axis]) for which in ("previous", "requested", "actual")
                    for axis in ("Width", "Height")), "invalid frame-setter dimensions")
    return dropped > 0


def summarize_auxiliary(capture, settings, motion):
    expected = {
        "document-geometry.json": settings.get("ALCOVE_MOTION_DOCUMENT_GEOMETRY") == "1",
        "native-frame-size.json": settings.get("ALCOVE_MOTION_FRAME_SIZE_TRACE") == "1",
        "runloop-telemetry.json": settings.get("ALCOVE_MOTION_RUNLOOP_TRACE") == "1",
        "native-geometry.json": False,
        "compositor-geometry.json": False,
    }
    writer_errors = motion.get("auxiliaryErrors", {})
    if not isinstance(writer_errors, dict):
        writer_errors = {"writerReport": "invalid auxiliary error record"}
    artifacts = {}
    for name, requested in expected.items():
        path = capture / name
        present = path.exists() or path.is_symlink()
        status = {"expected": requested, "present": present, "sha256": None,
                  "schemaValid": None, "potentiallyTruncated": False, "valid": False,
                  "error": writer_errors.get(name)}
        artifacts[name] = status
        try:
            if present:
                require(path.is_file() and not path.is_symlink(), "auxiliary artifact must be a regular file")
                data = path.read_bytes()
                status["sha256"] = hashlib.sha256(data).hexdigest()
            require(present == requested, "missing auxiliary artifact" if requested else "unexpected auxiliary artifact")
            if present:
                status["schemaValid"] = False
                report = json.loads(data)
                if name == "document-geometry.json":
                    status["potentiallyTruncated"] = verify_dom(report)
                elif name == "native-frame-size.json":
                    status["potentiallyTruncated"] = verify_setter(report, motion)
                else:
                    verify(report, motion)
                    status["potentiallyTruncated"] = report["droppedIntervals"] > 0 or report["omittedStreamFrames"] > 0
                    status["clockFailures"] = report["invalidHostClockReadings"] + report["failedCPUClockReadings"]
                status["schemaValid"] = True
            status["valid"] = not status["error"] and not status["potentiallyTruncated"] and not status.get("clockFailures")
        except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError) as error:
            if not status["error"]:
                status["error"] = str(error)
    return {"valid": not writer_errors and all(item["valid"] for item in artifacts.values()),
            "writerErrors": writer_errors, "artifacts": artifacts}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    args = parser.parse_args()
    try:
        report = json.loads((args.capture / "runloop-telemetry.json").read_bytes())
        motion = json.loads((args.capture / "motion.json").read_bytes())
        verify(report, motion)
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f"Telemetry validation failed: {error}\n")
    print(f"Verified {len(report['intervals'])} observer intervals and {len(report['streamFrames'])} unchanged oracle PTS rows.")

if __name__ == "__main__":
    main()
