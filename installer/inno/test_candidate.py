"""Portable fixture tests. No real installer, Windows trust or host settings."""
import hashlib
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

import candidate as c


class Candidate(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.payload = self.root / 'payload'
        self.payload.mkdir()

    def fixture(self, product, stage):
        channel = 'STABLE' if stage == 'RC' else stage
        plan = dict(project=product.lower(), family=c.FAMILY[product], platformCheck='msi',
                    source='c' * 40, version='0.5.0', sourceVersion='0.5.0', channel=channel,
                    stage=stage, status='reserved', buildNumber=117, gitCount=115,
                    highWater=117, iteration=1, revision=1 if channel == 'DEV' else 0,
                    request='bid1-1-ab12', buildIdentifier='005A117' + ('a' if channel == 'DEV' else ''))
        paths = [product + '.exe', 'LICENSE.txt', 'README.md']
        if product == 'MagicKeys':
            paths += ['layouts/en-GB.xml']
        else:
            paths += ['MANUAL.md']
            if channel == 'DEV':
                paths += ['DIIISPL.ExplorerTAP.dll']
        hashes = {}
        for path in paths:
            f = self.payload / path
            f.parent.mkdir(exist_ok=True)
            f.write_bytes(path.encode())
            hashes[path] = hashlib.sha256(f.read_bytes()).hexdigest()
        return plan, hashes

    def test_rendered_setup(self):
        plan, hashes = self.fixture('MagicKeys', 'RC')
        out = self.root / 'out'
        c.stage('MagicKeys', plan, self.payload, hashes, out)
        stem = c.render('MagicKeys', plan, out)
        self.assertEqual(stem, 'MagicKeys-0.5.0-005A117-candidate')
        script = (out / 'Setup.iss').read_text(encoding='utf-8-sig')
        self.assertIn('#define Number "117"', script)
        self.assertIn('#define Family "' + c.FAMILY['MagicKeys'] + '"', script)

    @unittest.skipUnless(os.environ.get('INNO_FIXTURE_COMPILER'), 'requires an isolated Inno compiler')
    def test_compile_both_channels_without_installing(self):
        compiler = Path(os.environ['INNO_FIXTURE_COMPILER'])
        self.assertTrue(compiler.is_absolute() and compiler.name.lower() == 'iscc.exe')
        for product in c.FAMILY:
            for stage in ('DEV', 'RC'):
                with self.subTest(product=product, stage=stage):
                    self.payload = self.root / (product + stage)
                    self.payload.mkdir()
                    plan, hashes = self.fixture(product, stage)
                    out = self.root / (product + stage + '-out')
                    c.stage(product, plan, self.payload, hashes, out)
                    stem = c.render(product, plan, out)
                    subprocess.run([compiler, '/Q', 'Setup.iss'], cwd=out, check=True, timeout=90)
                    self.assertGreater((out / (stem + '.exe')).stat().st_size, 0)

                    if (product, stage) in (('MagicKeys', 'DEV'), ('DIIISPL', 'RC')):
                        subprocess.run([compiler, '/DMigrationLab', '/Q', 'Setup.iss'],
                                       cwd=out, check=True, timeout=90)
                        self.assertGreater((out / (stem + '.exe')).stat().st_size, 0)

    def test_migration_marker_and_cleanup_are_lab_only(self):
        source = (c.HERE/'Setup.iss').read_text(encoding='utf-8')
        for action in ('.migration-id', 'uninsalwaysuninstall', 'RenameFile(Prepared, SelectedDir)'):
            start, tail = source.split(action)
            self.assertGreater(start.rfind('#ifdef MigrationLab'), start.rfind('#endif'))
            self.assertIn('#endif', tail)
        self.assertNotIn('[UninstallDelete]', source)
        self.assertNotIn('SaveStringToFile', source)
        self.assertLess(source.index('if String(Ticket) <> Attempt then Exit'),
                        source.index('RenameFile(Prepared, SelectedDir)'))

    @unittest.skipUnless(os.name == 'nt', 'requires Windows PowerShell')
    def test_first_copy_quarantine(self):
        # The CI driver may run in PowerShell 7. Let Windows PowerShell
        # discover its own built-in modules, including Get-FileHash.
        env = {k: v for k, v in os.environ.items() if k.upper() != 'PSMODULEPATH'}
        for product in c.FAMILY:
            subprocess.run(['powershell.exe', '-NoProfile', '-NonInteractive', '-File',
                            str(c.HERE/'TestPartial.ps1'), str(c.HERE/'Migration.ps1'),
                            product, str(self.root/product)], check=True, timeout=60, env=env)

    def test_reserved_identity(self):
        plan, _ = self.fixture('MagicKeys', 'DEV')
        c.validate('MagicKeys', plan)
        for key, bad in dict(project='diiispl', family='other', status='preview', buildNumber=True,
                             highWater=118, request='bid1-2-retry', source='a', version='00.5.0',
                             sourceVersion='0.6.0', stage='RC', revision=0, gitCount=118,
                             buildIdentifier='005A117b', platformCheck='android', channel='BETA').items():
            with self.subTest(key=key), self.assertRaises(ValueError):
                c.validate('MagicKeys', dict(plan, **{key:bad}))

    def test_diiispl_dev_requires_the_native_library(self):
        plan, hashes = self.fixture('DIIISPL', 'DEV')
        c.verify_files('DIIISPL', plan, self.payload, hashes)
        dll = 'DIIISPL.ExplorerTAP.dll'
        (self.payload / dll).unlink()
        del hashes[dll]
        with self.assertRaises(ValueError):
            c.verify_files('DIIISPL', plan, self.payload, hashes)

    def test_immutable_candidate_and_allowlist(self):
        plan, hashes = self.fixture('DIIISPL', 'RC')
        c.validate('DIIISPL', plan)
        c.verify_files('DIIISPL', plan, self.payload, hashes)
        for extra in ['AGENTS.md', 'DIIISPL.ExplorerTAP.dll', 'DIIISPL.exe.config', 'layouts/other.xml']:
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                c.verify_files('DIIISPL', plan, self.payload, {**hashes, extra:'f'*64})
        (self.payload / 'README.md').write_bytes(b'changed')
        with self.assertRaises(ValueError):
            c.verify_files('DIIISPL', plan, self.payload, hashes)

    def test_malicious_or_ambiguous_path(self):
        plan, hashes = self.fixture('MagicKeys', 'DEV')
        c.verify_files('MagicKeys', plan, self.payload, hashes)
        for name in ['../x','C:/x','layouts/../x.xml','layouts/EN-GB.xml','layouts/x";Flags.xml','layouts/aux.xml']:
            with self.subTest(name=name), self.assertRaises(ValueError):
                c.verify_files('MagicKeys', plan, self.payload, {**hashes, name:'a'*64})
        (self.payload / 'AGENTS.md').touch()
        with self.assertRaises(ValueError):
            c.verify_files('MagicKeys', plan, self.payload, hashes)

    def test_stages_once_without_linked_files_or_overwriting(self):
        plan, hashes = self.fixture('MagicKeys', 'RC')
        out = self.root / 'build'
        staged = c.stage('MagicKeys', plan, self.payload, hashes, out)
        self.assertEqual(c.digest(staged / 'MagicKeys.exe'), hashes['MagicKeys.exe'])
        with self.assertRaises(FileExistsError):
            c.stage('MagicKeys', plan, self.payload, hashes, out)
        os.link(staged / 'MagicKeys.exe', self.root / 'alias')
        with self.assertRaises(ValueError):
            c.verify_files('MagicKeys', plan, staged, hashes)

    def test_closed_channel_and_same_base_wrong_stage(self):
        plan, hashes = self.fixture('MagicKeys', 'RC')
        for change in (dict(stage='STABLE'), dict(stage='BETA',channel='BETA'),
                       dict(revision=1), dict(iteration=2, request='bid1-2-example')):
            with self.subTest(change=change), self.assertRaises(ValueError):
                c.stage('MagicKeys', dict(plan, **change), self.payload, hashes, self.root/'blocked')
        self.assertFalse((self.root/'blocked').exists())

    def test_template_excludes_any_destructive_msi_cutover(self):
        source = (c.HERE/'Setup.iss').read_text(encoding='utf-8')
        for guard in ['Installer.RelatedProducts(', 'Products.Count <> 0', 'RegKeyExists(Other, StateKey)',
                      'NewerBuild(PreviousBuild)', 'ComparePackedVersion(', 'UsePreviousPrivileges=yes',
                      'UsePreviousAppDir=yes', 'UsePreviousTasks=yes']:
            self.assertIn(guard, source)
        for unsafe in ('[InstallDelete]', '[Run]', 'msiexec', 'ignoreversion; Flags: replacesameversion'):
            self.assertNotIn(unsafe, source)

    def test_template_preserves_phase_for_same_base_ordering(self):
        # Enforce both the persisted decision and the comparison in the installation path.
        source = (c.HERE/'Setup.iss').read_text(encoding='utf-8')
        self.assertIn('ValueName: "Phase"; ValueData: "{#Channel}"', source)
        check = source.split('function PrepareToInstall', 1)[1]
        self.assertIn("if not RegQueryStringValue(Root, StateKey, 'Phase', PreviousPhase) then Exit;", check)
        self.assertIn("if (PreviousPhase <> 'DEV') and (PreviousPhase <> 'STABLE') then Exit;", check)
        self.assertIn("if (ComparePackedVersion(CandidateVersion, OldVersion) = 0) and (PreviousPhase = 'STABLE') then Exit;", check)
        self.assertLess(check.index("PreviousPhase = 'STABLE'"), check.index("Result := '';"))

    def test_duplicate_json_rejected(self):
        with self.assertRaises(ValueError):
            c.load_json('{"status":"reserved","status":"preview"}')


if __name__ == '__main__':
    unittest.main()
