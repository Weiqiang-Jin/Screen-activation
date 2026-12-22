# 屏幕常亮

macOS 菜单栏小工具。解锁且位于当前桌面时保持显示器和系统唤醒；锁屏、切换用户、手动休眠或暂停后释放保亮请求。解锁后自动恢复，手动暂停会保留到下次启动。

完整实现说明、跨机器安装步骤和实验记录模板见 [屏幕常亮工具_实现原理与复现实验.md](屏幕常亮工具_实现原理与复现实验.md)。

## 日常使用

- 菜单栏太阳图标表示正在保持常亮。
- 下班使用苹果菜单的“锁定屏幕”，或按 Control + Command + Q。
- 锁屏后停止保亮，系统按原有电源设置决定何时熄屏。
- 解锁后自动恢复常亮。
- 点击菜单栏图标可暂停、恢复、切换登录启动或退出。
- 退出只停止本次运行；如需以后也不启动，先取消“登录时自动启动”。

程序使用 IOKit 电源断言，不需要管理员密码或辅助功能权限。不改写系统电源设置、锁屏设置或公司配置描述文件。强制安全锁屏策略可能优先于保亮请求；程序不会重置空闲时间。手动休眠仍可生效。

## 构建与安装

```bash
bash build.sh
```

生成 `build/屏幕常亮.app`，安装目标是 `~/Applications/屏幕常亮.app`。在目标不存在时安装：

```bash
ditto 'build/屏幕常亮.app' "$HOME/Applications/屏幕常亮.app"
"$HOME/Applications/屏幕常亮.app/Contents/MacOS/ScreenAwake" --enable-login
```

`--enable-login` 写入 `~/Library/LaunchAgents/com.shijingshu.screen-awake.plist`，并由 launchd 启动当前会话。不要对已加载的服务重复执行该命令。没有设置 KeepAlive，因此菜单退出后不会被立即重新拉起。

## 检查与控制

```bash
"$HOME/Applications/屏幕常亮.app/Contents/MacOS/ScreenAwake" --self-test
"$HOME/Applications/屏幕常亮.app/Contents/MacOS/ScreenAwake" --status
"$HOME/Applications/屏幕常亮.app/Contents/MacOS/ScreenAwake" --pause
"$HOME/Applications/屏幕常亮.app/Contents/MacOS/ScreenAwake" --resume
"$HOME/Applications/屏幕常亮.app/Contents/MacOS/ScreenAwake" --quit
pmset -g assertions
```

状态文件：`~/Library/Application Support/ScreenAwake/status.json`。这是最近状态快照；异常退出时需结合进程状态核对。

程序订阅锁屏、会话切换和休眠通知，同时每两秒读取一次会话状态作为漏通知的补充。锁屏通知和 `CGSSessionScreenIsLocked` 字段没有公开稳定性保证，需要在 macOS 大版本升级后复核。如果无法读取当前会话，程序会释放保亮请求。

## 卸载

先在菜单中取消“登录时自动启动”，然后退出应用。删除 `~/Applications/屏幕常亮.app` 即可。源码目录和状态文件可按需保留。

## 验证范围

`--self-test` 覆盖锁屏、解锁、暂停、切换用户、休眠等状态决策，以及真实电源断言的创建与释放。它不会真正锁定屏幕。真实锁屏与重启后登录仍需要在用户方便时验证，不能以状态测试代替。
