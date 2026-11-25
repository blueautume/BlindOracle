#!/usr/bin/env python3
"""Build the offline world city catalog from official GeoNames dump files."""

import argparse
from collections import defaultdict
from datetime import date
import hashlib
import io
import json
from pathlib import Path
import sqlite3
import unicodedata
import zipfile
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError


ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "Resources" / "Locations" / "world-cities.sqlite"
SOURCE_URL = "https://download.geonames.org/export/dump/"
SOURCES = ("cities500.zip", "countryInfo.txt", "admin1CodesASCII.txt", "admin2Codes.txt", "alternateNamesV2.zip")
EXISTING_REGIONS = {"CN", "HK", "MO", "TW"}
SCHEMA_VERSION = 1


def search_key(value):
    parts = []
    for char in unicodedata.normalize("NFKD", value).casefold():
        if char in "'’ʼ":
            continue
        category = unicodedata.category(char)[0]
        if category in {"L", "N"}:
            parts.append(char)
        elif category != "M":
            parts.append(" ")
    return " ".join("".join(parts).split())


def lines(path, member=None):
    if member:
        with zipfile.ZipFile(path) as archive, archive.open(member) as stream:
            yield from io.TextIOWrapper(stream, encoding="utf-8")
    else:
        with path.open(encoding="utf-8") as stream:
            yield from stream


def columns(line):
    return line.rstrip("\r\n").split("\t")


def admin_names(path):
    return {code: (name.strip(), ascii_name.strip())
            for code, name, ascii_name, _ in map(columns, lines(path))}


def city_rows(directory):
    zones = set()
    rows = []
    for row in map(columns, lines(directory / "cities500.zip", "cities500.txt")):
        if len(row) != 19:
            raise ValueError(f"Unexpected GeoNames record shape: {row[:3]}")
        if row[8] in EXISTING_REGIONS:
            continue
        lat, lon = map(float, row[4:6])
        if not (-90 <= lat <= 90 and -180 <= lon <= 180):
            raise ValueError(f"Invalid WGS84 coordinate for GeoNames ID {row[0]}")
        if row[17] not in zones:
            try:
                ZoneInfo(row[17])
            except (ValueError, ZoneInfoNotFoundError) as error:
                raise ValueError(f"Unsupported IANA zone for GeoNames ID {row[0]}: {row[17]}") from error
            zones.add(row[17])
        rows.append(row)
    return sorted(rows, key=lambda row: int(row[0])), zones


def alternate_names(directory, local_languages):
    """Index selected current names in local languages, English and Chinese."""
    chinese_order = {"zh-hans": 0, "zh-cn": 1, "zh": 2, "zh-sg": 3, "zh-hant": 4, "zh-tw": 5, "zh-hk": 6}
    aliases = defaultdict(set)
    labels = {}
    for line in lines(directory / "alternateNamesV2.zip", "alternateNamesV2.txt"):
        fields = columns(line)
        if len(fields) < 8 or fields[1] not in local_languages or fields[6] == "1" or fields[7] == "1":
            continue
        if len(fields) > 9 and fields[9] and fields[9] != "now":
            continue
        alias_id, city_id, language, value, preferred, short = fields[:6]
        language = language.lower()
        value = value.strip()
        if not value or len(value) > 100:
            continue
        if language in chinese_order:
            if not any("\u3400" <= char <= "\u9fff" for char in value):
                continue
            aliases[city_id].add(value)
            if chinese_order[language] <= chinese_order["zh-sg"]:
                choice = (chinese_order[language], preferred != "1", short == "1", int(alias_id), value)
                if city_id not in labels or choice < labels[city_id]:
                    labels[city_id] = choice
        elif language.split("-")[0] in local_languages[city_id] and (preferred == "1" or short == "1"):
            aliases[city_id].add(value)
    return aliases, {key: value[-1] for key, value in labels.items()}


def database_rows(directory):
    raw, zones = city_rows(directory)
    country_codes = {row[8] for row in raw}
    country_rows = {row[0]: row for row in map(columns, lines(directory / "countryInfo.txt"))
                    if row[0] in country_codes}
    if country_codes - country_rows.keys():
        raise ValueError(f"Missing country metadata: {sorted(country_codes - country_rows.keys())}")
    countries = {code: row[4] for code, row in country_rows.items()}
    languages = {code: {"en", *(value.lower().split("-")[0] for value in row[15].split(",") if value)}
                 for code, row in country_rows.items()}
    admin1 = admin_names(directory / "admin1CodesASCII.txt")
    admin2 = admin_names(directory / "admin2Codes.txt")
    aliases, chinese = alternate_names(directory, {row[0]: languages[row[8]] for row in raw})
    timezone_ids = {zone: index for index, zone in enumerate(sorted(zones), 1)}
    area_ids = {}
    cities = []
    names = []
    for row in raw:
        geoname_id, name, ascii_name = row[:3]
        city_id = int(geoname_id)
        country, division1, division2 = row[8], row[10], row[11]
        area1 = admin1.get(f"{country}.{division1}", ("", ""))
        area2 = admin2.get(f"{country}.{division1}.{division2}", ("", ""))
        labels = dict.fromkeys(label for label in (area2[0], area1[0]) if label and search_key(label) != search_key(name))
        qualifiers = {search_key(value) for value in (*area1, *area2, countries[country], country)}
        if country in {"US", "CA", "AU"} and division1.isalpha():
            qualifiers.add(search_key(division1))
        if country == "US":
            qualifiers.add("usa")
        if country == "GB":
            qualifiers.add("uk")
        area = (", ".join(labels), "|" + "|".join(sorted(qualifiers - {""})) + "|")
        area_id = area_ids.setdefault(area, len(area_ids) + 1)
        cities.append((city_id, name, chinese.get(geoname_id), area_id, country,
                       float(row[4]), float(row[5]), timezone_ids[row[17]], int(row[14])))
        for key in sorted({search_key(value) for value in (name, ascii_name, *aliases.get(geoname_id, ()))} - {""}):
            names.append((key, city_id))
    return countries, cities, names, timezone_ids, area_ids


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            checksum.update(block)
    return checksum.hexdigest()


def build(directory, output, snapshot_date):
    countries, cities, names, zones, areas = database_rows(directory)
    output.parent.mkdir(parents=True, exist_ok=True)
    temp = output.with_suffix(".temp")
    temp.unlink(missing_ok=True)
    try:
        db = sqlite3.connect(temp)
        try:
            db.executescript(f"""
                PRAGMA user_version = {SCHEMA_VERSION};
                PRAGMA page_size = 4096;
                CREATE TABLE country (code TEXT PRIMARY KEY, name TEXT NOT NULL) WITHOUT ROWID;
                CREATE TABLE area (id INTEGER PRIMARY KEY, name TEXT NOT NULL, qualifiers TEXT NOT NULL);
                CREATE TABLE zone (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
                CREATE TABLE city (
                    id INTEGER PRIMARY KEY, name TEXT NOT NULL, localized_name TEXT, area_id INTEGER NOT NULL,
                    country_code TEXT NOT NULL, latitude REAL NOT NULL, longitude REAL NOT NULL,
                    zone_id INTEGER NOT NULL, population INTEGER NOT NULL
                );
                CREATE TABLE city_name (
                    key TEXT NOT NULL, city_id INTEGER NOT NULL, PRIMARY KEY (key, city_id)
                ) WITHOUT ROWID;
            """)
            with db:
                db.executemany("INSERT INTO country VALUES (?, ?)", sorted(countries.items()))
                db.executemany("INSERT INTO area VALUES (?, ?, ?)", ((index, *area) for area, index in areas.items()))
                db.executemany("INSERT INTO zone VALUES (?, ?)", ((index, zone) for zone, index in zones.items()))
                db.executemany("INSERT INTO city VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", cities)
                db.executemany("INSERT INTO city_name VALUES (?, ?)", sorted(names))
                db.execute("CREATE INDEX city_country_rank ON city(country_code, population DESC, id)")
            db.execute("VACUUM")
            if db.execute("PRAGMA quick_check").fetchone() != ("ok",):
                raise ValueError("Generated SQLite catalog failed its integrity check")
        finally:
            db.close()
        manifest = {
            "source": "GeoNames",
            "license": "https://creativecommons.org/licenses/by/4.0/",
            "snapshot_date": snapshot_date.isoformat(),
            "schema_version": SCHEMA_VERSION,
            "excluded_region_codes": sorted(EXISTING_REGIONS),
            "countries_and_regions": len(countries),
            "cities_and_localities": len(cities),
            "timezone_identifiers": len(zones),
            "search_keys": len(names),
            "chinese_display_names": sum(bool(row[2]) for row in cities),
            "database_sha256": digest(temp),
            "database_bytes": temp.stat().st_size,
            "inputs": {name: {"url": SOURCE_URL + name, "sha256": digest(directory / name)} for name in SOURCES},
        }
        temp.replace(output)
        output.with_suffix(".manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        print(f"{len(cities):,} cities and localities, {len(countries):,} regions, {len(zones):,} timezones; {output.stat().st_size:,} bytes")
    finally:
        temp.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="directory containing the official files listed in the manifest")
    parser.add_argument("--output", type=Path, default=OUTPUT)
    parser.add_argument("--snapshot-date", type=date.fromisoformat, required=True)
    args = parser.parse_args()
    build(args.directory, args.output, args.snapshot_date)


if __name__ == "__main__":
    main()
