"""Build a release for the real Campus GitHub Pages path and version its static shell.
Requires Python 3 and Flutter SDK matching the original pubspec.lock."""
import argparse
import hashlib
import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BASE = "/campus_imi/"
TEMPLATE = ROOT / "scripts/campus_sw.template.js"

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def release_files(build):
    required = [
        "index.html", "flutter_bootstrap.js", "main.dart.js", "manifest.json",
        "canvaskit/canvaskit.js", "canvaskit/canvaskit.wasm",
        "canvaskit/chromium/canvaskit.js", "canvaskit/chromium/canvaskit.wasm",
    ]
    for rel in required:
        if not (build / rel).is_file():
            raise SystemExit(f"Missing expected Flutter release file: {rel}")
    if f'<base href="{BASE}">' not in (build / "index.html").read_text():
        raise SystemExit("Wrong base href: run flutter build web --base-href /campus_imi/")
    if "campus_sw.js" not in (build / "flutter_bootstrap.js").read_text():
        raise SystemExit("Build does not include the project's custom bootstrap")
    paths = {build / rel for rel in required}
    for name in ("version.json", "favicon.png"):
        if (build / name).is_file():
            paths.add(build / name)
    for dirname in ("assets", "icons"):
        directory = build / dirname
        if not directory.is_dir():
            raise SystemExit(f"Missing release directory: {dirname}")
        for path in directory.rglob("*"):
            if path.is_file() and path.suffix not in (".map", ".symbols"):
                paths.add(path)
    return sorted(paths)

def generate(build):
    files = release_files(build)
    manifest = [{"path": path.relative_to(build).as_posix(), "sha256": digest(path)} for path in files]
    body = json.dumps(manifest, ensure_ascii=True, separators=(",", ":"))
    template = TEMPLATE.read_text()
    release = hashlib.sha256((BASE + body + template).encode()).hexdigest()[:24]
    prefix = "campus-imi-shell-" + hashlib.sha256(BASE.encode()).hexdigest()[:10] + "-"
    (build / "campus_sw.js").write_text(
        template.replace("__CAMPUS_VERSION__", json.dumps(release))
                .replace("__CAMPUS_PREFIX__", json.dumps(prefix))
                .replace("__CAMPUS_MANIFEST__", body),
        encoding="utf-8",
    )
    # GitHub Pages must serve the Flutter output without Jekyll processing.
    (build / ".nojekyll").touch()
    total = sum(path.stat().st_size for path in files)
    print(f"Campus release {release}: {len(files)} verified static files, {total / (1024**2):.2f} MiB.")
    print("Output:", build)
    return release

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--prepare-only", action="store_true",
                        help="Only create the worker for an already compiled release")
    args = parser.parse_args()
    if not args.prepare_only:
        # Windows flutter is a batch wrapper; use shell only for this fixed command.
        import os
        command = ["flutter", "build", "web", "--release", "--base-href", BASE]
        subprocess.run(command, cwd=ROOT, check=True, shell=os.name == "nt")
    generate(ROOT / "build/web")

if __name__ == "__main__":
    main()
