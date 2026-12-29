#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把一个（已解密的）央视频 IPA 克隆成 N 份，每份独立 Bundle ID → 同一台手机同时挂多个账号。
作者：晚安vx：cwl-24-60

用法：
    python clone_ipa.py yangshipin.ipa -n 3
    python clone_ipa.py yangshipin.ipa -n 5 --base com.cctv.ysp.clone --name 央视频

产物：clone_out/央视频_1.ipa … 央视频_N.ipa
装进 TrollStore 后各自独立沙盒，各自登录，Cookies 互不干扰。
"""

import argparse
import os
import plistlib
import shutil
import sys
import tempfile
import zipfile


def patch_plist(path, new_id, new_name, old_id):
    with open(path, "rb") as f:
        info = plistlib.load(f)
    old = info.get("CFBundleIdentifier", "") or old_id
    info["CFBundleIdentifier"] = new_id
    if new_name:
        info["CFBundleDisplayName"] = new_name
        info["CFBundleName"] = new_name
        # iOS 14+ 本地网络权限：App 要连电脑(192.168.x.x) 必须有这句说明，系统才会弹「允许访问本地网络」
        info.setdefault("NSLocalNetworkUsageDescription",
                        "用于把本账号的登录状态同步到同一局域网内的电脑控制台")
        # 让「文件」App 能直接看到本 App 的 Documents（ysp_cookie.txt / ysp_server.txt / 日志）
        info["UIFileSharingEnabled"] = True
        info["LSSupportsOpeningDocumentsInPlace"] = True
    # URL scheme 也带上编号，避免多开时抢同一 scheme
    if info.get("CFBundleURLTypes"):
        urls = []
        for grp in info["CFBundleURLTypes"]:
            schemes = []
            for s in grp.get("CFBundleURLSchemes", []):
                schemes.append(s if old not in s else s.replace(old, new_id))
            grp["CFBundleURLSchemes"] = schemes or grp.get("CFBundleURLSchemes", [])
            urls.append(grp)
        info["CFBundleURLTypes"] = urls
    with open(path, "wb") as f:
        plistlib.dump(info, f)
    return old


def build(src, idx, base, name, outdir):
    tmp = tempfile.mkdtemp()
    try:
        with zipfile.ZipFile(src) as z:
            z.extractall(tmp)
        payload = os.path.join(tmp, "Payload")
        apps = [d for d in os.listdir(payload) if d.endswith(".app")]
        if not apps:
            raise SystemExit("Payload 里没找到 .app，这个包结构不对")
        app = os.path.join(payload, apps[0])
        new_id = f"{base}{idx}"
        new_name = f"{name}{idx}" if idx > 1 else name
        plist = os.path.join(app, "Info.plist")
        old_id = patch_plist(plist, new_id, new_name, "com.cctv.yangshipin.app.iphone")
        # 插件/扩展的 bundle id 一起换，主 App 前缀要跟着变
        for root, dirs, files in os.walk(app):
            for d in list(dirs):
                if d.endswith((".appex", ".app")):
                    p = os.path.join(root, d, "Info.plist")
                    if os.path.isfile(p):
                        with open(p, "rb") as f:
                            sub = plistlib.load(f)
                        sid = sub.get("CFBundleIdentifier", "")
                        if sid.startswith(old_id):
                            patch_plist(p, sid.replace(old_id, new_id), None, old_id)
        # 旧签名留着只会让安装器犯迷糊，直接删
        for junk in ("_CodeSignature", "SC_Info"):
            p = os.path.join(app, junk)
            if os.path.isdir(p):
                shutil.rmtree(p, ignore_errors=True)
        os.makedirs(outdir, exist_ok=True)
        out = os.path.join(outdir, f"{name}_{idx}.ipa")
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
            for root, dirs, files in os.walk(tmp):
                for f in files:
                    full = os.path.join(root, f)
                    z.write(full, os.path.relpath(full, tmp))
        return out, new_id
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ipa")
    ap.add_argument("-n", "--count", type=int, default=3)
    ap.add_argument("--base", default="com.cctv.ysp.clone")
    ap.add_argument("--name", default="央视频")
    ap.add_argument("-o", "--out", default="clone_out")
    a = ap.parse_args()
    if not os.path.isfile(a.ipa):
        raise SystemExit(f"找不到 {a.ipa}")
    outs = []
    for i in range(1, a.count + 1):
        out, bid = build(a.ipa, i, a.base, a.name, a.out)
        outs.append((out, bid))
        print(f"[{i}] {out}  →  {bid}")
    print(f"\n共 {len(outs)} 份，丢进 TrollStore 安装即可。")
    print("装好后每个副本第一次打开会弹「允许访问本地网络」——要点允许；")
    print("没弹或点错了：设置 → 隐私与安全性 → 本地网络 → 把每个副本的开关打开。")


if __name__ == "__main__":
    main()
