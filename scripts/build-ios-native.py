"""Build WanyueCloud native iOS app into an unsigned IPA on macOS.

Supports two build profiles:
  - sideload (default): Single main App target, zero App Group / Extension entitlements (for Sideloadly / SideStore).
  - full: Enables App Groups + ShareExtension + FileProvider + Widgets (Live Activities) for TestFlight / TrollStore.
"""
import argparse
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile


def run(command, cwd=None, env=None, log_file=None):
    print(f"+ {' '.join(command)}", flush=True)
    if log_file is None:
        subprocess.run(command, cwd=cwd, env=env, check=True)
        return
    with log_file.open('w', encoding='utf-8') as log:
        proc = subprocess.Popen(command, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        for line in proc.stdout:
            print(line, end='')
            log.write(line)
        if proc.wait() != 0:
            raise SystemExit(f"Command failed (exit {proc.returncode}). See {log_file}")


def main():
    parser = argparse.ArgumentParser(description='Build native iOS unsigned IPA')
    parser.add_argument('--profile', choices=['sideload', 'full'], default='sideload')
    args = parser.parse_args()

    if platform.system() != 'Darwin':
        raise SystemExit('iOS native compilation requires macOS + Xcode. Push to GitHub to run ios-native.yml.')

    root = Path(__file__).resolve().parent.parent
    ios_dir = root / 'ios'
    spec_file = ios_dir / ('project-full.yml' if args.profile == 'full' else 'project.yml')
    output = root / 'release-dist' / 'ios-native'
    output.mkdir(parents=True, exist_ok=True)

    # 1. Generate Xcode project via XcodeGen
    run(['xcodegen', 'generate', '--spec', str(spec_file), '--project', str(ios_dir)], cwd=ios_dir)

    # 2. Compile Release iphoneos binary without signing
    project_path = ios_dir / 'WanyueCloud.xcodeproj'
    with tempfile.TemporaryDirectory(prefix='cloudlane-native-ios-') as tmp:
        derived = Path(tmp) / 'DerivedData'
        build_cmd = [
            'xcodebuild',
            '-project', str(project_path),
            '-scheme', 'WanyueCloud',
            '-configuration', 'Release',
            '-sdk', 'iphoneos',
            '-destination', 'generic/platform=iOS',
            '-derivedDataPath', str(derived),
            'CODE_SIGNING_ALLOWED=NO',
            'CODE_SIGNING_REQUIRED=NO',
            'CODE_SIGN_IDENTITY=',
            f"CURRENT_PROJECT_VERSION={os.environ.get('GITHUB_RUN_NUMBER', '1')}",
            'build',
        ]
        run(build_cmd, log_file=output / 'xcodebuild.log')

        app_bundle = derived / 'Build/Products/Release-iphoneos/WanyueCloud.app'
        if not (app_bundle / 'WanyueCloud').is_file():
            raise SystemExit('WanyueCloud.app executable was not produced.')

        payload = Path(tmp) / 'Payload'
        payload.mkdir()
        shutil.copytree(app_bundle, payload / 'WanyueCloud.app', symlinks=True)
        ipa_name = f"Wanyue-Native-{args.profile}-unsigned.ipa"
        ipa_path = output / ipa_name
        run(['ditto', '-c', '-k', '--keepParent', str(payload), str(ipa_path)])
        print(f"Created {ipa_path}", flush=True)


if __name__ == '__main__':
    main()
