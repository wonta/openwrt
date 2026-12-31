#!/usr/bin/env python3
"""Keep a verified-final static FIT checkpoint as a diagnosis only.
Never promotes, installs, or publishes a firmware or accesses any device.
"""
import argparse, hashlib, json, os, pathlib, re, shutil, stat, tempfile

P = pathlib.Path
FIT = "CKB01-persistent-UNVERIFIED-FIT-do-not-install.itb"
AUDIT = "persistent-audit-static.txt"
STATUS = "UNVERIFIED-STATUS.json"
SUMS = "SHA256SUMS"
FILES = {FIT, AUDIT, STATUS}
CAP = 35000000

def require(condition, message):
    if not condition:
        raise SystemExit(message)

def regular(path):
    return stat.S_ISREG(path.lstat().st_mode) and path.stat().st_size > 0

def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()

def identity():
    commit = os.environ.get("GITHUB_SHA", "")
    run = os.environ.get("GITHUB_RUN_ID", "")
    attempt = os.environ.get("GITHUB_RUN_ATTEMPT", "")
    require(re.fullmatch(r"[0-9a-f]{40}", commit), "Missing/invalid commit")
    require(run.isascii() and run.isdecimal() and attempt.isascii() and attempt.isdecimal(),
            "Missing/invalid run identity")
    return {"repository_commit": commit, "run_id": run, "run_attempt": attempt,
            "version": f"persistent-candidate-{run}-{attempt}"}

def static_audit(path, fit):
    require(regular(fit) and 0 < fit.stat().st_size < CAP, "Final FIT is missing/invalid")
    require(regular(path), "Missing static FIT audit")
    lines = path.read_text(encoding="utf8").splitlines()
    match = [line for line in lines if line.startswith("FIT SHA256: ")]
    require(match == [f"FIT SHA256: {digest(fit)}"], "Static FIT SHA mismatch")
    require(any(line.startswith("Device: ") and "oppo,ckb01" in line.split(":",1)[1].split() for line in lines),
            "Static audit does not identify CKB01")
    require(any(line.startswith("Offline inspection only.") for line in lines),
            "Unrecognized static audit marker")

def check(root):
    require(root.is_dir() and not root.is_symlink(), "Missing diagnostic directory")
    require({p.name for p in root.iterdir()} == FILES | {SUMS}, "Diagnostic file set differs")
    for name in FILES | {SUMS}:
        require(regular(root / name), f"Not a nonempty regular file: {name}")
    hashes = {}
    for line in (root / SUMS).read_text().splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  ([A-Za-z0-9_.-]+)", line)
        require(match and match[2] not in hashes, "Invalid/duplicate diagnostic checksum")
        hashes[match[2]] = match[1]
    require(set(hashes) == FILES, "Wrong diagnostic checksum set")
    for name, expected in hashes.items():
        require(digest(root / name) == expected, f"Diagnostic SHA mismatch: {name}")
    static_audit(root / AUDIT, root / FIT)
    status = json.loads((root / STATUS).read_text())
    expected = {**identity(), "kind": "STATIC_FINAL_FIT_CHECKPOINT_DIAGNOSTIC_ONLY",
                "static_fit_passed": True, "network_fixture_status": "NOT_CERTIFIED_BY_THIS_CHECKPOINT",
                "hardware_validation": "not_performed", "installation": "NOT_FOR_INSTALL",
                "publication": "NOT_A_RELEASE_CANDIDATE", "fit_sha256": hashes[FIT],
                "fit_size_bytes": (root / FIT).stat().st_size}
    require(status == expected, "Diagnostic identity/status differs")
    print(f"Verified NOT_FOR_INSTALL diagnosis only: {expected['fit_size_bytes']} bytes; {hashes[FIT]}")

def stage(fit, audit, destination):
    require(not destination.exists() and not destination.is_symlink(),
            "Refusing to overwrite existing diagnosis")
    require(destination.parent.is_dir() and not destination.parent.is_symlink(),
            "Diagnostic parent must be an existing ordinary directory")
    static_audit(audit, fit)
    ident = identity()
    tmp = P(tempfile.mkdtemp(prefix=".verified-fit-diag-", dir=destination.parent))
    try:
        shutil.copyfile(fit, tmp / FIT)
        shutil.copyfile(audit, tmp / AUDIT)
        record = {**ident, "kind": "STATIC_FINAL_FIT_CHECKPOINT_DIAGNOSTIC_ONLY",
                  "static_fit_passed": True, "network_fixture_status": "NOT_CERTIFIED_BY_THIS_CHECKPOINT",
                  "hardware_validation": "not_performed", "installation": "NOT_FOR_INSTALL",
                  "publication": "NOT_A_RELEASE_CANDIDATE", "fit_sha256": digest(tmp / FIT),
                  "fit_size_bytes": (tmp / FIT).stat().st_size}
        (tmp / STATUS).write_text(json.dumps(record, sort_keys=True, indent=2) + "\n")
        (tmp / SUMS).write_text("".join(f"{digest(tmp / n)}  {n}\n" for n in sorted(FILES)))
        check(tmp)
        require(not destination.exists() and not destination.is_symlink(), "Diagnosis now exists")
        tmp.rename(destination)
    finally:
        if tmp.exists():
            shutil.rmtree(tmp)

ap = argparse.ArgumentParser()
sub = ap.add_subparsers(dest="mode", required=True)
st = sub.add_parser("stage")
st.add_argument("fit", type=P); st.add_argument("audit", type=P); st.add_argument("directory", type=P)
ck = sub.add_parser("check")
ck.add_argument("directory", type=P)
args = ap.parse_args()
if args.mode == "stage":
    stage(args.fit, args.audit, args.directory)
else:
    check(args.directory)
