"""Exercise the early-boot loader without privileges or real kernel modules."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ChargeLoadTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.bat = self.root / 'BAT0'
        (self.bat / 'extensions').mkdir(parents=True)
        self.link = self.bat / 'extensions/xiaomi-charge-wmi'
        self.attr = self.bat / 'charge_control_end_threshold'
        self.attr.write_text('100\n')
        self.attempts = self.root / 'attempts'

    def run_loader(self, retries):
        text = (ROOT / 'native/charge-load').read_text()
        text = text.replace('/sys/class/power_supply/BAT0', str(self.bat))
        text = text.replace('/sys/module/', str(self.root) + '/')
        self.assertNotIn('/sys/', text)
        script = '''
        modprobe() {
            [[ $1 == xiaomi_charge_wmi ]] || exit 2
            echo probe >> attempts
            [[ -e ready ]] || return 1
            mkdir "$1"
            ln -s "$PWD/$1" BAT0/extensions/xiaomi-charge-wmi
        }
        sleep() { touch ready; }
        ''' + text.replace('SECONDS + 45', f'SECONDS + {retries}')
        return subprocess.run(['bash', '-c', script], cwd=self.root, timeout=3,
                              capture_output=True, text=True)

    def test_retry_then_read_without_writing(self):
        result = self.run_loader(1)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.attempts.read_text().splitlines(), ['probe', 'probe'])
        self.assertEqual(self.attr.read_text(), '100\n')

    def test_refuse_foreign_interface(self):
        self.assertEqual(self.run_loader(0).returncode, 1)

    def test_refuse_invalid_readback(self):
        (self.root / 'xiaomi_charge_wmi').mkdir()
        self.link.symlink_to(self.root / 'xiaomi_charge_wmi')
        self.attr.write_text('0\n')
        self.assertEqual(self.run_loader(0).returncode, 1)
        self.assertFalse(self.attempts.exists())
        self.assertEqual(self.attr.read_text(), '0\n')
