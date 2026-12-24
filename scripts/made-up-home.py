"""Writes a data folder with made-up channels and 300 videos that have real titles and pictures (from Tests/Fixtures), for scrolling
and screenshots without anyone's account:
    python3 scripts/made-up-home.py .build/dev-home && scripts/yt dev build && scripts/yt dev start --sample-account
With --publishable, a few videos instead whose pictures may be published: Blender's open films (CC BY, Blender Studio), for the README."""
import gzip,json,pathlib,sys,time
root=pathlib.Path(__file__).resolve().parents[1]/'Tests/Fixtures'; out=pathlib.Path(next(a for a in sys.argv[1:] if not a.startswith('--')))
seen={}
def text(x):
    if isinstance(x,str): return x
    if isinstance(x,dict):
        for k in('content','simpleText','text'):
            if isinstance(x.get(k),str): return x[k]
        if 'runs' in x: return ''.join(r.get('text','') for r in x['runs'])
    return None
def walk(n):
    if isinstance(n,dict):
        vid=n.get('videoId') or (n.get('contentId') if isinstance(n.get('contentId'),str) and len(n.get('contentId'))==11 else None)
        if isinstance(vid,str) and len(vid)==11:
            t=text(n.get('title')) or text(((n.get('metadata') or {}).get('lockupMetadataViewModel') or {}).get('title')) if isinstance(n.get('metadata'),(dict,type(None))) else text(n.get('title'))
            if t and vid not in seen: seen[vid]=t
        for v in n.values(): walk(v)
    elif isinstance(n,list):
        for v in n: walk(v)
for f in sorted(root.glob('*.json*')):
    raw=gzip.open(f).read() if f.suffix=='.gz' else f.read_bytes()
    try: walk(json.loads(raw))
    except Exception as e: print('skip',f.name,type(e).__name__)
items=list(seen.items()); print('distinct videos in fixtures:',len(items))
now=time.time(); out.mkdir(parents=True,exist_ok=True); sup=out/'Application Support'; sup.mkdir(exist_ok=True)
chans=[{"id":f"UC{i:022d}","title":f"Channel {i}"} for i in range(40)]
vids=[{"id":v,"title":t,"channelID":f"UC{i%40:022d}","channelTitle":f"Channel {i%40}","duration":600+i*7,"timestamp":now-i*2600} for i,(v,t) in enumerate(items[:300])]
n=len(items)
for i in range(n,300):
    v,t=items[i%n]
    vids.append({"id":f"x{i:010d}","title":t if i%3 else t+" "+items[(i*7)%n][1],"channelID":f"UC{i%40:022d}","channelTitle":f"Channel {i%40}","duration":600+i*7,"timestamp":now-i*2600,"views":f"{i*3}K views","thumbnailURL":f"https://i.ytimg.com/vi/{v}/hq720.jpg?copy={i}"})
if '--publishable' in sys.argv:
    # Three to a day, and never three of one channel's in a day: those are drawn as a stack.
    FILMS=[("l5OZu-IrXpw","SINGULARITY - Painterly Space Adventure",391,1),("aqz-KE-bpKQ","Big Buck Bunny 60fps 4K - Official Blender Foundation Short Film",635,3),("_cMxraX_5RE","Sprite Fright - Blender Open Movie",630,6),
           ("WhWc3b3KhnY","Spring - Blender Open Movie",464,26),("SkVqJ1SGeL0","Caminandes 3: Llamigos",150,29),("UXqq0ZvbOnk","CHARGE - Blender Open Movie",259,33),
           ("u9lj-c29dxI","WING IT! - Blender Open Movie",236,55),("eRsGyueVLvQ","Sintel - Open Movie by Blender Foundation",888,58),("gPENs56vfYk","DOGWALK - Trailer",31,61)]
    older={"aqz-KE-bpKQ","SkVqJ1SGeL0","eRsGyueVLvQ"}
    AVATAR="https://yt3.googleusercontent.com/%s=s176-c-k-c0x00ffffff-no-rj"
    chans=[{"id":"UCz75RVbH8q2jdBJ4SnwuZZQ","title":"Blender Studio","avatarURL":AVATAR%"YbwH7a-sj1obL4iayp8McKsoU7xSWmcI5T-V6UMAokamhlm0WOtWsSVnlaC6uv5l0BCWzZbodA"},
           {"id":"UCSMOQeBJ2RAnuFungnQOxLg","title":"Blender","avatarURL":AVATAR%"ytc/AIdro_nqhez5E1j4YzrCvzTAAB6z_KDFFZznqWv0x-vfY2gsXdY"}]
    vids=[{"id":v,"title":t,"channelID":chans[v in older]["id"],"channelTitle":chans[v in older]["title"],"avatarURL":chans[v in older]["avatarURL"],"duration":d,"timestamp":now-h*3600} for v,t,d,h in FILMS]
for old in sup.glob('feeds.sqlite*'): old.unlink()   # the app reads library.json only when it has no cache yet
(sup/'library.json').write_text(json.dumps({"channels":chans,"channelsSynced":now-978307200,"videos":vids,"refreshed":now-978307200,"channelPages":{}}))
print('videos written:',len(vids))
