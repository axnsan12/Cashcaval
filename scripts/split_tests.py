"""Prints the test files that one CI job runs, one per line.

    python3 ../scripts/split_tests.py <job, from 1> <number of jobs>   (in budget/)

Every job gets whole files, because the sharding of `flutter test` splits the tests inside each file, so
every shard would compile and load every file. The files are dealt out so that all jobs take about the same
time. Each file's time is estimated from its content, so a new test file needs no entry anywhere. The
estimates of all jobs go to stderr.
"""
import re
import sys
from pathlib import Path

# Seconds on a CI runner, fitted to the times that the files of a CI run took. Compiling and loading a file
# costs the same for every file. Pages that a page harness opens are the slowest tests.
PER_FILE = 4.0
PER_PAGE_TEST = 1.2
PER_WIDGET_TEST = 0.35
PER_LOGIC_TEST = 0.03
PER_SETTLE = 0.27
PER_LARGE_SCREEN = 2.0

PAGE_HARNESS = re.compile(r"helpers/(external_pages|review|statement)_harness\.dart")
WIDGET_TEST = re.compile(r"\btestWidgets\(")
LOGIC_TEST = re.compile(r"\btest\(")
SETTLE = re.compile(r"\bsettle\w*\(")
# The screens of test/helpers/large_data_harness.dart, each a test of its own.
LARGE_SCREEN = re.compile(r"^  large(?:Page|Sheet)\(", re.MULTILINE)


def estimate(source: str) -> float:
    per_widget_test = PER_PAGE_TEST if PAGE_HARNESS.search(source) else PER_WIDGET_TEST
    return (
        PER_FILE
        + per_widget_test * len(WIDGET_TEST.findall(source))
        + PER_LOGIC_TEST * len(LOGIC_TEST.findall(source))
        + PER_SETTLE * len(SETTLE.findall(source))
        + PER_LARGE_SCREEN * len(LARGE_SCREEN.findall(source))
    )


def split(times: dict[str, float], jobs: int) -> list[list[str]]:
    """Deals the files out, the slowest first, each to the job with the least work so far."""
    totals = [0.0] * jobs
    files: list[list[str]] = [[] for _ in range(jobs)]
    for name in sorted(times, key=lambda name: (-times[name], name)):
        job = totals.index(min(totals))
        totals[job] += times[name]
        files[job].append(name)
    return files


def main() -> None:
    job, jobs = int(sys.argv[1]), int(sys.argv[2])
    if not 1 <= job <= jobs:
        sys.exit(f"There is no job {job} of {jobs}.")
    times = {
        path.as_posix(): estimate(path.read_text(encoding="utf-8"))
        for path in Path("test").rglob("*_test.dart")
    }
    parts = split(times, jobs)
    if not parts[job - 1]:
        sys.exit(f"Job {job} of {jobs} has no test files.")
    for number, files in enumerate(parts, start=1):
        seconds = sum(times[name] for name in files)
        print(f"Job {number}: {len(files)} files, about {seconds:.0f} s of work", file=sys.stderr)
    print("\n".join(sorted(parts[job - 1])))


main()
