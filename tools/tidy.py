# SPDX-License-Identifier: GPL-3.0-only
"""Standard iOS port repository hygiene, stub detector, and LOC parity check.

Usage:
    python3 tools/tidy.py --spdx GPL-3.0-only --upstream-loc 4713 --min-ratio 0.65
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CYRILLIC = re.compile(r'[\u0400-\u04FF\u0500-\u052F]')
STUB_PATTERNS = [
    (re.compile(r'\bTODO\b'), 'TODO marker'),
    (re.compile(r'\bFIXME\b'), 'FIXME marker'),
    (re.compile(r'\bXXX\b'), 'XXX marker'),
    (re.compile(r'fatalError\s*\(\s*"[^"]*not\s+implemented', re.I), 'not-implemented fatalError'),
    (re.compile(r'preconditionFailure\s*\(\s*"[^"]*not\s+implemented', re.I), 'not-implemented preconditionFailure'),
    (re.compile(r'XCTFail\s*\(\s*"[^"]*not\s+implemented', re.I), 'not-implemented test'),
    (re.compile(r'Text\s*\(\s*"(?:TODO|Coming\s+soon|Placeholder|Not\s+implemented)', re.I), 'placeholder UI text'),
]

TEXT_SUFFIXES = {
    '.swift', '.m', '.mm', '.h', '.c', '.cpp', '.py', '.yml', '.yaml',
    '.md', '.txt', '.sh', '.bash', '.plist', '.strings', '.xcconfig',
}
TEXT_NAMES = {'LICENSE', 'NOTICE', 'Makefile', '.gitignore', 'Package.swift'}
BINARY_SUFFIXES = {
    '.png', '.jpg', '.jpeg', '.webp', '.ico', '.pdf', '.wav', '.mp3', '.m4a',
    '.caf', '.ogg', '.ttf', '.otf', '.woff', '.woff2', '.ipa', '.zip', '.gz',
    '.car', '.xcassets', '.sqlite', '.db',
}
NO_SPDX_SUFFIXES = {'.json', '.plist', '.entitlements', '.xcworkspacedata', '.storyboard', '.xib'}
NO_SPDX_NAMES = {'LICENSE', 'NOTICE', '.gitignore'}
EXCLUDED_DIRS = {'.git', '.build', 'DerivedData', 'build-ios', '__pycache__', '.swiftpm'}


def tracked_files():
    try:
        res = subprocess.run(
            ['git', '-C', str(ROOT), 'ls-files'],
            capture_output=True, text=True, check=True,
        )
        files = [line.strip() for line in res.stdout.splitlines() if line.strip()]
        if files:
            return [ROOT / f for f in files if (ROOT / f).is_file()]
    except (OSError, subprocess.CalledProcessError):
        pass
    found = []
    for p in ROOT.rglob('*'):
        if not p.is_file():
            continue
        rel = p.relative_to(ROOT)
        if any(part in EXCLUDED_DIRS or part.endswith('.xcodeproj') for part in rel.parts):
            continue
        found.append(p)
    return sorted(found)


def is_binary(path: Path) -> bool:
    if path.suffix.lower() in BINARY_SUFFIXES:
        return True
    try:
        return b'\x00' in path.read_bytes()[:4096]
    except OSError:
        return True


def needs_spdx(path: Path) -> bool:
    rel = path.relative_to(ROOT).as_posix()
    if path.name in NO_SPDX_NAMES or rel.endswith('.xcodeproj'):
        return False
    if path.suffix.lower() in NO_SPDX_SUFFIXES:
        return False
    if 'Assets.xcassets/' in rel:
        return False
    if is_binary(path):
        return False
    return path.suffix.lower() in TEXT_SUFFIXES or path.name in TEXT_NAMES


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--spdx', required=True, help='Required SPDX identifier')
    parser.add_argument('--upstream-loc', type=int, default=0, help='Upstream source LOC')
    parser.add_argument('--min-ratio', type=float, default=0.65, help='Minimum Swift/upstream LOC ratio')
    args = parser.parse_args()

    spdx_token = f'SPDX-License-Identifier: {args.spdx}'
    failures = []
    files = tracked_files()

    swift_src_loc = 0
    swift_test_loc = 0
    swift_src_files = 0
    swift_test_files = 0

    for path in files:
        rel = path.relative_to(ROOT).as_posix()
        if '.xcodeproj/' in rel or is_binary(path):
            continue
        try:
            text = path.read_text(encoding='utf-8')
        except UnicodeDecodeError:
            failures.append(f'{rel}: invalid UTF-8')
            continue

        lines = text.splitlines()

        if needs_spdx(path):
            if not any(spdx_token in line for line in lines[:8]):
                failures.append(f'{rel}: missing "{spdx_token}" in top 8 lines')

        m = CYRILLIC.search(text)
        if m:
            line_no = text[:m.start()].count('\n') + 1
            failures.append(f'{rel}:{line_no}: Cyrillic character forbidden in English-only repo: {m.group(0)!r}')

        if path.suffix.lower() == '.swift':
            is_test = rel.startswith('Tests/') or rel.startswith('UITests/') or '/Tests/' in rel
            if is_test:
                swift_test_loc += len(lines)
                swift_test_files += 1
            else:
                swift_src_loc += len(lines)
                swift_src_files += 1

            # Check for stubs in Swift code (skip tidy.py itself)
            for idx, line in enumerate(lines, 1):
                for pat, label in STUB_PATTERNS:
                    if pat.search(line):
                        failures.append(f'{rel}:{idx}: forbidden {label}: {line.strip()}')

    for req_file in ('LICENSE', 'NOTICE', 'README.md', 'PARITY.md', 'project.yml'):
        if not (ROOT / req_file).is_file():
            failures.append(f'missing required repository file: {req_file}')

    if swift_src_files == 0:
        failures.append('no Swift source files found')
    if swift_test_files == 0:
        failures.append('no Swift test files found')

    if args.upstream_loc > 0:
        ratio = swift_src_loc / args.upstream_loc
        print(
            f'LOC metrics: Swift Sources = {swift_src_loc} ({swift_src_files} files), '
            f'Swift Tests = {swift_test_loc} ({swift_test_files} files), '
            f'Upstream = {args.upstream_loc}, Ratio = {ratio:.2f}x (min {args.min_ratio:.2f}x)'
        )
        if ratio < args.min_ratio:
            failures.append(
                f'Swift source LOC ({swift_src_loc}) is below {args.min_ratio:.2f}x of upstream LOC ({args.upstream_loc}); '
                'verify full feature parity without omissions'
            )

    if failures:
        for f in failures:
            print(f'ERROR: {f}', file=sys.stderr)
        print(f'tidy: FAILED ({len(failures)} error(s))', file=sys.stderr)
        return 1

    print(f'tidy: PASSED ({len(files)} files checked, {swift_src_loc} src LOC, {swift_test_loc} test LOC)')
    return 0


if __name__ == '__main__':
    sys.exit(main())
