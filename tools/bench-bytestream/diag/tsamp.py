"""tsamp.py <label=pid>... [--int 2] [--dur 30]：每 int 秒打印各进程里 ≥8% 单核的线程（user/sys 分开）"""
import sys, os, time
args=[a for a in sys.argv[1:] if "=" in a]; opts=dict(zip(sys.argv[1::1], sys.argv[2::1]))
iv=float(opts.get("--int", 2)); dur=float(opts.get("--dur", 30)); hz=os.sysconf("SC_CLK_TCK")
procs=[(a.split("=")[0], int(a.split("=")[1])) for a in args]
def snap():
    out={}
    for lab,pid in procs:
        try: tids=os.listdir(f"/proc/{pid}/task")
        except FileNotFoundError: continue
        for t in tids:
            try:
                s=open(f"/proc/{pid}/task/{t}/stat").read()
                comm=s[s.index("(")+1:s.rindex(")")]; f=s[s.rindex(")")+2:].split()
                out[(lab,t)]=(comm,int(f[11]),int(f[12]))  # utime, stime（字段 14/15）
            except (FileNotFoundError, ProcessLookupError): pass
    return out
t0=time.time(); a=snap()
while time.time()-t0<dur:
    time.sleep(iv); b=snap(); rows=[]
    for k,(c,u,s) in b.items():
        if k in a:
            du=(u-a[k][1])/hz/iv*100; ds=(s-a[k][2])/hz/iv*100
            if du+ds>=8: rows.append(f"{k[0]}:{c}[{k[1]}] {du:.0f}+{ds:.0f}")
    tot={lab: sum(((b[k][1]-a[k][1])+(b[k][2]-a[k][2])) for k in b if k in a and k[0]==lab)/hz/iv*100 for lab,_ in procs}
    print(f"t={time.time()-t0:5.1f}", " ".join(f"{l}_total={v:.0f}%" for l,v in tot.items()), "|", "; ".join(sorted(rows)), flush=True)
    a=b
    if not b: break
