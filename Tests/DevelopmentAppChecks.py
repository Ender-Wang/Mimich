"""Offline safety checks for the local Dev updater; never builds or launches an app."""
from functools import lru_cache
from pathlib import Path
import plistlib
import runpy
import subprocess
import tempfile
from unittest.mock import patch

repo = Path(__file__).resolve().parent.parent
module = runpy.run_path(str(repo / 'scripts/dev-app.py'), run_name='development_checks')
namespace = module['watcher_running'].__globals__
assert module['DESTINATION'].name == module['PRODUCT'].name == 'Mimich.app'

# Check both slices, even on Macs where Homebrew happens to supply the missing libraries.
maplibre = repo / 'Vendor/MapLibre/MapLibre.xcframework/macos-arm64_x86_64/MapLibre.framework/MapLibre'
dependencies = subprocess.check_output(['otool', '-arch', 'all', '-L', maplibre], text=True)
for line in dependencies.splitlines():
    if ' (compatibility version ' in line:
        assert line.strip().startswith(('/System/Library/', '/usr/lib/', '@rpath/', '@loader_path/', '@executable_path/')), line

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    pid_file = root / 'watch.pid'
    pid_file.write_text('123')
    script = str(repo / 'scripts/dev-app.py')
    with patch.dict(namespace, WATCH_PID=pid_file):
        for command, expected in [
            ('/Applications/Xcode.app/Python.app/Contents/MacOS/Python ' + script + ' --watch', True),
            ('/usr/bin/python3 ' + script + ' --watch', True),
            ('/usr/bin/python3 /other-checkout/scripts/dev-app.py --watch', False),
            ('/usr/bin/python3 ' + script, False),
            ('', False),
        ]:
            with patch('subprocess.run', return_value=subprocess.CompletedProcess([], 0, stdout=command)):
                assert module['watcher_running']() == expected, command

    for directory in ['Mimich', 'MimichWidget', 'MimichFileProvider', 'FileProviderShared', 'Shared', 'Config',
                      'Mimich.xcodeproj', 'build']:
        (root / directory).mkdir()
    source = root / 'Mimich/Example.swift'
    source.write_text('initial')
    with patch.dict(namespace, ROOT=root):
        initial = module['fingerprint']()
        (root / 'build/output.log').write_text('A build must not trigger another build')
        assert module['fingerprint']() == initial
        source.write_text('changed')
        assert module['fingerprint']() != initial
        changed = module['fingerprint']()
        (root / 'MimichFileProvider/Extension.swift').write_text('Finder access')
        assert module['fingerprint']() != changed, 'File Provider sources must trigger a Dev update'

    dev = root / 'Dev.app'
    product = root / 'Build.app'
    for app, executable in [(dev, 'MimichDev'), (product, 'Mimich')]:
        (app / 'Contents').mkdir(parents=True)
        with (app / 'Contents/Info.plist').open('wb') as stream:
            plistlib.dump({'CFBundleIdentifier': module['BUNDLE_ID'], 'CFBundleExecutable': executable}, stream)
    output = f'11 {dev}/Contents/MacOS/MimichDev\n12 {product}/Contents/MacOS/Mimich\n13 /Applications/Mimich.app/Contents/MacOS/Mimich\n14 /some/other/app\n'
    with patch.dict(namespace, DESTINATION=dev, PRODUCT=product), patch('subprocess.run', return_value=subprocess.CompletedProcess([], 0, stdout=output)):
        assert module['development_pids']() == [11, 12], 'Production and unrelated processes must never be stopped'

# Crosslink: the Info.plist each configuration builds, with Xcode's own build settings (read, not built). Release
# registers and announces the protocol's scheme; Dev only its own, which no other app takes part with.
import re


@lru_cache(maxsize=None)
def build_settings(target, configuration):
    output = subprocess.run(['xcodebuild', '-project', str(repo / 'Mimich.xcodeproj'), '-target', target,
                             '-configuration', configuration, '-showBuildSettings'],
                            cwd=repo, capture_output=True, text=True, check=True).stdout
    return dict(re.findall(r'^\s+(\w+) = (.*)$', output, re.M))


def processed_info(configuration):
    settings = build_settings('Mimich', configuration)
    template = (repo / 'Config/Info.plist').read_text()
    return plistlib.loads(re.sub(r'\$\((\w+)\)', lambda m: settings[m[1]], template).encode())


def crosslink_info(info):
    schemes = [scheme for entry in info['CFBundleURLTypes'] if entry['CFBundleURLName'].endswith('.crosslink')
               for scheme in entry['CFBundleURLSchemes']]
    every = [scheme for entry in info['CFBundleURLTypes'] for scheme in entry['CFBundleURLSchemes']]
    return schemes, every, info['ImmichCrosslink']['Version']


release_schemes, _, release_version = crosslink_info(processed_info('Release'))
assert (release_schemes, release_version) == (['immich-crosslink'], '0.2'), (release_schemes, release_version)
debug_schemes, debug_every, debug_version = crosslink_info(processed_info('Debug'))
assert debug_schemes == ['immich-crosslink-dev'], debug_schemes
assert 'immich-crosslink' not in debug_every, 'Dev must not register the public Crosslink scheme'
assert debug_version != '0.2', 'Dev must not announce the protocol draft other apps follow'
source = (repo / 'Mimich/App/Crosslink.swift').read_text()
assert '#if DEBUG\n    static let scheme = "immich-crosslink-dev"' in source, 'Crosslink.scheme must match the Debug plist'
print('Crosslink: Release registers immich-crosslink 0.2; Dev only immich-crosslink-dev')


# Finder access: each configuration's File Provider extension belongs to that configuration's app and App Group, so
# Dev never hands credentials to, or shares a replica with, the public app (read from Xcode's settings, nothing built).
def processed_provider(configuration):
    settings = build_settings('MimichFileProvider', configuration)
    template = (repo / 'Config/MimichFileProvider-Info.plist').read_text()
    return settings, plistlib.loads(re.sub(r'\$\((\w+)\)', lambda m: settings.get(m[1], ''), template).encode())


release_id = 'io.github.ender-wang.mimich'
assert module['BUNDLE_ID'] == release_id + '.dev'
for configuration, app_id in [('Debug', module['BUNDLE_ID']), ('Release', release_id)]:
    assert processed_info(configuration)['CFBundleName'] == 'Mimich'
    exported = {entry['UTTypeIdentifier'] for entry in processed_info(configuration)['UTExportedTypeDeclarations']}
    assert {'io.github.ender-wang.Mimich.asset-ids', 'io.github.ender-wang.Mimich.original-drag'} <= exported
    widget_scheme = 'mimich-dev' if configuration == 'Debug' else 'mimich'
    assert processed_info(configuration)['CFBundleURLTypes'][0]['CFBundleURLSchemes'] == [widget_scheme]
    assert build_settings('MimichWidget', configuration)['PRODUCT_BUNDLE_IDENTIFIER'] == app_id + '.Widget'
    app_settings = build_settings('Mimich', configuration)
    for target in ('Mimich', 'MimichWidget', 'MimichFileProvider'):
        target_settings = build_settings(target, configuration)
        assert target_settings['MIMICH_APP_BUNDLE_ID'] == app_id, (configuration, target)
        assert target_settings['INFOPLIST_KEY_CFBundleDisplayName'] == 'Mimich', (configuration, target)
        for key in ('CODE_SIGN_IDENTITY', 'DEVELOPMENT_TEAM', 'MIMICH_APP_GROUP'):
            assert target_settings.get(key) == app_settings.get(key), (configuration, target, key)
    settings, info = processed_provider(configuration)
    assert settings['PRODUCT_BUNDLE_IDENTIFIER'] == app_id + '.FileProvider', settings['PRODUCT_BUNDLE_IDENTIFIER']
    assert info['MimichAppBundleIdentifier'] == app_id, info
    assert info['MimichAppGroup'].endswith(app_id), info['MimichAppGroup']
    assert info['NSExtension']['NSExtensionFileProviderDocumentGroup'] == info['MimichAppGroup']
    assert info.get('NSAppTransportSecurity') == processed_info(configuration).get('NSAppTransportSecurity'), \
        'the File Provider must reach the same plain-HTTP servers as the app'
    assert app_settings['PRODUCT_BUNDLE_IDENTIFIER'] == app_id, 'MIMICH_APP_BUNDLE_ID must name the app'
print('Finder access: Dev and Release File Providers belong to their own app and App Group, with the app\'s ATS')
print('Dev updater source detection, watcher identity, and production-process isolation passed')
