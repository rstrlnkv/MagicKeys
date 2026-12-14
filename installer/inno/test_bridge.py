"""Simulated registration readbacks. No operating system changes or package launches."""
from copy import deepcopy
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import bridge as b


class Transition(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def inputs(self, product):
        family = b.FAMILY[product]
        old = dict(family=family, scope='machine', directory='C:\\Program Files\\' + product, shortcut=False,
                   channel='STABLE', version='0.3.0', number=100, settings='a' * 64)
        data = dict(installed=old, consent=True, interrupted=False, recoveryReady=True, observations=[])
        for name, ext, version, number, label in [('bridge','msi','0.4.0',101,'004A101'),
                                                   ('setup','exe','0.5.0',102,'005A102')]:
            suffix = '-stable' if product == 'DIIISPL' else ''
            filename = product + '-' + version + suffix + '-x64.msi' if ext == 'msi' else product + '-' + label + '.exe'
            path = self.root / filename
            path.write_bytes(label.encode())
            plan = dict(project=product.lower(), family=family, platformCheck='msi', source='a'*40,
                        version=version, sourceVersion=version, channel='STABLE', stage='RC',
                        status='reserved', buildNumber=number, gitCount=90, highWater=number,
                        iteration=1, revision=0, request='bid1-1-'+label, buildIdentifier=label)
            data[name] = dict(plan=plan, format=ext, signer=b.PUBLISHER, verified=True, family=family,
                              version=version, build=label, file=path.name, sha256=b.digest(path))
        return data

    def add(self, data, stage):
        old = data['installed']
        owner = dict(old, format='msi')
        del owner['settings']
        if stage != 'old':
            target = data['setup' if stage == 'inno' else 'bridge']
            owner.update(format=target['format'], version=target['version'], number=target['plan']['buildNumber'])
        row = dict(stage=stage, binding=b.binding_id(data), idle=True, dllLoaded=False, otherScope=False,
                   settings=old['settings'], owners=[] if stage == 'detached' else [owner],
                   directoryAbsent=stage=='detached', recoveryVerified=True, consented=True)
        data['observations'].append(row)
        return row

    def test_both_families_handoff_and_recovery(self):
        for product in b.FAMILY:
            data = self.inputs(product)
            for stage, action in [('old','CHECK_BRIDGE'), ('bridge','CHECK_MSI_REMOVAL'), ('detached','CHECK_SETUP')]:
                self.add(data,stage)
                result = b.rehearse(product,data,self.root)
                self.assertEqual(result['action'],action)
                self.assertEqual(result['setupOptions'], ['/ALLUSERS','/TASKS='] if stage == 'detached' else [])
                self.assertFalse(result['installAuthorized'] or result['publicationAuthorized'] or result['shortcut'])
                for flag in [dict(consent=False),dict(interrupted=True)]:
                    expected = 'RESTORE_BRIDGE' if stage == 'detached' else 'KEEP_MSI'
                    self.assertEqual(b.rehearse(product,dict(data,**flag),self.root)['action'],expected)
            recovery = deepcopy(data)
            self.add(recovery,'restored')
            self.assertEqual(b.rehearse(product,recovery,self.root)['action'],'ROLLED_BACK')
            self.add(data,'inno')
            self.assertEqual(b.rehearse(product,data,self.root)['action'],'COMPLETE')

    def test_successor_is_product_specific_and_never_replaces_the_bridge_pin(self):
        for product in b.FAMILY:
            data = self.inputs(product)
            pin = 'A' * 64
            data['setup'].update(signer=pin, windowsTrusted=True)
            self.add(data, 'old')
            with self.assertRaisesRegex(ValueError, 'unexpected signer'):
                b.rehearse(product, data, self.root)
            with patch.dict(b.SUCCESSORS, {product: pin}):
                self.assertEqual(b.rehearse(product, data, self.root)['action'], 'CHECK_BRIDGE')
                for target, change in [('bridge', dict(signer=pin)), ('setup', dict(windowsTrusted=False)),
                                       ('setup', dict(signer=b.PUBLISHER)), ('setup', dict(signer='B'*64))]:
                    changed = deepcopy(data)
                    changed[target].update(change)
                    changed['observations'][0]['binding'] = b.binding_id(changed)
                    with self.assertRaisesRegex(ValueError, 'unexpected signer'):
                        b.rehearse(product, changed, self.root)

    def test_ownership_and_evidence(self):
        for product in b.FAMILY:
            data = self.inputs(product)
            self.add(data,'old')
            row = self.add(data,'bridge')
            def blocked(case):
                with self.assertRaises(ValueError):
                    b.rehearse(product,case,self.root)
            invalid = deepcopy(data)
            wrong = self.root / (product + '-0.3.9-x64.msi')
            wrong.write_bytes((self.root / data['bridge']['file']).read_bytes())
            invalid['bridge']['file'] = wrong.name
            for event in invalid['observations']:
                event['binding'] = b.binding_id(invalid)
            with self.assertRaisesRegex(ValueError, 'cannot discover'):
                b.rehearse(product,invalid,self.root)
            blocked(dict(data,recoveryReady=False))
            for change in (dict(directoryAbsent=True),dict(owners=row['owners']*2),dict(binding='wrong'),dict(otherScope=True),
                           dict(dllLoaded=True),dict(idle=False),dict(settings='b'*64)):
                blocked(dict(data,observations=[data['observations'][0],dict(row,**change)]))
            for name in ('setup','bridge'):
                for change in (dict(signer='other'),dict(verified=False),dict(sha256='f'*64),
                               dict(file='../payload.exe'),dict(family='other'),dict(build='wrong')):
                    blocked(dict(data,**{name:dict(data[name],**change)}))
            for change in (dict(scope='user'),dict(directory='C:\\Other'),dict(version='0.4.0'),dict(number=101)):
                blocked(dict(data,installed=dict(data['installed'],**change)))
            row = self.add(data,'detached')
            blocked(dict(data,recoveryReady=False))
            blocked(dict(data,interrupted=0))
            for change in (dict(directoryAbsent=False),dict(owners=[{}]),dict(consented=False),dict(recoveryVerified=False)):
                blocked(dict(data,observations=data['observations'][:-1]+[dict(row,**change)]))
            target = self.add(data,'inno')
            blocked(dict(data,observations=data['observations'][:-1]+[dict(target,directoryAbsent=True)]))
            for change in (dict(scope='user'),dict(shortcut=True),dict(directory='C:\\Other'),dict(number=101)):
                blocked(dict(data,observations=data['observations'][:-1]+[dict(target,owners=[dict(target['owners'][0],**change)])]))
            blocked(dict(data,observations=data['observations'][1:]))


if __name__ == '__main__':
    unittest.main()
