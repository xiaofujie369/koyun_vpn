#!/usr/bin/env python3
"""给安装包签名：生成 update.json 并放进 GitHub Release（publish.sh 发布前自动调用）

App 1.1.10 起，Windows 自动更新会核对安装包的 SHA-256 和 Ed25519 签名，不一致就拒绝安装。
私钥和启动引导配置用同一把（koyunvpn资料/boot_keys.json），只在这台机器上。

用法：
  python3 tools/sign_update.py 1.1.10              下载 v1.1.10-test 里的安装包，签名后上传 update.json
  python3 tools/sign_update.py 1.1.10 文件...      只给本地文件签名，结果打印出来（不上传）
"""
import base64, hashlib, json, os, subprocess, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from bootstrap import load_keys  # noqa: E402

REPO = "xiaofujie369/koyun_vpn"
# 安卓不用签：系统自己会核对 APK 签名
SUFFIX = {"-setup.exe": "windows", ".dmg": "macos"}


def manifest(version, files):
    priv, _, _ = load_keys()
    out = {}
    for path in files:
        name = os.path.basename(path)
        plat = next((p for s, p in SUFFIX.items() if name.endswith(s)), None)
        if not plat:
            continue
        if plat in out:
            sys.exit(f"❌ {plat} 有两个安装包，不知道该签哪个")
        if f"-{version}-" not in name:
            sys.exit(f"❌ {name} 的版本号不是 {version}")
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        sig = priv.sign(f"koyun-update-v1\n{version}\n{plat}\n{h.hexdigest()}".encode())
        out[plat] = {"name": name, "sha256": h.hexdigest(), "sig": base64.b64encode(sig).decode()}
    if "windows" not in out:
        sys.exit("❌ 没有找到 Windows 安装包（-setup.exe）")
    return {"version": version, "files": out}


def main():
    if len(sys.argv) < 2 or sys.argv[1].startswith("-"):
        sys.exit(__doc__)
    v = sys.argv[1]
    if len(sys.argv) > 2:
        print(json.dumps(manifest(v, sys.argv[2:]), indent=1))
        return
    tag = f"v{v}-test"
    with tempfile.TemporaryDirectory() as d:
        subprocess.run(["gh", "release", "download", tag, "-R", REPO, "-D", d,
                        "-p", "*-setup.exe", "-p", "*.dmg"], check=True)
        m = manifest(v, [os.path.join(d, f) for f in sorted(os.listdir(d))])
        out = os.path.join(d, "update.json")
        with open(out, "w") as f:
            json.dump(m, f, indent=1)
        subprocess.run(["gh", "release", "upload", tag, out, "-R", REPO, "--clobber"], check=True)
    print("✅ 已签名：" + "、".join(f["name"] for f in m["files"].values()))


if __name__ == "__main__":
    main()
