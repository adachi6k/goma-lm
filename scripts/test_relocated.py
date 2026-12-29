"""Check result stores with explicit images or the relocated standalone CLI."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory


def check(exe, images, work, relocated):
    if relocated:
        exe = Path(shutil.copy2(exe, work / "bin"))
    word, byte, half, bad = images
    for image, strb, data, status in [(word, "f", 1, 0), (byte, "1", 1, 1),
                                      (half, "3", 1, 1), (bad, "f", 3, 1)]:
        if relocated:
            # Leave the original build image in place and require the local path.
            loaded = exe.parent / word.name
            shutil.copyfile(image, loaded)
            command = [exe]
        else:
            loaded = image
            command = [exe, "-q", image]
        env = os.environ.copy()
        if not relocated and env.get("LM_FST_FILE"):
            # CTest assigns one waveform per model, but each image opens it anew.
            wave = Path(env["LM_FST_FILE"])
            if wave.suffix == ".fst":
                env["LM_FST_FILE"] = str(wave.with_name(f"{wave.stem}-{image.stem}.fst"))
        result = subprocess.run(command, cwd=work, env=env, text=True, stdout=subprocess.PIPE)
        print(exe.name, image, result.stdout)
        verdict = "FAIL" if status else "PASS"
        if exe.stem in ("simx", "simx_axi_zmmul"):
            terminal = (f"tb_LM: mtohost write completed: data={data:08x}, "
                        f"strb={strb}, bresp=0")
        else:
            model = {"simx_direct": "direct", "simx_obi": "obi", "simx_cosim": "cosim"}[exe.stem]
            terminal = (f"tb_LM_{model}: mtohost_addr write detected! "
                        f"addr=80001000, data={data:08x}, strb={strb}")
        lines = result.stdout.splitlines()
        if (result.returncode != status or f"{verdict}: {loaded}" not in lines
                or sum(line.endswith(terminal) for line in lines) != 1):
            raise SystemExit(f"{exe} did not report {verdict}/{status} for {image}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--explicit", type=Path, help="development simulator with explicit HEX input")
    parser.add_argument("images", nargs=4, type=Path)
    parser.add_argument("standalone", nargs="*", type=Path)
    args = parser.parse_args()
    if args.explicit is not None and args.standalone:
        parser.error("unexpected standalone simulators")
    if args.explicit is None:
        models = sorted(exe.resolve().stem for exe in args.standalone)
        if models != ["simx", "simx_axi_zmmul", "simx_direct"]:
            parser.error(f"expected Direct, AXI and AXI Zmmul once each, got {models}")
    with TemporaryDirectory() as tmp:
        work = Path(tmp).resolve()
        (work / "bin").mkdir()
        images = [path.resolve() for path in args.images]
        for exe in args.standalone or [args.explicit]:
            check(exe.resolve(), images, work, relocated=args.explicit is None)


if __name__ == "__main__":
    main()
