import difflib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time


PROJECT = Path('Koecho.xcodeproj/project.pbxproj')
PACKAGE = Path('Packages/KoechoKit')
GOLDENS = Path('scripts/testdata')
BUILD_SETTINGS = {
    'PRODUCT_BUNDLE_IDENTIFIER',
    'MACOSX_DEPLOYMENT_TARGET',
    'SWIFT_VERSION',
    'SWIFT_DEFAULT_ACTOR_ISOLATION',
    'SWIFT_APPROACHABLE_CONCURRENCY',
    'ENABLE_APP_SANDBOX',
    'CODE_SIGN_ENTITLEMENTS',
    'WARNING_CFLAGS',
    'OTHER_SWIFT_FLAGS',
    'OTHER_CFLAGS',
    'OTHER_CPLUSPLUSFLAGS',
}


def json_value(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(',', ':'))


def configurations(objects, owner):
    return {
        objects[key]['name']: objects[key]
        for key in objects[owner['buildConfigurationList']]['buildConfigurations']
    }


def inherited_setting(value, parent):
    marker = '$(inherited)'
    if value == marker:
        return parent
    if isinstance(value, list):
        previous = parent if isinstance(parent, list) else [parent] if parent else []
        return [item for part in value for item in (previous if part == marker else [part])]
    if isinstance(value, str) and marker in value:
        previous = ' '.join(parent) if isinstance(parent, list) else parent or ''
        return value.replace(marker, previous)
    return value


def project_settings(root, project):
    objects = project['objects']
    project_object = objects[project['rootObject']]
    project_configs = configurations(objects, project_object)
    for target_key in project_object['targets']:
        target = objects[target_key]
        for name, configuration in configurations(objects, target).items():
            inherited = project_configs[name]
            prefix = f'Xcode {target["name"]}/{name}'
            if any('baseConfigurationReference' in config or 'baseConfigurationReferenceAnchor' in config
                   for config in (inherited, configuration)):
                raise ValueError(f'{prefix}: cannot compare settings from an xcconfig')
            project_values = inherited['buildSettings']
            target_values = configuration['buildSettings']
            for key in sorted(project_values.keys() | target_values.keys() | BUILD_SETTINGS):
                setting = key.split('[', 1)[0]
                if setting not in BUILD_SETTINGS and 'WARN' not in setting:
                    continue
                parent = project_values.get(key)
                value = inherited_setting(target_values[key], parent) if key in target_values else parent
                yield f'{prefix} {key} = {json_value(value)}'
                if setting == 'CODE_SIGN_ENTITLEMENTS' and value:
                    path = root / value.removeprefix('$(SRCROOT)/').removeprefix('$(PROJECT_DIR)/')
                    with path.open('rb') as file:
                        keys = sorted(plistlib.load(file).keys())
                    yield f'{prefix} {key} keys = {json_value(keys)}'


def package_settings(package):
    yield f'Package tools version = {package["toolsVersion"]["_version"]}'
    for target in package['targets']:
        prefix = f'Package {target["name"]}'
        settings = [json_value(item) for item in target['settings'] if item['tool'] == 'swift']
        yield f'{prefix} swiftSettings = [{",".join(settings)}]'


def command_output(command, timeout, **options):
    completed = subprocess.run(command, timeout=timeout, capture_output=True, **options)
    if completed.returncode:
        diagnostic = (completed.stderr or completed.stdout).decode(errors='replace').strip()
        raise ValueError(f'{command[0]} exited {completed.returncode}: {diagnostic}')
    return completed.stdout


def build_settings(root, timeout):
    project = json.loads(command_output(
        ['/usr/bin/plutil', '-convert', 'json', '-o', '-', str(root / PROJECT)], timeout))
    package = json.loads(command_output(
        ['xcrun', 'swift', 'package', '--package-path', str(root / PACKAGE), 'dump-package'], timeout))
    return [*project_settings(root, project), *package_settings(package)]


def echo_env(script, environment, payload, *, shell='/bin/sh', timeout=30):
    return command_output([shell, str(script)], timeout, env=environment, input=payload)


def script_interface(root, evidence, timeout):
    binary = evidence / 'script-interface'
    core = root / PACKAGE / 'Sources/KoechoCore'
    command_output(
        ['xcrun', 'swiftc', '-swift-version', '6',
         '-module-cache-path', str(evidence / 'module-cache'),
         str(core / 'ScriptRunner.swift'), str(core / 'ShellCommand.swift'),
         str(core / 'LoggerSubsystem.swift'),
         str(root / 'scripts/script_interface_probe.swift'), '-o', str(binary)], timeout)
    environments = json.loads(command_output([str(binary)], timeout, env={}))
    lines = [
        f'{scenario} {key} = {json_value(value)}'
        for scenario, environment in environments.items()
        for key, value in environment.items()
    ]
    example = echo_env(root / 'examples/echo-env.sh', environments['provided'], b'', timeout=timeout)
    _, _, variables = example.decode().partition('=== Environment ===\n')
    lines.extend(f'echo-env.sh {line}' for line in variables.splitlines())
    return lines


def persistence_surface(root, evidence, timeout):
    sources = root / PACKAGE / 'Sources'
    binary = evidence / 'persistence-surface'
    compiler = ['xcrun', 'swiftc', '-swift-version', '6', '-warnings-as-errors',
                '-module-cache-path', str(evidence / 'module-cache')]
    command_output(
        [*compiler, '-emit-library', '-emit-module', '-module-name', 'KoechoCore',
         '-emit-module-path', str(evidence / 'KoechoCore.swiftmodule'),
         '-Xlinker', '-install_name', '-Xlinker', '@rpath/libKoechoCore.dylib',
         *map(str, sorted((sources / 'KoechoCore').glob('*.swift'))),
         '-o', str(evidence / 'libKoechoCore.dylib')], timeout)
    command_output(
        [*compiler, '-I', str(evidence), '-L', str(evidence), '-lKoechoCore',
         '-Xlinker', '-rpath', '-Xlinker', str(evidence),
         str(sources / 'KoechoPlatform/HistoryStore.swift'),
         str(root / 'scripts/persistence_surface_probe.swift'), '-o', str(binary)], timeout)
    return command_output([str(binary)], timeout).decode().splitlines()


def compare_golden(path, lines, update):
    actual = '\n'.join(sorted(lines)) + '\n'
    if update:
        with tempfile.TemporaryDirectory(dir=path.parent) as directory:
            replacement = Path(directory) / path.name
            replacement.write_text(actual, encoding='utf-8')
            replacement.replace(path)
        return {'success': True}
    if not path.exists():
        return {'success': False, 'message': f'Missing golden: {path.name}'}
    expected = path.read_text(encoding='utf-8')
    if expected == actual:
        return {'success': True}
    diff = ''.join(difflib.unified_diff(
        expected.splitlines(keepends=True), actual.splitlines(keepends=True),
        fromfile=path.name, tofile='current'))
    return {'success': False, 'diff': diff}


def check_surfaces(root, evidence, timeout):
    started = time.monotonic()
    result = {'success': False, 'goldens': {}}
    update = os.environ.get('KOECHO_UPDATE_GOLDEN') == '1'
    try:
        snapshots = {
            'build-settings.golden': build_settings(root, timeout),
            'script-interface.golden': script_interface(root, evidence, timeout),
            'persistence-surface.golden': persistence_surface(root, evidence, timeout),
        }
        result['goldens'] = {
            name: compare_golden(root / GOLDENS / name, lines, update)
            for name, lines in snapshots.items()
        }
        result['success'] = all(item['success'] for item in result['goldens'].values())
        if not result['success']:
            result['message'] = 'Check the diffs. To accept them, rerun with KOECHO_UPDATE_GOLDEN=1.'
    except (OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError, plistlib.InvalidFileException) as error:
        result['message'] = str(error)
    result['duration_seconds'] = round(time.monotonic() - started, 3)
    return result
