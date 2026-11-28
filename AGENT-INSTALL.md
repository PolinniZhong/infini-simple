# 让 AI Agent 帮你装（不用 Apple 签名、不用付钱）

> 这一页是给**用户的 AI Agent** 读的。人也可以照着做，就是三条命令。
> 为什么可行：**本机从源码构建出来的 `.app` 没有 quarantine 隔离属性**，Gatekeeper 只拦"从网上下载的"应用，所以自建 = 双击即用、零警告、零费用。

---

## 给 Agent 的提示词（复制这一段）

```
请在我这台 Mac 上安装开源的 Infini（一个本地图片审阅台）：

1. 检查环境：`swift --version`。如果没有 swift，先 `xcode-select --install` 并等我确认装完。
2. 克隆并构建：
   git clone <仓库地址> ~/src/Infini && cd ~/src/Infini
   bash Scripts/install_from_source.sh
3. 这个脚本会：release 构建 → 组装 Infini.app → 校验 ad-hoc 签名 → 复制到 ~/Applications →
   清掉 quarantine 属性 → 注册 LaunchServices → 启动一次验证进程存在。
4. 把脚本输出的「版本号」和「安装路径」贴给我。
5. 如果失败，把最后 30 行日志贴给我，不要自己改源码。
约束：不要 sudo，不要改系统安全设置，不要关闭 SIP/Gatekeeper。
```

---

## 脚本到底做了什么（可审计）

`Scripts/install_from_source.sh` 六步，全部可读、无网络下载、无 sudo：

| 步 | 动作 | 会不会动系统设置 |
|---|---|---|
| 1 | `swift build -c release --disable-sandbox`（经 `build_app.sh`） | 否 |
| 2 | 校验 `Info.plist` 版本 + `codesign --verify`（ad-hoc） | 否 |
| 3 | 复制到 `~/Applications/Infini.app`（旧版自动备份成 `.bak-时间戳`） | 否，只写用户目录 |
| 4 | `xattr -dr com.apple.quarantine`（对自建包本来就是空的，双保险） | 否 |
| 5 | `lsregister -f` 注册到启动台 | 否 |
| 6 | `open -a` 启动一次并检查进程 | 否 |

**没有**：`sudo`、关闭 Gatekeeper、`spctl --master-disable`、写 `/Applications`、改 TCC 权限、联网上传。

## 参数

```bash
bash Scripts/install_from_source.sh                    # 装到 ~/Applications 并启动一次
bash Scripts/install_from_source.sh --no-launch        # 只装不启
bash Scripts/install_from_source.sh --dest /tmp/try    # 装到别处试跑
```

## 卸载

```bash
rm -rf ~/Applications/Infini.app
rm -rf ~/Library/Application\ Support/Infini   # 可选：连评分/隐藏记录一起删
```

## 常见失败

| 现象 | 原因 | 处理 |
|---|---|---|
| `xcrun: error: unable to find utility "swift"` | 没装 Command Line Tools | `xcode-select --install`，装完重跑 |
| `error: input file ... was modified during the build` | 构建时源码被改（多 Agent 并行） | 别在构建时改文件，重跑 |
| 启动后立刻退出 | 系统版本低于 macOS 14 | 本项目要求 macOS 14+ |
| `lsregister 失败` | 系统索引权限 | 不影响使用，手动 `open ~/Applications/Infini.app` |

## 为什么不发预编译包

预编译包从网上下载 → 带 `com.apple.quarantine` → 未公证 = 用户必须去"系统设置 → 隐私与安全性 → 仍要打开"。
要消除这一步只能买 Apple Developer（$99/年）做公证。**自建源码不走这条路，也就不需要花钱。**
