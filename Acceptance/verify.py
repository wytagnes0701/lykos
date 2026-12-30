"""Run public regression and mock checks without private captures."""
import hashlib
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


# Counts include the language header. Freeze prefixes, allowing new rows at the end.
# Builds 33–36 used nonempty rows. Build 39 compared raw rows to Build 38.
PREFIXES = {
    775: "2bf1cba363798290835458b1a4dc87ee7c8c9ca748ad923cbd110ac5a549c503",
    786: "d21951b8d5795a7544d3e2d42dfb70a32c8dc43e7678a68980b756432d1ecaa7",
    803: "93a1c66c9e01cd7025d763953846a68dd54ebe4e37aa3354ecd77ff31855d28d",
    809: "dc4d68fc8e000b1da2025e6176785947fc78ce57f76475f55ca05f681bca113d",
}
BUILD38 = "413043a23372e055a33a1c9b3103aa5d130f6768e87db15e3a995e8c32eeec79"


def verify_history(source, catalog):
    marker = "struct NavigationStrip: View {"
    check(marker in source, "NavigationStrip missing")
    strip = source.split(marker, 1)[1]
    check(strip.count(".focusEffectDisabled().focused($navigationFocus, equals:") == 2,
          "Both More and tab buttons must disable the system focus effect")
    check(strip.count("navigationFocus") == 3, "Unexpected focus bindings")
    check("NavigationFocusRing" not in strip and "accentColor" not in strip, "Custom focus ring")
    check(strip.count(".strokeBorder(") == 1 and "strokeBorder(.white.opacity(0.028))" in strip,
          "Unexpected navigation border")
    check(".isSelected" in strip, "Missing accessibility selection trait")

    raw = catalog.splitlines()
    rows = [row for row in raw if row]
    check(len(raw) >= 828 + 5 and len(rows) >= 838, "Missing translation rows")
    check(all(len(row.split(b"|")) == 11 for row in rows), "Translation column count")
    for count, digest in PREFIXES.items():
        check(hashlib.sha256(b"\n".join(rows[:count])).hexdigest() == digest,
              f"Changed translation prefix through row {count}")
    check(hashlib.sha256(b"\n".join(raw[:828])).hexdigest() == BUILD38,
          "Changed Build 38 translation prefix")
    return rows


def mocks(executable, group, names, *args):
    output = run(executable, "--mock-" + group, *args)
    if group == "app-transactions":
        check("PASS Synthetic history" in output, "Synthetic projections did not run")
        print("PASS synthetic inventory, update routes, startup permissions and disk grouping")
    found = set(re.findall(r"^PASS (\w+) mock\b", output, re.M))
    check(set(names.split()) <= found, (group, args, found))
    return found


if __name__ == "__main__":
    rows = verify_history((root / "Sources/InterfaceNavigation.swift").read_text(),
                          (root / "Localization/labels.txt").read_bytes())
    print("PASS five focus checks and five translation baselines", flush=True)
    results = run(root / "test.sh", timeout=900)
    count = len(re.findall(r"^PASS", results, re.M))
    check(count >= 258, results)
    print(f"PASS {count} standard checks", flush=True)

    languages = rows[0].decode().split("|")
    check(len(set(languages)) == 11, languages)
    tabs = ["Clean", "Apps", "Optimize", "Analyze", "Status"]
    for language in languages:
        path = translations / (language + ".lproj") / "Localizable.strings"
        labels = plistlib.loads(path.read_bytes())
        check(len(labels) == len(rows) - 1 and all(v.strip() for v in labels.values()), language)
        keys = [row.decode().split("|")[0] for row in rows[809:827]]
        for key in keys + ["More", "Use the left and right arrow keys to move between tabs",
                           "Toggle {value}", "Runtime installers", "{value} selected",
                           "Thermal state", "1 hour"]:
            check(labels[key].strip(), (language, key))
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
