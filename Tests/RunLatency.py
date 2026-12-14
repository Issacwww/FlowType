"""Instrumented real audio test. Never sends a message or reads a user's input."""
import json
import os
import statistics
import subprocess
import sys
import time
from pathlib import Path

os.umask(0o077)
root = Path.home()/".config/flowtype"
folder = root/"latency-test"
folder.mkdir(mode=0o700, exist_ok=True)
binary = Path(__file__).resolve().parents[1]/".build/checks/PasteTarget"
audio = binary.with_name("voice.aiff")
count = int(sys.argv[1]) if len(sys.argv)>1 else 1
gain = min(.4, float(sys.argv[2])) if len(sys.argv)>2 else .16
def wait(condition, reason, seconds=10):
    start = time.monotonic()
    while not condition():
        if time.monotonic()-start >= seconds:
            raise TimeoutError(reason)
        time.sleep(.015)

def ready():
    data = json.loads((root/'status.json').read_text())
    try: os.kill(data["pid"],0)
    except ProcessLookupError: return False
    return all(data.get(k) for k in ('microphone','hotkey','service','postEvent')) and not data['cloudConfigured'] and not data['audioActive']
wait(ready, "Service not ready or cloud enabled")
for f in ['start','stop','recording','ready','result.json','quit','reset','metrics.json']:
    (folder/f).unlink(missing_ok=True)
(folder/'opaque').unlink(missing_ok=True)
if "opaque" in sys.argv:
    (folder/'opaque').touch()
recipient = subprocess.Popen(["open","-W","-n",str(binary)+".app","--args",str(folder)])
try:
    wait((folder/'ready').exists, 'Target not ready')
    times=[]
    for i in range(count):
        (folder/'reset').touch()
        wait(lambda:not (folder/'reset').exists(),"not cleared")
        for f in ['recording','metrics.json']:
            (folder/f).unlink(missing_ok=True)
        time.sleep(.45)
        (folder/'start').touch()
        wait(lambda:(folder/'recording').exists() or (folder/'metrics.json').exists(),"Recording did not start")
        if (folder/'recording').exists():
            subprocess.run(['afplay','-v',str(gain),str(audio)],check=True)
            (folder/'stop').touch()
        wait((folder/'metrics.json').exists,'Did not finish pasting',16)
        metrics=json.loads((folder/'metrics.json').read_text())
        print(i+1,metrics,flush=True)
        if 'error' in metrics: raise SystemExit(1)
        if metrics['mixed']: times.append(metrics['end_ms'])
    if times: print('mixed:',len(times),'median:',statistics.median(times),'range:',min(times),max(times))
finally:
    (folder/'quit').touch()
    recipient.wait(timeout=3)
    for f in ['ready','result.json','recording','start','stop','quit','reset','metrics.json','target-state','opaque']:
        (folder/f).unlink(missing_ok=True)
