<img src="https://raw.githubusercontent.com/leeloveloli/TailClear/main/Resources/AppIcon-1024.png" width="92" alt="TailClear">

# TailClear 清尾

AI 工具跑完了，测试服务和后台脚本还占着端口？用清尾启动临时任务，结束时它会核对进程归属，回收仍在运行的子进程。同一个目录下可以同时跑多份任务。

**macOS 14 及以上 · Apple 芯片 · 中文界面 · MIT 开源**　[下载预览版](https://github.com/leeloveloli/TailClear/releases) · [English](#english)

## 先试一个例子

从发布页下载以 `macos-arm64.zip` 结尾的文件，解压后在 TailClear 文件夹运行 `Install.command`。预览版使用本地临时签名，未经 Apple 公证，macOS 可能拦截。遇到拦截时，可按下方步骤从源码构建。使用安装包无需 Python、Homebrew 或模型密钥。

安装器把清尾放到 `~/Applications/TailClear.app`，并在 `~/.local/bin` 添加 `ai-task` 和 `agentreap-native`。如系统提示，请允许清尾在后台运行。在终端试试这组命令。

```sh
~/.local/bin/ai-task run --timeout 5 --label demo -- /bin/sleep 30
~/.local/bin/ai-task status
~/.local/bin/ai-task doctor
```

第一条命令让一个原本要等 30 秒的任务在 5 秒后超时。第二条能看到它的任务编号和退出码 124。第三条能查看后台服务和任务记录是否正常。关闭应用窗口后，后台防护会继续运行。

## 用在自己的项目里

如果 `~/.local/bin` 已在命令搜索路径里，就可以直接使用 `ai-task`。下面的命令分别运行测试、启动交互式工具、查看当前负载。前两条需要本机已有相应工具。

```sh
ai-task run --timeout 900 --label tests -- python3 -m unittest
ai-task run --tool codex -- codex
ai-task checkup --fast
```

- 临时任务必须指定时限。正常结束时保留命令的退出码，超时返回 124。命令成功但回收未确认时返回 75，请查看任务状态。
- 交互式工具可省略时限。需要持续运行的服务，可在任务到期前用 `ai-task retain TASK-ID "保留开发服务"` 取消时限。把 `TASK-ID` 换成 `ai-task status` 里的编号。确认不再需要后，运行 `ai-task stop TASK-ID`。
- 在应用中可以查看进程、项目、端口和负载。新安装默认关闭对未登记程序的自动关闭规则，升级保留原有设置。开启自定义自动关闭时，请填完整的可执行文件名或路径，避免用多个项目共用的解释器名称。

## 哪些进程能被回收

清尾在命令执行前登记任务，普通子进程会继承任务标记。收尾时会重新核对启动身份，并连续检查有无新子进程。已有的图形应用代为启动的程序、主动丢弃标记的子进程和远端任务可能无法归属。看到某个客户端的负载，不代表能判断它的每次会话何时结束。任务标记也不能隔离同一用户下的恶意程序。

任务状态、工作目录、规则和历史存放在 `~/Library/Application Support/AgentReap`。请避免在任务名称和保留原因里写入密钥。基础监测在本机完成。AI 诊断默认只复制摘要，确认调用外部工具后，该工具会沿用你的账号和配置，可能访问已授权的资源并将摘要发送给模型服务。开启 `--mcp` 后，连接的客户端能查询本机项目和会话信息。

## 更新与卸载

更新和卸载前，请从菜单栏退出清尾，关闭窗口会保留菜单栏进程。运行新版本的 `Install.command` 即可更新。卸载时运行同一安装包中的 `Uninstall.command`。有任务在运行或记录无法读取时，操作会暂停。先查看 `ai-task doctor`，等任务结束或处理损坏的记录。

安装器会备份旧应用和同名命令。卸载会恢复安装前的命令，保留用户后来替换的命令、任务记录和备份。旧版 AgentReap 与清尾使用同一份本机数据，请勿并排安装。

## 从源码构建与验证

在 Apple 芯片的 Mac 上准备 Swift 6 工具链和 Python 3。在项目根目录运行以下命令。构建结果在 `dist/TailClear`，压缩包和校验文件在 `dist`。

```sh
swift build -c debug -j 4
scripts/package.sh
python3 -B -m unittest discover -s Tests -v
```

测试会在临时目录里启动真实子进程，验证超时、异常退出、并行任务、保留服务和安装升级。安装测试会跳过系统后台服务注册。开发者签名与公证另需 Developer ID 和钥匙串中的公证配置，见 `scripts/release.sh`。

## English

TailClear is a native Swift and C utility for Apple Silicon Macs running macOS 14 or later. Wrap a temporary command with `ai-task run --timeout 60 -- COMMAND` to track it and clean up identifiable descendants when it exits or times out. The app has a Chinese interface. It can also inspect local projects, ports and resource use.

Download the [preview](https://github.com/leeloveloli/TailClear/releases) and run `Install.command` from the extracted directory. The preview is ad hoc signed and has no Apple notarization. To build locally with Swift 6, run `scripts/package.sh` and open `dist/TailClear`. Run `~/.local/bin/ai-task --help` for usage. Quit TailClear from the menu bar before upgrading or uninstalling. Use `Uninstall.command` to remove the app and restore previous launchers. Local records and backups remain under `~/Library/Application Support/AgentReap`.

Automatic rules for unmanaged processes are off on a fresh install. Processes that drop inherited markers or start through another application may escape tracking. Check the summary before sharing it with an external AI tool.

[MIT License](LICENSE) · [原作者与第三方声明 / Credits](THIRD_PARTY.md) · [Upstream license](LICENSE-UPSTREAM)
