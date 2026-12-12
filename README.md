# 齐我输入法 · macOS

> **开源声明与上游说明**
>
> 本项目基于 [rime/squirrel](https://github.com/rime/squirrel) 二次开发，遵循上游的 [GNU GPL-3.0](LICENSE.txt)。
> 在上游基础上，我们集成了齐我词库、WebDAV 跨端同步和伴侣端（齐我助手），并简化了 macOS 安装流程。

Qiwo Input Method for macOS —— 基于 [RIME | 中州韵输入法引擎](https://rime.im)
的输入法，派生自 [rime/squirrel](https://github.com/rime/squirrel)（鼠鬚管）。

授权条款：GPLv3

## 安装

从 [qiwo-releases](https://github.com/LeaWron/qiwo-releases/releases) 下载
`mac-v*` 的 `Qiwo-macOS-<版本>.tar.gz`：

```sh
tar -xzf Qiwo-macOS-0.1.0.tar.gz
cd Qiwo-macOS-0.1.0
./install.sh
```

装到 `/Library/Input Methods/Qiwo.app`（可用 `--dstroot` 覆盖）。
适用于 macOS 13.0+，通用二进制（Intel / Apple Silicon）。
初次安装如果在部分应用里打不出字，注销并重新登录。

**不提供 dmg**：没有代码签名，dmg 装法容易被 Gatekeeper 拦下，
`install.sh` 会在需要时提示如何放行。

## 菜单

从输入法指示器菜单进入：重新部署、同步用户数据、WebDAV 同步、
**齐我助手**、日志、设置、Rime Wiki、**检查更新**。

「检查更新」走 [Sparkle](https://sparkle-project.org/)，读
[`appcast/mac.xml`](https://github.com/LeaWron/qiwo-releases/blob/main/appcast/mac.xml)，
点一下就下载安装完。更新包经 Ed25519 签名，公钥（`SUPublicEDKey`）内嵌在 app 里，
签名对不上 Sparkle 会拒绝安装。

## 与上游鼠鬚管的差别

- **自带数据**：内置[白霜拼音](https://github.com/gaboolic/rime-frost)
  （经 qiwo-rime-data 整理），扁平铺在 `Qiwo.app/Contents/SharedSupport`
  ——librime 的 `shared_data_dir` 就是这个目录本身，不能再套一层子目录。
  装完即用，首次启动不需要从包内往用户目录复制方案。
- **WebDAV 同步**：链接 `qiwo-sync-core`，与 Windows / Linux / Android 共用同一套
  同步协议与配置文件（`<Rime 用户目录>/.qiwo-sync/webdav.ini`）。
  密码存系统钥匙串（服务名 `im.rime.inputmethod.Qiwo.webdav`），不落明文。
- **中英数字自动空格**：链接 `qiwo-input-format-core`，默认关闭，
  由 `switcher/save_options` 记忆开关状态。
- **桌面助手**：`Qiwo.app/Contents/Helpers/qiwo-companion.app` 随包分发，
  菜单里的「齐我助手」直接拉起，用户不需要另外装。

## 从源码构建

需要 Xcode 与 Rust（`aarch64-apple-darwin`、`x86_64-apple-darwin` 两个 target
要在各 crate 目录里分别装——两个 core 各自带 `rust-toolchain.toml` 钉版本，
而 rustup 按当前目录解析工具链）。

```sh
git submodule update --init --recursive
make deps        # librime + 数据
./action-build.sh release
```

`tests/` 下是源码断言式的测试（跨端行为一致性、默认值、打包路径），CI 会跑。

## 发布

打 `mac-v<版本>` tag 触发 `release-ci`：构建 → 从 qiwo-releases 取最新
`companion-v*` 的 app 包嵌进 `Contents/Helpers` → 打包安装包与更新包 →
发布到 qiwo-releases → 用 `SPARKLE_ED_PRIVATE_KEY` 签名更新包并改写
`appcast/mac.xml`。

**tag 版本必须与 `CFBundleVersion` 一致**，CI 会对账，不一致直接失败。

main 分支的推送只跑 `commit-ci`（不发布）。macOS runner 按 10 倍计费，
所以 tag 之外的构建都尽量少跑。

## 致谢

派生自 [rime/squirrel](https://github.com/rime/squirrel)，
构建于 [librime](https://github.com/rime/librime) 之上，
默认方案来自 [rime-frost](https://github.com/gaboolic/rime-frost)，
更新框架为 [Sparkle](https://sparkle-project.org/)。

### 助手发布基线

内置齐我助手由 `companion.lock.json` 固定通用版本及源码提交。构建从三端齐全的正式通用发布下载，校验发布清单和 SHA-256；取用失败会停止发布，不再选择各自的“最新版本”或省略助手。更新基线时同步各端锁文件。

同步内容管理已接入本体：助手先生成预览，再由原生任务执行共享 `cleanup-residuals` 命令，备份后清理所选旧设备快照，并保留学习词库。清理与本机同步、部署互斥；其他设备须按助手提示暂停。旧版本助手或输入法需一并升级。

清理接口使用 `qiwo-cleanup-v2`，支持按预览任务 ID 取消；须与通用助手 0.1.12 一同分发。

共享助手 0.1.17 起支持独立更新：助手里分别提供“更新助手”和“更新输入法”。新版助手下载校验后安装到用户数据目录，启动确认成功后才切换；保留旧版，不修改输入法程序或词库。后续从输入法菜单打开，会使用比内置版更新且校验通过的用户版；输入法整包内置版本更高时优先使用更高版本。旧整包需先升级一次，以部署支持这段启动逻辑的助手。
