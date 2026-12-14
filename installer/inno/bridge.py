"""Reconcile a signed MSI bridge and Inno handoff in an isolated migration exercise.

The caller supplies independently verified package and machine observations.
This module never executes packages or modifies registrations.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

from candidate import FAMILY, check_entry, digest, load_json, require, validate

PUBLISHER = '103850469089DEECC19D0DD6CE1D4DD3307601FA'


# Uppercase SHA-256 of the DER leaf. Empty means the original pin is still required.
SUCCESSORS = {'MagicKeys': '', 'DIIISPL': ''}


def version(text):
    require(re.fullmatch(r'(?:0|[1-9][0-9]*)(?:[.](?:0|[1-9][0-9]*)){2}', text), 'Invalid MSI version')
    parts = tuple(map(int, text.split('.')))
    require(all(x <= y for x, y in zip(parts, (255, 255, 65535))), 'MSI version out of range')
    return parts


def package(product, row, kind, folder):
    plan = row['plan']
    validate(product, plan)
    # Legacy MSI always uses the original signer, even when Setup changes identity.
    pin = SUCCESSORS[product] if kind == 'exe' else ''
    identity = row['signer'] == PUBLISHER
    if pin:
        identity = (re.fullmatch('[0-9A-F]{64}', pin) and row['signer'] == pin
                    and row.get('windowsTrusted') is True)
    require(row['format'] == kind and identity and row['verified'] is True,
            'Unverified package or unexpected signer')
    require(row['family'] == FAMILY[product] and row['version'] == plan['version']
            and row['build'] == plan['buildIdentifier'], 'Embedded identity mismatch')
    name = row['file']
    require(re.fullmatch(product + r'-[A-Za-z0-9._-]+[.]' + kind, name), 'Unexpected package name')
    if kind == 'msi':
        suffix = '-' + plan['channel'].lower() if product == 'DIIISPL' else ''
        require(name == product + '-' + plan['version'] + suffix + '-x64.msi',
                'The legacy updater cannot discover this MSI')
    path = folder / name
    check_entry(path)
    require(path.stat().st_size > 0 and digest(path) == row['sha256'], 'Package bytes changed')
    return plan


def binding_id(evidence):
    binding = {k: evidence[k] for k in ('installed', 'bridge', 'setup')}
    return hashlib.sha256(json.dumps(binding, sort_keys=True, separators=(',', ':')).encode()).hexdigest()


def rehearse(product, evidence, folder):
    """Derive the next safe lab step from ordered readbacks. Never trust a saved step alone."""
    check_entry(folder, directory=True)
    old = evidence['installed']
    require(old['family'] == FAMILY[product] and old['scope'] == 'machine'
            and old['channel'] in ('DEV', 'STABLE') and type(old['shortcut']) is bool,
            'Unknown MSI owner, scope, channel or shortcut')
    require(old['directory'] == 'C:\\Program Files\\' + product, 'Retain the custom MSI location pending review')
    require(type(old['number']) is int and old['number'] > 0 and
            re.fullmatch('[a-f0-9]{64}', old['settings']), 'Missing original build or settings evidence')
    bridge = package(product, evidence['bridge'], 'msi', folder)
    setup = package(product, evidence['setup'], 'exe', folder)
    require(version(old['version']) < version(bridge['version']) <= version(setup['version'])
            and old['number'] < bridge['buildNumber'] < setup['buildNumber']
            and bridge['request'] != setup['request'], 'Require a forward bridge and separate reservations')
    require(old['channel'] == bridge['channel'] == setup['channel'], 'Preserve the installed channel')
    require(evidence['bridge']['sha256'] != evidence['setup']['sha256'], 'Distinct packages required')
    identity = binding_id(evidence)
    states = evidence['observations']
    require(isinstance(states, list) and states, 'Missing installation readback')
    transitions = {
        'start': {'old'}, 'old': {'bridge'}, 'bridge': {'detached'},
        'detached': {'inno','restored'}, 'inno': set(), 'restored': set()
    }
    prior = 'start'
    for row in states:
        stage = row['stage']
        require(stage in transitions[prior] and row['binding'] == identity, 'Wrong attempt or skipped step')
        require(row['idle'] is True and row['dllLoaded'] is False and row['otherScope'] is False,
                'Close active applications and loaded integrations before handoff')
        require(row['settings'] == old['settings'], 'Settings changed during migration')
        expected = {'old':old, 'bridge':bridge, 'restored':bridge, 'inno':setup}.get(stage)
        if expected is None:
            require(row['recoveryVerified'] is True and row['consented'] is True,
                    'Missing recovery or prior consent evidence')
            require(row['owners'] == [] and row['directoryAbsent'] is True,
                    'MSI ownership or residual files block Setup')
        else:
            owner = dict(format='exe' if stage == 'inno' else 'msi', family=old['family'],
                         scope=old['scope'], directory=old['directory'], shortcut=old['shortcut'],
                         version=expected['version'], number=old['number'] if stage == 'old' else expected['buildNumber'],
                         channel=old['channel'])
            require(row['directoryAbsent'] is False and row['owners'] == [owner] and type(row['owners'][0]['shortcut']) is bool and
                    type(row['owners'][0]['number']) is int, 'Duplicate registration or changed install identity')
        prior = stage
    consent = evidence['consent']
    require(all(type(evidence[k]) is bool for k in ('consent','interrupted','recoveryReady')),
            'Unknown consent, interruption or recovery state')
    if prior == 'inno':
        require(consent and evidence['interrupted'] is False, 'Unconfirmed setup completion')
    if prior in ('inno','restored'):
        action = 'COMPLETE' if prior == 'inno' else 'ROLLED_BACK'
    elif prior == 'detached':
        require(evidence['recoveryReady'], 'Bridge recovery unavailable')
        action = 'CHECK_SETUP' if consent and evidence['interrupted'] is False else 'RESTORE_BRIDGE'
    elif not consent or evidence['interrupted'] is not False:
        action = 'KEEP_MSI'
    elif prior == 'old':
        action = 'CHECK_BRIDGE'
    else:
        require(evidence['recoveryReady'] is True, 'Verify recovery before releasing MSI ownership')
        action = 'CHECK_MSI_REMOVAL'
    # Only the machine-wide path can inherit a legacy per-machine installation.
    options = []
    if action == 'CHECK_SETUP':
        options = ['/ALLUSERS', '/TASKS=shortcut' if old['shortcut'] else '/TASKS=']
    return dict(binding=identity, action=action, setupOptions=options, scope=old['scope'], directory=old['directory'],
                shortcut=old['shortcut'], installAuthorized=False, publicationAuthorized=False)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('product', choices=FAMILY)
    parser.add_argument('evidence',type=Path)
    parser.add_argument('packages',type=Path)
    args = parser.parse_args()
    try:
        result = rehearse(args.product, load_json(args.evidence.read_text(encoding='utf-8')), args.packages)
        print(json.dumps(result, indent=2))
    except (OSError,ValueError,TypeError,KeyError,AttributeError) as error:
        sys.exit('Migration blocked: ' + str(error))
