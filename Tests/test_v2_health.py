"""Tests for AgentReap v2: auto-discovery, lineage redlines, sleep reset, fail-closed rules, daemon safety & checkup."""
import json, os, shutil, signal, subprocess, sys, tempfile, time, unittest
from pathlib import Path
from test_runtime import BIN, alive


class V2HealthTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='agentreap-v2-')
        self.base = Path(self.tmp.name)
        self.env = dict(os.environ, AGENTREAP_DATA=str(self.base / 'state'), AGENTREAP_NO_DAEMON='1')
        self.procs = []

    def tearDown(self):
        subprocess.run([str(BIN), '--stop-daemon'], env=self.env, capture_output=True, timeout=3)
        for p in self.procs:
            if p.poll() is None:
                p.kill()
            try:
                p.communicate(timeout=3)
            except Exception:
                pass
        self.tmp.cleanup()

    def test_01_v2_selftest_covers_core_rules(self):
        r = subprocess.run([str(BIN), '--v2-selftest'], env=self.env, capture_output=True, text=True, timeout=15)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        data = json.loads(r.stdout)
        self.assertTrue(data['ok'])
        expected = {
            'tool-auto-discovery-and-optout',
            'lineage-live-parent-and-orphan',
            'sleep-reset-120s',
            'restart-loop-circuit-breaker',
            'ai-diagnoser-redaction',
            'exact-auto-close',
            'checkup-buckets-and-chinese-explanations',
            'battery-telemetry-and-runtime',
            'rolling-power-history',
        }
        self.assertTrue(expected.issubset(set(data['passed'])), data['passed'])

    def test_02_checkup_json_returns_three_buckets_without_disk_cleanup(self):
        r = subprocess.run([str(BIN), 'checkup', '--fast', '--json'], env=self.env, capture_output=True, text=True, timeout=20)
        self.assertEqual(r.returncode, 0, r.stderr)
        data = json.loads(r.stdout)
        for key in ('aiSuspects', 'nonAIHighDrain', 'normalProtected', 'summaryText'):
            self.assertIn(key, data)
        self.assertFalse(data['rulesCorrupted'])
        self.assertNotIn('"executablePath"', r.stdout)
        for forbidden in ('reclaimableDisk', 'junkBytes', 'worktrees', 'spaceLens'):
            self.assertNotIn(forbidden, data)
        for bucket in ('aiSuspects', 'nonAIHighDrain', 'normalProtected'):
            for item in data[bucket]:
                self.assertTrue(item['whatIsIt'].strip())
                self.assertTrue(item['whySuspect'].strip())
                self.assertTrue(item['riskAdvice'].strip())

    def test_03_tools_json_discovers_local_ai_tools(self):
        # A clean Mac may have no installed AI tools. Give the scanner one unique local process.
        name = f"WindsurfFixture{os.getpid()}"
        binary = self.base / (name + ".app") / "Contents/MacOS/Fixture"
        binary.parent.mkdir(parents=True)
        shutil.copy(BIN, binary)
        fixture = subprocess.Popen([str(binary), "--mcp"], env=self.env, stdin=subprocess.PIPE)
        self.procs.append(fixture)
        r = subprocess.run([str(BIN), 'tools', '--json'], env=self.env, capture_output=True, text=True, timeout=15)
        self.assertEqual(r.returncode, 0, r.stderr)
        tools = json.loads(r.stdout)
        self.assertIsInstance(tools, list)
        self.assertIsNone(fixture.poll())
        matches = [tool for tool in tools if tool["id"] == "discovered:" + name.lower()]
        self.assertEqual(len(matches), 1)
        self.assertTrue(matches[0]["running"])
        self.assertTrue(matches[0]["discoveredDynamically"])
        self.assertEqual(matches[0]["processCount"], 1)
        for t in tools:
            self.assertIn('id', t)
            self.assertIn('enabled', t)
            self.assertIn('surfaces', t)

    def test_04_corrupted_rules_file_and_unreadable_root_fail_closed(self):
        # Case A: corrupted JSON file
        state = self.base / 'state'
        state.mkdir(parents=True)
        bad_file = state / 'rules.json'
        bad_file.write_text('{corrupted-json')

        r = subprocess.run([str(BIN), 'rules', '--json'], env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(r.returncode, 1)
        data = json.loads(r.stdout)
        self.assertTrue(data['corrupted'])
        self.assertEqual(bad_file.read_text(), '{corrupted-json')

        # Case B: out-of-bounds numeric value fails closed
        bad_bounds = {
            'schema': 2,
            'monitorAllAITools': True,
            'disabledToolIDs': [],
            'enabledToolIDs': [],
            'builtinRedlines': {
                'autoReapOrphanAIHelpers': True, 'autoReapAntigravitySidecars': True,
                'alertSustainedHighCPU': True, 'alertSleepAssertions': True,
                'alertSystemWatts': 30, 'cpuThresholdPercent': 80, 'memoryThresholdMB': 1024, 'aiAssistCLI': 'auto'
            },
            'customRules': [{
                'id': 'r1', 'name': 'overflow', 'matchKeyword': 'sleep',
                'scope': 'anyProcess', 'triggerKind': 'sustainedHighCPU',
                'thresholdValue': 80, 'durationMinutes': 999999999,
                'action': 'autoClose', 'enabled': True, 'createdAt': '2026-11-30T00:00:00Z'
            }],
            'ignoredPatterns': [],
            'appearance': 'system'
        }
        bad_file.write_text(json.dumps(bad_bounds))
        r2 = subprocess.run([str(BIN), 'rules', '--json'], env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(r2.returncode, 1)
        self.assertTrue(json.loads(r2.stdout)['corrupted'])

        # Case C: /dev/null as AGENTREAP_DATA fails closed (never falls back to defaults)
        env_null = dict(self.env, AGENTREAP_DATA='/dev/null')
        r3 = subprocess.run([str(BIN), 'rules', '--json'], env=env_null, capture_output=True, text=True, timeout=10)
        self.assertEqual(r3.returncode, 1)
        self.assertTrue(json.loads(r3.stdout)['corrupted'])

    def test_05_isolated_daemon_refuses_to_touch_unwhitelisted_fixtures(self):
        state = self.base / 'state'
        state.mkdir(parents=True)
        # Fixture running a unique marker
        marker = f'agentreap_fixture_guard_{os.getpid()}'
        fixture = subprocess.Popen([sys.executable, '-c', f'import time; _={marker!r}; time.sleep(60)'])
        self.procs.append(fixture)

        # Write aggressive custom autoClose rule matching our fixture
        rules = {
            'schema': 2, 'monitorAllAITools': True, 'disabledToolIDs': [], 'enabledToolIDs': [],
            'builtinRedlines': {
                'autoReapOrphanAIHelpers': True, 'autoReapAntigravitySidecars': True,
                'alertSustainedHighCPU': True, 'alertSleepAssertions': True,
                'alertSystemWatts': 30, 'cpuThresholdPercent': 80, 'memoryThresholdMB': 1024, 'aiAssistCLI': 'auto'
            },
            'customRules': [{
                'id': 'r-fix', 'name': 'match-fixture', 'matchKeyword': marker,
                'scope': 'anyProcess', 'triggerKind': 'highMemoryMB',
                'thresholdValue': 1, 'durationMinutes': 1,
                'action': 'autoClose', 'enabled': True, 'createdAt': '2026-11-30T00:00:00Z'
            }],
            'ignoredPatterns': [], 'appearance': 'system'
        }
        (state / 'rules.json').write_text(json.dumps(rules))

        # Launch isolated daemon WITHOUT whitelisting fixture PID -> must NEVER kill fixture
        env_d = dict(self.env, AGENTREAP_TEST_METRIC_INTERVAL='0.5')
        env_d.pop('AGENTREAP_NO_DAEMON', None)
        daemon = subprocess.Popen([str(BIN), '--daemon'], env=env_d, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.procs.append(daemon)

        end = time.monotonic() + 4
        while not (state / 'heartbeat.json').exists() and time.monotonic() < end:
            time.sleep(0.05)
        self.assertTrue((state / 'heartbeat.json').exists())
        time.sleep(1.5)
        self.assertTrue(alive(fixture.pid), 'Isolated daemon must never signal non-whitelisted processes')

        # Also verify doctor reports healthy in isolated mode with valid rules
        doc = subprocess.run([str(BIN), 'doctor'], env=env_d, capture_output=True, text=True, timeout=8)
        self.assertEqual(doc.returncode, 0, doc.stdout + doc.stderr)
        self.assertTrue(json.loads(doc.stdout)['healthy'])


if __name__ == '__main__':
    unittest.main(verbosity=2)
