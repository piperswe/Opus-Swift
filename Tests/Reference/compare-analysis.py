"""Compare scalar tonality fixture fields across platforms."""
import math
import sys
from pathlib import Path
reference, actual = (Path(path).read_text().splitlines() for path in sys.argv[1:])
if len(reference) != len(actual):
    raise SystemExit("Tonality reference frame count differs")
for i, (left, right) in enumerate(zip(reference, actual)):
    a, b = left.split(), right.split()
    if len(a) != len(b) or any(not math.isclose(float(x), float(y), abs_tol=5e-5) for x, y in zip(a, b)):
        raise SystemExit(f"Tonality reference differs at row {i+1}: {left} / {right}")
