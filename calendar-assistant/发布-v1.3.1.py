#!/usr/bin/env python3
"""行程助手 CalendarAssistant v1.3.1 发布脚本（幂等，复用非空挂 v1.2.1 模式：坑①strict=False + 坑②先查后建 + GH007 noreply tag）"""
import subprocess, json, urllib.request, sys

API = 'https://api.github.com/repos/nannanpa/macos-apps'
TAG = 'v1.3.1-calendarassistant'
COMMIT = 'b911923'
ASSET = 'CalendarAssistant-1.3.1-arm64.dmg'
DMG = '/Users/mabin/WorkBuddy/macos-apps/calendar-assistant/' + ASSET
NOTES = '/Users/mabin/WorkBuddy/macos-apps/calendar-assistant/发布说明-v1.3.1.md'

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
         'User-Agent': 'calendar-assistant-release', 'X-GitHub-Api-Version': '2022-11-28'}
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
    # 注意：tag 已通过 git push 预先推至远端，此处不能再带 target_commitish（会 422 invalid）
    body = {'tag_name': TAG,
            'name': '行程助手 CalendarAssistant v1.3.1',
            'body': open(NOTES, encoding='utf-8').read(),
            'draft': False, 'prerelease': False}
    rel = jload(call('POST', f'{API}/releases', body))
    print('已建 Release id=', rel['id'], 'tag=', rel['tag_name'])

rid = rel['id']

# 资产：先查后传（同 tag 重跑不重复上传）
assets = jload(call('GET', f'{API}/releases/{rid}/assets'))
if any(a['name'] == ASSET for a in assets):
    print('资产已存在，跳过上传：', ASSET)
else:
    raw = open(DMG, 'rb').read()
    up = call('POST', f'https://uploads.github.com/repos/nannanpa/macos-apps/releases/{rid}/assets?name={ASSET}',
              raw_body=raw, ctype='application/octet-stream')
    a = jload(up)
    print('已上传资产：', a['name'], a['size'], 'bytes')

rel2 = jload(call('GET', f'{API}/releases/{rid}'))
print('完成：', rel2['html_url'])
