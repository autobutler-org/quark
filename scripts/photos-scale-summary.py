#!/usr/bin/env python3
"""Render a photos scale-scroll JSON report as Markdown for GITHUB_STEP_SUMMARY."""

import json
import pathlib
import sys


def fmt_ms(value: object) -> str:
    if isinstance(value, (int, float)):
        return f"{value:.2f} ms"
    return "n/a"


def main() -> int:
    if len(sys.argv) != 3:
        sys.stderr.write("Usage: photos-scale-summary.py <title> <report.json>\n")
        return 2

    title = sys.argv[1]
    report_path = pathlib.Path(sys.argv[2])

    print(f"### {title}\n")
    if not report_path.is_file():
        print(
            f"- **Status**: FAIL (no report at `{report_path}`: the run ended before "
            "the test reported; see the step log and the uploaded artifact)"
        )
        return 0

    try:
        raw = json.loads(report_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        print(f"- **Status**: FAIL (could not parse `{report_path}`: {exc})")
        return 0

    payload = raw.get("photos_scale_scroll", raw)
    run = payload.get("run") or {}
    timings = payload.get("frameTimings") or {}
    summary = timings.get("summary") or {}
    budget = timings.get("budget") or {}
    build = summary.get("build") or {}
    raster = summary.get("raster") or {}
    total = summary.get("total") or {}
    passed = bool(timings.get("passed")) and bool(run)
    status = "PASS" if passed else "FAIL"

    print(f"- **Status**: {status}")
    if run:
        print(
            f"- **Library**: {run.get('photoCount', 'n/a')} photos, "
            f"{run.get('rounds', 'n/a')} rounds, "
            f"{run.get('tilesVerified', 'n/a')} tile checks, "
            f"{run.get('uniqueListingPages', 'n/a')} listing pages"
        )
        print(f"- **Slowest stop to show every tile**: {fmt_ms(run.get('slowestResolveMs'))}")
    print(f"- **Frames recorded**: {summary.get('frameCount', 0)}\n")

    error = payload.get("error")
    if error:
        print(f"**Failure:**\n\n```text\n{error.strip()}\n```\n")

    print("| Metric | p50 | p95 | p99 | Max | p95 Budget |")
    print("| --- | ---: | ---: | ---: | ---: | ---: |")
    print(
        f"| Build | {fmt_ms(build.get('p50Ms'))} | {fmt_ms(build.get('p95Ms'))} "
        f"| {fmt_ms(build.get('p99Ms'))} | {fmt_ms(build.get('maxMs'))} "
        f"| {fmt_ms(budget.get('maxBuildP95Ms'))} |"
    )
    print(
        f"| Raster | {fmt_ms(raster.get('p50Ms'))} | {fmt_ms(raster.get('p95Ms'))} "
        f"| {fmt_ms(raster.get('p99Ms'))} | {fmt_ms(raster.get('maxMs'))} "
        f"| {fmt_ms(budget.get('maxRasterP95Ms'))} |"
    )
    print(
        f"| Total (build + raster) | {fmt_ms(total.get('p50Ms'))} "
        f"| {fmt_ms(total.get('p95Ms'))} | {fmt_ms(total.get('p99Ms'))} "
        f"| {fmt_ms(total.get('maxMs'))} | {fmt_ms(budget.get('maxTotalP95Ms'))} |"
    )

    violations = timings.get("violations") or []
    if violations:
        print("\n**Budget violations:**")
        for item in violations:
            print(f"- {item}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
