"""Read SonarQube results through its web API, for the CI jobs.

usage: sonar.py summary <project-key> <token-dir>          print the gate and the measures
       sonar.py expect-blocked <project-key> <token-dir>   check the planted code was caught
"""

import json
import os
import sys
import urllib.parse
import urllib.request
from pathlib import Path

HOST = os.environ.get("SONAR_HOST_URL", "http://localhost:9000")
MQR_METRICS = [
    "ncloc",
    "coverage",
    "software_quality_security_issues",
    "software_quality_reliability_issues",
    "software_quality_maintainability_issues",
    "security_hotspots",
    "duplicated_lines_density",
]
STANDARD_METRICS = [
    "ncloc",
    "coverage",
    "vulnerabilities",
    "bugs",
    "code_smells",
    "security_hotspots",
    "duplicated_lines_density",
]
PLANTED_RULES = {
    "python:S4830": "TLS certificate checks turned off",
    "python:S5445": "predictable temporary file name",
}


def get(path: str, token: str, **params: str) -> dict:
    url = f"{HOST}/api/{path}?{urllib.parse.urlencode(params)}"
    # HOST is our own SonarQube (http or https), never a user-supplied URL
    request = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})  # noqa: S310
    with urllib.request.urlopen(request, timeout=30) as response:  # noqa: S310
        return json.load(response)


def read_tokens(token_dir: str) -> tuple[str, str]:
    folder = Path(token_dir)
    return (folder / "api").read_text().strip(), (folder / "security_metric").read_text().strip()


def gate(key: str, token: str) -> dict:
    return get("qualitygates/project_status", token, projectKey=key)["projectStatus"]


def summary(key: str, token_dir: str) -> int:
    token, security_metric = read_tokens(token_dir)
    metrics = MQR_METRICS if security_metric.startswith("software_quality") else STANDARD_METRICS
    component = get("measures/component", token, component=key, metricKeys=",".join(metrics))
    values = {m["metric"]: m.get("value", "") for m in component["component"]["measures"]}
    status = gate(key, token)
    lines = [f"### SonarQube: {key}", "", f"Quality gate: **{status['status']}**", ""]
    lines += ["| Gate condition | Actual | Fails if |", "|---|---|---|"]
    for c in status["conditions"]:
        rule = f"{c['comparator']} {c['errorThreshold']}"
        lines.append(f"| {c['metricKey']} ({c['status']}) | {c.get('actualValue', '')} | {rule} |")
    lines += ["", "| Measure | Value |", "|---|---|"]
    lines += [f"| {m} | {values.get(m, '-')} |" for m in metrics]
    issues = get("issues/search", token, componentKeys=key, issueStatuses="OPEN", ps="50")
    lines += ["", f"Open issues: {issues['total']}", ""]
    if issues["issues"]:
        lines += ["| Rule | Where | Impact | Message |", "|---|---|---|---|"]
        for issue in issues["issues"]:
            where = f"{issue['component'].split(':', 1)[-1]}:{issue.get('line', '-')}"
            impacts = ", ".join(
                f"{i['softwareQuality']} {i['severity']}" for i in issue.get("impacts", [])
            )
            lines.append(f"| {issue['rule']} | {where} | {impacts} | {issue['message']} |")
    text = "\n".join(lines)
    print(text)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as out:
            out.write(text + "\n\n")
    return 0 if status["status"] == "OK" else 1


def expect_blocked(key: str, token_dir: str) -> int:
    token, security_metric = read_tokens(token_dir)
    status = gate(key, token)
    failed = {c["metricKey"]: c for c in status["conditions"] if c["status"] == "ERROR"}
    problems = []
    if status["status"] != "ERROR":
        problems.append(f"gate status is {status['status']}, expected ERROR")
    if security_metric in failed:
        found = failed[security_metric]["actualValue"]
        print(f"ok: gate condition {security_metric} failed ({found} security issues, limit 0)")
    else:
        problems.append(f"gate condition {security_metric} did not fail")
    rules = ",".join(PLANTED_RULES)
    issues = get("issues/search", token, componentKeys=key, rules=rules, ps="100")["issues"]
    by_rule = {issue["rule"]: issue for issue in issues}
    for rule, meaning in PLANTED_RULES.items():
        issue = by_rule.get(rule)
        if issue is None:
            problems.append(f"SonarQube did not report {rule} ({meaning})")
            continue
        where = f"{issue['component'].split(':', 1)[-1]}:{issue.get('line', '?')}"
        print(f"ok: {rule} found at {where}: {issue['message']}")
    for problem in problems:
        print(f"FAIL: {problem}")
    return 1 if problems else 0


def main(argv: list[str]) -> int:
    commands = {"summary": summary, "expect-blocked": expect_blocked}
    if len(argv) != 4 or argv[1] not in commands:
        print(__doc__)
        return 2
    return commands[argv[1]](argv[2], argv[3])


if __name__ == "__main__":
    sys.exit(main(sys.argv))
