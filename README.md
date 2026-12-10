# macos-apps

MA Bin 的 macOS 小工具集合。每个应用一个子目录，安装包（DMG）发布在各自的 GitHub Releases。

## 这些 app 是怎么来的

三个都不是"想做个工具"的结果，是三个具体的堵点，堵到不愿意再忍。

**行程助手**：手机上收到一条微信，通知明天下午两点去哪栋楼开会。要么当场把它拆成日期、时间、地点、事由，在手机日历里一项一项填；要么关掉，等快到时间了才想起来。两种都不舒服。现在把那段话原样贴进来，一条命令写进 iCloud 日历，手机上自动就有。结束时间多半是估的，人到会场再改。

**非空挂**：Galaxy 手机配 Mac，三星自己的 DeX for Mac 在 2022 年停服，官方不再管。传个文件回来，要么翻数据线，要么经第三方网盘绕一圈。这个 app 把手机存储挂成访达里的一个卷，手机端不装任何东西，双击就连上。

**网盘轻应用**：不买会员也得能下载自己的文件。网页版体积大、广告多，还得一直开着那个页面。这里做的是一个轻外壳：官方网页登录，然后在窗口里浏览云盘、多选排队下载、上传、转存。不做限速绕过，也不碰会员。

## 关于写法

代码主要是 AI 协作产出的，这点不藏。我负责的部分是问题从哪来、方案怎么定、每一版验收什么——比如"提醒要提前 15 分钟，5 分钟太短"，或者"标题里别把'请您参加'和主持人一起吞进去"。这类判断只能由天天用它的人给，模型给不出来。

验收也只看一件事：我自己是不是日常在用。装上去好看、但三天后不再打开的，就算没做对。

## 应用列表

| 应用 | 简介 | 下载 |
|---|---|---|
| [行程助手 CalendarAssistant](calendar-assistant/) | 一段中文会议通知原样贴进去，解析出时间、地点、标题，写入 macOS 日历（iCloud 同步到手机）。支持"明天上午10点""4月7日18:30到8日18:30"这类口语；主持人从标题里剥出写进备注；可命令行调用，默认提前 15 分钟提醒。 | [Latest Release](https://github.com/nannanpa/macos-apps/releases/tag/v1.3.1-calendarassistant) |
| [非空挂 BeamMount](beam-mount/) | macOS ↔ 安卓手机无线互传，并把手机存储挂成访达里的卷——手机端零 App。三星 DeX for Mac 2022 年停服后 Galaxy 用户在 macOS 上无官方方案，此为补位之作。双击即连，默认用手机型号作卷名，可自定义。FUSE-T 安装包已随 dmg 附带，首次运行弹窗引导安装。 | [Latest Release](https://github.com/nannanpa/macos-apps/releases/tag/v1.3.0-beammount) |
| [网盘轻应用 NetdiskLite](netdisk-lite/) | 百度网盘的非官方轻量外壳：官方网页登录后浏览云盘、多选排队下载、上传、转存。不买会员，不含限速绕过与会员破解。 | [Latest Release](https://github.com/nannanpa/macos-apps/releases/tag/v1.6.3-netdisk) |

## 系统要求

- Apple Silicon（arm64）Mac
- macOS 12 Monterey 及以上

## 安装方式

从对应应用的 Release 页下载 DMG，打开后把应用拖入 Applications 文件夹即可。

## 许可

各应用源码以 [MIT License](LICENSE) 发布。
