"""Static checks of .gitlab-ci.yml, since GitHub Actions cannot run GitLab pipelines.

Checks that stages, extends and needs line up, that every script the jobs call exists and
is executable, that images are pinned, and that jobs reading Vault have an ID token whose
audience matches JWT_AUDIENCE.
"""

import re
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
KEYWORDS = {"stages", "variables", "default", "include", "workflow", "image", "services", "cache"}


def merged(name: str, jobs: dict) -> dict:
    """The job with its `extends` templates merged in (later ones win, like GitLab)."""
    job = jobs[name]
    parents = job.get("extends", [])
    result: dict = {}
    for parent in [parents] if isinstance(parents, str) else parents:
        result.update(merged(parent, jobs))
    result.update({k: v for k, v in job.items() if k != "extends"})
    return result


def image_names(job: dict) -> list[str]:
    names = []
    for item in [job.get("image")] + job.get("services", []):
        if item:
            names.append(item if isinstance(item, str) else item["name"])
    return names


def check(config: dict) -> list[str]:
    problems: list[str] = []
    stages = config.get("stages", [])
    audience = config.get("variables", {}).get("JWT_AUDIENCE")
    jobs = {k: v for k, v in config.items() if k not in KEYWORDS and isinstance(v, dict)}
    for name, job in jobs.items():
        parents = job.get("extends", [])
        for parent in [parents] if isinstance(parents, str) else parents:
            if parent not in jobs:
                problems.append(f"{name}: extends unknown template {parent}")
    if problems:
        return problems

    real_jobs = [name for name in jobs if not name.startswith(".")]
    for name in real_jobs:
        before = len(problems)
        job = merged(name, jobs)
        stage = job.get("stage")
        if stage not in stages:
            problems.append(f"{name}: stage {stage!r} is not in stages {stages}")
            continue
        for needed in job.get("needs", []):
            needed = needed if isinstance(needed, str) else needed["job"]
            if needed not in real_jobs:
                problems.append(f"{name}: needs unknown job {needed}")
            elif stages.index(merged(needed, jobs)["stage"]) > stages.index(stage):
                problems.append(f"{name}: needs {needed}, which runs in a later stage")
        for image in image_names(job):
            tag = image.rsplit(":", 1)[-1] if ":" in image.rsplit("/", 1)[-1] else ""
            if not tag or tag == "latest":
                problems.append(f"{name}: image {image} is not pinned to a version")
        lines = job.get("before_script", []) + job.get("script", [])
        for script in re.findall(r"\b((?:ci|tests)/[\w./-]+\.(?:sh|py))", "\n".join(lines)):
            path = ROOT / script
            if not path.is_file():
                problems.append(f"{name}: calls {script}, which does not exist")
            elif script.endswith(".sh") and not path.stat().st_mode & 0o111:
                problems.append(f"{name}: {script} is not executable")
        if any("vault_login.sh" in line for line in lines):
            aud = job.get("id_tokens", {}).get("VAULT_ID_TOKEN", {}).get("aud")
            if aud != audience:
                problems.append(f"{name}: reads Vault but its VAULT_ID_TOKEN audience is {aud!r}")
        if len(problems) == before:
            print(f"ok: {name} (stage {stage})")
    return problems


def main() -> int:
    config = yaml.safe_load((ROOT / ".gitlab-ci.yml").read_text())
    problems = check(config)
    for problem in problems:
        print(f"FAIL: {problem}")
    if not problems:
        print("GITLAB CI CHECK PASSED")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
