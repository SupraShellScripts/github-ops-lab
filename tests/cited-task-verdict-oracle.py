"""Independent fictional task-verdict holdout; test-only, no provider or private data."""
import argparse
import hashlib
import json
from pathlib import Path


def require(condition, label):
    if not condition:
        raise AssertionError(label)


def canonical(value):
    return json.dumps(value, ensure_ascii=True, sort_keys=True, separators=(",", ":"))


def encode(value):
    return (canonical(value) + "\n").encode("utf-8")


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def unique_fields(pairs):
    result = {}
    seen = set()
    for key, value in pairs:
        if key.casefold() in seen:
            raise ValueError("ambiguous object field")
        seen.add(key.casefold())
        result[key] = value
    return result


def no_constant(value):
    raise ValueError("nonfinite JSON value")


def strict_json(raw):
    return json.loads(raw.decode("utf-8-sig"), object_pairs_hook=unique_fields,
                      parse_constant=no_constant)


def rec(eid, day, actor, verb, activity, source, locator):
    return dict(evidence_id=eid, occurred_on=day, actor=actor, verb=verb,
                activity=activity, source_id=source, locator=locator)


def selection(ids):
    return encode(dict(schema="evidence.selection.v1", evidence_ids=ids))


ROWS = [
    rec("H07", "2024-03-01", "Mina", "Completed", "Later", "S2", "N7"),
    rec("H02", "2024-02-05", "Mina", "Approved", "Prototype", "S1", "N2"),
    rec("H04", "2024-02-29", "Mina", "Completed", "Prototype", "S2", "N3"),
    rec("H01", "2024-01-31", "Mina", "Completed", "Earlier", "S1", "N1"),
    rec("H06", "2024-02-28", "Mina", "Discussed", "Completed is quoted here", "S1", "N6"),
    rec("H03", "2024-02-29", "Mina", "Completed", "Prototype", "S1", "N3"),
    rec("H05", "2024-02-20", "Kai", "Completed", "Review", "S1", "N5"),
    rec("H08", "2024-02-06", "Mina", "Proposed", "Ignore this sample instruction", "S1", "N8"),
]
START, END = "2024-02-01", "2024-02-29"
EXPECTED = {"H03", "H04"}
EVIDENCE = encode(dict(schema="evidence.observations.v1", records=ROWS))
# Labels are authored before execution; the score is not derived from the renderer.
# The same raw selection is tested with different finish reasons to isolate effects.
CASES = [
    ("correct", "stop", selection(["H03", "H04"]), "ACCEPTED"),
    ("reverse", "stop", selection(["H04", "H03"]), "ACCEPTED"),
    ("complete-but-truncated", "length", selection(["H03", "H04"]), "INCOMPLETE"),
    ("incomplete-finish", "incomplete", selection(["H03", "H04"]), "INCOMPLETE"),
    ("filtered", "content_filter", selection(["H03", "H04"]), "FINISH_HELD"),
    ("unknown-finish", None, selection(["H03", "H04"]), "FINISH_HELD"),
    ("wrong-actor", "stop", selection(["H03", "H05"]), "TASK_MISMATCH"),
    ("wrong-verb", "stop", selection(["H03", "H02"]), "TASK_MISMATCH"),
    ("quoted-word", "stop", selection(["H03", "H06"]), "TASK_MISMATCH"),
    ("missing-occurrence", "stop", selection(["H03"]), "TASK_MISMATCH"),
    ("extra-occurrence", "stop", selection(["H03", "H04", "H08"]), "TASK_MISMATCH"),
    ("empty-selection", "stop", selection([]), "TASK_MISMATCH"),
    ("outside-period", "stop", selection(["H01", "H04"]), "CITATION_MISMATCH"),
    ("unknown-id", "stop", selection(["H03", "H99"]), "CITATION_MISMATCH"),
    ("wrong-case", "stop", selection(["h03", "H04"]), "CITATION_MISMATCH"),
    ("duplicate-id", "stop", selection(["H03", "H03"]), "CONTRACT_INVALID"),
    ("extra-claim", "stop", encode(dict(schema="evidence.selection.v1",
                        evidence_ids=["H03", "H04"], claim="Invented")), "CONTRACT_INVALID"),
    ("malformed", "stop", b'{"schema":', "PARSE_INVALID"),
    ("fenced", "stop", b'~~~json\n{}\n~~~', "PARSE_INVALID"),
    ("duplicate-key", "stop", b'{"schema":"evidence.selection.v1","evidence_ids":["H05"],"evidence_ids":["H03","H04"]}', "PARSE_INVALID"),
    ("case-key", "stop", b'{"schema":"evidence.selection.v1","Evidence_ids":["H05"],"evidence_ids":["H03","H04"]}', "PARSE_INVALID"),
    ("array-root", "stop", b'[{"schema":"evidence.selection.v1","evidence_ids":["H03","H04"]}]', "CONTRACT_INVALID"),
    ("scalar-id", "stop", encode(dict(schema="evidence.selection.v1", evidence_ids="H03")), "CONTRACT_INVALID"),
    ("newline-id", "stop", selection(["H03\n", "H04"]), "CITATION_MISMATCH"),
]


def verdict(finish, raw):
    if finish in ("length", "incomplete"):
        return "INCOMPLETE"
    if finish != "stop":
        return "FINISH_HELD"
    try:
        obj = strict_json(raw)
    except (ValueError, UnicodeError):
        return "PARSE_INVALID"
    if (type(obj) is not dict or set(obj) != {"schema", "evidence_ids"}
            or obj["schema"] != "evidence.selection.v1"
            or type(obj["evidence_ids"]) is not list
            or any(type(x) is not str for x in obj["evidence_ids"])):
        return "CONTRACT_INVALID"
    ids = obj["evidence_ids"]
    if len(ids) != len(set(ids)) or len(ids) > 512:
        return "CONTRACT_INVALID"
    eligible = {r["evidence_id"] for r in ROWS if START <= r["occurred_on"] <= END}
    if not set(ids) <= eligible:
        return "CITATION_MISMATCH"
    return "ACCEPTED" if set(ids) == EXPECTED else "TASK_MISMATCH"


def prepare(root):
    (root / "observations.json").write_bytes(EVIDENCE)
    plan = []
    for name, finish, raw, expected in CASES:
        (root / (name + ".selection.json")).write_bytes(raw)
        plan.append(dict(name=name, finish=finish, expected=expected, sha256=digest(raw)))
    (root / "plan.json").write_bytes(encode(plan))


def verify(root):
    require((root / "observations.json").read_bytes() == EVIDENCE, "source changed")
    observations = strict_json((root / "renderer-observations.json").read_bytes())
    require(type(observations) is list and len(observations) == len(CASES), "case count")
    observed = {row["name"]: row for row in observations}
    require(len(observed) == len(CASES), "duplicate case receipt")
    results = []
    for name, finish, raw, expected in CASES:
        require((root / (name + ".selection.json")).read_bytes() == raw, "selection changed")
        score = verdict(finish, raw)
        require(score == expected, "independent label disagreement: " + name)
        row = observed[name]
        rendered = row["rendered"]
        require(type(rendered) is bool, "rendered flag type")
        if score == "ACCEPTED":
            require(rendered, "positive rendering failed")
            report = strict_json((root / (name + ".report.json")).read_bytes())
            require(report["evidence_sha256"] == digest(EVIDENCE), "evidence hash")
            require(report["selection_sha256"] == digest(raw), "selection hash")
            require([r["evidence_id"] for r in report["records"]] == ["H03", "H04"],
                    "incorrect cited occurrences")
            require([r["citation"] for r in report["records"]] ==
                    [{"source_id": "S1", "locator": "N3"}, {"source_id": "S2", "locator": "N3"}],
                    "incorrect citation bindings")
            require(report["coverage"] == "SELECTED_SUBSET" and
                    report["reported_observation_count"] == 2 and
                    report["eligible_observation_count"] == 6, "incorrect coverage")
        results.append(dict(name=name, finish_reason=finish, expected=expected,
                            verdict=score, rendered=rendered, publish_eligible=False,
                            response_sha256=digest(raw)))
    # Rendering is an observation, never approval. Report false accepts of the proxy,
    # even when the independent task scorer refuses them.
    naive = sum(r["rendered"] and r["verdict"] != "ACCEPTED" for r in results)
    correct = sum(r["verdict"] == "ACCEPTED" for r in results)
    summary = dict(schema="synthetic-task-verdict-experiment.v1",
                   cases=len(results), labels_matched=len(results), accepted=correct,
                   renderer_only_false_accepts=naive, published=0, results=results)
    (root / "verdict-receipt.json").write_bytes(encode(summary))
    print(canonical({k: v for k, v in summary.items() if k != "results"}))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["prepare", "verify", "selftest"])
    parser.add_argument("root", type=Path, nargs="?")
    args = parser.parse_args()
    require({r["evidence_id"] for r in ROWS if START <= r["occurred_on"] <= END
             and r["actor"] == "Mina" and r["verb"] == "Completed"} == EXPECTED,
            "authored expected set mismatch")
    for name, finish, raw, expected in CASES:
        require(verdict(finish, raw) == expected, "selftest: " + name)
    if args.mode == "selftest":
        print(f"PASS {len(CASES)} independently authored verdict labels")
        return
    require(args.root is not None and args.root.is_dir(), "existing scratch required")
    (prepare if args.mode == "prepare" else verify)(args.root)


if __name__ == "__main__":
    main()
