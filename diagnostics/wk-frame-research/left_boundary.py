"""Stricter independent check: painted page left must reach native header left.

Use the original header color predicate and scan region, extending its min/max
measurement rather than inferring displayed geometry from view setter values.
"""
import hashlib
import io
import json
from pathlib import Path
import zipfile
from PIL import Image


def measure(data):
    image=Image.open(io.BytesIO(data)).convert('RGB');width,height=image.size;pixels=image.load()
    header=[]
    for y in range(5,min(80,height)):
        for x in range(width):
            r,g,b=pixels[x,y]
            if b>200 and 65<r<150 and 65<g<150:header.append(x)
    page_xs=[x for x in range(width) if pixels[x,int(height*.55)][1]>170 and pixels[x,int(height*.55)][0]<80 and 70<pixels[x,int(height*.55)][2]<160]
    decoded={'pageEdge':min(page_xs) if page_xs else -1}
    left=min(header) if header else -1
    right=max(header) if header else -1
    gap=decoded['pageEdge']-left if left>=0 and decoded['pageEdge']>=0 else None
    return {'nativeHeaderLeft':left,'nativeHeaderRight':right,'paintedPageLeft':decoded['pageEdge'],'leftGap':gap,
            'aligned':gap is not None and abs(gap)<=2}


def analyze(archive):
    results=[]
    with zipfile.ZipFile(archive) as zipped:
        name,=[n for n in zipped.namelist() if n.endswith('/motion.json')]
        motion=json.loads(zipped.read(name));prefix=name.rsplit('/',1)[0]+'/'
        for item in motion['images']:
            if item['phase']=='post-stream-restored':continue
            data=zipped.read(prefix+item['file'])
            assert hashlib.sha256(data).hexdigest()==item['sha256']
            measured=measure(data)
            assert measured['nativeHeaderRight']==item['headerRight'] and measured['paintedPageLeft']==item['pageEdge']
            results.append({'file':item['file'],'phase':item['phase'],'time':item['presentationTime'],**measured})
    assert len(results)==motion['retainedStreamFrames']
    return {'frames':results,'phases':[{'phase':p,'frames':len([x for x in results if x['phase']==p]),
        'failures':sum(not x['aligned'] for x in results if x['phase']==p),
        'largestGap':max((abs(x['leftGap']) for x in results if x['phase']==p and x['leftGap'] is not None),default=None)}
        for p in ['pinned-start','hiding','showing']]}

if __name__=='__main__':
    import argparse
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archives',nargs='+',type=Path)
    parser.add_argument('--require-aligned',action='store_true')
    args=parser.parse_args();passed=True
    for path in args.archives:
        result=analyze(path)
        path.with_suffix('.left-boundary.json').write_text(json.dumps(result,indent=2)+'\n')
        print(json.dumps({'archive':path.name,'archiveSHA256':hashlib.sha256(path.read_bytes()).hexdigest(),'phases':result['phases']}))
        passed=passed and all(x['frames']>0 and x['failures']==0 for x in result['phases'])
    raise SystemExit(1 if args.require_aligned and not passed else 0)
