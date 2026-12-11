from __future__ import annotations

import json
import re
from collections import Counter
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]

SWIFT_SPECIFIER = re.compile(
    r"%%|%#@(?P<sub>\w+)@|(?P<arg>%arg)\b|%(?:(?P<position>[1-9]\d*)\$)?"
    r"(?P<kind>[-+#0']*\d*(?:\.\d+)?(?:hh|ll|[hljztL])?[@diouxXfFeEgGaAcsp])"
)


def _catalogs() -> list[Path]:
    found = sorted(p for p in (ROOT / "app").rglob("*.xcstrings") if ".build" not in p.parts)
    if not found:
        raise ValueError("No .xcstrings catalogs found under app/")
    return found


def _swift_fields(message: str, substitutions: dict[str, Any] | None = None) -> Counter[tuple[int, str]]:
    fields: Counter[tuple[int, str]] = Counter()
    direct = 0
    positional = False
    for match in SWIFT_SPECIFIER.finditer(message):
        if match["arg"] is not None:
            fields[(0, "arg")] += 1
            continue
        sub_name = match["sub"]
        if sub_name is not None:
            if not substitutions or sub_name not in substitutions:
                raise ValueError(f"Unknown substitution {sub_name!r} in {message!r}")
            sub = substitutions[sub_name]
            fields[(int(sub["argNum"]), str(sub["formatSpecifier"]))] += 1
            continue
        kind = match["kind"]
        if kind is None:
            continue
        position = match["position"]
        if position is None:
            direct += 1
        else:
            positional = True
        fields[(int(position) if position else direct, kind)] += 1
    if positional and direct:
        raise ValueError(f"Mixed positional and sequential Swift placeholders in {message!r}")
    return fields


def _check_unit(
    path: Path,
    key: str,
    source: str,
    unit: dict[str, Any] | None,
    label: str,
    en_subs: dict[str, Any] | None = None,
    de_subs: dict[str, Any] | None = None,
    allow_omitted: bool = False,
) -> None:
    if not unit or unit.get("state") != "translated":
        raise ValueError(f"{path.relative_to(ROOT)}: missing German translation for {key!r} ({label})")
    value = unit.get("value")
    if not isinstance(value, str) or (source.strip() and not value.strip()):
        raise ValueError(f"{path.relative_to(ROOT)}: empty German translation for {key!r} ({label})")
    en_fields = _swift_fields(source, en_subs)
    de_fields = _swift_fields(value, de_subs)
    if allow_omitted:
        if not (de_fields <= en_fields):
            raise ValueError(f"{path.relative_to(ROOT)}: German placeholders differ for {key!r} ({label})")
    elif en_fields != de_fields:
        raise ValueError(f"{path.relative_to(ROOT)}: German placeholders differ for {key!r} ({label})")


def _check_substitutions(path: Path, key: str, en_subs: dict[str, Any], de_subs: dict[str, Any]) -> None:
    for name in sorted(set(en_subs) | set(de_subs)):
        if name not in de_subs:
            raise ValueError(f"{path.relative_to(ROOT)}: missing German substitution {name!r} for {key!r}")
        en_sub = en_subs.get(name, {})
        de_plural = de_subs[name].get("variations", {}).get("plural", {})
        en_plural = en_sub.get("variations", {}).get("plural", {})
        for form in ("one", "other"):
            source = en_plural.get(form, {}).get("stringUnit", {}).get("value", "%arg")
            unit = de_plural.get(form, {}).get("stringUnit")
            _check_unit(path, key, source, unit, f"substitution.{name}.{form}", allow_omitted=(form == "one"))


def _check_catalog(path: Path) -> None:
    catalog = json.loads(path.read_text(encoding="utf-8"))
    source_lang = catalog["sourceLanguage"]
    for key, entry in catalog["strings"].items():
        if not key:
            continue
        if entry.get("extractionState") == "stale":
            raise ValueError(f"{path.relative_to(ROOT)}: stale catalog key {key!r}")
        if entry.get("shouldTranslate") is False:
            continue
        localizations = entry.get("localizations", {})
        en = localizations.get(source_lang, {})
        de = localizations.get("de", {})
        if not de:
            raise ValueError(f"{path.relative_to(ROOT)}: missing German translation for {key!r}")
        en_subs = en.get("substitutions")
        de_subs = de.get("substitutions")
        if en_subs or de_subs:
            _check_substitutions(path, key, en_subs or {}, de_subs or {})
        if "variations" in de:
            de_plural = de["variations"].get("plural", {})
            en_plural = en.get("variations", {}).get("plural", {})
            for form in ("one", "other"):
                source = en_plural.get(form, {}).get("stringUnit", {}).get("value", key)
                unit = de_plural.get(form, {}).get("stringUnit")
                _check_unit(path, key, source, unit, f"plural.{form}", en_subs, de_subs, allow_omitted=(form == "one"))
        else:
            source = en.get("stringUnit", {}).get("value", key)
            _check_unit(path, key, source, de.get("stringUnit"), "stringUnit", en_subs, de_subs)


def main() -> None:
    try:
        for path in _catalogs():
            _check_catalog(path)
    except ValueError as exc:
        raise SystemExit(str(exc)) from exc


if __name__ == "__main__":
    main()
