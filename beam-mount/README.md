# 非空挂 BeamMount

把安卓手机挂成访达里的一块盘，双向拖拽互传文件——**手机端不用装任何 App**。

**为什么最该装的是三星用户**：vivo / OPPO / 小米都有官方的 Mac 互联方案，而三星的 DeX for Mac 已于 2022 年 1 月终止支持（Samsung Flow 从未支持 Mac，Quick Share 也没有 macOS 客户端）——Galaxy 用户在 macOS 上一直处于官方方案真空，非空挂补上这块。华为、小米等其他安卓机型同样适用。

名字由来：「非空挂」读音即「飞空挂」——飞（Beam 飞射）+ 空（隔空无线）+ 挂（Mount 挂载成卷）；「非空」也是程序员的老朋友（判空、NOT NULL），同时明说这盘不空。

灵感来自一篇 D 版帖子（4Day4Year · Discovery 版，《手搓App第二弹：电脑和安卓手机无线互传文件》）：作者用 adb 无线调试连手机、再用 WinFSP 挂成盘符。原作品是 Windows 侧的实现，依赖 Windows 组件，本项目是 macOS 上的重新实现：adb（Google 官方）＋ adbmount（Go 单文件）＋ FUSE-T（用户态文件系统，不需内核扩展、不需重启）。

## 下载安装

1. 打开 [Latest Release](https://github.com/nannanpa/macos-apps/releases/latest)，下载 `BeamMount-1.3.0-arm64.dmg`（**已内含 FUSE-T 安装包**，不用再上网找依赖）
2. 打开 DMG，把 **BeamMount** 拖入 Applications 文件夹
3. 首次打开：安装包未做公证（无签名），若系统提示"无法验证开发者"或"已损坏"，请 **右键点击应用 → 打开 → 打开**；若仍被拦，终端执行 `xattr -cr /Applications/BeamMount.app` 后重试
4. **首次运行**会弹窗提示安装 FUSE-T（访达挂载必需，20 多 MB）：点「安装 FUSE-T」→ 系统安装器一路「继续」「安装」→ 提示输入 **Mac 开机密码**（不是 Apple ID；输密码时屏幕不显示字符是正常的）→ 装完**不用重启**，再双击一次 BeamMount。
   - 若安装器打不开：访达 → 应用程序 → 右键 BeamMount → 显示包内容 → `Contents/Resources/FUSE-T-Installer.pkg`，双击它。
   - 想在终端装也行：`sudo installer -pkg /Applications/BeamMount.app/Contents/Resources/FUSE-T-Installer.pkg -target /`（`sudo` 就是向系统申请管理员权限，回车后输开机密码、屏幕上不显示字符属正常）。
   - FUSE-T 依其许可随附；许可证原文在 app 包内 `Contents/Resources/FUSE-T-License.txt`。

## 快速上手

**第 1 次 · 手机开调试**（三星 S24 Ultra 为例）
- 设置 → 关于手机 → 连点「版本号」7 次，解锁开发者选项
- 开发者选项 → 打开 **USB 调试** 和 **无线调试**
- 手机与 Mac 连同一个 Wi-Fi（不能是开了客户端隔离的访客网），手机保持亮屏

**第 1 次 · 配对**
- 打开 BeamMount.app，在弹窗引导下输入配对地址和配对码；或终端执行 `beammount pair`
- 手机进「无线调试 → 使用配对码配对设备」，屏幕上有 IP:端口 和 6 位配对码
- 注意：**配对端口 ≠ 连接端口**。配对成功后，回到「无线调试」主页面，看「IP 地址和端口」那一栏

**每次连接**
- 双击**非空挂**（BeamMount.app）：菜单栏出现一束斜光+圆盘的小图标，点它 → 状态行显示实时状态 → 点「挂载」即连手机挂载进访达；挂载后菜单变「推出」，一键安全移除
- 若手机无线调试端口每次开关会变，需先在终端跑一次 `beammount connect 手机IP:新端口`，之后点「挂载」会记住地址
- 菜单里还有「在访达中显示」「查看运行日志」；app 常驻菜单栏（不占 Dock），想退出点菜单最底部的「退出」

**传文件**
- 图形方式：访达侧边栏出现手机卷（默认名是型号如 `SM-S9280`），像 U 盘一样拖放、复制、删除
- 命令行方式：`beammount pull /sdcard/DCIM/Camera ~/Pictures/照片`、`beammount push ~/Desktop/文件.pdf /sdcard/Download/`

## 命令行（app 内已内置，终端可直接用）

```
beammount pair                      首次配对
beammount connect [IP:端口]         连接手机（不带参数用上次地址）
beammount status                    查看连接状态
beammount ls [手机路径]             列出手机目录
beammount pull <手机路径> [本地]    手机 → Mac
beammount push <本地> <手机路径>    Mac → 手机
beammount gui [--ro]                一键挂载到访达（--ro 只读）
beammount volname [名字|--auto]     查看/设置卷名；不设则自动读型号
beammount disconnect                断开并卸载
```

终端版已链接到 `~/.local/bin/beammount`。dmg 内 app 自带 adb/adbmount，不依赖系统 PATH。

## 卷名

默认自动读取手机型号（`adb shell getprop ro.product.model`，如 `SM-S9280`）——安卓系统不存"S24 Ultra"这类市场名，只存型号代码。想换成好记的名字：

```
beammount volname "S24 Ultra"   # 记住，以后挂载都用这个
beammount volname --auto        # 恢复自动读型号
```

## 断开自动推出（v1.1.1 起）

手机走远、息屏断连或 Wi-Fi 切换后，挂载点若无人收尾会"挂死"——访达枚举到它就整个窗口转圈。v1.1.1 起 app **内建守护**自动处理：

- 挂载成功后自动拉起守护进程，每 **60 秒**巡检一次
- 探测挂载点是否响应（超时 **8 秒**）、手机是否在线；**连续 2 次**异常才动手——单次异常不动，防 Wi-Fi 抖动误断正在进行的传输
- 触发后按 `adbmount down` → 等 2 秒 → `umount -f` 顺序推出，推出后访达立即恢复
- 手动 `disconnect` 时守护随挂载一起收掉，不留孤儿进程

日志在 `~/Library/Application Support/BeamMount/watchdog.log`（守护启动/异常判定/推出结果三类记录）。理论最迟 2–4 分钟自动推出，这是有意保守的代价。

## v1.3.0 变更

- **状态面板大改版**：左键呼出自绘面板（去掉系统弹层自带的三角凸起，面板贴菜单栏留窄缝、与图标左对齐），一屏显示挂载状态/挂载路径/设备型号/连接方式/守护心跳/最近事件，底部挂载·访达·日志三按钮；原右键菜单整体并入面板底部设置区（开机自启开关、配对手机…、项目主页、退出），交互对齐「系统数据」类状态栏工具，右键不再弹菜单。
- **配对向导**：手机端配对信息被清空后无需终端手敲——面板点「配对手机…」，先填配对页的地址+6 位码，成功后引导补连接端口，两步自动完成配对与挂载。
- **开机自启**：SMAppService 登录项注册，面板里开关即可。
- **守护常驻化**：自愈 3 轮未果不再退出，转入待命模式降频轮询，设备上线即自动重挂、新守护接管。
- **自愈 mDNS 窗口 3 秒→20 秒**：适配仅能经 mDNS 发现的机型（部分 One UI 设备拒绝 IP 直连，mDNS 自动发现是唯一重连路径）。
- **挂载/推出失败弹窗报错**：不再静默失败，脚本输出原文可见。
- **修复连接方式误标**：mDNS 形态的无线连接不再误显示为 USB。
- 菜单栏图标画布 18→22，修复顶部信号弧被裁。

## v1.2.2 变更

- **假离线自愈**：巡检遇"手机离线"不再直接判死——先自动重启 adb server 再重测。adb 长期运行后 mDNS 设备发现会卡死（Mac 休眠唤醒、网络切换后易触发），此前只能手动 `adb kill-server`，现在守护 60 秒内自己恢复，挂载不受影响。
- **自动重挂**：手机真离线（关机、出门）导致挂载被推出后，守护每 60 秒重试重新挂载、至多 3 轮，手机回来即自动恢复访达挂载；连续 3 轮不成才退出并留日志。
- **连接判定加 3 秒 mDNS 窗口**：一键挂载时给 adb 的无线设备发现留出就绪时间，不再误报"手机未连接"。

## v1.2.1 变更

- **关于页改系统原生面板**（与行程助手同款版式）：app 图标、版本、版权与官方页面（指向本项目子目录）自动呈现，标语走 Credits；菜单项简化为「关于 BeamMount」。
- **修复菜单状态行**：挂载卷名解析切片错误导致显示 `use-t:/S24 Ultra`，现在正确显示「● S24 Ultra 已挂载」。
- **菜单栏图标重绘**：与 app 图标同款的手机+信号波造型（template，自动适配明暗菜单栏）。

## v1.2.0 变更

- **菜单栏形态**：app 从"双击跑一次"改为菜单栏常驻（状态栏图标一束斜光+圆盘；英文显示名 BeamMount，中文名**非空挂**）。挂载/推出/日志查看都在菜单里一键完成。
- **修复多设备误判**：手机开着无线调试时，macOS 会经 mDNS 自动注册第二个 adb 设备，旧版会误报"手机未连接"、挂载进程也会报 "more than one device"。现在用 ANDROID_SERIAL 锁定直连设备，双设备下稳定挂载。
- 中文名由「光挂」改判为「**非空挂**」（fēikōngguà＝飞空挂的谐音；「非空」兼是程序员判空术语的双关）。

## 系统要求

- Apple Silicon（arm64）Mac，macOS 12+
- 安卓 11+（无线调试功能），已实测三星 S24 Ultra（One UI）
- FUSE-T 已随 dmg 附带，首次运行按弹窗安装即可；手机端零 App

## 已知限制

- 安装包无签名、未公证：首次打开需按上面第 3 步操作。要双击即开不弹警告，需 Apple Developer ID 签名并公证（年费）
- 访达挂载依赖 FUSE-T：app 检测到未装会弹窗提示，装上后不用重启、重开 app 即可
- 安卓不存市场名，卷名默认只能是型号代码；可用 `volname` 自定义
- Wi-Fi 下大批量传文件速度受无线环境影响；对速度敏感可用 `adb tcpip` 走 5 GHz Wi-Fi

## 作者与许可

MA Bin (nannanpa) · [MIT License](../LICENSE)
