#!/usr/bin/env python3
"""非空挂 BeamMount 通用发布脚本（参数化，替代逐版脚本）

用法：
    python3 release.py <版本号>            # 例：python3 release.py 1.3.1

前置条件（按序人工完成）：
    1. 改码、编译部署验收完毕
    2. bash 打包.sh                        # dmg 产物：发布/BeamMount-<版本>-arm64.dmg
    3. 写好 发布说明-v<版本>.md             # Release 正文
    4. README（子目录）下载链接与变更段已更新并提交
    5. git push origin main                # Release 的 tag 会指向远端 main HEAD
    6. 发布成功后脚本会自动改仓库首页表格的 tag 链接（输出提示后记得 commit+push）

幂等：Release/资产已存在则跳过，可安全重跑。
"""
import subprocess, json, urllib.request, sys

if len(sys.argv) < 2:
    print(__doc__)
    sys.exit(1)
V = sys.argv[1].lstrip('vV')

API = 'https://api.github.com/repos/nannanpa/macos-apps'
TAG = f'v{V}-beammount'
ASSET = f'BeamMount-{V}-arm64.dmg'
DMG = f'/Users/mabin/WorkBuddy/macos-apps/beam-mount/发布/{ASSET}'
NOTES = f'/Users/mabin/WorkBuddy/macos-apps/beam-mount/发布说明-v{V}.md'

import os
if not os.path.isfile(DMG):
    print(f'dmg 不存在：{DMG}（先跑 bash 打包.sh）'); sys.exit(1)
if not os.path.isfile(NOTES):
    print(f'发版说明不存在：{NOTES}'); sys.exit(1)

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
    print('无 token，退出'); sys.exit(1)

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
            'name': f'BeamMount · 非空挂 v{V}',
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

# —— 收尾：自动更新仓库首页表格的 tag 链接（根治“首页还指向旧版本”）——
import re
ROOT_README = '/Users/mabin/WorkBuddy/macos-apps/README.md'
txt = open(ROOT_README, encoding='utf-8').read()
new_txt, n = re.subn(r'releases/tag/v[\d.]+-beammount', f'releases/tag/{TAG}', txt)
if n:
    open(ROOT_README, 'w', encoding='utf-8').write(new_txt)
    print(f'首页表格链接已更新 {n} 处 → {TAG}（记得 commit + push）')
else:
    print('警告：首页 README 未找到 beammount tag 链接，请手工核对')

print('完成：', rel2['html_url'])
