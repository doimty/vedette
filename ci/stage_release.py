#!/usr/bin/env python3
"""Select package-only rootless metadata; never change runtime or execute hooks.
Pinned Theos wraps the install prefix after before-package, so staging paths
are unprefixed here even for rootless. DEBIAN/control is already generated.
"""
from pathlib import Path
import argparse, os, plistlib, shutil
ROOT=Path(__file__).resolve().parents[1]
ARCH={'roothide':'iphoneos-arm64e','rootless':'iphoneos-arm64'}

ENGINE_LOG='/var/mobile/Library/Logs/vedetted.log'

def check_engine_job(job):
    """The launch job must log to the device-visible file (launchd does not
    rotate it; vedetted writes only on state changes), keep the supervised
    worker in launchd's process group and stay KeepAlive."""
    if not isinstance(job,dict) or job.get('Label')!='com.doimty.vedetted': raise ValueError('wrong engine job label')
    if job.get('StandardErrorPath')!=ENGINE_LOG or job.get('StandardOutPath')!=ENGINE_LOG:
        raise ValueError('engine job must log to '+ENGINE_LOG)
    if 'AbandonProcessGroup' in job: raise ValueError('engine job must not set AbandonProcessGroup')
    if job.get('KeepAlive') is not True or job.get('UserName')!='root': raise ValueError('engine job must be a root KeepAlive job')

def stage_release(stage,scheme):
    if scheme not in ARCH: raise ValueError('unsupported package scheme')
    stage=Path(stage).resolve()
    if stage==Path('/') or not (stage/'usr/libexec/vedette-nicectl').is_file():
        raise ValueError('unexpected staging directory or missing control tool')
    if not (stage/'usr/libexec/vedetted').is_file():
        raise ValueError('missing engine daemon')
    job=stage/'Library/LaunchDaemons/com.doimty.vedetted.plist'
    if not job.is_file() or job.is_symlink(): raise ValueError('missing/unsafe engine launch job')
    check_engine_job(plistlib.loads(job.read_bytes()))
    control=stage/'DEBIAN/control'
    if not control.is_file() or control.is_symlink(): raise ValueError('missing/unsafe staged control')
    text=control.read_text();fields=dict(line.split(':',1) for line in text.splitlines() if ':' in line)
    if fields.get('Package','').strip()!='com.doimty.vedette' or fields.get('Version','').strip()!='1.2.0':
        raise ValueError('wrong staged package/version')
    if fields.get('Architecture','').strip()!=ARCH[scheme]: raise ValueError('staged scheme/architecture mismatch')
    old='Depends: firmware (>= 15.0), roothide, preferenceloader, mobilesubstrate (>= 0.9.5000), com.opa334.altlist'
    if text.count(old)!=1: raise ValueError('unexpected dependency declaration')
    if scheme=='rootless':
        text=text.replace(old,old.replace('roothide, ',''),1)
        for name in ('postinst','prerm'):
            target=stage/'DEBIAN'/name
            if target.is_symlink(): raise ValueError('unsafe hook target')
            shutil.copyfile(ROOT/'layout-rootless/DEBIAN'/name,target)
            os.chmod(target,0o755)
        control.write_text(text)
        # RootHide's launchctl resolves the jbroot-relative program path;
        # rootless launchd needs the fixed /var/jb path spelled out.
        program='<string>/usr/libexec/vedetted</string>'
        body=job.read_text()
        if body.count(program)!=1: raise ValueError('unexpected engine launch job')
        job.write_text(body.replace(program,'<string>/var/jb/usr/libexec/vedetted</string>',1))
    print('Staged '+scheme+' metadata; original recovery gates remain required.')

if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--scheme',choices=ARCH,required=True);p.add_argument('--stage',type=Path,required=True)
    a=p.parse_args();stage_release(a.stage,a.scheme)
