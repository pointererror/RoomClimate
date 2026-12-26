from pathlib import Path
import os, subprocess, plistlib, re, shutil, tempfile, base64
os.umask(0o077)
root = Path(__file__).resolve().parent.parent
os.chdir(root)
test = os.environ.get('ROOM_TEST') == '1'
identifier = 'local.room.climate.updatecheck' if test else 'local.room.climate'
version = '1.0.1'
build = '2'
if test:
    version = os.environ.get('TEST_VERSION','1.5')
    build = os.environ.get('TEST_BUILD','11')
    feed = 'http://127.0.0.1:18986/appcast.xml'
else:
    repo = os.environ.get('ROOM_REPO','pointererror/RoomClimate')
    if not re.fullmatch(r'[A-Za-z0-9-]+/[A-Za-z0-9_.-]+',repo):
        raise SystemExit('请指定 ROOM_REPO=账号/仓库')
    feed = 'https://github.com/'+repo+'/releases/latest/download/appcast.xml'
key = (root/'Native/sparkle.pub').read_text().strip()
if len(base64.b64decode(key,validate=True)) != 32:
    raise SystemExit('更新公钥格式错误')
out=Path(tempfile.mkdtemp(prefix="build-",dir=root/'.local'))
app=out/('RoomUpdateTest.app' if test else '室内环境.app')
widget = app/'Contents/PlugIns/ClimateWidget.appex'
def bundle(path,exe,extension):
    contents=path/'Contents'
    (contents/'MacOS').mkdir(exist_ok=True,parents=True)
    (contents/'Resources').mkdir(exist_ok=True)
    plist=dict(CFBundleIdentifier=identifier+('.widget' if extension else ''),
        CFBundleName='室内环境',CFBundleDisplayName='室内环境',CFBundleExecutable=exe,
        CFBundlePackageType='XPC!' if extension else 'APPL',CFBundleDevelopmentRegion='zh-Hans',
        CFBundleShortVersionString=version,CFBundleVersion=build,LSMinimumSystemVersion=os.environ['MACOSX_DEPLOYMENT_TARGET'])
    if extension:
        plist['NSExtension']={'NSExtensionPointIdentifier':'com.apple.widgetkit-extension'}
    else:
        plist.update(SUFeedURL=feed,SUPublicEDKey=key,SUEnableAutomaticChecks=True,
                     SUScheduledCheckInterval=86400,SUAutomaticallyUpdate=False,
                     SUVerifyUpdateBeforeExtraction=True,SURequireSignedFeed=True,
                     SUSignedFeedFailureExpirationInterval=0)
        if test:
            plist.update(CFBundleDisplayName='RoomUpdateTest',CFBundleName='RoomUpdateTest',
                         NSAppTransportSecurity={'NSAllowsLocalNetworking':True})
        plist.update(CFBundleIconFile='Room.icns',NSBluetoothAlwaysUsageDescription='接收你的米家温湿度计广播并同步历史记录。',NSPrincipalClass='NSApplication')
    (contents/'Info.plist').write_bytes(plistlib.dumps(plist))
    shutil.copy2('.local/widget-test' if extension else '.local/app-test',contents/'MacOS'/exe)
bundle(app,'RoomClimate',False)
if not test: bundle(widget,'ClimateWidget',True)
agents=app/'Contents/Library/LaunchAgents'
agents.mkdir(exist_ok=True,parents=True)
label=identifier+'.collector'
(agents/(label+'.plist')).write_bytes(plistlib.dumps(dict(
    Label=label,BundleProgram='Contents/MacOS/RoomClimate',
    ProgramArguments=['RoomClimate','--collect'],RunAtLoad=True,
    KeepAlive=True,ProcessType='Background',ThrottleInterval=15)))
res=app/'Contents/Resources'
shutil.copyfile(Path(os.environ['ROOM_OPENSSL'])/'LICENSE.txt',res/'OpenSSL-LICENSE.txt')
shutil.copyfile('.local/Room.icns',res/'Room.icns')
sparkle=root/'.local/deps/Sparkle'
framework=app/'Contents/Frameworks/Sparkle.framework'
shutil.copytree(sparkle/'Sparkle.framework',framework,symlinks=True)
shutil.copyfile(sparkle/'LICENSE',res/'Sparkle-LICENSE.txt')
if not test:
    source = root/'Native/Device.bin'
    if source.stat().st_size!=22: raise SystemExit('配对信息无效')
    shutil.copyfile(source,res/'Device.bin')
ent=root/'.local/widget.entitlements'
ent.write_bytes(plistlib.dumps({'com.apple.security.app-sandbox':True,
    'com.apple.security.temporary-exception.files.home-relative-path.read-only':['/Library/Application Support/local.room.climate/']}))
if not test: subprocess.run(['codesign','--force','-s','-','--entitlements',ent,widget],check=True)
subprocess.run(['codesign','--force','-s','-',app],check=True)
subprocess.run(['codesign','--verify','--strict','--deep',app],check=True)
print(app)
