import hashlib, os, subprocess, sys, time, shutil, concurrent.futures as cf
ROOT="/root/build/clang-r450784e"
PARTS="/root/build/lfs-parts"
BASE="https://media.githubusercontent.com/media/LeafOS-experimental/android_prebuilts_clang_kernel_linux-x86_clang-r450784e/leaf-4.0"
FILES=[
 ("bin/clang-14","78778caa0f0e5ae1d5d83106b25a9b0b351703206ca4e3d1385d0c54948f6001",136188616),
 ("lib64/libclang-cpp.so.14git","97057eee376783499f3d5eb9f6c2710530f96b224ab270dafc2f2a2fa37ca865",189036128),
 ("lib64/libclang.so.13","47f7e0b8d8f54177b00bf389005b3431975415d9e9d6a6f7e151ea4dc532b454",107284256),
 ("lib64/liblldb.so.14.0.7git","a994a2a590fda3a624825b645122350271b71a4e83cd52242049c7e1da2b44e6",147212192),
]
CHUNK=8*1024*1024
THREADS=24
def log(*a): print(*a, flush=True)
def sha(p):
 h=hashlib.sha256()
 with open(p,"rb") as f:
  for b in iter(lambda:f.read(4*1024*1024),b""): h.update(b)
 return h.hexdigest()
def fetch_chunk(url,start,end,out):
 want=end-start+1
 for attempt in range(400):
  have=os.path.getsize(out) if os.path.exists(out) else 0
  if have==want: return True
  if have>want: os.remove(out); have=0
  a=start+have
  try:
   with open(out,"ab") as f:
    p=subprocess.Popen(["curl","-sS","--connect-timeout","20","--max-time","90","-r",f"{a}-{end}",url],stdout=f,stderr=subprocess.DEVNULL)
    try: p.wait(timeout=110)
    except subprocess.TimeoutExpired:
     p.kill(); p.wait()
  except Exception: pass
  time.sleep(1)
 return False
def do_file(rel, oid, size):
 dst=os.path.join(ROOT,rel)
 if os.path.exists(dst) and os.path.getsize(dst)==size and sha(dst)==oid:
  log("SKIP",rel); return True
 os.makedirs(PARTS,exist_ok=True)
 name=rel.replace("/","_")
 url=f"{BASE}/{rel}"
 for round_ in range(3):
  jobs=[]
  for idx,start in enumerate(range(0,size,CHUNK)):
   end=min(start+CHUNK-1,size-1)
   jobs.append((start,end,f"{PARTS}/{name}.p{idx}"))
  with cf.ThreadPoolExecutor(THREADS) as ex:
   futs=[ex.submit(fetch_chunk,url,s,e,o) for s,e,o in jobs]
   ok=all(f.result() for f in futs)
  if not ok:
   log("CHUNK_FAIL",rel,"round",round_); continue
  tmp=dst+".new"
  with open(tmp,"wb") as w:
   for s,e,o in jobs:
    with open(o,"rb") as r: shutil.copyfileobj(r,w,4*1024*1024)
  got=sha(tmp)
  if got!=oid:
   log("SHA_FAIL",rel,got,oid,"round",round_); os.remove(tmp)
   for s,e,o in jobs:
    try: os.remove(o)
    except FileNotFoundError: pass
   continue
  os.replace(tmp,dst); os.chmod(dst,0o755)
  for s,e,o in jobs:
   try: os.remove(o)
   except FileNotFoundError: pass
  log("OK",rel,size)
  return True
 return False
allok=True
for rel,oid,size in FILES:
 try:
  if not do_file(rel,oid,size): allok=False; break
 except Exception as e:
  log("EXC",rel,repr(e)); allok=False; break
log("ALLDONE" if allok else "FAILED")
sys.exit(0 if allok else 1)
