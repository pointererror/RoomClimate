"""下载校验过的 Sparkle 二进制，不使用项目以外的安装路径。"""
from pathlib import Path
import hashlib,subprocess
root = Path(__file__).resolve().parent.parent / '.local/deps'
root.mkdir(parents=True,exist_ok=True)
tarball = root/'Sparkle-2.11.0.tar.xz'
if not tarball.exists():
    subprocess.run(['curl','--fail','-sSL','--proto','=https','https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/'+tarball.name,'-o',tarball],check=True)
if hashlib.sha256(tarball.read_bytes()).hexdigest()!='34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e':
    raise SystemExit('Sparkle 下载校验失败')
destination=root/'Sparkle'
destination.mkdir(exist_ok=True)
subprocess.run(['tar','-xf',tarball,'-C',destination],check=True)
