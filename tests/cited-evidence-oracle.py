"""Independent test-only oracle for the public evidence-report.v1 contract."""
import argparse
import copy
import hashlib
import json
from pathlib import Path


def require(ok, label):
    if not ok:
        raise AssertionError(label)


def canonical(obj):
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def encode(obj):
    return (canonical(obj) + "\n").encode("utf-8")


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def unique_object(items):
    result = {}
    for key, value in items:
        require(key not in result, "duplicate JSON key")
        result[key] = value
    return result


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8-sig"),
                      object_pairs_hook=unique_object)


def row(eid, day, actor, verb, activity, source, locator):
    return dict(evidence_id=eid, occurred_on=day, actor=actor, verb=verb,
                activity=activity, source_id=source, locator=locator)


def fixtures():
    rows = [
        row("E006", "2024-03-01", "Casey", "Observed", "Outside after", "S2", "N6"),
        row("E004", "2024-02-29", "Casey", "Completed", "Reviewed prototype", "S2", "N3"),
        row("E001", "2024-02-01", "Mina", "Proposed", "Proposed prototype", "S1", "N1"),
        row("E005", "2024-01-31", "Mina", "Observed", "Outside before", "S1", "N5"),
        row("E003", "2024-02-29", "Casey", "Completed", "Reviewed prototype", "S1", "N3"),
        row("E002", "2024-02-14", "Mina", "Approved",
            "Pr\u00fcfung \u0e01\u0e32\u0e23", "S1", "N2"),
    ]
    doc = dict(schema="evidence.observations.v1", records=rows)
    files = {"observations.json": encode(doc)}
    for name, ids in [("selected", ["E004", "E001"]), ("empty", []),
                      ("single", ["E002"])]:
        files[name + ".selection.json"] = encode(
            dict(schema="evidence.selection.v1", evidence_ids=ids))
    cases = [
        ("full", "2024-02-01", "2024-02-29", "Monthly", None,
         ["E001", "E002", "E003", "E004"], 4),
        ("selected", "2024-02-01", "2024-02-29", "Monthly", "selected",
         ["E001", "E004"], 4),
        ("empty", "2024-02-01", "2024-02-29", "Monthly", "empty", [], 4),
        ("single", "2024-02-01", "2024-02-29", "Monthly", "single", ["E002"], 4),
        ("no-range", "2024-04-01", "2024-04-01", "Custom", None, [], 0),
    ]
    return files, {r["evidence_id"]: r for r in rows}, cases


LIMITS = [
    "Structured input only; no PST extraction or source completeness claim.",
    "Records are observations, not independently established outcomes or personal performance metrics.",
]


def expected(case, files, rows):
    name, start, end, period, selection, ids, eligible = case
    records = []
    for eid in ids:
        r = rows[eid]
        records.append(dict(evidence_id=eid, occurred_on=r["occurred_on"],
                            actor=r["actor"], verb=r["verb"], activity=r["activity"],
                            citation=dict(source_id=r["source_id"], locator=r["locator"])))
    return dict(schema="evidence.report.v1", period=period, period_start=start,
                period_end=end, evidence_sha256=sha(files["observations.json"]),
                selection_sha256=(sha(files[selection + ".selection.json"])
                                  if selection is not None else None),
                eligible_observation_count=eligible, reported_observation_count=len(ids),
                coverage=("ALL_ELIGIBLE_OBSERVATIONS" if len(ids) == eligible
                          else "SELECTED_SUBSET"), records=records, limitations=LIMITS)


def expected_markdown(report):
    # These fixtures contain plain text, not Markdown syntax in record fields.
    lines = ["# " + report["period"] + " evidence report", "",
             "Period: " + report["period_start"] + " through " + report["period_end"],
             "", "Coverage: " + report["coverage"] + " (" +
             str(report["reported_observation_count"]) + " of " +
             str(report["eligible_observation_count"]) + " eligible observations)", ""]
    for r in report["records"]:
        c = r["citation"]
        lines.append("- {occurred_on} | {actor} | {verb} | {activity} [{evidence_id}]"
                     " (source: {source} / {locator})".format(
                         **r, source=c["source_id"], locator=c["locator"]))
    return lines + ["", "## Limitations"] + ["- " + item for item in LIMITS]


def check_report(got, wanted):
    require(canonical(got) == canonical(wanted), "report contract or evidence mismatch")


def comparator_controls(wanted):
    changes = [
        lambda x: x["records"][0].update(actor="Other"),
        lambda x: x["records"][0]["citation"].update(locator="N999"),
        lambda x: x.update(coverage="ALL_ELIGIBLE_OBSERVATIONS"),
        lambda x: x.update(evidence_sha256="0" * 64),
        lambda x: x.update(selection_sha256=None),
        lambda x: x.update(eligible_observation_count=2),
        lambda x: x["records"].reverse(),
        lambda x: x.update(unreviewed_claim="Invented outcome"),
        lambda x: x.update(reported_observation_count=True),
    ]
    for change in changes:
        mutated = copy.deepcopy(wanted)
        change(mutated)
        try:
            check_report(mutated, wanted)
        except AssertionError:
            continue
        raise AssertionError("independent oracle accepted a mutated report")
    return len(changes)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["generate", "verify", "selftest"])
    parser.add_argument("root", type=Path, nargs="?")
    args = parser.parse_args()
    files, rows, cases = fixtures()
    controls = comparator_controls(expected(cases[1], files, rows))
    if args.mode == "selftest":
        print(f"PASS {controls} independent comparator negative controls")
        return
    require(args.root is not None and args.root.is_dir(), "existing test root required")
    root = args.root
    if args.mode == "generate":
        for name, raw in files.items():
            with (root / name).open("xb") as f:
                f.write(raw)
        print("Generated four immutable fictional fixture files")
        return
    for name, raw in files.items():
        require((root / name).read_bytes() == raw, "fixture changed: " + name)
    checked = []
    for case in cases:
        name = case[0]
        wanted = expected(case, files, rows)
        for suffix in ["", "-repeat"]:
            check_report(read_json(root / (name + suffix + ".json")), wanted)
            lines = (root / (name + suffix + ".md")).read_text(
                encoding="utf-8-sig").splitlines()
            require(lines == expected_markdown(wanted), "Markdown mismatch: " + name + suffix)
        checked.append(dict(case=name, records=len(wanted["records"]), status="PASS"))
    summary = dict(schema="synthetic-report-oracle.v1", status="PASS",
                   cases=checked, json_checks=2 * len(cases), markdown_checks=2 * len(cases),
                   unchanged_fixtures=len(files), negative_controls=controls)
    (root / "oracle-summary.json").write_bytes(encode(summary))
    print(canonical(summary))


if __name__ == "__main__":
    main()
