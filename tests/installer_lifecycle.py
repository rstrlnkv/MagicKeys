"""Exercise ordinary Setup against the real unsigned CI payload in a disposable Windows job."""
import ctypes
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PRODUCT = 'MagicKeys'
CHANNEL = 'DEV'
REPOSITORY = 'rstrlnkv/' + PRODUCT


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def require_guest():
    env = os.environ
    require(os.name == 'nt' and sys.maxsize > 2**32 and env.get('GITHUB_ACTIONS') == 'true'
            and env.get('RUNNER_ENVIRONMENT') == 'github-hosted' and env.get('RUNNER_OS') == 'Windows'
            and env.get('GITHUB_EVENT_NAME') == 'pull_request' and env.get('GITHUB_REPOSITORY') == REPOSITORY,
            'Requires a disposable hosted Windows PR runner')
    event = json.loads(Path(env['GITHUB_EVENT_PATH']).read_text(encoding='utf-8'))
    require(event['pull_request']['head']['repo']['full_name'] == REPOSITORY, 'Unexpected PR source')
    require(Path(env['GITHUB_WORKSPACE']).resolve() == ROOT, 'Unexpected checkout')


def check_process(*args, expected=0):
    result = subprocess.run(args, timeout=120)
    require(result.returncode == expected, f'{Path(args[0]).name} exited {result.returncode}, expected {expected}')


def digest(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def related(family):
    enum = ctypes.WinDLL('msi').MsiEnumRelatedProductsW
    enum.argtypes = [ctypes.c_wchar_p, ctypes.c_uint, ctypes.c_uint, ctypes.c_wchar_p]
    enum.restype = ctypes.c_uint
    code = ctypes.create_unicode_buffer(39)
    for index in range(2):
        rc = enum('{' + family + '}', 0, index, code)
        if rc == 259:  # ERROR_NO_MORE_ITEMS
            return index
        require(rc == 0, f'MSI registration query failed with {rc}')
    raise RuntimeError('Duplicate MSI registrations')


def package(directory, candidate, version, number):
    # Synthetic validation input only. No release reservation, private key or upload.
    major, minor, patch = map(int, version.split('.'))
    label = f'{minor:02d}' if minor < 100 else f'M{minor}'
    revision = patch + 1
    suffix = ''
    while revision:
        revision, digit = divmod(revision - 1, 26)
        suffix = chr(65 + digit) + suffix
    identifier = f'{major}{label}{suffix}{number}a'
    plan = dict(project=PRODUCT.lower(), family=candidate.FAMILY[PRODUCT], platformCheck='msi',
                source=os.environ['GITHUB_SHA'], version=version, sourceVersion=version,
                channel=CHANNEL, stage='DEV', status='reserved', buildNumber=number,
                gitCount=number, highWater=number, iteration=1, revision=1,
                request='bid1-1-test-only', buildIdentifier=identifier)
    files = directory / 'files'
    files.mkdir()
    shutil.copyfile(ROOT / (PRODUCT + '.exe'), files / (PRODUCT + '.exe'))
    shutil.copyfile(ROOT / 'LICENSE', files / 'LICENSE.txt')
    shutil.copyfile(ROOT / 'MANUAL.ru.md', files / 'README.md')
    shutil.copytree(ROOT / 'layouts', files / 'layouts')
    hashes = {p.relative_to(files).as_posix(): digest(p) for p in files.rglob('*') if p.is_file()}
    out = directory / 'inno'
    candidate.stage(PRODUCT, plan, files, hashes, out)
    name = candidate.render(PRODUCT, plan, out)
    compiler = Path(os.environ['ProgramFiles(x86)']) / 'Inno Setup 6' / 'ISCC.exe'
    check_process(compiler, '/Q', out / 'Setup.iss')
    return out / (name + '.exe')


def registry(key, value=None, *, user=False):
    import winreg
    hive = winreg.HKEY_CURRENT_USER if user else winreg.HKEY_LOCAL_MACHINE
    try:
        with winreg.OpenKey(hive, key, 0,
                            winreg.KEY_READ | winreg.KEY_WOW64_64KEY) as handle:
            return winreg.QueryValueEx(handle, value)[0] if value else True
    except FileNotFoundError:
        return None


def exercise(directory):
    sys.path.insert(0, str(ROOT / 'installer' / 'inno'))
    import candidate
    family = candidate.FAMILY[PRODUCT]
    windows = Path(os.environ['SystemRoot']) / 'System32'
    ps = windows / 'WindowsPowerShell' / 'v1.0' / 'powershell.exe'
    engine = windows / 'msiexec.exe'
    msi, = ROOT.glob(PRODUCT + '-*.msi')
    exe = ROOT / (PRODUCT + '.exe')
    expected = digest(exe)
    installed = Path(os.environ['ProgramFiles']) / PRODUCT / exe.name
    profile = Path(os.environ['APPDATA']) / PRODUCT
    shortcut = Path(os.environ['ProgramData']) / 'Microsoft/Windows/Start Menu/Programs' / (PRODUCT + '.lnk')
    state = 'SOFTWARE\\' + PRODUCT + r'\Inno'
    arp = r'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' + '\\' + PRODUCT + '.Inno_is1'
    raw = subprocess.check_output([ps, '-NoProfile', '-NonInteractive', '-Command', r"""
$ErrorActionPreference = 'Stop'
$app = [Reflection.Assembly]::ReflectionOnlyLoadFrom((Resolve-Path 'MagicKeys.exe').Path)
$build = $app.GetType('MagicKeys.BuildInfo', $true)
if ($build.GetField('DistributionId').GetRawConstantValue() -or
    $build.GetField('DistributionChannel').GetRawConstantValue() -ne 'DEV') { throw 'Expected a local DEV build' }
$app.GetName().Version.ToString(3)
$build.GetField('Number').GetRawConstantValue()
"""], cwd=ROOT, text=True, timeout=30)
    version, number = raw.strip().splitlines()
    require(subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()
            == os.environ['GITHUB_SHA'], 'Unexpected checkout revision')
    count = int(subprocess.check_output(['git', 'rev-list', '--count', 'HEAD'], cwd=ROOT))
    require(int(number) == count, 'Embedded build differs from the checkout')
    setup = package(directory, candidate, version, count)
    options = ['/ALLUSERS', '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/TASKS=']

    # msi-upgrade.ps1 left the candidate installed after exercising cancellation and retry.
    settings = profile / 'settings.xml'
    saved = {settings: digest(settings)}

    def verify(owner):
        require(related(family) == int(owner == 'msi'), 'Wrong number of MSI registrations')
        require(bool(registry(arp)) == bool(registry(state)) == (owner == 'inno'), 'Inno ownership mismatch')
        require(not registry(arp, user=True) and not registry(state, user=True), 'Unexpected per-user registration')
        folder = registry('SOFTWARE\\' + PRODUCT, 'InstallFolder')
        if owner == 'msi':
            require(folder and Path(folder) == installed.parent, 'Wrong MSI folder')
        else:
            require(folder is None, 'Stale MSI folder registration')
        require(not shortcut.exists(), 'Shortcut opt-out lost')
        require(installed.exists() == (owner != 'none'), 'Wrong installation state')
        if owner != 'none':
            require(digest(installed) == expected, 'Unexpected installed executable')
        if owner == 'inno':
            require(Path(registry(state, 'InstallDir')) == installed.parent and
                    registry(state, 'Version') == version and registry(state, 'Build') == number and
                    registry(state, 'Phase') == CHANNEL, 'Unexpected Setup metadata')
        require(all(p.exists() and digest(p) == h for p, h in saved.items()), 'User data changed')

    verify('msi')
    check_process(setup, *options, expected=7)
    verify('msi')
    print('PASS ordinary Setup refused to replace MSI and preserved its files')
    check_process(engine, '/x', msi, '/qn', '/norestart')
    verify('none')
    check_process(engine, '/i', msi, '/qn', '/norestart', 'INSTALLSHORTCUT=0')
    verify('msi')
    check_process(engine, '/x', msi, '/qn', '/norestart')
    verify('none')
    print('PASS retained MSI restored the same executable and its removal preserved user data')
    check_process(setup, *options)
    verify('inno')
    check_process(setup, *options, expected=7)
    verify('inno')
    check_process(installed.parent / 'unins000.exe', '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART')
    verify('none')
    print(f'PASS {PRODUCT} {version} build {number} ordinary install, duplicate refusal and removal')


if __name__ == '__main__':
    require_guest()
    with tempfile.TemporaryDirectory(dir=os.environ['RUNNER_TEMP']) as temp:
        exercise(Path(temp))
