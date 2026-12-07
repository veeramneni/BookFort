#!/usr/bin/env bash
# Test the exact AAB on a dedicated, clean emulator.
set -euo pipefail
serial=${1:?Usage: smoke_android.sh emulator-SERIAL path/to/app.aab}
bundle=${2:?Missing Android App Bundle}
[[ "$serial" == emulator-* && "$bundle" == *.aab && -f "$bundle" ]] || exit 2
export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
export PATH="$PATH:$ANDROID_HOME/platform-tools"
jar=${BUNDLETOOL_JAR:-"$HOME/.local/share/bookfort/bundletool-all.jar"}
if [[ -f "$jar" ]]; then
  tool=(java -jar "$jar")
elif command -v bundletool >/dev/null; then
  tool=(bundletool)
else
  echo 'Install bundletool or set BUNDLETOOL_JAR to its standalone JAR.' >&2
  exit 1
fi
adb=(adb -s "$serial")
installed=$("${adb[@]}" shell pm list packages app.bookfort)
if [[ "$installed" == *package:app.bookfort* ]]; then
  echo 'Use a clean emulator. BookFort is already installed.' >&2
  exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp "$bundle" "$tmp/release.aab"
"${tool[@]}" build-apks --bundle="$tmp/release.aab" --output="$tmp/test.apks" \
  --connected-device --device-id="$serial"
"${tool[@]}" install-apks --apks="$tmp/test.apks" --device-id="$serial"
"${adb[@]}" shell am start -W -n app.bookfort/.MainActivity

python3 - "$serial" <<'PY'
import re, subprocess, sys, time
import xml.etree.ElementTree as ET

def shell(*args):
    return subprocess.check_output(
        ['adb', '-s', sys.argv[1], 'shell', *args], timeout=15, text=True)

def wait_for(label):
    end = time.monotonic() + 35
    while time.monotonic() < end:
        time.sleep(1)
        path = '/sdcard/bookfort-smoke.xml'
        shell('rm', '-f', path)
        if 'dumped to:' not in shell('uiautomator', 'dump', path):
            continue
        xml = shell('cat', path)
        shell('rm', '-f', path)
        root = ET.fromstring(xml)
        for node in root.iter('node'):
            if node.get('package') != 'app.bookfort':
                continue
            text = node.get('content-desc') or node.get('text', '')
            if 'BookFort needs Supabase' in text:
                sys.exit('Missing configuration screen detected')
            if label == text.strip() and node.get('enabled') == 'true':
                return node
    sys.exit('BookFort did not display ' + label)

button = wait_for('Get Started')
x1, y1, x2, y2 = map(int, re.findall(r'-?\d+', button.attrib['bounds']))
shell('input', 'tap', str((x1+x2)//2), str((y1+y2)//2))
wait_for('Meet your storyteller')
PY
cd "$(dirname "$0")/.."
mkdir -p build/verified
mv "$tmp/release.aab" build/verified/bookfort.aab
echo 'Welcome and onboarding passed: build/verified/bookfort.aab'
