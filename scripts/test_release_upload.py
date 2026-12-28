"""Exercise only the publishing tail of the recipe with an isolated PATH."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
DMG = "MacPowerToys-9.9.9.dmg"
FILES = [DMG, DMG + ".sha256", "release.json"]


class ReleaseUpload(unittest.TestCase):
    def run_recipe(self, mode, *, missing=False):
        (ROOT / "tmp").mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / "tmp", prefix="release_321_") as folder:
            root = Path(folder)
            for tool in ("shasum", "tee", "jq", "wc"):
                (root / tool).symlink_to(shutil.which(tool))
            (root / "releases.json").touch()
            (root / "calls").touch()
            files = {DMG: b"installer", "release.json": b'{"version":"9.9.9","edition":"free","notarized":true}\n'}
            if not missing:
                (root / DMG).write_bytes(files[DMG])
            files[FILES[1]] = f"{hashlib.sha256(files[DMG]).hexdigest()}  {DMG}\n".encode()
            assets = [dict(name=name, state="uploaded", size=len(data),
                           digest="sha256:" + hashlib.sha256(data).hexdigest())
                      for name, data in files.items()]
            if mode == "different":
                assets[1]["digest"] = "sha256:" + "0" * 64
            if mode == "incomplete":
                assets.pop()
            if mode == "starter":
                assets[0]["state"] = "starter"
            if mode == "empty":
                assets[0]["size"] = 0
            if mode == "fresh_unverified":
                assets[0].pop("digest")
            draft = mode in ("fresh", "fresh_unverified", "draft", "interrupt", "starter")
            info = dict(tagName="v9.9.9", isDraft=draft, databaseId=42)
            if mode == "unknown":
                info["isDraft"] = "true"
            if mode == "wrong_tag":
                info.update(tagName="v9.9.8", isDraft=True)
            release = dict(tag_name="v9.9.9", draft=draft, assets=assets)
            (root / "gh").write_text("""#!/bin/sh
case "$1 $2" in
  "release view")
    case "$MODE" in fresh*) [ -f created ] || exit 1 ;; esac
    echo "$INFO" ;;
  "release create"|"release upload")
    echo "$2" >> calls
    case "$*" in *"MacPowerToys-9.9.9.dmg MacPowerToys-9.9.9.dmg.sha256 release.json") ;; *) exit 2;; esac
    if [ "$MODE" = interrupt ]; then exit 17; fi
    if [ "$2" = create ]; then
      case "$*" in *--draft*) : > created ;; *) echo public >> calls ;; esac
    else
      case "$*" in *--clobber*) ;; *) exit 3;; esac
    fi ;;
  "api repos/samhqapp/macpowertoys/releases/42") echo "$RELEASE" ;;
  "release edit") case "$*" in *--draft=false*) echo public >> calls ;; *) exit 4 ;; esac ;;
  *) exit 99 ;;
esac
""")
            (root / "zsh").write_text("#!/bin/sh\necho backend >> calls\n")
            for tool in ("gh", "zsh"):
                (root / tool).chmod(0o700)
            result = subprocess.run(["/bin/sh", ROOT / "scripts/release_upload.sh", "9.9.9", "free", root, "90909"],
                                    cwd=root, env=dict(PATH=folder, MODE=mode, INFO=json.dumps(info),
                                                       RELEASE=json.dumps(release)), capture_output=True, timeout=5)
            return result.returncode, (root / "calls").read_text().splitlines(), result.stderr

    def test_publish(self):
        for mode, expected in [("fresh", ["create", "public", "backend"]),
                               ("draft", ["upload", "public", "backend"]), ("public", ["backend"])]:
            with self.subTest(mode=mode):
                code, calls, error = self.run_recipe(mode)
                self.assertEqual((code, calls), (0, expected), error)

    def test_stop(self):
        for mode in ("different", "incomplete", "empty", "starter", "interrupt", "missing", "unknown",
                     "wrong_tag", "fresh_unverified"):
            with self.subTest(mode=mode):
                code, calls, error = self.run_recipe(mode, missing=mode == "missing")
                self.assertNotEqual(code, 0, error)
                expected = {"interrupt": ["upload"], "starter": ["upload"], "fresh_unverified": ["create"]}
                self.assertEqual(calls, expected.get(mode, []))


if __name__ == "__main__":
    unittest.main()
