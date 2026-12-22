"""Run offline macOS view checks, or stage the same fixture for XCUITest with --prepare."""
import argparse
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
ui = root / "Tests/UI"
out = root / "build/ui"
views = root / "ImmichGallery/Views"


def fixture():
    yield (views / "MimmichControlStyle.swift").read_text()
    yield (views / "MimmichHoverReveal.swift").read_text()
    for file in sorted((ui / "Fixture").glob("*.swift")):
        yield file.read_text()


def main():
    checks = sorted((ui / "Checks").glob("*.swift"))
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prepare", action="store_true", help="stage the fixture only")
    parser.add_argument("case", nargs="?", choices=[p.stem for p in checks])
    args = parser.parse_args()
    out.mkdir(parents=True, exist_ok=True)
    source = "\n".join(fixture())
    (out / "Fixture.swift").write_text(source)
    if args.prepare:
        return
    selected = [p for p in checks if not args.case or p.stem == args.case]
    runner = out / "main.swift"
    runner.write_text("\n".join([
        source, (ui / "Offscreen.swift").read_text(),
        *(p.read_text() for p in selected),
        "NSApplication.shared.setActivationPolicy(.prohibited)",
        *(f'check{p.stem}(); print("PASS {p.stem}")' for p in selected)
    ]))
    subprocess.run(["swift", "-swift-version", "6", "-D", "OFFSCREEN", str(runner)],
                   cwd=out, check=True)


if __name__ == "__main__":
    main()
