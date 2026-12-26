"""仅在临时的 RAPL 和 KScreen 环境中执行两种配置。"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

PROJECT = Path(__file__).resolve().parents[1]


class ProfileTest(unittest.TestCase):
    def setUp(self):
        self.root = root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        for script in ['cpu_profile.sh', 'cpu_balance.sh', 'cpu_powersave.sh']:
            shutil.copy(PROJECT / script, root)
        common = root / 'cpu_profile.sh'
        text = common.read_text().replace('/sys/class/powercap/intel-rapl:0', str(root))
        self.assertNotIn('/sys/', text)
        common.write_text(text)
        for name, value in dict(name='package-0', enabled='1', constraint_0_name='long_term',
                                constraint_1_name='short_term', constraint_0_power_limit_uw='35000000',
                                constraint_1_power_limit_uw='45000000').items():
            (root / name).write_text(value + '\n')
        output = dict(name="eDP-1", connected=True, enabled=True, currentModeId="1",
                      modes=[dict(id=key, refreshRate=hz, size=dict(width=3120, height=2080))
                             for key, hz in [('1', 120.0), ('2', 60.0)]])
        (root/'screen').write_text(json.dumps({'outputs':[output]}))
        for name, body in [('sleep','exit 0'), ('kscreen-doctor', """
if [[ $1 == -j ]]; then cat screen; exit; fi
[[ $1 == output.eDP-1.mode.* ]] || exit 1
case $BEHAVIOR in
    fail) exit 9 ;;
    ignored) exit 0 ;;
    *) jq --arg id "${1##*.}" '.outputs[0].currentModeId=$id' screen > new && mv new screen ;;
esac
""")]:
            (root/name).write_text("#!/bin/bash\n"+body)
            (root/name).chmod(0o755)

    def run_profile(self, profile='powersave', expect=0, behavior='normal'):
        env = dict(PATH=f'{self.root}:/usr/bin', XDG_RUNTIME_DIR=str(self.root), BEHAVIOR=behavior)
        run = subprocess.run([self.root/f'cpu_{profile}.sh'], cwd=self.root, env=env,
                             text=True, capture_output=True, timeout=6)
        self.assertEqual(run.returncode, expect, run.stdout+run.stderr)
        return run

    def test_both_modes(self):
        for profile, limits, mode in [('powersave', [8,14], '2'), ('balance', [35,45], '1')]:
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
