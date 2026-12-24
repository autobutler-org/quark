#!/usr/bin/env python3
# cspell:ignore Åland Barthélemy Eustatius Côte d'Ivoire Cunha Tomé Príncipe Leste Türkiye compresslevel subdiv
# cspell:ignore Rosh Hashanah Fitr Adha Ashura Mawlid Arafah Makar Sankranti Maha Shivaratri Holi Navami Raksha Bandhan Janmashtami Ganesh Chaturthi Navaratri Dussehra Diwali Qingming Dongzhi Purim Shavuot Sukkot Hanukkah Maundy Epiphany sharad navratri daeboreum
"""Builds internal/calendar/holidaysdata/, the offline public holiday dataset.

Generated from vacanza/holidays (MIT) at a pinned release for a deterministic
rolling 10-year window (2024-2034). Each country gets its own sorted, gzipped
TSV file (with national/subdivision public holidays and optional non-public
observances), and each standalone religious/cultural calendar gets its own
rel_<id>.tsv.gz file so Quark embeds all data via //go:embed and lazily
decompresses only what a household turns on.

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
from holidays.calendars import GREGORIAN_CALENDAR, JULIAN_CALENDAR
from holidays.constants import OPTIONAL, UNOFFICIAL
from holidays.groups import (
    ChineseCalendarHolidays,
    ChristianHolidays,
    HebrewCalendarHolidays,
    HinduCalendarHolidays,
    IslamicHolidays,
)
from holidays.holiday_base import HolidayBase

PINNED_VERSION = "0.111"
FIRST_YEAR = 2024
LAST_YEAR = 2034

LUNAR_MOON_SIGHTING_NOTE = (
    "Dates follow the standard lunar calendar and may shift by a day "
    "based on local moon sighting."
)


class _WesternChristianCalendar(HolidayBase, ChristianHolidays):
    def __init__(self, **kwargs: object) -> None:
        ChristianHolidays.__init__(self, GREGORIAN_CALENDAR)
        super().__init__(**kwargs)

    def _populate(self, year: int) -> None:
        super()._populate(year)
        self._add_epiphany_day("Epiphany")
        self._add_ash_wednesday("Ash Wednesday")
        self._add_palm_sunday("Palm Sunday")
        self._add_holy_thursday("Maundy Thursday")
        self._add_good_friday("Good Friday")
        self._add_easter_sunday("Easter Sunday")
        self._add_easter_monday("Easter Monday")
        self._add_ascension_thursday("Ascension Day")
        self._add_pentecost("Pentecost")
        self._add_all_saints_day("All Saints' Day")
        self._add_christmas_eve("Christmas Eve")
        self._add_christmas_day("Christmas Day")


class _OrthodoxChristianCalendar(HolidayBase, ChristianHolidays):
    def __init__(self, **kwargs: object) -> None:
        ChristianHolidays.__init__(self, JULIAN_CALENDAR)
        super().__init__(**kwargs)

    def _populate(self, year: int) -> None:
        super()._populate(year)
        self._add_christmas_day("Orthodox Christmas Day")
        self._add_epiphany_day("Orthodox Epiphany")
        self._add_palm_sunday("Orthodox Palm Sunday")
        self._add_good_friday("Orthodox Good Friday")
        self._add_easter_sunday("Orthodox Easter Sunday")
        self._add_easter_monday("Orthodox Easter Monday")
        self._add_ascension_thursday("Orthodox Ascension Day")
        self._add_pentecost("Orthodox Pentecost")


class _JewishCalendar(HolidayBase, HebrewCalendarHolidays):
    def __init__(self, **kwargs: object) -> None:
        HebrewCalendarHolidays.__init__(self)
        super().__init__(**kwargs)

    def _populate(self, year: int) -> None:
        super()._populate(year)
        self._add_purim("Purim")
        self._add_passover("Passover")
        self._add_shavuot("Shavuot")
        self._add_rosh_hashanah("Rosh Hashanah")
        self._add_yom_kippur("Yom Kippur")
        self._add_sukkot("Sukkot")
        self._add_hanukkah("Hanukkah")


class _IslamicCalendar(HolidayBase, IslamicHolidays):
    estimated_label = "%s"

    def __init__(self, **kwargs: object) -> None:
        IslamicHolidays.__init__(self)
        super().__init__(**kwargs)

    def _populate(self, year: int) -> None:
        super()._populate(year)
        self._add_islamic_new_year_day("Islamic New Year")
        self._add_ashura_day("Ashura")
        self._add_mawlid_day("Mawlid")
        self._add_ramadan_beginning_day("Ramadan Start")
        self._add_eid_al_fitr_day("Eid al-Fitr")
        self._add_arafah_day("Day of Arafah")
        self._add_eid_al_adha_day("Eid al-Adha")


class _HinduCalendar(HolidayBase, HinduCalendarHolidays):
    estimated_label = "%s"

    def __init__(self, **kwargs: object) -> None:
        HinduCalendarHolidays.__init__(self)
        super().__init__(**kwargs)

    def _populate(self, year: int) -> None:
        super()._populate(year)
        self._add_makar_sankranti("Makar Sankranti")
        self._add_maha_shivaratri("Maha Shivaratri")
        self._add_holi("Holi")
        self._add_ram_navami("Rama Navami")
        self._add_raksha_bandhan("Raksha Bandhan")
        self._add_janmashtami("Janmashtami")
        self._add_ganesh_chaturthi("Ganesh Chaturthi")
        self._add_sharad_navratri("Navaratri")
        self._add_dussehra("Dussehra")
        self._add_diwali_india("Diwali")


class _LunarChineseCalendar(HolidayBase, ChineseCalendarHolidays):
    estimated_label = "%s"

    def __init__(self, **kwargs: object) -> None:
        ChineseCalendarHolidays.__init__(self)
        super().__init__(**kwargs)

    def _populate(self, year: int) -> None:
        super()._populate(year)
        self._add_chinese_new_years_eve("Lunar New Year Eve")
        self._add_chinese_new_years_day("Lunar New Year")
        self._add_daeboreum_day("Lantern Festival")
        self._add_qingming_festival("Qingming Festival")
        self._add_dragon_boat_festival("Dragon Boat Festival")
        self._add_mid_autumn_festival("Mid-Autumn Festival")
        self._add_double_ninth_festival("Double Ninth Festival")
        self._add_dongzhi_festival("Dongzhi Festival")


STANDALONE_CALENDARS: tuple[tuple[str, str, str, type[HolidayBase]], ...] = (
    ("christian_western", "Christian (Western)", "", _WesternChristianCalendar),
    ("christian_orthodox", "Christian (Orthodox)", "", _OrthodoxChristianCalendar),
    ("jewish", "Jewish", "", _JewishCalendar),
    ("islamic", "Islamic", LUNAR_MOON_SIGHTING_NOTE, _IslamicCalendar),
    ("hindu", "Hindu", "", _HinduCalendar),
    ("lunar_chinese", "Lunar / Chinese", "", _LunarChineseCalendar),
)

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
        f"Public holiday, regional observance, and religious/cultural calendar data "
        f"in this directory is generated from vacanza/holidays "
        f"(version {version}, https://github.com/vacanza/holidays).\n\n"
        f"{license_text}\n"
    )
    (out_dir / "NOTICE").write_text(notice, encoding="utf-8")


def observance_categories(cls: type) -> tuple[str, ...]:
    supported_cats = set(getattr(cls, "supported_categories", ()))
    return tuple(c for c in (OPTIONAL, UNOFFICIAL) if c in supported_cats)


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

    # Remove stale data files from previous generations.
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
        obs_cats = observance_categories(cls)

        nat_pairs = extract_pairs(nat_cal, FIRST_YEAR, LAST_YEAR)
        rows: set[tuple[str, str, str, str]] = {
            (iso, "", "public", name) for iso, name in nat_pairs
        }

        nat_obs_pairs: set[tuple[str, str]] = set()
        if obs_cats:
            nat_obs_cal = holidays.country_holidays(
                code, years=years, categories=obs_cats, language="en_US"
            )
            nat_obs_pairs = extract_pairs(nat_obs_cal, FIRST_YEAR, LAST_YEAR) - nat_pairs
            for iso, name in nat_obs_pairs:
                rows.add((iso, "", "observance", name))

        has_observances = bool(nat_obs_pairs)

        active_subdivisions: list[dict[str, str]] = []
        for sub in subdivisions:
            sub_cal = holidays.country_holidays(
                code, subdiv=sub, years=years, language="en_US"
            )
            sub_pairs = extract_pairs(sub_cal, FIRST_YEAR, LAST_YEAR)
            additions = sub_pairs - nat_pairs
            exclusions = nat_pairs - sub_pairs

            sub_obs_additions: set[tuple[str, str]] = set()
            sub_obs_exclusions: set[tuple[str, str]] = set()
            if obs_cats:
                sub_obs_cal = holidays.country_holidays(
                    code,
                    subdiv=sub,
                    years=years,
                    categories=obs_cats,
                    language="en_US",
                )
                sub_obs_pairs = (
                    extract_pairs(sub_obs_cal, FIRST_YEAR, LAST_YEAR) - sub_pairs
                )
                sub_obs_additions = sub_obs_pairs - nat_obs_pairs
                sub_obs_exclusions = nat_obs_pairs - sub_obs_pairs
                if sub_obs_additions:
                    has_observances = True

            if (
                not additions
                and not exclusions
                and not sub_obs_additions
                and not sub_obs_exclusions
            ):
                continue
            for iso, name in additions:
                rows.add((iso, sub, "public", name))
            for iso, name in exclusions:
                rows.add((iso, sub, "exclude", name))
            for iso, name in sub_obs_additions:
                rows.add((iso, sub, "observance", name))
            for iso, name in sub_obs_exclusions:
                rows.add((iso, sub, "exclude_observance", name))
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
        if has_observances:
            entry["hasObservances"] = True
        catalog_countries.append(entry)

    catalog_countries.sort(key=lambda item: (str(item["name"]).casefold(), str(item["code"])))

    catalog_calendars: list[dict[str, object]] = []
    for cal_id, cal_name, lunar_note, cal_cls in STANDALONE_CALENDARS:
        cal = cal_cls(years=years)
        pairs = extract_pairs(cal, FIRST_YEAR, LAST_YEAR)
        lines = [
            f"{iso}\t\tobservance\t{name}\n"
            for iso, name in sorted(pairs)
        ]
        tsv_path = data_dir / f"rel_{cal_id}.tsv.gz"
        write_gzip_deterministic(tsv_path, "".join(lines).encode("utf-8"))
        total_rows += len(pairs)
        total_bytes += os.path.getsize(tsv_path)

        cal_entry: dict[str, object] = {
            "id": cal_id,
            "name": cal_name,
        }
        if lunar_note:
            cal_entry["lunarNote"] = lunar_note
        catalog_calendars.append(cal_entry)

    catalog = {
        "version": 1,
        "source": f"vacanza/holidays@{PINNED_VERSION}",
        "firstYear": FIRST_YEAR,
        "lastYear": LAST_YEAR,
        "countries": catalog_countries,
        "calendars": catalog_calendars,
    }
    (out_dir / "catalog.json").write_text(
        json.dumps(catalog, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    write_notice(out_dir, PINNED_VERSION)

    print(
        f"Generated {len(catalog_countries)} countries and "
        f"{len(catalog_calendars)} calendars ({FIRST_YEAR}-{LAST_YEAR}): "
        f"{total_rows} rows, {total_bytes / 1024:.1f} KiB compressed."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
