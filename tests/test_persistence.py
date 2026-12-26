"""Exercise boot and resume against temporary files, including WMI-only fallback."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class RestoreTest(unittest.TestCase):
    def setUp(self):
        d = Path(self.enterContext(tempfile.TemporaryDirectory()))
        bat = d / 'BAT0'
        (bat / 'extensions').mkdir(parents=True)
        (bat / 'extensions/xiaomi-charge-wmi').symlink_to(d)
        self.attr = bat / 'charge_control_end_threshold'
        self.attr.write_text('100\n')
        self.saved = d / 'limit'
        self.saved.write_text('77\n')
        self.hybrid = d / 'parameters/hybrid'
        self.hybrid.parent.mkdir()
        self.hybrid.write_text('Y\n')
        text = (ROOT / 'native/persistence/charge-state').read_text()
        for src, dest in [('/sys/class/power_supply/BAT0', bat),
                          ('/sys/module/xiaomi_charge_wmi', d),
                          ('/var/lib/xiaomi-charge-wmi', d),
                          ('/run/xiaomi-charge-wmi', d / 'tmp')]:
            text = text.replace(src, str(dest))
        self.assertNotIn('/sys/', text)
        self.script = d / 'test.sh'
        self.script.write_text(text.replace('modprobe xiaomi_charge_wmi', 'false'))

    def action(self, arg, success=True):
        r = subprocess.run(['bash', self.script, arg], capture_output=True, text=True, timeout=10)
        self.assertEqual(r.returncode == 0, success, r.stderr)

    def test_boot_and_resume(self):
        self.action('boot')
        self.assertEqual(self.attr.read_text().strip(), '77')
        self.attr.write_text('83\n')
        self.action('save')
        self.action('pre')
        self.attr.write_text('100\n')
        self.action('save')
        self.action('post')
        self.assertEqual(self.attr.read_text().strip(), '83')

    def test_unknown_firmware_preserves_requested_value(self):
        self.hybrid.write_text('N\n')
        self.action('boot', False)
        self.action('save')
        self.assertEqual(self.saved.read_text().strip(), '77')
        self.assertEqual(self.attr.read_text().strip(), '100')
        self.hybrid.write_text('Y\n')
        self.action('boot')
        self.assertEqual(self.attr.read_text().strip(), '77')

    def test_preset_still_works_without_hybrid(self):
        self.hybrid.write_text('N\n')
        self.saved.write_text('80\n')
        self.action('boot')
        self.assertEqual(self.attr.read_text().strip(), '80')

    def test_invalid_record(self):
        self.saved.write_text('105\n')
        self.action('boot', False)
        self.assertEqual(self.attr.read_text().strip(), '100')
