"""Run each standalone simulator outside the build tree with its local image."""
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory


def main(image, *simulators):
    with TemporaryDirectory() as tmp:
        work = Path(tmp).resolve()
        bin_dir = work / "bin"
        bin_dir.mkdir()
        local = shutil.copy2(image, bin_dir)
        for simulator in simulators:
            exe = shutil.copy2(simulator, bin_dir)
            result = subprocess.run([exe], cwd=work, text=True, stdout=subprocess.PIPE)
            print(result.stdout)
            result.check_returncode()
            # The original build image still exists. Check which file was loaded.
            if f"PASS: {local}" not in result.stdout.splitlines():
                raise SystemExit(f"{exe} did not use {local}")


if __name__ == "__main__":
    main(*sys.argv[1:])
