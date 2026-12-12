import hashlib,json,os,shutil,subprocess,tempfile,unittest,time
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
STAGE=Path(os.environ.get("TAILCLEAR_STAGE", ROOT / "dist/TailClear"))

@unittest.skipUnless((STAGE/'TailClear.app').exists(),'build the preview package first')
class DistributionTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(prefix='agentreap-install-');self.base=Path(self.tmp.name)
        self.env=dict(os.environ,AGENTREAP_INSTALL_ROOT=str(self.base/'Applications'),AGENTREAP_BIN_DIR=str(self.base/'bin'),
                      AGENTREAP_DATA=str(self.base/'data'),AGENTREAP_SKIP_SERVICE='1',AGENTREAP_NO_DAEMON='1')
        self.bin=self.base/'Applications/TailClear.app/Contents/MacOS/AgentReap'

    def tearDown(self):self.tmp.cleanup()
    def call(self,script):return subprocess.run(['/bin/bash',str(STAGE/script)],env=self.env,capture_output=True,text=True,timeout=25)

    def test_install_upgrade_uninstall_restores_original_entry(self):
        (self.base/'bin').mkdir();original=self.base/'bin/ai-task';original.write_text('#!/bin/sh\necho previous\n');original.chmod(0o755)
        r=self.call('Install.command');self.assertEqual(r.returncode,0,r.stderr)
        self.assertTrue(self.bin.exists());self.assertTrue(original.is_symlink())
        native=subprocess.run([str(original),'run','--timeout','2','--','/bin/echo','user-entry-ok'],env=self.env,capture_output=True,text=True,timeout=8)
        self.assertEqual(native.returncode,0,native.stderr);self.assertIn('user-entry-ok',native.stdout)
        states=list((self.base/'data/tasks').glob('*.json'));self.assertEqual(len(states),1)
        saved=states[0].read_bytes()
        r=self.call('Install.command');self.assertEqual(r.returncode,0,r.stderr)
        self.assertEqual(states[0].read_bytes(),saved)
        r=self.call('Uninstall.command');self.assertEqual(r.returncode,0,r.stderr)
        self.assertFalse(self.bin.exists());self.assertFalse(original.is_symlink());self.assertIn('previous',original.read_text())
        self.assertEqual(states[0].read_bytes(),saved)
        self.assertEqual(self.call('Uninstall.command').returncode,0)

    def test_upgrade_refuses_live_task_and_keeps_old_application(self):
        self.assertEqual(self.call('Install.command').returncode,0)
        digest=hashlib.sha256(self.bin.read_bytes()).hexdigest()
        p=subprocess.Popen([str(self.bin),'run','--timeout','15','--','/bin/sleep','10'],env=self.env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        try:
            end=time.monotonic()+4
            while not list((self.base/'data/tasks').glob('*.json')) and time.monotonic()<end:time.sleep(.05)
            self.assertEqual(self.call('Install.command').returncode,4)
            self.assertEqual(self.call('Uninstall.command').returncode,4)
            self.assertEqual(hashlib.sha256(self.bin.read_bytes()).hexdigest(),digest)
        finally:p.terminate();p.wait(timeout=6)

    def test_invalid_package_fails_before_replacing_app(self):
        self.assertEqual(self.call('Install.command').returncode,0)
        before=hashlib.sha256(self.bin.read_bytes()).hexdigest()
        self.env['AGENTREAP_INSTALL_SOURCE']=str(self.base/'missing.app')
        self.assertNotEqual(self.call('Install.command').returncode,0)
        self.assertEqual(hashlib.sha256(self.bin.read_bytes()).hexdigest(),before)

    def test_maintenance_excludes_new_tasks_and_concurrent_installers(self):
        self.assertEqual(self.call("Install.command").returncode, 0)
        helper = self.base / "hold.sh"
        helper.write_text('echo ready\nread -r line\n')
        holder = subprocess.Popen([str(self.bin), "--maintenance", str(helper)], env=self.env,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        try:
            import select
            self.assertTrue(select.select([holder.stdout], [], [], 4)[0])
            self.assertEqual(holder.stdout.readline().strip(), "ready")
            output = self.base / "must-not-run"
            cmd = [str(self.bin), "run", "--timeout", "4", "--", "/usr/bin/touch", str(output)]
            result = subprocess.run(cmd, env=self.env, capture_output=True, timeout=6)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(output.exists())
            for action in ("Install.command", "Uninstall.command"):
                self.assertEqual(self.call(action).returncode, 4)
                self.assertTrue(self.bin.exists())
        finally:
            holder.communicate("\n", timeout=5)
        self.assertEqual(holder.returncode, 0)
        self.assertEqual(self.call("Uninstall.command").returncode, 0)

    def test_missing_bundle_uninstall_restores_original_entry(self):
        original = self.base / "bin/ai-task"
        original.parent.mkdir()
        original.write_text("original")
        self.assertEqual(self.call("Install.command").returncode, 0)
        self.bin.parents[2].rename(self.base / "moved.app")
        result = self.call("Uninstall.command")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(original.read_text(), "original")
        self.assertFalse((self.base / "bin/agentreap-native").is_symlink())
        self.assertTrue((self.base / "moved.app").exists())

    def test_running_ui_holds_shared_lock_until_quit(self):
        import fcntl
        self.assertEqual(self.call("Install.command").returncode, 0)
        with (self.base / "data/locks/maintenance.lock").open("a") as handle:
            fcntl.flock(handle, fcntl.LOCK_SH)
            for action in ("Install.command", "Uninstall.command"):
                self.assertEqual(self.call(action).returncode, 4)
                self.assertTrue(self.bin.exists())
        self.assertEqual(self.call("Uninstall.command").returncode, 0)

    def test_failed_uninstall_restores_both_launchers_and_app(self):
        self.assertEqual(self.call("Install.command").returncode, 0)
        tools = self.base / "tools"
        tools.mkdir()
        shim = tools / "mv"
        shim.write_text('#!/bin/bash\nif [[ "$1" == "$AGENTREAP_INSTALL_ROOT/TailClear.app" ]]; then exit 23; fi\nexec /bin/mv "$@"\n')
        shim.chmod(0o755)
        self.env["PATH"] = str(tools) + ":/usr/bin:/bin:/usr/sbin:/sbin"
        result = self.call("Uninstall.command")
        self.assertEqual(result.returncode, 23, result.stderr)
        self.assertTrue(self.bin.exists())
        for name in ("ai-task", "agentreap-native"):
            self.assertTrue((self.base / "bin" / name).samefile(self.bin))

    def test_legacy_task_registered_during_upgrade_rolls_back(self):
        self.assertEqual(self.call("Install.command").returncode, 0)
        tools = self.base / "tools"
        tools.mkdir()
        shim = tools / "mv"
        shim.write_text("""#!/bin/bash
/bin/mv "$@" || exit $?
if [[ "$1" == "$AGENTREAP_INSTALL_ROOT/TailClear.app" ]]; then
  /bin/mkdir -p "$AGENTREAP_DATA/tasks"
  echo '{' > "$AGENTREAP_DATA/tasks/legacy.json"
fi
""")
        shim.chmod(0o755)
        self.env["PATH"] = str(tools) + ":/usr/bin:/bin:/usr/sbin:/sbin"
        before = self.bin.stat().st_ino
        result = self.call("Install.command")
        self.assertEqual(result.returncode, 4, result.stderr)
        self.assertEqual(self.bin.stat().st_ino, before)
        self.assertTrue((self.base / "bin/ai-task").samefile(self.bin))

    def test_unreadable_record_blocks_upgrade_and_uninstall(self):
        self.assertEqual(self.call("Install.command").returncode, 0)
        tasks = self.base / "data/tasks"
        tasks.mkdir(parents=True, exist_ok=True)
        record = tasks / "corrupt.json"
        record.write_text("{")
        for action in ("Install.command", "Uninstall.command"):
            self.assertEqual(self.call(action).returncode, 4)
            self.assertTrue(self.bin.exists())
            self.assertEqual(record.read_text(), "{")

    def test_foreign_application_is_preserved(self):
        self.bin.parent.mkdir(parents=True)
        self.bin.write_text("foreign application")
        self.assertNotEqual(self.call("Install.command").returncode, 0)
        self.assertEqual(self.bin.read_text(), "foreign application")

    def test_changed_launcher_survives_upgrade_and_uninstall(self):
        self.assertEqual(self.call("Install.command").returncode, 0)
        entry = self.base / "bin/ai-task"
        entry.rename(entry.with_suffix(".saved"))
        entry.write_text("replacement")
        self.assertEqual(self.call("Install.command").returncode, 5)
        self.assertEqual(self.call("Uninstall.command").returncode, 0)
        self.assertEqual(entry.read_text(), "replacement")

    def test_second_install_cycle_restores_latest_local_entry(self):
        entry = self.base / "bin/ai-task"
        entry.parent.mkdir()
        for label in ("first", "second"):
            entry.write_text(label)
            self.assertEqual(self.call("Install.command").returncode, 0)
            self.assertTrue(entry.is_symlink())
            self.assertEqual(self.call("Uninstall.command").returncode, 0)
            self.assertEqual(entry.read_text(), label)

if __name__=='__main__':unittest.main(verbosity=2)
