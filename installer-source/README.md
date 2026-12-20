# P5S v1.2.0 安装器源码

安装和卸载脚本使用 Windows 自带的 Windows PowerShell 5.1。两个 CMD 文件内含可直接阅读的脚本源码，运行时无需单独的安装器 EXE。

## 复现发布脚本

在 Windows 上运行本目录的 `Build.cmd`。它读取 `src/launcher.cmd.in`、`src/patch.ps1` 和 `src/Credits.txt`，在 `build` 目录生成 `Install.cmd` 和 `Uninstall.cmd`，并核对发布版 SHA-256。构建过程不会启动游戏或改动游戏文件。

仓库根目录有 `P5S Simplified Chinese.zip` 时，构建脚本还会验证压缩包，提取并校验其中的 `P5S-Simplified-Chinese.p5sc`。三个文件放在一起即可使用。汉化数据沿用发布包中的成品，这里只提供安装器的构建源码。

## 核对与恢复

- `review/manifest.json` 对应汉化数据容器内的 `localization.json`。`review/release-file-hashes.json` 记录 ZIP 和内部三个文件的 SHA-256。
- 安装器检查目标字节、资源定位信息和起名组件的兼容性。字库追加到现有归档末尾，未参与汉化的内容保留原样。
- 安装时将还原数据保存到游戏目录的 `.p5s-simplified-chinese/restore-v1.2.0.bin`。卸载前请保留该文件。可用 `Install.cmd --check` 只读检查，用 `Install.cmd --recover` 恢复中断的操作。
- 中文起名组件的源码、编译说明和许可见 [native-input-source](../native-input-source)。
