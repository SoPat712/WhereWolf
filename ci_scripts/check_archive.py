#!/usr/bin/env python3
"""Check an App Store archive: python3 ci_scripts/check_archive.py WhereWolf.xcarchive

Archive with WHEREWOLF_APP_STORE=YES. Signing is not checked, so an unsigned archive works."""
import plistlib
import sys
from pathlib import Path

if len(sys.argv) != 2:
    sys.exit(__doc__)
app = Path(sys.argv[1]) / 'Products/Applications/WhereWolf.app'
if not app.is_dir():
    sys.exit(f'No app at {app}')
problems = []


def expect(condition, message):
    if not condition:
        problems.append(message)


def load(bundle, name='Info.plist'):
    path = bundle / name
    expect(path.exists(), f'{bundle.name} has no {name}')
    return plistlib.loads(path.read_bytes()) if path.exists() else {}


widget = app / 'PlugIns/WhereWolfTrackingActivity.appex'
watch = app / 'Watch/WhereWolfWatch.app'
info = load(app)
for bundle in (widget, watch):
    other = load(bundle)
    for key in ('CFBundleShortVersionString', 'CFBundleVersion'):
        expect(other.get(key) == info.get(key), f'{bundle.name} {key} is {other.get(key)}, the app has {info.get(key)}')

# Silent audio, test diagnostics and preview fixtures stay out of the App Store.
expect(set(info.get('UIBackgroundModes', [])) == {'location', 'processing'},
       f"background modes are {info.get('UIBackgroundModes')}")
binary = (app / 'WhereWolf').read_bytes()
for word in ('TestFlightDiagnostics', 'SilentAudioWorker', 'HistoryPreviewFixture',
             'InsightsFixtures', 'TripActivityPreview', '-WhereWolfHistoryPreview', '-WhereWolfInsightsPreview',
             '-WhereWolfMotionTour', '-WhereWolfQRScanPreview'):
    expect(word.encode() not in binary, f'the app binary contains {word}')
expect(not list(app.rglob('*.xctest')) and not list(app.rglob('*.storekit')), 'test files are in the app')

for key in ('NSLocationWhenInUseUsageDescription', 'NSLocationAlwaysAndWhenInUseUsageDescription',
            'NSMotionUsageDescription', 'NSCameraUsageDescription', 'NSHealthShareUsageDescription',
            'NSHealthUpdateUsageDescription'):
    expect(info.get(key), f'{key} is missing')
expect(info.get('ITSAppUsesNonExemptEncryption') is False, 'export compliance is not answered')
for bundle in (app, widget):
    manifest = load(bundle, 'PrivacyInfo.xcprivacy')
    expect(manifest.get('NSPrivacyTracking') is False, f'{bundle.name} does not declare tracking off')
expect((app / 'FMDB_Privacy.bundle').is_dir(), 'FMDB has no privacy manifest')
expect((app / 'Acknowledgements.txt').is_file(), 'the third-party notices are missing')

size = sum(path.stat().st_size for path in app.rglob('*') if path.is_file()) / 1_000_000
print('\n'.join(problems) or f"WhereWolf {info['CFBundleShortVersionString']} ({info['CFBundleVersion']}), {size:.1f} MB: passed.")
sys.exit(bool(problems))
