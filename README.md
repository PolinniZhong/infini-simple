# Infini

一个 macOS 上的**本地图片审阅台**：打开一个文件夹，快速挑选、比较、隐藏/收藏、批量改名与整理。不联网、不上传、不动原图。

> 这是「简单版」的独立开源版本（从 0.70.0 抽出）。
> 完整版（含摄影级调色 / 裁剪 / 分享包 / 项目墙）在另一个仓库，与本项目互不依赖。

## 它解决什么问题

- 一次导入几百张图，用键盘在缩略图墙里快速过一遍：`←/→` 切换、`空格` 预览、数字键评分、`H` 隐藏
- 多屏 / 分组布局：按文件夹分组、按列分屏对比
- 隐藏是**可恢复**的（不是删除），评分与隐藏都按绝对路径记在本地
- 预览里可以直接拖出、复制文件路径、复制图片

## 安装（三种方式，选一个）

**① 让 AI Agent 帮你装（推荐，零签名问题）** → 见 [AGENT-INSTALL.md](AGENT-INSTALL.md)，一句话：
```bash
git clone <this-repo> && cd Infini && bash Scripts/install_from_source.sh
```
装到 `~/Applications/Infini.app` 并自动去隔离、注册、启动一次。

**② 自己构建** → 见下节「构建与运行」。

**③ 下载预编译 `.app`** → 未公证，首次打开需要「系统设置 → 隐私与安全性 → 仍要打开」（macOS 15 起右键打开已移除）。

## 构建与运行

要求：macOS 14+、Swift 6 工具链（Xcode 或 Command Line Tools）。

```bash
git clone <this-repo> && cd Infini
swift build -c release --disable-sandbox
# 产物：.build/<triple>/release/Infini
```

打包成 `.app`（可选）：

```bash
bash Scripts/build_app.sh
```

没有第三方依赖、没有网络请求、没有遥测。

## 快捷键（常用）

| 键 | 作用 |
|---|---|
| `←` / `→` | 上一张 / 下一张 |
| `空格` | 打开 / 关闭预览 |
| `1`–`5` | 评分 |
| `H` | 隐藏 / 取消隐藏 |
| `F` | 收藏 |
| `⌘A` / `⌘⇧A` | 全选 / 取消全选 |

（完整列表见应用内 `⌘/` 快捷键面板。）

## 数据放在哪

```
~/Library/Application Support/Infini/
  ratings.json      评分（按绝对路径）
  hidden.json       隐藏记录
  ...
```

**不写原图、不改元数据。** 删除会先进 `Trash/` 子目录。

## 自动化钩子（可选）

本项目为无鼠标自动化留了一组环境变量（截图、预览、布局测量等），命名统一为 `INFINI_*`；它们只影响启动行为，不写业务数据。示例：

```bash
INFINI_OPEN_FOLDER=$HOME/Pictures INFINI_SNAPSHOT=/tmp/shot.png \
  INFINI_SNAPSHOT_FRAME=1 INFINI_SNAPSHOT_QUIT=1 \
  .build/release/Infini
```

## 状态与边界（先说清楚）

- 这是**审阅工具**，不是修图软件：不调色、不导出成品、不做 RAW 解码
- 只处理 macOS 本机文件；不联网、不同步、不做云端
- 评分/隐藏以**绝对路径**为键：移动或改名后需要重新标记（迁移脚本可自行实现，见 `Scripts/`）
- 无代码签名/公证：从源码构建即可运行；分发 `.app` 给他人时 macOS 可能提示"未验证的开发者"

## 开发

```bash
swift build            # 调试构建
bash Scripts/run_tests.sh   # 测试
```

目录：

```
Sources/Infini/
  Views/        画布、缩略图、预览、侧栏
  Services/     扫盘、缩略图缓存、评分/隐藏存储、布局计算
  Models/       MediaItem 等
Resources/      本地化（en / zh-Hans）
Scripts/        构建、测试、验证脚本
```

## 许可

MIT，见 [LICENSE](LICENSE)。

## 致谢

界面与交互参考了 macOS 原生「照片 / 访达」的心智模型；没有引入任何第三方 UI 库或图标字体，图标为本项目自带。
