from pathlib import Path
import os, subprocess, plistlib, shutil, tempfile
os.umask(0o077)
root = Path(__file__).resolve().parent.parent
os.chdir(root)
identifier = 'local.room.climate'
version = '1.5.1'
build = '12'
out=Path(tempfile.mkdtemp(prefix="build-",dir=root/'.local'))
app=out/'室内环境.app'
widget = app/'Contents/PlugIns/ClimateWidget.appex'
def bundle(path,exe,extension):
    contents=path/'Contents'
    (contents/'MacOS').mkdir(exist_ok=True,parents=True)
    (contents/'Resources').mkdir(exist_ok=True)
    plist=dict(CFBundleIdentifier=identifier+('.widget' if extension else ''),
        CFBundleName='室内环境',CFBundleDisplayName='室内环境',CFBundleExecutable=exe,
        CFBundlePackageType='XPC!' if extension else 'APPL',CFBundleDevelopmentRegion='zh-Hans',
        CFBundleShortVersionString=version,CFBundleVersion=build,LSMinimumSystemVersion='27.3')
    if extension:
        plist['NSExtension']={'NSExtensionPointIdentifier':'com.apple.widgetkit-extension'}
    else:
        plist.update(CFBundleIconFile='Room.icns',NSBluetoothAlwaysUsageDescription='接收你的米家温湿度计广播并同步历史记录。',NSPrincipalClass='NSApplication')
    (contents/'Info.plist').write_bytes(plistlib.dumps(plist))
    shutil.copy2('.local/widget-test' if extension else '.local/app-test',contents/'MacOS'/exe)
bundle(app,'RoomClimate',False)
bundle(widget,'ClimateWidget',True)
agents=app/'Contents/Library/LaunchAgents'
agents.mkdir(exist_ok=True,parents=True)
label=identifier+'.collector'
(agents/(label+'.plist')).write_bytes(plistlib.dumps(dict(
    Label=label,BundleProgram='Contents/MacOS/RoomClimate',
    ProgramArguments=['RoomClimate','--collect'],RunAtLoad=True,
    KeepAlive=True,ProcessType='Background',ThrottleInterval=15)))
res=app/'Contents/Resources'
shutil.copyfile('/opt/homebrew/opt/openssl@3/LICENSE.txt',res/'OpenSSL-LICENSE.txt')
shutil.copyfile('.local/Room.icns',res/'Room.icns')
source = root/'Native/Device.bin'
if source.stat().st_size!=22: raise SystemExit('配对信息无效')
shutil.copyfile(source,res/'Device.bin')
ent=root/'.local/widget.entitlements'
ent.write_bytes(plistlib.dumps({'com.apple.security.app-sandbox':True,
    'com.apple.security.temporary-exception.files.home-relative-path.read-only':['/Library/Application Support/local.room.climate/']}))
subprocess.run(['codesign','--force','-s','-','--entitlements',ent,widget],check=True)
subprocess.run(['codesign','--force','-s','-',app],check=True)
subprocess.run(['codesign','--verify','--strict','--deep',app],check=True)
print(app)
