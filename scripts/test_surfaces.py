import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

from surfaces import GOLDENS, check_surfaces, package_settings, project_settings


class SurfaceTests(unittest.TestCase):
    def test_xcode_settings_include_inherited_warnings_and_target_entitlements(self):
        def config_list(*keys):
            return {'buildConfigurations': keys}

        def debug(**settings):
            return {'name': 'Debug', 'buildSettings': settings}

        project = {'rootObject': 'project', 'objects': {
            'project': {'targets': ['app'], 'buildConfigurationList': 'project-configurations'},
            'app': {'name': 'Example', 'buildConfigurationList': 'app-configurations'},
            'project-configurations': config_list('project-debug'),
            'app-configurations': config_list('app-debug'),
            'project-debug': debug(MACOSX_DEPLOYMENT_TARGET='27.0', SWIFT_VERSION='6.0',
                                   SWIFT_TREAT_WARNINGS_AS_ERRORS='YES', OTHER_SWIFT_FLAGS=['-warnings-as-errors']),
            'app-debug': debug(SWIFT_VERSION='5.0', CODE_SIGN_ENTITLEMENTS='App.entitlements',
                             OTHER_SWIFT_FLAGS=['$(inherited)', '-suppress-warnings']),
        }}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'App.entitlements').write_bytes(plistlib.dumps({'com.example.feature': True}))
            lines = list(project_settings(root, project))
        self.assertIn('Xcode Example/Debug MACOSX_DEPLOYMENT_TARGET = "27.0"', lines)
        self.assertIn('Xcode Example/Debug SWIFT_TREAT_WARNINGS_AS_ERRORS = "YES"', lines)
        self.assertIn('Xcode Example/Debug OTHER_SWIFT_FLAGS = ["-warnings-as-errors","-suppress-warnings"]', lines)
        self.assertIn('Xcode Example/Debug SWIFT_VERSION = "5.0"', lines)
        self.assertIn('Xcode Example/Debug CODE_SIGN_ENTITLEMENTS keys = ["com.example.feature"]', lines)

    def test_package_settings_record_tools_version_and_resolved_warning_setting(self):
        setting = {'kind': {'treatAllWarnings': {'_0': 'error'}}, 'tool': 'swift'}
        package = {'toolsVersion': {'_version': '6.2.0'}, 'targets': [
            {'name': 'Example', 'settings': [setting]},
        ]}
        self.assertEqual(list(package_settings(package)), [
            'Package tools version = 6.2.0',
            'Package Example swiftSettings = [{"kind":{"treatAllWarnings":{"_0":"error"}},"tool":"swift"}]',
        ])

    def test_missing_and_changed_goldens_fail_until_explicitly_updated(self):
        with tempfile.TemporaryDirectory() as directory, \
                patch('surfaces.build_settings', return_value=['current build']), \
                patch('surfaces.script_interface', return_value=['current environment']), \
                patch('surfaces.persistence_surface', return_value=['current persistence']):
            root = Path(directory)
            (root / GOLDENS).mkdir(parents=True)
            build = root / GOLDENS / 'build-settings.golden'
            script = root / GOLDENS / 'script-interface.golden'
            persistence = root / GOLDENS / 'persistence-surface.golden'
            other = root / GOLDENS / 'unrelated.golden'
            build.write_text('old build\n')
            other.write_text('untouched\n')

            with patch.dict(os.environ, {'KOECHO_UPDATE_GOLDEN': '0'}):
                result = check_surfaces(root, root, 30)
            self.assertFalse(result['success'])
            self.assertIn('+current build', result['goldens'][build.name]['diff'])
            self.assertIn('Missing golden', result['goldens'][script.name]['message'])
            self.assertEqual(build.read_text(), 'old build\n')
            self.assertFalse(script.exists())
            self.assertIn('Missing golden', result['goldens'][persistence.name]['message'])
            self.assertFalse(persistence.exists())

            with patch.dict(os.environ, {'KOECHO_UPDATE_GOLDEN': '1'}):
                self.assertTrue(check_surfaces(root, root, 30)['success'])
            self.assertEqual(build.read_text(), 'current build\n')
            self.assertEqual(script.read_text(), 'current environment\n')
            self.assertEqual(other.read_text(), 'untouched\n')
            self.assertEqual(persistence.read_text(), 'current persistence\n')

            with patch.dict(os.environ, {'KOECHO_UPDATE_GOLDEN': '0'}):
                self.assertTrue(check_surfaces(root, root, 30)['success'])
