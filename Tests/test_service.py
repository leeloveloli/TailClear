import json, os, signal, subprocess, sys, tempfile, time, unittest
from pathlib import Path
from test_runtime import ROOT,BIN,alive

class ServiceTests(unittest.TestCase):
    def setUp(self):
        (ROOT/'evidence/fixtures').mkdir(parents=True,exist_ok=True)
        self.tmp=tempfile.TemporaryDirectory(dir=ROOT/'evidence/fixtures',prefix='service-')
        self.base=Path(self.tmp.name);self.env=dict(os.environ,AGENTREAP_DATA=str(self.base/'state'))
        self.daemon=None;self.jobs=[]

    def tearDown(self):
        subprocess.run([str(BIN),'--stop-daemon'],env=self.env,capture_output=True,timeout=3)
        for p in self.jobs:
            if p.poll() is None:p.terminate()
            try:p.communicate(timeout=6)
            except subprocess.TimeoutExpired:p.kill();p.communicate(timeout=3)
        if self.daemon:
            try:self.daemon.wait(timeout=7)
            except subprocess.TimeoutExpired:self.daemon.kill();self.daemon.wait(timeout=3)
        for f in self.base.glob('*.pid'):
            try:
                pid=int(f.read_text())
                if alive(pid):os.kill(pid,signal.SIGKILL)
            except (ValueError,OSError):pass
        self.tmp.cleanup()

    def start(self):
        self.daemon=subprocess.Popen([str(BIN),'--daemon'],env=self.env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        end=time.monotonic()+8
        while time.monotonic()<end:
            h=self.base/'state/heartbeat.json'
            if h.exists():return json.loads(h.read_text())
            time.sleep(.05)
        self.fail('No heartbeat')

    def test_01_singleton_and_health(self):
        self.start()
        r=subprocess.run([str(BIN),'--daemon'],env=self.env,capture_output=True,timeout=3)
        self.assertEqual(r.returncode,0)
        r=subprocess.run([str(BIN),'doctor'],env=self.env,capture_output=True,text=True)
        self.assertEqual(r.returncode,0,r.stdout+r.stderr)
        self.assertTrue(json.loads(r.stdout)['healthy'])

    def test_02_owner_crash_automatically_recovered(self):
        self.start();pidfile=self.base/'worker.pid'
        code="import os,time;from pathlib import Path;Path(%r).write_text(str(os.getpid()));time.sleep(90)"%str(pidfile)
        p=subprocess.Popen([str(BIN),'run','--timeout','30','--',sys.executable,'-c',code],env=self.env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        self.jobs.append(p);end=time.monotonic()+6
        while not pidfile.exists() and time.monotonic()<end:time.sleep(.03)
        self.assertTrue(pidfile.exists());pid=int(pidfile.read_text());p.kill();p.wait(timeout=3)
        end=time.monotonic()+10
        while alive(pid) and time.monotonic()<end:time.sleep(.1)
        self.assertFalse(alive(pid))

    def test_03_corrupt_record_visible_healthy_task_continues(self):
        self.start();(self.base/'state/tasks/broken.json').write_text('{')
        r=subprocess.run([str(BIN),'run','--timeout','3','--','/bin/echo','saved'],env=self.env,capture_output=True,text=True,timeout=8)
        self.assertEqual(r.returncode,0,r.stderr);self.assertIn('saved',r.stdout)
        h=subprocess.run([str(BIN),'doctor'],env=self.env,capture_output=True,text=True)
        self.assertEqual(h.returncode,1);self.assertEqual(json.loads(h.stdout)['unreadableRecords'],1)
        self.assertTrue((self.base/'state/tasks/broken.json').exists())

    def test_04_twenty_concurrent_jobs_keep_separate_records(self):
        self.start()
        for n in range(20):
            p=subprocess.Popen([str(BIN),'run','--timeout','8','--label',str(n),'--',sys.executable,'-c','import time;time.sleep(.5)'],env=self.env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
            self.jobs.append(p)
        for p in self.jobs:self.assertEqual(p.wait(timeout=15),0)
        records=[json.loads(f.read_text()) for f in (self.base/'state/tasks').glob('*.json')]
        self.assertEqual(len(records),20);self.assertEqual(len({r['token'] for r in records}),20)
        self.assertTrue(all(r['state']=='finished' for r in records))

    def test_05_mcp_does_not_mix_sibling_projects(self):
        a=self.base/'repo';b=self.base/'repo-api';a.mkdir();b.mkdir()
        for p in [a,b]:subprocess.run(['git','init','-q',str(p)],capture_output=True,check=True)
        # Python's framework executable must be recognized, including its .app path.
        server=subprocess.Popen([sys.executable,'-m','http.server','0','--bind','127.0.0.1'],cwd=b,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        self.jobs.append(server);time.sleep(.2)
        messages=[{'jsonrpc':'2.0','id':1,'method':'initialize','params':{}},
                  {'jsonrpc':'2.0','id':2,'method':'tools/call','params':{'name':'running_for_repo','arguments':{'path':str(a)}}},
                  {'jsonrpc':'2.0','id':3,'method':'tools/call','params':{'name':'running_for_repo','arguments':{'path':str(b)}}}]
        r=subprocess.run([str(BIN),'--mcp'],input=''.join(json.dumps(x)+'\n' for x in messages),env=self.env,capture_output=True,text=True,timeout=45)
        self.assertEqual(r.returncode,0,r.stderr)
        responses=[json.loads(l) for l in r.stdout.splitlines()]
        self.assertIn('Nothing is running',responses[1]['result']['content'][0]['text'])
        self.assertIn('localhost:',responses[2]['result']['content'][0]['text'])

    def test_06_daemon_heap_remains_bounded_across_ticks(self):
        import re
        env_job=dict(self.env,AGENTREAP_NO_DAEMON='1')
        job=subprocess.Popen([str(BIN),'run','--timeout','30','--',sys.executable,'-c','import time;time.sleep(30)'],env=env_job,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        self.jobs.append(job)
        end=time.monotonic()+6
        while not list((self.base/'state/tasks').glob('*.json')) and time.monotonic()<end:time.sleep(.05)
        self.assertTrue(list((self.base/'state/tasks').glob('*.json')))
        env_d=dict(self.env,AGENTREAP_TEST_METRIC_INTERVAL='0.2')
        self.daemon=subprocess.Popen([str(BIN),'--daemon'],env=env_d,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        end=time.monotonic()+8
        while not (self.base/'state/heartbeat.json').exists() and time.monotonic()<end:time.sleep(.05)
        self.assertTrue((self.base/'state/heartbeat.json').exists())
        self.assertIsNone(self.daemon.poll(),'Daemon exited prematurely')

        def sample_heap():
            r=subprocess.run(['/usr/bin/heap',str(self.daemon.pid)],capture_output=True,text=True,timeout=15)
            self.assertEqual(r.returncode,0,r.stderr)
            m=re.search(r'All zones:\s+(\d+)\s+nodes\s+\((\d+)\s+bytes\)',r.stdout)
            self.assertIsNotNone(m,r.stdout[:400])
            ns_m=re.search(r'^\s*(\d+)\s+\d+\s+[\d.]+\s+NSPathStore2\b',r.stdout,re.M)
            return int(m.group(1)),int(m.group(2)),(int(ns_m.group(1)) if ns_m else 0)

        def read_metrics_updated():
            p=self.base/'state/metrics.json'
            return json.loads(p.read_text())['updated'] if p.exists() else None

        end=time.monotonic()+6
        while read_metrics_updated() is None and time.monotonic()<end:time.sleep(.05)
        self.assertIsNotNone(read_metrics_updated())

        # Warm up across a couple of ticks, then sample minimum of 2 probes per window and confirm metrics keep advancing.
        time.sleep(1.5)
        seen_updates={read_metrics_updated()}
        w1=[sample_heap() for _ in range(2)]
        nodes_1,bytes_1=min(x[0] for x in w1),min(x[1] for x in w1)
        for _ in range(4):
            time.sleep(1.0)
            u=read_metrics_updated()
            if u is not None:seen_updates.add(u)
        w2=[sample_heap() for _ in range(2)]
        nodes_2,bytes_2,nspath_2=min(x[0] for x in w2),min(x[1] for x in w2),min(x[2] for x in w2)
        self.assertGreaterEqual(len(seen_updates),3,f'Daemon metrics did not advance across ticks: {seen_updates}')
        self.assertLess(nodes_2-nodes_1,500,f'Daemon heap nodes grew across ticks: {nodes_1} -> {nodes_2}')
        self.assertLess(bytes_2-bytes_1,256*1024,f'Daemon heap bytes grew across ticks: {bytes_1} -> {bytes_2}')
        self.assertLess(nspath_2,200,f'NSPathStore2 objects accumulated in daemon: {nspath_2}')

    def test_07_unreadable_task_recovers_after_permission_fix(self):
        self.start()
        pidfile=self.base/'perm-worker.pid'
        code="import os,time;from pathlib import Path;Path(%r).write_text(str(os.getpid()));time.sleep(90)"%str(pidfile)
        p=subprocess.Popen([str(BIN),'run','--timeout','30','--',sys.executable,'-c',code],env=dict(self.env,AGENTREAP_NO_DAEMON='1'),stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        self.jobs.append(p)
        end=time.monotonic()+6
        while not pidfile.exists() and time.monotonic()<end:time.sleep(.03)
        self.assertTrue(pidfile.exists())
        worker_pid=int(pidfile.read_text())
        task_files=list((self.base/'state/tasks').glob('*.json'))
        self.assertEqual(len(task_files),1)
        tf=task_files[0]
        try:
            os.chmod(tf,0)
            p.kill();p.wait(timeout=3)
            # Let daemon observe unreadable file at least once without caching nil forever.
            time.sleep(1.5)
            self.assertTrue(alive(worker_pid))
        finally:
            os.chmod(tf,0o600)
        end=time.monotonic()+12
        while alive(worker_pid) and time.monotonic()<end:time.sleep(.1)
        self.assertFalse(alive(worker_pid),'Daemon failed to recover and reap task after chmod 600')

if __name__=='__main__':unittest.main(verbosity=2)
