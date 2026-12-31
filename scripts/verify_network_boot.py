#!/usr/bin/env python3
"""Exercise final rootfs's actual board/network/DHCP scripts in disposable copies.
  python3 verify_network_boot.py extracted-rootfs --original-board pinned-02_network
  --executor bwrap # x86 host test with same architecture; default chroot for ARM+binfmt
"""
import argparse, json, os, pathlib, shutil, subprocess, tempfile
P=pathlib.Path
ap=argparse.ArgumentParser()
ap.add_argument("rootfs", type=P)
ap.add_argument("--original-board", type=P, required=True)
ap.add_argument("--executor", choices=["chroot","bwrap"], default="chroot")
a=ap.parse_args()
original=a.original_board.read_bytes()
def require(c, m):
    if not c: raise RuntimeError(m)
def run(f, script):
    if a.executor=="chroot":
        cmd=["sudo","chroot","--userspec="+str(os.getuid())+":"+str(os.getgid()),str(f),"/bin/sh","-c",script]
    else:
        cmd=["bwrap","--unshare-user","--unshare-net","--bind",str(f),"/","--dev","/dev","--chdir","/","/bin/sh","-c",script]
    p=subprocess.run(cmd,text=True,capture_output=True,timeout=30)
    if p.stderr: print("diagnostic:",p.stderr.rstrip())
    require(p.returncode==0,f"{script!r}: exit {p.returncode}; {p.stdout} {p.stderr}")
    return p.stdout.strip()
def case(root, model, revision):
    f=root/(model.replace(",","-")+"-"+revision)
    shutil.copytree(a.rootfs,f,symlinks=True)
    if revision=="old": (f/"etc/board.d/02_network").write_bytes(original)
    for p in ["tmp/sysinfo","tmp/.uci","proc/sys/net/ipv6","dev"]:
        (f/p).mkdir(parents=True,exist_ok=True)
    if a.executor=="chroot" and not (f/"dev/null").exists():
        subprocess.run(["sudo","mknod","-m","666",str(f/"dev/null"),"c","1","3"],check=True)
    (f/"tmp/sysinfo/board_name").write_text(model+"\n")
    (f/"tmp/sysinfo/model").write_text("synthetic first-boot regression\n")
    (f/"etc/board.json").unlink(missing_ok=True)
    path="export PATH=/usr/sbin:/usr/bin:/sbin:/bin; "
    def r(s):return run(f,path+s)
    def get(k):return r("uci -q get "+k)
    # Real target executables and subprocess execution. Never launch init/services.
    r('jshn -r \'{"ok":1}\' >/dev/null && uci -q get network.lan.proto')
    require(r("if uci -q get dhcp.odhcpd >/dev/null; then echo present; else echo absent; fi")=="absent",
      "Fresh packaged DHCP has unexpected odhcpd section; test real migration branch explicitly")
    before=r("uci export network")
    r("CFG=/etc/board.json /bin/sh /etc/board.d/02_network")
    board=json.loads((f/"etc/board.json").read_text())
    r("/bin/config_generate")
    require(r("uci export network")==before,"config_generate unexpectedly changed embedded network")
    r("/bin/sh /etc/uci-defaults/15_odhcpd")
    dhcp=r("uci export dhcp")
    vals={k:get("dhcp.lan."+k) for k in ["dhcpv4","dhcpv6","ra","ra_flags"]}
    require(get("dhcp.wan.ignore")=="1","WAN DHCP server not ignored")
    require(r("uci changes dhcp")=="","uncommitted DHCP changes")
    require(vals["ra_flags"].split()==["managed-config","other-config"],"incorrect RA flag list")
    r("/bin/sh /etc/uci-defaults/15_odhcpd")
    require(r("uci export dhcp")==dhcp and r("uci changes dhcp")=="","second boot changed DHCP config")
    if model=="oppo,ckb01" and revision=="new":
        require(get("network.lan.proto")=="static" and get("network.lan.device")=="br-lan"
          and get("network.lan.ipaddr")=="192.168.2.1" and get("network.lan.netmask")=="255.255.255.0",
          "Incorrect embedded LAN")
        require(get("network.wan.proto")=="dhcp" and get("network.wan.device")=="br-wan","Incorrect WAN")
        require(get("network.@device[0].name")=="br-lan" and get("network.@device[0].ports")=="lan2"
          and get("network.@device[1].name")=="br-wan" and get("network.@device[1].ports")=="lan1",
          "LAN/WAN membership incorrect")
    return board,dhcp,vals
def mode(vals,m):
    require(all(vals[k]==m for k in ("dhcpv4","dhcpv6","ra")),f"DHCP mode {vals}, expected {m}")
with tempfile.TemporaryDirectory(prefix="ckb01-dhcp-fixture-") as td:
    root=P(td)
    ob,od,ov=case(root,"oppo,ckb01","old")
    nb,nd,nv=case(root,"oppo,ckb01","new")
    require(ob["network"]["lan"]=={"ports":["lan1","lan2"],"protocol":"dhcp"},"old negative control mismatched")
    require(nb["network"]["lan"]=={"device":"lan2","protocol":"static","ipaddr":"192.168.2.1",
      "netmask":"255.255.255.0"} and nb["network"]["wan"]=={"device":"lan1","protocol":"dhcp"},"new board mismatch")
    mode(ov,"disabled"); mode(nv,"server")
    print("PASS CKB01 negative/positive and repeated boot")
    for model,m in [("netgear,rbs750","disabled"),("netgear,wax630","disabled"),("netgear,rax120v2","server")]:
        x=case(root,model,"old"); y=case(root,model,"new")
        require(x==y,f"{model}: changed behavior")
        mode(y[2],m)
        print("PASS",model,"unchanged, repeated boot")
print("PASS real BusyBox, jshn, UCI, board script and 15_odhcpd fixture (no hardware/network services)")

