"""Generate an isolated, unsigned Inno candidate from a verified Windows payload."""
from argparse import ArgumentParser
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys

FAMILY = {'MagicKeys': 'A32F9840-B221-44E1-85E5-02D76E790FA2',
          'DIIISPL': '0E2BE8B0-FF5F-4590-9D0A-F7D9E6C6BDC1'}
HERE = Path(__file__).resolve().parent


def require(ok, message):
    if not ok:
        raise ValueError(message)


def load_json(text):
    def unique(items):
        obj = dict(items)
        require(len(items) == len(obj), 'Duplicate JSON field')
        return obj
    return json.loads(text, object_pairs_hook=unique)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def validate(product, plan):
    require(product in FAMILY and plan['family'] == FAMILY[product] and
            plan['project'] == product.lower() and plan['status'] == 'reserved' and
            plan['platformCheck'] == 'msi', 'Wrong source family or reservation')
    require(re.fullmatch('[a-f0-9]{40}', plan['source']) and plan['sourceVersion'] == plan['version']
            and re.fullmatch(r'(?:0|[1-9][0-9]*)(?:[.](?:0|[1-9][0-9]*)){2}', plan['version']),
            'Invalid source identity')
    major, minor, patch = map(int, plan['version'].split('.'))
    require(major <= 255 and minor <= 255 and patch <= 65535, 'Invalid bridge version')
    for field in ('buildNumber', 'gitCount', 'highWater', 'iteration', 'revision'):
        require(type(plan[field]) is int and 0 <= plan[field] < 2**63, 'Invalid ' + field)
    number, iteration, revision = plan['buildNumber'], plan['iteration'], plan['revision']
    require(0 < plan['gitCount'] <= number == plan['highWater'] and iteration > 0 and
            re.fullmatch('bid1-' + str(iteration) + '-[A-Za-z0-9._-]+', plan['request']) and
            len(plan['request']) <= 100, 'Stale or mismatched reservation')
    require((plan['channel'] == 'DEV' and plan['stage'] == 'DEV' and revision > 0) or
            (plan['channel'] == 'STABLE' and plan['stage'] == 'RC' and iteration == 1 and revision == 0),
            'Only an existing Dev or internal RC reservation can be inspected')

    def letters(n):
        result = ''
        while n:
            n, digit = divmod(n-1, 26)
            result = chr(65 + digit) + result
        return result

    minor_text = 'M' + str(minor) if minor >= 100 else f'{minor:02d}'
    expected = f'{major}{minor_text}{letters(patch+1)}{number}{letters(revision).lower()}'
    require(plan['buildIdentifier'] == expected, 'Build identifier mismatch')


def check_entry(path, directory=False):
    mode = path.lstat()
    require(not getattr(mode, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT and
            (stat.S_ISDIR(mode.st_mode) if directory else stat.S_ISREG(mode.st_mode) and mode.st_nlink == 1),
            'Refused linked or nonregular input')


def verify_files(product, plan, payload, hashes):
    check_entry(payload, directory=True)
    names = {product + '.exe', 'README.md', 'LICENSE.txt'}
    if product == 'DIIISPL':
        names.add('MANUAL.md')
        if plan['channel'] == 'DEV':
            names.add('DIIISPL.ExplorerTAP.dll')
    else:
        layouts = {x for x in hashes if re.fullmatch(r'layouts/[a-zA-Z0-9_-]+[.]xml', x)}
        require(layouts and not any(Path(x).stem.upper() in {'AUX','PRN','NUL','CON'} for x in layouts),
                'Missing or invalid layout set')
        names.update(layouts)
    require(set(hashes) == names and len({n.lower() for n in names}) == len(names),
            'Unexpected or missing payload entry')
    directories = {'layouts'} if product == 'MagicKeys' else set()
    for entry in payload.iterdir():
        check_entry(entry, entry.name in directories)
    require({x.relative_to(payload).as_posix() for x in payload.rglob('*')} == names | directories,
            'Unexpected file or directory on disk')
    for name in sorted(names):
        f = payload / name
        check_entry(f)
        require(digest(f) == hashes[name], 'Payload hash mismatch for ' + name)


def stage(product, plan, payload, hashes, out):
    validate(product, plan)
    verify_files(product, plan, payload, hashes)
    out.mkdir(mode=0o700, parents=False, exist_ok=False)
    target = out / 'payload'
    target.mkdir()
    for name in sorted(hashes):
        dst = target / name
        dst.parent.mkdir(exist_ok=True)
        with dst.open('xb') as dest, (payload / name).open('rb') as src:
            shutil.copyfileobj(src, dest)
    verify_files(product, plan, target, hashes)
    (out / 'plan.json').write_text(json.dumps(plan), encoding='utf-8')
    return target


def render(product, plan, out):
    validate(product, plan)
    stem = product + '-' + plan['version'] + '-' + plan['buildIdentifier'] + '-candidate'
    values = dict(Product=product, Family=plan['family'], Version=plan['version'],
                  Number=plan['buildNumber'], Channel=plan['channel'], Stem=stem)
    declarations = ''.join(f'#define {k} "{v}"\n' for k,v in values.items())
    template = (HERE / 'Setup.iss').read_text(encoding='utf-8')
    (out/'Setup.iss').write_text(declarations + template, encoding='utf-8-sig')
    return stem


def build(product, plan, payload, hashes, out, compiler, compiler_hash):
    require(os.name == 'nt', 'Windows is required to verify Authenticode and compile Setup')
    check_entry(compiler)
    require(compiler.name.lower() == 'iscc.exe' and digest(compiler) == compiler_hash,
            'Use a trusted, pinned ISCC.exe')
    target = stage(product, plan, payload, hashes, out)
    ps = Path(os.environ['SystemRoot']) / 'System32/WindowsPowerShell/v1.0/powershell.exe'
    subprocess.run([ps, '-NoProfile', '-NonInteractive', '-File', HERE / 'VerifyPayload.ps1',
                    '-Product', product, '-Plan', out/'plan.json', '-Payload', target], check=True)
    verify_files(product, plan, target, hashes)
    stem = render(product, plan, out)
    subprocess.run([compiler, 'Setup.iss'], cwd=out, check=True)
    verify_files(product, plan, target, hashes)
    setup = out / (stem + '.exe')
    check_entry(setup)
    return dict(candidate=setup.name, sha256=digest(setup), source=plan['source'],
                request=plan['request'], payload=hashes, publicationAuthorized=False)


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('product', choices=FAMILY)
    for name in ('plan', 'payload', 'hashes', 'out', 'compiler'):
        parser.add_argument('--' + name, required=True, type=Path)
    parser.add_argument('--compiler-sha256', required=True)
    args = parser.parse_args()
    try:
        report = build(args.product, load_json(args.plan.read_text(encoding='utf-8')),
                       args.payload.absolute(), load_json(args.hashes.read_text(encoding='utf-8')),
                       args.out.absolute(), args.compiler.absolute(), args.compiler_sha256)
        print(json.dumps(report, sort_keys=True))
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        sys.exit('Candidate blocked: ' + str(error))
