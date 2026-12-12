"""Run real isolated jobs through the shipping native CLI, without model calls."""
import json, os, signal, subprocess, sys, tempfile, time, unittest
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
BIN=Path(os.environ.get('AGENTREAP_TEST_BIN',ROOT/'.build/debug/AgentReap'))

def alive(pid):
    r=subprocess.run(['/bin/ps','-p',str(pid),'-o','stat='],capture_output=True,text=True)
    return r.returncode==0 and bool(r.stdout.strip()) and not r.stdout.strip().startswith('Z')

class RuntimeTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(prefix='agentreap-native-')
        self.base=Path(self.tmp.name)
        self.env=dict(os.environ,AGENTREAP_DATA=str(self.base/'state'),AGENTREAP_NO_DAEMON='1')
        self.children=[]
        self.work=self.base/'work';self.work.mkdir()

    def tearDown(self):
        for p in self.children:
            if p.poll() is None:p.kill()
        # Only fixture PIDs recorded by their own test program.
        for f in self.work.glob('*.pid'):
            try:
                pid=int(f.read_text())
                if alive(pid):os.kill(pid,signal.SIGKILL)
            except (OSError,ValueError):pass
        for p in self.children:
            p.communicate(timeout=5)
        self.tmp.cleanup()

    def run_job(self,code,timeout=5,background=False,daemon=False):
        env=dict(self.env)
        if daemon:env.pop('AGENTREAP_NO_DAEMON')
        p=subprocess.Popen([str(BIN),'run','--timeout',str(timeout),'--label','fixture','--',sys.executable,'-c',code],
            cwd=self.work,env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
        self.children.append(p)
        if background:return p
        out,err=p.communicate(timeout=timeout+12)
        return p.returncode,out,err

    def child(self,name='worker',ignore=False):
        path=self.work/(name+'.pid')
        code="import os,time,signal;from pathlib import Path;Path(%r).write_text(str(os.getpid()));"%str(path)
        if ignore:code+="signal.signal(signal.SIGTERM,signal.SIG_IGN);"
        code+="time.sleep(90)"
        return path,code

    def wait_file(self,f):
        end=time.monotonic()+8
        while time.monotonic()<end:
            if f.exists() and f.stat().st_size:return
            time.sleep(.02)
        self.fail('Fixture not ready: '+str(f))

    def assert_gone(self,f):
        self.wait_file(f);pid=int(f.read_text());end=time.monotonic()+4
        while alive(pid) and time.monotonic()<end:time.sleep(.05)
        self.assertFalse(alive(pid),'fixture remains pid='+str(pid))

    def leases(self):
        return [json.loads(p.read_text()) for p in (self.base/'state/tasks').glob('*.json')]

    def test_01_instant_detach_keeps_identity(self):
        f,code=self.child()
        result=self.run_job('import subprocess,sys;subprocess.Popen([sys.executable,"-c",%r],start_new_session=True)'%code)
        self.assertEqual(result[0],0,result)
        # Child can be reaped before it writes its readiness file; no remaining tagged members is definitive.
        if f.exists():self.assert_gone(f)
        self.assertEqual(self.leases()[0]['state'],'finished')

    def test_02_double_fork_same_image(self):
        f=self.work/'grandchild.pid'
        code="""import os,time
from pathlib import Path
p=os.fork()
if p: os._exit(0)
os.setsid()
p=os.fork()
if p: os._exit(0)
Path(%r).write_text(str(os.getpid()))
time.sleep(90)
"""%str(f)
        result=self.run_job(code)
        self.assertEqual(result[0],0,result)
        if f.exists():self.assert_gone(f)
        self.assertEqual(self.leases()[0]['state'],'finished')

    def test_03_new_child_from_term_handler(self):
        f,child=self.child()
        code="""import subprocess,sys,signal,time
def stop(*a):
 subprocess.Popen([sys.executable,'-c',%r],start_new_session=True)
 raise SystemExit(0)
signal.signal(signal.SIGTERM,stop)
time.sleep(90)
"""%child
        result=self.run_job(code,timeout=.6)
        self.assertEqual(result[0],124,result)
        if f.exists():self.assert_gone(f)
        self.assertEqual(self.leases()[0]['state'],'finished')

    def test_04_ignored_term_gets_killed_within_bound(self):
        f,code=self.child(ignore=True);start=time.monotonic()
        result=self.run_job(code,timeout=.5)
        self.assertEqual(result[0],124,result);self.assertLess(time.monotonic()-start,6)
        self.assert_gone(f)

    def test_05_midstage_failure_preserves_output(self):
        f,child=self.child()
        result=self.run_job("import subprocess,sys;from pathlib import Path;Path('output.txt').write_text('saved');subprocess.Popen([sys.executable,'-c',%r],start_new_session=True);sys.exit(7)"%child)
        self.assertEqual(result[0],7,result)
        self.assertEqual((self.work/'output.txt').read_text(),'saved')
        if f.exists():self.assert_gone(f)

    def test_06_same_directory_independent_tasks(self):
        a,ca=self.child('a');b,cb=self.child('b')
        pa=self.run_job(ca,timeout=15,background=True);pb=self.run_job(cb,timeout=15,background=True)
        self.wait_file(a);self.wait_file(b);pa.terminate();pa.communicate(timeout=8)
        self.assert_gone(a);self.assertTrue(alive(int(b.read_text())))
        pb.terminate();pb.communicate(timeout=8);self.assert_gone(b)

    def test_07_owner_sigkill_then_sweep_no_duplicate_execution(self):
        f,code=self.child();p=self.run_job("from pathlib import Path;Path('count').write_text('x');"+code,timeout=30,background=True)
        self.wait_file(f);p.kill();p.wait(timeout=3)
        for _ in range(2):
            r=subprocess.run([str(BIN),'sweep'],env=self.env,capture_output=True,text=True,timeout=8);self.assertEqual(r.returncode,0,r.stderr)
        self.assert_gone(f);self.assertEqual((self.work/'count').read_text(),'x')

    def test_08_retain_explicit_then_stop(self):
        f,code=self.child();p=self.run_job(code,timeout=3,background=True)
        self.wait_file(f);lease=self.leases()[0]
        r=subprocess.run([str(BIN),'retain',lease['id'],'long running user service'],env=self.env,capture_output=True,text=True)
        self.assertEqual(r.returncode,0,r.stderr)
        time.sleep(3.2);self.assertTrue(alive(int(f.read_text())))
        r=subprocess.run([str(BIN),'stop',lease['id']],env=self.env,capture_output=True,text=True,timeout=8)
        self.assertEqual(r.returncode,0,r.stderr);p.communicate(timeout=5);self.assert_gone(f)

    def test_09_unknown_pid_file_never_signalled(self):
        f,code=self.child('unrelated');p=subprocess.Popen([sys.executable,'-c',code],cwd=self.work)
        self.children.append(p);self.wait_file(f)
        directory=self.base/'state/tasks';directory.mkdir(parents=True)
        (directory/'corrupt.json').write_text('{broken')
        r=subprocess.run([str(BIN),'sweep'],env=self.env,capture_output=True,text=True,timeout=8)
        self.assertEqual(r.returncode,0);self.assertTrue(alive(p.pid))

    def test_10_failed_launch_reports_127(self):
        r=subprocess.run([str(BIN),'run','--timeout','3','--','/does/not/exist'],env=self.env,capture_output=True,text=True,timeout=8)
        self.assertEqual(r.returncode,127,r.stderr)

    def test_11_missing_timeout_rejected(self):
        r=subprocess.run([str(BIN),'run','--','/bin/sleep','20'],env=self.env,capture_output=True,text=True,timeout=3)
        self.assertEqual(r.returncode,2)

    def test_12_status_does_not_export_token_or_command_args(self):
        self.run_job('print("private-value-fixture")')
        r=subprocess.run([str(BIN),'status'],env=self.env,capture_output=True,text=True)
        d=json.loads(r.stdout);self.assertEqual(len(d),1)
        self.assertNotIn('token',r.stdout);self.assertNotIn('private-value-fixture',r.stdout)

    def test_13_internal_query_has_hard_timeout(self):
        r=subprocess.run([str(BIN),'--native-selftest','--extended'],env=self.env,capture_output=True,text=True,timeout=8)
        self.assertEqual(r.returncode,0,r.stderr+r.stdout)
        d=json.loads(r.stdout);self.assertEqual(d['exit'],124);self.assertLess(d['elapsed'],6)

    def test_14_real_terminal_entry(self):
        import pty, select
        pid,fd=pty.fork()
        if pid==0:
            os.environ.update(self.env)
            os.execv(str(BIN),[str(BIN),'run','--tool','terminal-test','--','/bin/sh','-c','read value; printf "result:%s\\n" "$value"'])
        try:
            os.write(fd,b'hello-terminal\n');output=b'';end=time.monotonic()+6
            while time.monotonic()<end:
                if select.select([fd],[],[],.1)[0]:
                    try:output+=os.read(fd,4096)
                    except OSError:break
            got,status=os.waitpid(pid,os.WNOHANG)
            self.assertEqual(got,pid);self.assertEqual(os.waitstatus_to_exitcode(status),0)
            self.assertIn(b'result:hello-terminal',output)
        finally:
            os.close(fd)
            try:os.kill(pid,signal.SIGKILL);os.waitpid(pid,0)
            except (ProcessLookupError,ChildProcessError):pass

    def test_15_finished_task_cannot_be_retained(self):
        self.assertEqual(self.run_job('pass')[0],0)
        lease=self.leases()[0]
        r=subprocess.run([str(BIN),'retain',lease['id'],'too late'],env=self.env,capture_output=True,text=True)
        self.assertEqual(r.returncode,2)
        self.assertFalse(self.leases()[0]['retained'])

    def test_retain_committing_at_deadline_is_respected(self):
        import fcntl
        f, code = self.child()
        p = self.run_job(code, timeout=1.5, background=True)
        self.wait_file(f)
        record = next((self.base / "state/tasks").glob("*.json"))
        task = json.loads(record.read_text())
        locks = self.base / "state/locks"
        # Hold both locks like retain, then commit after the original deadline.
        with (locks / ("cleanup-" + task["id"] + ".lock")).open("a") as cleanup, \
             (locks / (task["id"] + ".lock")).open("a") as state:
            fcntl.flock(cleanup, fcntl.LOCK_EX)
            fcntl.flock(state, fcntl.LOCK_EX)
            time.sleep(2)
            task.update(retained=True, retainedReason="persistent service")
            task.pop("deadline")
            pending = record.with_suffix(".pending")
            pending.write_text(json.dumps(task))
            pending.replace(record)
        time.sleep(.5)
        self.assertIsNone(p.poll())
        self.assertTrue(alive(int(f.read_text())))
        self.assertTrue(self.leases()[0]["retained"])
        subprocess.run([str(BIN), "stop", task["id"]], env=self.env, timeout=8, check=True)
        p.communicate(timeout=7)
        self.assert_gone(f)

    def test_finished_retained_job_does_not_block_updates(self):
        f, code = self.child()
        p = self.run_job(code.replace("time.sleep(90)", "time.sleep(1.5)"), background=True)
        self.wait_file(f)
        task = self.leases()[0]
        result = subprocess.run([str(BIN), "retain", task["id"], "keep alive"], env=self.env, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        p.communicate(timeout=6)
        self.assertEqual(p.returncode, 0)
        self.assertEqual(self.leases()[0]["state"], "finished")
        self.assertEqual(subprocess.run([str(BIN), "--has-active-tasks"], env=self.env).returncode, 1)

    def test_record_becomes_unreadable_while_waiting_for_another_collector(self):
        import fcntl
        f, code = self.child()
        p = self.run_job(code.replace("time.sleep(90)", "time.sleep(.8)"), background=True)
        self.wait_file(f)
        record = next((self.base / "state/tasks").glob("*.json"))
        lock = self.base / "state/locks" / ("cleanup-" + record.stem + ".lock")
        with lock.open("a") as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            deadline = time.monotonic() + 4
            while "exitCode" not in json.loads(record.read_text()) and time.monotonic() < deadline:
                time.sleep(.03)
            self.assertEqual(json.loads(record.read_text())["exitCode"], 0)
            record.write_text("{")
            _, err = p.communicate(timeout=7)
            self.assertEqual(p.returncode, 75, err)
            self.assertIn("not confirmed", err)

    def test_stop_reports_unconfirmed_cleanup(self):
        import fcntl
        f, code = self.child()
        p = self.run_job(code, timeout=25, background=True)
        self.wait_file(f)
        task = self.leases()[0]
        lock = self.base / "state/locks" / ("cleanup-" + task["id"] + ".lock")
        with lock.open("a") as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            result = subprocess.run([str(BIN), "stop", task["id"]], env=self.env, capture_output=True, timeout=9)
            self.assertEqual(result.returncode, 75)
            self.assertTrue(alive(int(f.read_text())))
        subprocess.run([str(BIN), "sweep"], env=self.env, capture_output=True, timeout=8, check=True)
        p.communicate(timeout=8)
        self.assert_gone(f)

    def test_defaults_require_opt_in(self):
        result = subprocess.run([str(BIN), "rules"], env=self.env, capture_output=True, check=True)
        rules = json.loads(result.stdout)["config"]["builtinRedlines"]
        self.assertFalse(rules["autoReapOrphanAIHelpers"])
        self.assertFalse(rules["autoReapAntigravitySidecars"])
        self.assertEqual(rules["aiAssistCLI"], "copy-only")

    def test_corruption_during_job_does_not_cancel_timeout(self):
        f, code = self.child()
        p = self.run_job(code.replace("time.sleep(90)", "time.sleep(3)"), timeout=1, background=True)
        self.wait_file(f)
        record = next((self.base / "state/tasks").glob("*.json"))
        record.write_text("{")
        _, error = p.communicate(timeout=7)
        self.assertEqual(p.returncode, 124, error)
        self.assertIn("record", error)
        self.assertEqual(record.read_text(), "{")
        self.assert_gone(f)

    def test_wrong_member_from_other_live_job_is_protected(self):
        a, ca = self.child("first")
        b, cb = self.child("second")
        first = self.run_job(ca, timeout=20, background=True)
        self.wait_file(a)
        second = self.run_job(cb, timeout=20, background=True)
        self.wait_file(b)
        leases = sorted(self.leases(), key=lambda t: t["created"])
        leases[0]["members"] = [leases[1]["child"]]
        record = self.base / "state/tasks" / (leases[0]["id"] + ".json")
        record.write_text(json.dumps(leases[0]))
        first.terminate()
        first.communicate(timeout=8)
        self.assert_gone(a)
        self.assertTrue(alive(int(b.read_text())))
        second.terminate()
        second.communicate(timeout=8)
        self.assert_gone(b)

if __name__=='__main__':unittest.main(verbosity=2)
