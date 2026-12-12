"""Measure shared guard + N native wrappers using idle payloads, then clean them."""
import ctypes,json,os,subprocess,sys,tempfile,time
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
BIN=Path(os.environ.get('AGENTREAP_TEST_BIN',ROOT/'dist/TailClear/TailClear.app/Contents/MacOS/AgentReap'))
class Usage(ctypes.Structure):
    _fields_=[('uuid',ctypes.c_uint8*16)]+[(x,ctypes.c_uint64) for x in ['user','system','wakes','interrupts','pageins','wired','rss','footprint','birth','exit','childuser','childsys','childwakes','childinterrupts','childpageins','childelapsed']]
class Timebase(ctypes.Structure):_fields_=[('numer',ctypes.c_uint32),('denom',ctypes.c_uint32)]
lib=ctypes.CDLL('/usr/lib/libproc.dylib');lib.proc_pid_rusage.argtypes=[ctypes.c_int,ctypes.c_int,ctypes.POINTER(Usage)]
tb=Timebase();ctypes.CDLL('/usr/lib/libSystem.dylib').mach_timebase_info(ctypes.byref(tb));scale=tb.numer/tb.denom/1e9
def usage(pid):
    u=Usage()
    if lib.proc_pid_rusage(pid,1,ctypes.byref(u))!=0:return None
    return ((u.user+u.system)*scale,(u.childuser+u.childsys)*scale,u.rss,u.birth)

(ROOT / 'evidence').mkdir(exist_ok=True)
results=[]
with tempfile.TemporaryDirectory(prefix='agentreap-perf-') as tmp:
    env=dict(os.environ,AGENTREAP_DATA=tmp)
    daemon=subprocess.Popen([str(BIN),'--daemon'],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    wrappers=[]
    try:
        deadline=time.monotonic()+8
        while not (Path(tmp)/'heartbeat.json').exists() and time.monotonic()<deadline:time.sleep(.1)
        for count in [1,10]:
            while len(wrappers)<count:
                wrappers.append(subprocess.Popen([str(BIN),'run','--timeout','120','--label','idle-benchmark','--','/bin/sleep','90'],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL))
            time.sleep(2)
            pids=[daemon.pid]+[p.pid for p in wrappers];before={p:usage(p) for p in pids};start=time.monotonic();time.sleep(20);elapsed=time.monotonic()-start
            sample={'wrappers':count,'seconds':elapsed,'processes':[]}
            for p in pids:
                a=before[p];b=usage(p)
                if a and b and a[3]==b[3]:sample['processes'].append({'role':'shared-service' if p==daemon.pid else 'wrapper','cpu_percent':(b[0]-a[0])/elapsed*100,'child_cpu_percent':(b[1]-a[1])/elapsed*100,'rss_bytes':b[2]})
            sample['total_cpu_percent']=sum(x['cpu_percent']+x['child_cpu_percent'] for x in sample['processes'])
            sample['heartbeat']=json.loads((Path(tmp)/'heartbeat.json').read_text())
            results.append(sample)
            (ROOT/'evidence/native-performance.json').write_text(json.dumps(results,indent=2));print(json.dumps(sample),flush=True)
    finally:
        for p in wrappers:
            if p.poll() is None:p.terminate()
        for p in wrappers:p.wait(timeout=12)
        subprocess.run([str(BIN),'--stop-daemon'],env=env,capture_output=True,timeout=5)
        try:daemon.wait(timeout=8)
        except subprocess.TimeoutExpired:daemon.kill();daemon.wait(timeout=3)
