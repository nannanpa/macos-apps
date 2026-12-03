#!/usr/bin/env python3
"""非空挂 BeamMount v1.3.0 发布脚本（幂等，复用 v1.2.2 模式）"""
import subprocess, json, urllib.request, sys

API = 'https://api.github.com/repos/nannanpa/macos-apps'
TAG = 'v1.3.0-beammount'
ASSET = 'BeamMount-1.3.0-arm64.dmg'
DMG = '/Users/mabin/WorkBuddy/macos-apps/beam-mount/发布/' + ASSET
NOTES = '/Users/mabin/WorkBuddy/macos-apps/beam-mount/发布说明-v1.3.0.md'

p = subprocess.run(['git', 'credential', 'fill'],
                   input='protocol=https\nhost=github.com\n\n',
                   capture_output=True, text=True)
cred = {}
for line in p.stdout.splitlines():
    if '=' in line:
        k, v = line.split('=', 1)
        cred[k] = v
tok = cred.get('password', '')
if not tok:
    print('无 token，退出')
    sys.exit(1)

def call(method, url, data=None, raw_body=None, ctype=None):
    body = raw_body if raw_body is not None else (json.dumps(data).encode() if data else None)
    h = {'Authorization': f'Bearer {tok}', 'Accept': 'application/vnd.github+json',
         'User-Agent': 'beammount-release', 'X-GitHub-Api-Version': '2022-11-28'}
    if ctype:
        h['Content-Type'] = ctype
    req = urllib.request.Request(url, data=body, method=method, headers=h)
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()

def jload(b):
    return json.loads(b.decode('utf-8', errors='replace'), strict=False)

try:
    rel = jload(call('GET', f'{API}/releases/tags/{TAG}'))
    print('Release 已存在，复用 id=', rel['id'])
except Exception:
    print('Release 不存在，新建')
    body = {'tag_name': TAG,
            'name': 'BeamMount · 非空挂 v1.3.0',
            'body': open(NOTES, encoding='utf-8').read(),
            'draft': False, 'prerelease': False}
    rel = jload(call('POST', f'{API}/releases', body))
    print('已建 Release id=', rel['id'], 'tag=', rel['tag_name'])

rid = rel['id']
assets = jload(call('GET', f'{API}/releases/{rid}/assets'))
if any(a['name'] == ASSET for a in assets):
    print('资产已存在，跳过上传：', ASSET)
else:
    raw = open(DMG, 'rb').read()
    a = jload(call('POST', f'https://uploads.github.com/repos/nannanpa/macos-apps/releases/{rid}/assets?name={ASSET}',
                   raw_body=raw, ctype='application/octet-stream'))
    print('已上传资产：', a['name'], a['size'], 'bytes')

rel2 = jload(call('GET', f'{API}/releases/{rid}'))
print('完成：', rel2['html_url'])
