"""Check local documentation links and classify a GitHub push or PR. No dependencies."""
import os
from pathlib import Path
import re
import subprocess
from urllib.parse import unquote, urlsplit
import xml.etree.ElementTree as ET


def documentation(name):
    # The app bundles THIRD_PARTY_NOTICES.md and files under Assets.
    return name != "THIRD_PARTY_NOTICES.md" and bool(re.fullmatch(
        r"[^/]+\.md|docs/(?:[^/]+\.md|demo\.html|images/[^/]+\.(?:png|gif|svg|jpe?g))"
        r"|\.github/(?:PULL_REQUEST_TEMPLATE|ISSUE_TEMPLATE/[^/]+)\.md", name))


def docs_only(event, before):
    if event not in ("push", "pull_request") or not re.fullmatch(r"[0-9a-f]{40}", before):
        return False
    # Compare the PR merge result with its base. For pushes cover every commit
    # in the push. Include both paths of a rename so moving code cannot skip CI.
    result = subprocess.run(["git", "diff", "--no-renames", "--name-only", "-z",
                             before, "HEAD", "--"], stdout=subprocess.PIPE)
    if result.returncode:
        return False
    paths = os.fsdecode(result.stdout).split("\0")[:-1]
    return bool(paths) and all(map(documentation, paths))


def anchors(path):
    values = set()
    for heading in re.findall(r"^#+ (.+)$", path.read_text(), re.M):
        name = re.sub(r"[^\w -]", "", heading.lower()).replace(" ", "-")
        values.add(name)
    return values


def check():
    files = {Path(s) for s in subprocess.check_output(
        ["git", "ls-files", "-z"]).decode().split("\0") if s}
    dirs = {parent for path in files for parent in path.parents}
    errors = []
    links = 0
    for path in sorted(files):
        if not documentation(path.as_posix()):
            continue
        if path.suffix == ".svg":
            ET.parse(path)
        if path.suffix != ".md":
            continue
        text = path.read_text()
        if len(re.findall(r"^```", text, re.M)) % 2:
            errors.append(f"{path}: unclosed code block")
        for match in re.finditer(r'\]\(([^)]+)\)|<img [^>]*?src="([^"]+)"', text):
            url = urlsplit(match[1] or match[2])
            if url.scheme or url.netloc:
                continue
            dest = Path(os.path.normpath(path.parent / unquote(url.path))) if url.path else path
            links += 1
            if dest not in files and dest not in dirs:
                errors.append(f"{path}: missing {dest}")
            elif url.fragment and dest.suffix == ".md" and unquote(url.fragment) not in anchors(dest):
                errors.append(f"{path}: missing {dest}#{url.fragment}")
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"Checked {links} local links, Markdown fences and SVG files.")


if __name__ == "__main__":
    only = docs_only(os.getenv("GITHUB_EVENT_NAME", ""), os.getenv("BASE_SHA", ""))
    print(f"Documentation only: {only}")
    if os.getenv("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a") as output:
            print(f"docs_only={str(only).lower()}", file=output)
    check()
