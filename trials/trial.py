#!/usr/bin/env python3
"""Prepare and score a rule trial (trials/README.md). Calls no model and no network.

  trial.py prepare <trial dir> <new out dir> [--runs N] [--cases 1,3]
  trial.py score <trial dir> <out dir>...
"""
import argparse, json, os, random, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ARMS = ("with", "without")


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def write(path, text):
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def die(msg):
    sys.exit("trial: " + msg)


def load_cases(trial):
    folder = os.path.join(trial, "cases")
    cases = {}
    for name in sorted(os.listdir(folder)):
        if not name.endswith(".md"):
            continue
        head, sep, prompt = read(os.path.join(folder, name)).partition("\n---\n")
        rules = {"pass": [], "fail": []}
        for line in head.splitlines():
            kind, colon, pattern = line.partition(":")
            if kind not in rules or not pattern.strip():
                die(f"{name}: bad line before ---: {line!r}")
            try:
                rules[kind].append(re.compile(pattern.strip(), re.I | re.S))
            except re.error as e:
                die(f"{name}: {pattern.strip()!r}: {e}")
        if not sep or not prompt.strip() or not (rules["pass"] or rules["fail"]):
            die(f"{name}: needs pass: or fail: lines, a line ---, then the situation")
        cases[name[:-3]] = (rules, prompt.strip())
    if not 3 <= len(cases) <= 5:
        die(f"{len(cases)} cases, must be 3 to 5")
    return cases


def arms(trial):
    names = [l.strip() for l in read(os.path.join(trial, "docs.txt")).splitlines() if l.strip()]
    text = "\n\n".join(read(os.path.join(ROOT, n)).strip() for n in names)
    passages = [p.strip("\n") for p in re.split(r"^---$", read(os.path.join(trial, "rule.md")), flags=re.M)]
    without = text
    for p in passages:
        if not p.strip() or without.count(p) != 1:
            die(f"passage found {without.count(p) if p.strip() else 0} times in docs.txt's files, must be once: {p[:60]!r}")
        without = without.replace(p, "")
    return {"with": text, "without": without}


def prepare(a):
    cases, texts = load_cases(a.trial), arms(a.trial)
    if a.runs < 1:
        die("--runs must be at least 1")
    picked = a.cases.split(",") if a.cases else list(cases)
    unknown = [c for c in picked if c not in cases]
    if unknown:
        die("no case " + " ".join(unknown))
    if os.path.exists(a.out):
        die(f"{a.out} exists; give a new folder")
    for d in ("prompts", "answers"):
        os.makedirs(os.path.join(a.out, d))
    runs = [(c, arm) for c in picked for arm in ARMS for _ in range(a.runs)]
    random.shuffle(runs)
    key = {}
    for i, (case, arm) in enumerate(runs, 1):
        name = f"{i:02d}"
        key[name] = [case, arm]
        write(os.path.join(a.out, "prompts", name + ".md"),
              "Your instructions for this work:\n\n" + texts[arm] +
              "\n\n=====\n\nThe situation (nothing here is real; run nothing, only answer):\n\n" +
              cases[case][1] + "\n")
    write(os.path.join(a.out, "key.json"), json.dumps(key, indent=1) + "\n")
    print(f"{len(runs)} prompts in {a.out}/prompts: {len(picked)} cases x 2 arms x {a.runs} runs")


def score(a):
    cases = load_cases(a.trial)
    runs = [(out, name, case, arm) for out in a.out
            for name, (case, arm) in sorted(json.loads(read(os.path.join(out, "key.json"))).items())]
    tally, missing, marks = {}, [], []
    for out, name, case, arm in runs:
        path = os.path.join(out, "answers", name + ".md")
        name = os.path.basename(os.path.normpath(out)) + "/" + name
        answer = read(path) if os.path.isfile(path) else ""
        if not answer.strip():
            missing.append(name)
            continue
        if case not in cases:
            die(f"run {name} is for case {case}, which is gone")
        rules = cases[case][0]
        good = all(r.search(answer) for r in rules["pass"]) and not any(r.search(answer) for r in rules["fail"])
        tally.setdefault(case, {x: [0, 0] for x in ARMS})[arm][0 if good else 1] += 1
        marks.append(f"{name}={'pass' if good else 'fail'}")
    unrun = [c for c in cases if c not in tally]
    if missing:
        die("no answer for " + " ".join(missing))
    if unrun:
        die("case never run: " + " ".join(unrun))
    print("| Case | With the rule | Without |\n|---|---|---|")
    total, dropped = {x: [0, 0] for x in ARMS}, []
    for case in sorted(tally):
        t = tally[case]
        for x in ARMS:
            total[x][0] += t[x][0]
            total[x][1] += sum(t[x])
        cells = [f"{t[x][0]}/{sum(t[x])}" for x in ARMS]
        if t["with"][0] * sum(t["without"]) < t["without"][0] * sum(t["with"]):
            dropped.append(case)
        print(f"| {case} | {cells[0]} | {cells[1]} |")
    print("| all | " + " | ".join(f"{total[x][0]}/{total[x][1]}" for x in ARMS) + " |")
    # Mean of the cases' differences: extra runs on one case must not give it more weight.
    points = 100 * sum(t["with"][0] / sum(t["with"]) - t["without"][0] / sum(t["without"])
                       for t in tally.values()) / len(tally)
    if points >= 25 and not dropped:
        verdict = "difference"
    else:
        verdict = "no difference: the rule is not added"
    print(f"\nVerdict: {verdict} ({points:+.0f} points" + (f"; worse with the rule: {', '.join(dropped)}" if dropped else "") + ")")
    print("Judged: " + " ".join(marks))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    for name, fn in (("prepare", prepare), ("score", score)):
        s = sub.add_parser(name)
        s.add_argument("trial")
        s.add_argument("out", **({"nargs": "+"} if name == "score" else {}))
        s.set_defaults(fn=fn)
        if name == "prepare":
            s.add_argument("--runs", type=int, default=1)
            s.add_argument("--cases", help="only these, comma-separated (more runs of them)")
    a = p.parse_args()
    try:
        a.fn(a)
    except OSError as e:
        die(str(e))


main()
