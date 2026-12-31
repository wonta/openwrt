#!/usr/bin/env python3
"""Exercise final rootfs's actual board/network/DHCP scripts in disposable copies.
  python3 verify_network_boot.py extracted-rootfs --original-board pinned-02_network
  --executor bwrap # x86 host test with same architecture; default chroot for ARM+binfmt
"""
import argparse, hashlib, json, os, pathlib, shutil, subprocess, tempfile
P=pathlib.Path
ap=argparse.ArgumentParser()
ap.add_argument("rootfs", type=P)
ap.add_argument("--original-board", type=P, required=True)
ap.add_argument("--executor", choices=["chroot","bwrap"], default="chroot")
ap.add_argument("--verify-runtime", action="store_true", help="Check final persistent-only command dependencies after actual FIT extraction")
ap.add_argument("--helper-file", type=P, help="Public RAM preflight only: copy the exact new namespace library into a disposable rootfs")
a=ap.parse_args()
original=a.original_board.read_bytes()
def require(c, m):
    if not c: raise RuntimeError(m)
def run(f, script):
    if a.executor=="chroot":
        cmd=["sudo","chroot","--userspec="+str(os.getuid())+":"+str(os.getgid()),str(f),"/bin/sh","-c",script]
    else:
        cmd=["bwrap","--unshare-user","--unshare-net","--bind",str(f),"/","--dev","/dev","--chdir","/","/bin/sh","-c",script]
    p=subprocess.run(cmd,text=True,capture_output=True,timeout=90)
    if p.stderr: print("diagnostic:",p.stderr.rstrip())
    require("segmentation fault" not in (p.stdout+p.stderr).lower() and "uncaught target signal" not in (p.stdout+p.stderr).lower(), "Target execution reported a crash")
    require(p.returncode==0,f"{script!r}: exit {p.returncode}; {p.stdout} {p.stderr}")
    return p.stdout.strip()
# OpenWrt boot.uci_apply_defaults() sources each default in a subshell
# INSIDE a function. odhcpd's repeated execution has function-local variables.
# The actual device removes a successfully applied default; repeat here only
# to verify idempotence. Never launch init/network services in the fixture.
APPLETS = r"""
set -eu
test "$(printf 'Linux   \t\r\n' | tr -d ' \t\r\n\v\f')" = Linux
test "$(printf ' 53 ef \t\r\n\v\f' | tr -d ' \t\r\n\v\f')" = 53ef
test "$(printf 'ckb01-overlay\000\000' | tr -d '\000')" = ckb01-overlay
printf 'oppo,ckb01\000qcom,ipq8074\000' | tr '\000' '\n' | grep -qx oppo,ckb01
test "$(printf '%d:%d' 0x8 0x10)" = 8:16
"""
APPLY_DEFAULT = ("uci_apply_one() { . /lib/functions/system.sh; "
                 "cd /etc/uci-defaults || return 1; ( . ./15_odhcpd ); }; uci_apply_one")

def namespace_smoke(root):
    f = root / "namespace-runtime"
    shutil.copytree(a.rootfs, f, symlinks=True)
    for p in ("tmp", "dev"):
        (f / p).mkdir(parents=True, exist_ok=True)
    if a.executor == "chroot" and not (f / "dev/null").exists():
        subprocess.run(["sudo","mknod","-m","666",str(f/"dev/null"),"c","1","3"],check=True)
    helper = f / "lib/functions/ckb01-persist.sh"
    if a.helper_file is not None:
        require(a.helper_file.is_file() and not a.helper_file.is_symlink(), "Wrong preflight helper")
        require(not helper.exists() and not helper.is_symlink(), "Refusing to override target helper")
        shutil.copyfile(a.helper_file, helper)
    require(helper.is_file() and not helper.is_symlink(), "Missing target namespace helper")
    script = (P(__file__).resolve().parents[1] / "tests/test_target_namespace.sh").read_text()
    print(run(f, "export PATH=/usr/sbin:/usr/bin:/sbin:/bin;\n" + script))

def runtime_smoke(root):
    f = root / "persistent-runtime"
    shutil.copytree(a.rootfs, f, symlinks=True)
    for p in ("tmp", "dev", "proc/self"):
        (f / p).mkdir(parents=True, exist_ok=True)
    (f / "proc/self/mountinfo").write_text("")
    # Host mkfs is used only on this fresh regular fixture file. Target e2fsck
    # -fn and the exact magic/label checks must not alter any of its bytes.
    image = f / "tmp/ckb01-check.ext4"
    with image.open("xb") as stream:
        stream.truncate(96 * 1024 * 1024)
    require(image.is_file() and not image.is_symlink(), "Not an ordinary fixture file")
    subprocess.run(["mkfs.ext4", "-q", "-F", "-L", "ckb01-overlay", str(image)], check=True)
    def image_sha():
        with image.open("rb") as stream:
            return hashlib.file_digest(stream, "sha256").hexdigest()
    prior = image_sha()
    if a.executor == "chroot" and not (f / "dev/null").exists():
        subprocess.run(["sudo","mknod","-m","666",str(f/"dev/null"),"c","1","3"],check=True)
    # Only disposable files and /dev/null metadata, never real devices or
    # mount/modem commands. Check package entrypoints that exist only in the
    # final persistent target, not in the older public RAM fixture.
    commands = (
        "awk basename cat chmod cp date dd df grep id ln mkdir mktemp mv readlink "
        "rm rmdir sed sha256sum sleep sync timeout tr wc e2fsck ip mknod mount umount "
        "modprobe uci stat od iperf3 printf"
    )
    script = r"""export PATH=/usr/sbin:/usr/bin:/sbin:/bin
set -eu
""" + APPLETS + r"""
for cmd in """ + commands + r"""; do command -v "$cmd" >/dev/null || exit 91; done
test "$(stat -c '%t:%T' /dev/null)" = 1:3
test "$(dd if=/tmp/ckb01-check.ext4 bs=1 skip=1080 count=2 2>/dev/null | od -An -tx1 | tr -d ' \t\r\n\v\f')" = 53ef
test "$(dd if=/tmp/ckb01-check.ext4 bs=1 skip=1144 count=16 2>/dev/null | tr -d '\000')" = ckb01-overlay
e2fsck -fn /tmp/ckb01-check.ext4
t="$(mktemp -d /tmp/ckb01-runtime.XXXXXX)"
trap 'rm -rf -- "$t"' EXIT
printf '\123\357' > "$t/magic"
test "$(od -An -tx1 "$t/magic" | tr -d ' \t\r\n\v\f')" = 53ef
mkdir "$t/from"
mv -T "$t/from" "$t/to"
test ! -e "$t/from" && test -d "$t/to" || exit 92
timeout 2 /bin/true
e2ver="$(e2fsck -V 2>&1)"
printf '%s\n' "$e2ver" | grep -q e2fsck
iperfver="$(iperf3 --version 2>&1)"
printf '%s\n' "$iperfver" | grep -q iperf
test "$(ckb01-persist status)" = "RAM only"
echo 'PASS actual persistent-target command entrypoints, stat/od syntax, mv/timeout, e2fsck/iperf3, RAM status'
"""
    print(run(f,script))
    require(image_sha() == prior, "Target e2fsck -fn changed fixture image bytes")
    print("PASS target e2fsck -fn, raw ext4 magic/label and unchanged 96MiB fixture SHA")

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
    system = f/"etc/config/system"
    if model=="oppo,ckb01" and revision=="new":
        require(not system.exists() or system.stat().st_size == 0, "Expected a clean system config fixture")
    r("/bin/config_generate")
    require(r("uci export network")==before,"config_generate unexpectedly changed embedded network")
    r(APPLY_DEFAULT)
    dhcp=r("uci export dhcp")
    vals={k:get("dhcp.lan."+k) for k in ["dhcpv4","dhcpv6","ra","ra_flags"]}
    require(get("dhcp.wan.ignore")=="1","WAN DHCP server not ignored")
    require(r("uci changes dhcp")=="","uncommitted DHCP changes")
    require(vals["ra_flags"].split()==["managed-config","other-config"],"incorrect RA flag list")
    r(APPLY_DEFAULT)
    require(r("uci export dhcp")==dhcp and r("uci changes dhcp")=="","second boot changed DHCP config")
    if model=="oppo,ckb01" and revision=="new":
        r(APPLETS)
        require(get("'system.@system[0].timezone'")=="JST-9" and
          get("'system.@system[0].zonename'")=="Asia/Tokyo", "Fresh system is not Tokyo local time")
        # Exercise the target's existing /etc/TZ -> /tmp/TZ mechanism without
        # invoking system init (which would set hostname/hardware clock).
        require(r("""unset TZ; printf '%s\n' "$(uci -q get 'system.@system[0].timezone')" > /tmp/TZ; date +%z""")=="+0900",
                "Actual target Tokyo UTC offset is incorrect")
        # A user-chosen timezone in an already populated system must survive.
        r("""set -e; uci set "system.@system[0].timezone=GMT0"; uci set "system.@system[0].zonename=UTC"; uci commit system""")
        require(r("uci changes system")=="","Unexpected uncommitted system config")
        customised = r("uci export system")
        r("/bin/config_generate")
        require(r("uci changes system")=="" and r("uci export system")==customised and get("'system.@system[0].timezone'")=="GMT0" and
          get("'system.@system[0].zonename'")=="UTC", "Existing timezone unexpectedly overridden")
        print("PASS actual target fresh Tokyo JST +0900 and existing timezone preserved")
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
    if a.helper_file is not None or a.verify_runtime: namespace_smoke(root)
    if a.verify_runtime: runtime_smoke(root)
print("PASS real BusyBox, jshn, UCI, board script and 15_odhcpd fixture (no hardware/network services)")

