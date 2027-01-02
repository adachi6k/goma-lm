"""Require both a clean simulator exit and a successful OBI transaction."""

import re
import subprocess
import sys


def main():
    result = subprocess.run(sys.argv[1:], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    sys.stdout.buffer.write(result.stdout)
    sys.stdout.buffer.flush()
    if result.returncode:
        sys.exit(f"OBI simulator returned {result.returncode}")
    # Some simulators continue after assertion violations and exit with zero.
    if re.search(rb"assert(?:ion)? failed|%Error", result.stdout, re.IGNORECASE):
        sys.exit("OBI simulator reported an assertion failure or error")
    if b"PASS OBI: SRAM store/load and MMIO report 42" not in result.stdout.splitlines():
        sys.exit("Missing OBI MMIO success message")


if __name__ == "__main__":
    main()
