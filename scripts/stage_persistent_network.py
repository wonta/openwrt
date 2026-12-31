#!/usr/bin/env python3
"""Shared exact CKB01 board/network/Tokyo defaults for build and fixture."""
import argparse
import re
from pathlib import Path

OLD = '\tnetgear,rbs750|\\\n\tnetgear,wax630|\\\n\toppo,ckb01)\n\t\tucidef_set_interface_lan "lan1 lan2" "dhcp"\n\t\t;;'
NEW = '\tnetgear,rbs750|\\\n\tnetgear,wax630)\n\t\tucidef_set_interface_lan "lan1 lan2" "dhcp"\n\t\t;;\n\toppo,ckb01)\n\t\tucidef_set_interface "lan" device "lan2" protocol "static" ipaddr "192.168.2.1" netmask "255.255.255.0"\n\t\tucidef_set_interface "wan" device "lan1" protocol "dhcp"\n\t\t;;'
WAN = "\n    \nconfig device\n\toption name 'br-wan'\n\toption type 'bridge'\n\tlist ports 'lan1'\n\nconfig interface 'wan'\n\toption device 'br-wan'\n\toption proto 'dhcp'\n"

def stage(board, network, config_generate):
    for path in (board, network, config_generate):
        if not path.is_file() or path.is_symlink():
            raise SystemExit("Unexpected board/network/defaults path")
    original = board.read_text(encoding="utf-8")
    if original.count(OLD) != 1 or NEW in original:
        raise SystemExit("Pinned CKB01 board source anchor changed")
    text = network.read_text(encoding="utf-8")
    if ("192.168.2.1" not in text or "list ports 'lan2'" not in text or
        "list ports 'lan1'" in text or re.search(r"^\s*config interface ['\"]?wan['\"]?\s*$", text, re.M)):
        raise SystemExit("Unexpected baseline LAN")
    defaults = config_generate.read_text(encoding="utf-8")
    for old, new in (
        ("set system.@system[-1].timezone='GMT0'", "set system.@system[-1].timezone='JST-9'"),
        ("set system.@system[-1].zonename='UTC'", "set system.@system[-1].zonename='Asia/Tokyo'"),
    ):
        if defaults.count(old) != 1 or new in defaults:
            raise SystemExit("Pinned timezone default anchor changed")
        defaults = defaults.replace(old, new, 1)
    # Only the generator's fresh-system defaults change. Its existing check
    # for a populated system config and the rest of generation stay intact.
    config_generate.write_text(defaults, encoding="utf-8")
    board.write_text(original.replace(OLD, NEW, 1), encoding="utf-8")
    board.chmod(0o755)
    network.write_text(text.rstrip() + WAN, encoding="utf-8")

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--board", type=Path, required=True)
    ap.add_argument("--network", type=Path, required=True)
    ap.add_argument("--config-generate", type=Path, required=True)
    ap.add_argument("--original-board", type=Path, required=True)
    args = ap.parse_args()
    if args.original_board.exists() or args.original_board.is_symlink():
        raise SystemExit("Refusing to overwrite original board snapshot")
    args.original_board.write_bytes(args.board.read_bytes())
    stage(args.board, args.network, args.config_generate)
