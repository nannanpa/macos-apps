#!/usr/bin/env python3
"""BeamMount · 非空挂 v1.2.1 发布脚本（幂等，遵循分册三坑 + GH007）"""
import subprocess, json, urllib.request, os, sys

API = 'https://api.github.com/repos/nannanpa/macos-apps'
TAG = 'v1.2.1-beammount'
ASSET = 'BeamMount-1.2.1-arm64.dmg'
DMG = '/Users/mabin/WorkBuddy/macos-apps/beam-mount/发布/' + ASSET
NOTES = '/Users/mabin/WorkBuddy/macos-apps/beam-mount/发布说明-v1.2.1.md'

# token: 从 git credential 取（不落盘、不打印）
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
    # 坑①：release 回显含裸控制字符，必须 strict=False
    return json.loads(b.decode('utf-8', errors='replace'), strict=False)

# 坑②：先查后建
try:
    rel = jload(call('GET', f'{API}/releases/tags/{TAG}'))
    print('Release 已存在，复用 id=', rel['id'])
except Exception as e:
    print('Release 不存在，新建（', type(e).__name__, '）')
    body = {'tag_name': TAG, 'name': 'BeamMount · 非空挂 v1.2.1',
            'body': open(NOTES, encoding='utf-8').read(),
            'draft': False, 'prerelease': False}
    rel = jload(call('POST', f'{API}/releases', body))
    print('已建 Release id=', rel['id'], 'tag=', rel['tag_name'])

# 坑②：附件先查后传
assets = jload(call('GET', f'{API}/releases/{rel["id"]}/assets'))
if any(a['name'] == ASSET for a in assets):
    print('附件已存在，跳过')
else:
    data = open(DMG, 'rb').read()
    url = f'https://uploads.github.com/repos/nannanpa/macos-apps/releases/{rel["id"]}/assets?name={ASSET}'
    a = jload(call('POST', url, raw_body=data, ctype='application/octet-stream'))
    print('附件已上传:', a['name'], a['size'], 'bytes')

# 回读核验
check = jload(call('GET', f'{API}/releases/tags/{TAG}'))
print('回读：tag=', check['tag_name'], '| 正文长度=', len(check.get('body') or ''))
for a in check['assets']:
    print('  asset:', a['name'], a['size'], 'bytes')
print('URL:', check['html_url'])
