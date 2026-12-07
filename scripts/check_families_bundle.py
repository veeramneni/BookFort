"""Inspect every module of the exact BookFort AAB using Google's bundletool."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import xml.etree.ElementTree as ET
import zipfile

bundle = Path(sys.argv[1])
jar = Path(os.environ.get('BUNDLETOOL_JAR', '~/.local/share/bookfort/bundletool-all.jar')).expanduser()
android = '{http://schemas.android.com/apk/res/android}'
allowed = {'android.permission.INTERNET', 'android.permission.RECORD_AUDIO',
           'android.permission.ACCESS_NETWORK_STATE', 'com.android.vending.BILLING',
           'app.bookfort.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'}
with zipfile.ZipFile(bundle) as archive:
    modules = [p.split('/')[0] for p in archive.namelist()
               if p.endswith('/manifest/AndroidManifest.xml')]
if 'base' not in modules:
    sys.exit('Missing base manifest')
print('SHA256', hashlib.sha256(bundle.read_bytes()).hexdigest())
for module in modules:
    root = ET.fromstring(subprocess.check_output([
        'java', '-jar', str(jar), 'dump', 'manifest',
        f'--bundle={bundle}', f'--module={module}']))
    if root.get('package') != 'app.bookfort':
        sys.exit('Unexpected Android package')
    permissions = {p.attrib[android+'name'] for p in root
                   if p.tag.startswith('uses-permission')}
    print(module, root.get(android+'versionName'), root.get(android+'versionCode'), sorted(permissions))
    if permissions - allowed:
        sys.exit('Review additional permissions before release')
    app = root.find('application')
    if app is not None and any(app.get(android+k, 'false') != 'false'
                               for k in ('debuggable', 'usesCleartextTraffic')):
        sys.exit('Review debugging or cleartext traffic')
