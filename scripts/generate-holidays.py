#!/usr/bin/env python3
# cspell:ignore Åland Barthélemy Eustatius Côte d'Ivoire Cunha Tomé Príncipe Leste Türkiye compresslevel subdiv
"""Builds internal/calendar/holidaysdata/, the offline public holiday dataset.

Generated from vacanza/holidays (MIT) at a pinned release for a deterministic
rolling 10-year window (2024-2034). Each country gets its own sorted, gzipped
TSV file so Quark embeds all countries via //go:embed and lazily decompresses
only the 1-5 countries a household turns on.

Run manually via `make generate/backend/holidays`, never by CI.
"""

from __future__ import annotations

import gzip
import importlib.metadata
import io
import json
import os
import pathlib
import sys
from collections import defaultdict

import holidays

PINNED_VERSION = "0.111"
FIRST_YEAR = 2024
LAST_YEAR = 2034

# Readable English names where turning the Python module slug into title case
# needs punctuation, diacritics, or standard phrasing.
COUNTRY_NAME_OVERRIDES: dict[str, str] = {
    "AX": "Åland Islands",
    "BL": "Saint Barthélemy",
    "BQ": "Bonaire, Sint Eustatius, and Saba",
    "CD": "DR Congo",
    "CI": "Côte d'Ivoire",
    "CW": "Curaçao",
    "FM": "Micronesia",
    "GW": "Guinea-Bissau",
    "HM": "Heard Island and McDonald Islands",
    "SH": "Saint Helena, Ascension, and Tristan da Cunha",
    "ST": "São Tomé and Príncipe",
    "SY": "Syria",
    "TL": "Timor-Leste",
    "TR": "Türkiye",
    "UM": "United States Minor Outlying Islands",
    "VI": "U.S. Virgin Islands",
}

LOWERCASE_WORDS = {"and", "of", "the", "da", "de", "du", "et"}


def country_display_name(code: str, module_name: str) -> str:
    if code in COUNTRY_NAME_OVERRIDES:
        return COUNTRY_NAME_OVERRIDES[code]
    parts = module_name.split("_")
    words = []
    for i, word in enumerate(parts):
        if i > 0 and word in LOWERCASE_WORDS:
            words.append(word)
        else:
            words.append(word.capitalize())
    return " ".join(words)


def subdivision_display_names(cls: type, subdivisions: list[str]) -> dict[str, str]:
    aliases: dict[str, str] = getattr(cls, "subdivisions_aliases", {})
    candidates: dict[str, list[str]] = defaultdict(list)
    for alias, sub_code in aliases.items():
        if alias == sub_code:
            continue
        # Skip short all-caps abbreviations like "CA", "GP", "GUA", "NSW".
        if alias.isupper() and len(alias) <= 3:
            continue
        candidates[sub_code].append(alias)

    result: dict[str, str] = {}
    for sub in subdivisions:
        names = candidates.get(sub)
        if names:
            # vacanza/holidays lists the primary/English name first.
            result[sub] = names[0]
        else:
            result[sub] = sub
    return result


def extract_pairs(
    cal: holidays.HolidayBase, first_year: int, last_year: int
) -> set[tuple[str, str]]:
    pairs: set[tuple[str, str]] = set()
    for dt, raw_name in cal.items():
        if not (first_year <= dt.year <= last_year):
            continue
        iso = dt.isoformat()
        for part in raw_name.split("; "):
            clean = " ".join(part.replace("\t", " ").split())
            if clean:
                pairs.add((iso, clean))
    return pairs


def write_gzip_deterministic(path: pathlib.Path, content: bytes) -> None:
    buf = io.BytesIO()
    with gzip.GzipFile(
        filename="", mode="wb", fileobj=buf, compresslevel=9, mtime=0
    ) as gz:
        gz.write(content)
    path.write_bytes(buf.getvalue())


def write_notice(out_dir: pathlib.Path, version: str) -> None:
    dist = importlib.metadata.distribution("holidays")
    license_text = ""
    for p in dist.files or []:
        if str(p).endswith("/LICENSE") or str(p) == "LICENSE":
            license_text = p.read_text(encoding="utf-8").strip()
            break
    if not license_text:
        raise RuntimeError("could not locate MIT LICENSE inside holidays distribution")

    notice = (
        f"Public holiday data in this directory is generated from vacanza/holidays "
        f"(version {version}, https://github.com/vacanza/holidays).\n\n"
        f"{license_text}\n"
    )
    (out_dir / "NOTICE").write_text(notice, encoding="utf-8")


def main() -> int:
    installed = getattr(holidays, "__version__", "")
    if installed != PINNED_VERSION:
        print(
            f"error: expected holidays=={PINNED_VERSION}, found {installed!r}",
            file=sys.stderr,
        )
        return 1

    repo_root = pathlib.Path(__file__).resolve().parent.parent
    out_dir = repo_root / "internal" / "calendar" / "holidaysdata"
    data_dir = out_dir / "data"
    data_dir.mkdir(parents=True, exist_ok=True)

    # Remove stale country files from previous generations.
    for stale in data_dir.glob("*.tsv.gz"):
        stale.unlink()

    years = list(range(FIRST_YEAR, LAST_YEAR + 1))
    supported = holidays.list_supported_countries(include_aliases=False)

    catalog_countries: list[dict[str, object]] = []
    total_rows = 0
    total_bytes = 0

    for code in sorted(supported):
        subdivisions = sorted(supported[code])
        nat_cal = holidays.country_holidays(code, years=years, language="en_US")
        cls = nat_cal.__class__
        mod_name = cls.__module__.split(".")[-1]
        country_name = country_display_name(code, mod_name)
        sub_names = subdivision_display_names(cls, subdivisions)

        nat_pairs = extract_pairs(nat_cal, FIRST_YEAR, LAST_YEAR)
        rows: set[tuple[str, str, str, str]] = {
            (iso, "", "public", name) for iso, name in nat_pairs
        }

        active_subdivisions: list[dict[str, str]] = []
        for sub in subdivisions:
            sub_cal = holidays.country_holidays(
                code, subdiv=sub, years=years, language="en_US"
            )
            sub_pairs = extract_pairs(sub_cal, FIRST_YEAR, LAST_YEAR)
            additions = sub_pairs - nat_pairs
            exclusions = nat_pairs - sub_pairs
            if not additions and not exclusions:
                continue
            for iso, name in additions:
                rows.add((iso, sub, "public", name))
            for iso, name in exclusions:
                rows.add((iso, sub, "exclude", name))
            active_subdivisions.append({"code": sub, "name": sub_names[sub]})

        active_subdivisions.sort(key=lambda item: (item["name"].casefold(), item["code"]))

        lines = [
            f"{iso}\t{sub}\t{cat}\t{name}\n"
            for iso, sub, cat, name in sorted(rows)
        ]
        tsv_path = data_dir / f"{code}.tsv.gz"
        write_gzip_deterministic(tsv_path, "".join(lines).encode("utf-8"))
        total_rows += len(rows)
        total_bytes += os.path.getsize(tsv_path)

        entry: dict[str, object] = {
            "code": code,
            "name": country_name,
        }
        if active_subdivisions:
            entry["subdivisions"] = active_subdivisions
        catalog_countries.append(entry)

    catalog_countries.sort(key=lambda item: (str(item["name"]).casefold(), str(item["code"])))

    catalog = {
        "version": 1,
        "source": f"vacanza/holidays@{PINNED_VERSION}",
        "firstYear": FIRST_YEAR,
        "lastYear": LAST_YEAR,
        "countries": catalog_countries,
        "calendars": [],
    }
    (out_dir / "catalog.json").write_text(
        json.dumps(catalog, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    write_notice(out_dir, PINNED_VERSION)

    print(
        f"Generated {len(catalog_countries)} countries ({FIRST_YEAR}-{LAST_YEAR}): "
        f"{total_rows} rows, {total_bytes / 1024:.1f} KiB compressed."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
