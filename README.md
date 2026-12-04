# macos-apps

MA Bin 的 macOS 小工具集合。每个应用一个子目录，安装包（DMG）发布在各自的 GitHub Releases。

## 应用列表

| 应用 | 简介 | 下载 |
|---|---|---|
| [行程助手 CalendarAssistant](calendar-assistant/) | 粘贴一段会议通知，自动解析时间/地点/标题，确认后写入 macOS 日历。支持中文模糊时间（"明天上午10点""4月7日18:30到8日18:30"）、会议名提炼、备注精简、基于位置的发车提醒。 | [Latest Release](https://github.com/nannanpa/macos-apps/releases/tag/v1.3.0-calendarassistant) |
| [非空挂 BeamMount](beam-mount/) | macOS ↔ 安卓手机无线互传，并把手机存储挂成访达里的卷——手机端零 App。三星 DeX for Mac 2022 年停服后 Galaxy 用户在 macOS 上无官方方案，此为补位之作。双击即连，默认用手机型号作卷名，可自定义。FUSE-T 安装包已随 dmg 附带，首次运行弹窗引导安装。 | [Latest Release](https://github.com/nannanpa/macos-apps/releases/tag/v1.3.0-beammount) |
| [网盘轻应用 NetdiskLite](netdisk-lite/) | 百度网盘的非官方轻量外壳：官方网页登录后浏览云盘、多选排队下载、上传、转存。不买会员，不含限速绕过与会员破解。 | [Latest Release](https://github.com/nannanpa/macos-apps/releases/tag/v1.6.3-netdisk) |

## 系统要求

- Apple Silicon（arm64）Mac
- macOS 12 Monterey 及以上

## 安装方式

从对应应用的 Release 页下载 DMG，打开后把应用拖入 Applications 文件夹即可。

## 许可

各应用源码以 [MIT License](LICENSE) 发布。
