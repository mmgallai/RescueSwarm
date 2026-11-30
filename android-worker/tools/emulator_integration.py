"""Drive real Android ONNX inference against the unchanged Python coordinator.
Requires installed app + test APK and an explicit adb device serial.
USB reverse is test plumbing, not a Wi-Fi performance benchmark.
"""
import argparse, asyncio, hashlib, importlib.util, json, subprocess, sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
spec=importlib.util.spec_from_file_location('network',ROOT/'scheduling-simulation/network.py')
network=importlib.util.module_from_spec(spec);spec.loader.exec_module(network)

async def trial(args, recovery, disconnect=True):
    image=(ROOT/'android-worker/app/src/androidTest/assets/bus.jpg').read_bytes()
    images=[(f'bus-{i}.jpg',image) for i in range(4 if recovery else 2)]
    expected=None
    if args.manifest:
        assert not recovery, 'Custom aerial fixtures use single mode'
        expected={r['path']:r for r in json.loads(args.manifest.read_text())['images']}
        images=[(name,(args.manifest.parent/name).read_bytes()) for name in expected]
        for name,data in images:assert hashlib.sha256(data).hexdigest()==expected[name]['sha256']
    coordinator=network.Coordinator(images,min_workers=2 if recovery else 1,
        task_timeout=60,run_timeout=150,policy='next_available' if recovery else 'single')
    port=await coordinator.start('127.0.0.1',0)
    adb=[args.adb,'-s',args.serial]
    subprocess.run(adb+['reverse',f'tcp:{port}',f'tcp:{port}'],check=True)
    name='twoWorkerRecovery' if recovery else 'existingPythonCoordinatorAcceptsRealAndroidResults'
    cmd=adb+['shell','am','instrument','-w','-r','-e','class',f'org.rescueswarm.worker.DeviceTest#{name}',
        '-e','recoveryPort' if recovery else 'coordinatorPort',str(port),'-e','disconnect',str(disconnect).lower(),
        'org.rescueswarm.worker.test/androidx.test.runner.AndroidJUnitRunner']
    proc=await asyncio.create_subprocess_exec(*cmd,stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.STDOUT)
    try:
        report=await coordinator.finish()
        output,_=await asyncio.wait_for(proc.communicate(),45)
        label=('recovery' if disconnect else 'two-workers') if recovery else 'single'
        args.output.mkdir(parents=True,exist_ok=True)
        (args.output/f'{label}.json').write_text(json.dumps(report,indent=2))
        text=output.decode(errors='replace');(args.output/f'{label}-instrumentation.txt').write_text(text)
        assert 'OK (1 test)' in text,text
        assert report['metrics']['completed']==len(images),report['metrics']
        assert report['metrics']['failed']==0,report['metrics']
        assert len({r['task_id'] for r in report['results']})==len(images)
        for r in report['results']:
            assert r['synthetic'] is False and r['status']=='success'
            dims={'width':expected[r['image_id']]['width'],'height':expected[r['image_id']]['height']} if expected else {'width':810,'height':1080}
            assert r['image_size']==dims
            if not expected:assert len(r['detections'])>=3
            network.validate_detections(r)
        if expected:assert sum(len(r['detections']) for r in report['results'])>=args.min_detections
        if recovery and disconnect:assert report['metrics']['requeues']>=1
        if recovery and not disconnect:
            assert len(report['metrics']['tasks_per_worker'])==2
            assert min(report['metrics']['tasks_per_worker'].values())>=1
        print(label,report['metrics'],flush=True)
    finally:
        if proc.returncode is None:proc.kill();await proc.wait()
        subprocess.run(adb+['reverse','--remove',f'tcp:{port}'],check=False)

async def main(args):
    if args.mode in ('all','single'):await trial(args,False)
    if args.mode in ('all','two'):await trial(args,True,False)
    if args.mode in ('all','recovery'):await trial(args,True)

if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--adb',required=True);p.add_argument('--serial',required=True);p.add_argument('--output',type=Path,default=ROOT/'android-worker/test-results')
    p.add_argument('--mode',choices=['all','single','two','recovery'],default='all')
    p.add_argument('--manifest',type=Path,help='Hash-verified optional source images beside this manifest; single mode only')
    p.add_argument('--min-detections',type=int,default=0)
    asyncio.run(main(p.parse_args()))
