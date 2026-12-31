#!/usr/bin/env python3
"""Check translation coverage, format safety and reproducible generation."""
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
FORMAT = re.compile(r'%(?:\d+\$)?[-+#0 ]*\d*(?:\.\d+)?(?:ll|l|h|z|t|j)?[diuoxXfFeEgGaAcCsSp@%]')


def table(path):
    result = {}
    for line in path.read_text().splitlines():
        key, value = line.split(' = ', 1)
        key, value = json.loads(key), json.loads(value[:-1])
        if key in result:
            raise AssertionError(f'Duplicate key: {key}')
        result[key] = value
    return result


class LocalizationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / 'scripts').mkdir()
        for name in ('localizations.py', 'localizations-de.json'):
            shutil.copy(ROOT / 'scripts' / name, self.root / 'scripts' / name)

    def generate(self):
        return subprocess.run(['python3', str(self.root / 'scripts/localizations.py')], capture_output=True, text=True)

    def test_coverage_formats_and_generated_resources(self):
        result = self.generate()
        self.assertEqual(result.returncode, 0, result.stderr)
        english = table(ROOT / 'MacPad/Resources/en.lproj/Localizable.strings')
        for locale in ('en', 'zh-Hans', 'ja', 'de'):
            path = Path(f'MacPad/Resources/{locale}.lproj/Localizable.strings')
            values = table(ROOT / path)
            self.assertEqual(values.keys(), english.keys())
            self.assertEqual((self.root / path).read_bytes(), (ROOT / path).read_bytes())
            for key, value in values.items():
                self.assertTrue(value.strip(), (locale, key))
                self.assertEqual(FORMAT.findall(value), FORMAT.findall(english[key]), (locale, key))
                if locale == 'de':
                    self.assertNotRegex(value, r'[\u3400-\u9fff\u3040-\u30ff]')

    def reject_change(self, mutate):
        path = self.root / 'scripts/localizations-de.json'
        values = json.loads(path.read_text())
        mutate(values)
        path.write_text(json.dumps(values))
        result = self.generate()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.root / 'MacPad/Resources').exists(), 'Invalid translations must fail before writing any resource')
        return result.stderr

    def test_missing_key_rejected(self):
        self.assertIn('missing=', self.reject_change(lambda values: values.pop('保存')))

    def test_extra_key_rejected(self):
        self.assertIn('extra=', self.reject_change(lambda values: values.update(extra='Extra')))

    def test_invalid_format_rejected(self):
        self.assertIn('format', self.reject_change(lambda values: values.update({'字号 %ld': 'Schriftgröße %@'})))


if __name__ == '__main__':
    unittest.main()
