"""仅在临时的 RAPL 和 KScreen 环境中执行两种配置。"""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

PROJECT = Path(__file__).resolve().parents[1]


class ProfileTest(unittest.TestCase):
    def setUp(self):
        self.root = root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.script = root / 'power_profile.py'
        shutil.copy(PROJECT / self.script.name, self.script)
        text = self.script.read_text().replace('/sys/class/powercap/intel-rapl:0', str(root))
        self.assertNotIn('/sys/', text)
        self.script.write_text(text)
        self.saved = root / '.local/state/mibook-display-power/ac-colour.json'
        for name, value in dict(name='package-0', enabled='1', constraint_0_name='long_term',
                                constraint_1_name='short_term', constraint_0_power_limit_uw='35000000',
                                constraint_1_power_limit_uw='45000000').items():
            (root / name).write_text(value + '\n')
        output = dict(name="eDP-1", connected=True, enabled=True, currentModeId="1",
                      modes=[dict(id=key, refreshRate=hz, size=dict(width=3120, height=2080))
                             for key, hz in [('1', 120.0), ('2', 60.0)]])
        output.update(hdr=True, wcg=True, **{'sdr-brightness': 500})
        (root/'screen').write_text(json.dumps({'outputs':[output]}))
        doctor = root / 'kscreen-doctor'
        doctor.write_text("""#!/usr/bin/python3
import json, os, sys
from pathlib import Path
screen = Path('screen')
if sys.argv[1:] == ['-j']:
    print(screen.read_text())
    sys.exit()
if os.environ['BEHAVIOR'] == 'fail':
    sys.exit(9)
if os.environ['BEHAVIOR'] == 'ignored':
    sys.exit()
data = json.loads(screen.read_text())
panel = data['outputs'][0]
for arg in sys.argv[1:]:
    out, name, key, value = arg.split('.')
    assert (out, name) == ('output', 'eDP-1')
    if key == 'mode':
        panel['currentModeId'] = value
    elif key in ('hdr', 'wcg'):
        panel[key] = value == 'enable'
    elif key == 'sdr-brightness':
        panel[key] = int(value)
    else:
        sys.exit(1)
screen.write_text(json.dumps(data))
""")
        doctor.chmod(0o755)

    def run_profile(self, profile='powersave', expect=0, behavior='normal'):
        env = dict(PATH=f'{self.root}:/usr/bin', XDG_RUNTIME_DIR=str(self.root),
                   HOME=str(self.root), BEHAVIOR=behavior)
        run = subprocess.run([self.script, profile], cwd=self.root, env=env,
                             text=True, capture_output=True, timeout=10)
        self.assertEqual(run.returncode, expect, run.stdout+run.stderr)
        return run

    def test_invalid_profile_does_nothing(self):
        self.run_profile('unknown', expect=64)
        self.assertFalse(self.saved.exists())
        self.assertEqual(int((self.root/'constraint_0_power_limit_uw').read_text()), 35000000)

    def test_colour_restore_after_low_battery(self):
        self.run_profile()
        screen = self.root/'screen'
        data = json.loads(screen.read_text())
        panel = data['outputs'][0]
        self.assertFalse(panel['hdr'])
        self.assertFalse(panel['wcg'])
        panel['sdr-brightness'] = 300
        screen.write_text(json.dumps(data))
        self.run_profile()
        self.run_profile('balance')
        panel = json.loads(screen.read_text())['outputs'][0]
        self.assertTrue(panel['hdr'] and panel['wcg'])
        self.assertEqual(panel['sdr-brightness'], 500)
        self.assertFalse(self.saved.exists())

    def test_both_modes(self):
        for profile, limits, mode in [('powersave', [6,12], '2'), ('balance', [35,45], '1')]:
            self.run_profile(profile)
            for i, watts in enumerate(limits):
                self.assertEqual(int((self.root/f'constraint_{i}_power_limit_uw').read_text()), watts*1000000)
            self.assertEqual(json.loads((self.root/'screen').read_text())['outputs'][0]['currentModeId'], mode)

    def test_failure_or_driver_ignoring_request(self):
        for behavior in ['fail', 'ignored']:
            run = self.run_profile(expect=2, behavior=behavior)
            self.assertNotIn('显示回读已确认', run.stdout)
            self.assertIn('功耗回读已确认', run.stdout)

    def test_bad_rapl_does_not_block_display(self):
        (self.root/'constraint_1_name').write_text('peak_power\n')
        run = self.run_profile(expect=1)
        self.assertIn('显示回读已确认', run.stdout)
        self.assertEqual((self.root/'constraint_0_power_limit_uw').read_text(), '35000000\n')

    def test_both_fail(self):
        (self.root/'enabled').write_text('0\n')
        (self.root/'screen').write_text('{"outputs":[]}')
        self.run_profile(expect=3)
