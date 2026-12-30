"""Run public regression and mock checks without private captures."""
import plistlib
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
binary = root / ".build/tests"
translations = root / ".build/translations"


def run(*args, timeout=90):
    return subprocess.run(args, cwd=root, check=True, stdout=subprocess.PIPE,
                          text=True, timeout=timeout).stdout


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def mocks(executable, group, names, *args):
    output = run(executable, "--mock-" + group, *args)
    found = set(re.findall(r"^PASS (\w+) mock\b", output, re.M))
    check(set(names.split()) <= found, (group, args, found))
    return found


if __name__ == "__main__":
    results = run(root / "test.sh", timeout=900)
    count = len(re.findall(r"^PASS", results, re.M))
    check(count >= 258, results)
    print(f"PASS {count} standard checks", flush=True)

    languages = (root / "Localization/labels.txt").read_text().splitlines()[0].split("|")
    check(len(set(languages)) == 11, languages)
    tabs = ["Clean", "Apps", "Optimize", "Analyze", "Status"]
    for language in languages:
        path = translations / (language + ".lproj") / "Localizable.strings"
        labels = plistlib.loads(path.read_bytes())
        check(len(labels) >= 837 and all(v.strip() for v in labels.values()), language)
        check(len({labels[key] for key in tabs}) == len(tabs), language)
        for a, b in [("Expand {value}", "Collapse {value}"),
                     ("Select chat and related files", "Deselect chat and related files")]:
            check(labels[a] != labels[b], (language, a, b))
    print(f"PASS {len(labels)} labels across {len(languages)} languages")

    passed = set()
    for group, names in [
        ("app-transactions", "Transaction Uninstall Projection Updates"),
        ("optimize-ai", "Optimize AI"),
        ("hardware-startup", "Battery Fan Display StartupData Startup"),
        ("network", "Transport Proxy Archive Speed Background"),
        ("protection", "Awake Whitelist Reload Approval Evidence Exclusions"),
    ]:
        passed.update(mocks(binary, group, names))

    # Bundle.main must resolve translations just as it would in the application.
    with tempfile.TemporaryDirectory() as folder:
        contents = Path(folder) / "Interface.app/Contents"
        test_app = contents / "MacOS/tests"
        test_app.parent.mkdir(parents=True)
        shutil.copy2(binary, test_app)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "local.burrow.interfacefixture",
            "CFBundleExecutable": "tests", "CFBundlePackageType": "APPL",
            "CFBundleDevelopmentRegion": "en",
        }))
        shutil.copytree(translations, contents / "Resources")
        for lang in languages:
            passed.update(mocks(test_app, "interface", "RowAccess Navigation Menu Motion Interface",
                                "-burrowLanguage", lang))
    for lang in ("en", "zh-Hant"):
        check("PASS Tab appearance" in run(binary, "--tab-appearance", "-burrowLanguage", lang), lang)
    print(f"PASS {len(passed)} mock groups and tab appearance checks")
