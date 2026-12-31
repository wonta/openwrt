#!/usr/bin/env python3
"""Run the actual target install-input code on disposable public rootfs.
Only ordinary synthetic files. Never mounts a real filesystem or calls an OEM
or physical-device entrypoint. Host-side FIT stamping uses the production helper.
"""
import argparse, hashlib, os, pathlib, re, shutil, struct, subprocess, tempfile
P = pathlib.Path
REPO=P(__file__).resolve().parents[1]
def req(x,msg):
    if not x: raise RuntimeError(msg)
def sha(p): return hashlib.sha256(p.read_bytes()).hexdigest()
def components(p):
    """Compare complete kernel/DTB binary payloads, not only list metadata."""
    b=p.read_bytes(); magic,total,so,st,_,_,_,_,sl,ss=struct.unpack_from(">10I",b)
    req(magic==0xd00dfeed and total<=len(b) and 40<=so<so+ss<=total and 40<=st<st+sl<=total,"FIT bounds")
    pos=so; stack=[]; nodes={}
    while pos+4<=so+ss:
        tag=struct.unpack_from(">I",b,pos)[0]; pos+=4
        if tag==1:
            end=b.index(b"\0",pos,so+ss);stack.append(b[pos:end]);pos=(end+4)&~3
            req(tuple(stack) not in nodes,"duplicate FIT node"); nodes[tuple(stack)]={}
        elif tag==2:
            req(bool(stack),"FIT depth");stack.pop()
        elif tag==3:
            n,o=struct.unpack_from(">II",b,pos);pos+=8
            req(pos+n<=so+ss and o<sl and bool(stack),"FIT property bounds")
            end=b.index(b"\0",st+o,st+sl); key=b[st+o:end]
            req(key not in nodes[tuple(stack)],"duplicate FIT property")
            nodes[tuple(stack)][key]=b[pos:pos+n];pos=(pos+n+3)&~3
        elif tag==4: pass
        elif tag==9:
            req(not stack,"FIT depth after end");break
        else: raise RuntimeError("FIT token")
    out={k:hashlib.sha256(v[b"data"]).hexdigest() for k,v in nodes.items()
         if v.get(b"type") in (b"kernel\0",b"flat_dt\0")}
    req(len(out)==2,"FIT kernel/DTB set")
    return out

def duplicate_late_marker(src,dst):
    # Corrupt only a synthetic test copy: add the same root property after
    # its child nodes, a malformed FDT that the target must refuse.
    b=src.read_bytes(); h=list(struct.unpack_from(">10I",b))
    so,st,ss=h[2],h[3],h[9]
    pos=so; depth=0; prop=None; root_end=None
    while pos+4<=so+ss:
        start=pos; tag=struct.unpack_from(">I",b,pos)[0]; pos+=4
        if tag==1:
            depth+=1; pos=(b.index(b"\0",pos,so+ss)+4)&~3
        elif tag==2:
            if depth==1: root_end=start
            depth-=1
        elif tag==3:
            n,o=struct.unpack_from(">II",b,pos); pos+=8
            end=b.index(b"\0",st+o,st+h[8]); name=b[st+o:end]
            pos=(pos+n+3)&~3
            if depth==1 and name==b"wonta,release": prop=b[start:pos]
        elif tag==4: pass
        elif tag==9: break
        else: raise ValueError("FIT token")
    req(prop is not None and root_end is not None and st>=so+ss,"malformed fixture setup")
    h[1]+=len(prop); h[3]+=len(prop); h[9]+=len(prop)
    out=bytearray(b[:root_end]+prop+b[root_end:])
    struct.pack_into(">10I",out,0,*h)
    dst.write_bytes(out)

ap=argparse.ArgumentParser()
ap.add_argument("rootfs",type=P)
group=ap.add_mutually_exclusive_group(required=True)
group.add_argument("--pinned-fit",type=P,help="same-lock prior public FIT; stamp disposable copy")
group.add_argument("--actual-fit",type=P,help="final production FIT (already stamped)")
ap.add_argument("--preflight-resize2fs",type=P,help="static ARM64 tool from locked e2fsprogs source; pinned fixture only")
a=ap.parse_args()
req(bool(a.pinned_fit)==bool(a.preflight_resize2fs),"preflight resize2fs is required only with the pinned older FIT")
release=(a.rootfs/"etc/ckb01-release").read_text()
build=re.search(r"^Version: (persistent-candidate-[0-9]+-[0-9]+)$",release,re.M)
commit=re.search(r"^Repository commit: ([0-9a-f]{40})$",release,re.M)
req(build and commit,"version provenance")
b,c=build.group(1),commit.group(1)
with tempfile.TemporaryDirectory(prefix="ckb01-installer-target-") as td:
    t=P(td);root=t/"root"
    shutil.copytree(a.rootfs,root,symlinks=True)
    for d in ("tmp","dev","rom/etc","proc/self"): (root/d).mkdir(parents=True,exist_ok=True)
    shutil.copyfile(a.rootfs/"etc/ckb01-release",root/"rom/etc/ckb01-release")
    (root/"proc/self/mountinfo").write_text("")
    (root/"proc/swaps").write_text("")
    (root/"proc/mounts").write_text("")
    if a.pinned_fit:
        for name in ("ckb01-install.sh","ckb01-install-fit.sh","ckb01-install-transaction.sh","ckb01-persist.sh"):
            dst=root/"lib/functions"/name
            req(not dst.is_symlink(),"unexpected target symlink")
            shutil.copyfile(REPO/"persistent/overlay/lib/functions"/name,dst)
        cli=root/"usr/sbin/ckb01-persist"
        req(not cli.is_symlink(),"unexpected CLI symlink")
        shutil.copyfile(REPO/"persistent/overlay/usr/sbin/ckb01-persist",cli)
        cli.chmod(0o755)
        # Only the disposable previous rootfs receives the same-source ARM64
        # fixture helper. Never replace or inject a binary into the final FIT.
        dst=root/"usr/sbin/resize2fs"
        req(not dst.exists() and not dst.is_symlink(),"expected pinned rootfs without resize2fs")
        req(a.preflight_resize2fs.is_file() and not a.preflight_resize2fs.is_symlink(),"invalid preflight helper")
        shutil.copyfile(a.preflight_resize2fs,dst)
        dst.chmod(0o755)
        print("Preflight: static ARM64 e2fsprogs 1.47.4 resize2fs; final FIT uses its shipped binary")
    # For final FIT, never replace real shipped helpers.
    for name in ("ckb01-install.sh","ckb01-install-fit.sh","ckb01-install-transaction.sh","ckb01-persist.sh"):
        req((root/"lib/functions"/name).read_bytes()==(REPO/"persistent/overlay/lib/functions"/name).read_bytes(),"target helper mismatch")
    req((root/"usr/sbin/ckb01-persist").read_bytes()==(REPO/"persistent/overlay/usr/sbin/ckb01-persist").read_bytes(),"target CLI mismatch")
    for name,minor in (("null","3"),("zero","5"),("random","8"),("urandom","9")):
        path=root/"dev"/name
        req(not path.exists() and not path.is_symlink(),"unexpected dev fixture node")
        subprocess.run(["sudo","mknod","-m","666",str(path),"c","1",minor],check=True)
    bundle=root/"tmp/bundle";bundle.mkdir()
    itb=bundle/"CKB01-persistent-candidate.itb";original=a.pinned_fit or a.actual_fit
    shutil.copyfile(original,itb)
    if a.pinned_fit:
        pre=components(itb)
        subprocess.run(["sh",str(REPO/"scripts/stamp_install_fit.sh"),str(itb),b,c],check=True)
        req(components(itb)==pre,"FIT stamping changed actual kernel/DTB bytes")
        print("PASS production FIT stamp on actual published image with unchanged kernel/DTB")
    # Valid structural bytes with intentionally incomplete configuration.
    minimal=root/"tmp/minimal-invalid.itb"
    dts=t/"minimal.dts"
    dts.write_text('/dts-v1/; / { images { kernel { type = "kernel"; data = [58]; }; }; configurations {}; };')
    subprocess.run(["dtc","-I","dts","-O","dtb","-o",str(minimal),str(dts)],check=True)
    subprocess.run(["sh",str(REPO/"scripts/stamp_install_fit.sh"),str(minimal),b,c],check=True)
    duplicate_late_marker(itb,root/"tmp/late-duplicate.itb")
    # Install disk fixture intentionally contains ONLY the actual FIT.
    digest=sha(itb)
    req(list(bundle.iterdir()) == [itb],"single-file install bundle")
    script=(REPO/"tests/test_target_install.sh").read_text()
    (root/"tmp/test-target-install.sh").write_text(script)
    shutil.copyfile(REPO/"tests/test_install_storage.sh",root/"tmp/test-install-storage.sh")
    run=subprocess.run(["sudo","chroot","--userspec="+str(os.getuid())+":"+str(os.getgid()),str(root),"/bin/sh","/tmp/test-target-install.sh",b,c,digest],capture_output=True,text=True,timeout=600)
    print(run.stdout)
    if run.stderr: print("diagnostic:",run.stderr)
    req("segmentation fault" not in (run.stdout+run.stderr).lower() and "uncaught target signal" not in (run.stdout+run.stderr).lower(),"target signal")
    req(run.returncode==0,"actual target installer fixture failed")
print("PASS single-ITB target installer input, FIT layout/identity, optional explicit checksum, and new 160MiB ext4 plus 96-to-160MiB growth fixture")
