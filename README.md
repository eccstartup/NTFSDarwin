# NTFS-Darwin

NTFS-Darwin 是面向 Apple Silicon 和 macOS 26 的开源 NTFS 读写原型。菜单栏显示已挂载的 NTFS 卷、读写状态和文件系统类型，可以在 Finder 中打开或卸载卷。FSKit 扩展在用户态运行，通过 libntfs-3g 读写底层数据，无需安装内核扩展或降低启动安全性。

扩展会尝试将干净且设备可写的 NTFS 卷挂载为读写。检测到脏卷、Windows 休眠或无法确认元数据状态时，扩展限制写入。若不能安全读取，系统可能拒绝挂载。应用未启用格式化和修复。当前版本已在磁盘镜像上通过 C 桥接测试，FSKit 扩展加载和 USB 真盘的 Finder 读写仍待验证。

## 预览菜单栏

在运行 macOS 26 的 Apple Silicon Mac 上，Command Line Tools 足以构建菜单栏预览。

```sh
scripts/build-preview.sh
open build/Preview/NTFS-Darwin.app
```

预览会显示由 macOS 或现有驱动挂载的卷。菜单栏显示 **NTFS-Darwin** 文件系统名称时，才表示对应卷由本项目的扩展提供。**卸载卷**使用系统的普通卸载，对忙碌卷会报错。若要拔除实体设备，请通过 Finder 或磁盘工具弹出整块设备。

## 构建包含驱动的 App

需要完整 Xcode 26、XcodeGen、pkg-config 和支持 FSKit Module capability 的 Apple 开发者团队。

```sh
brew install xcodegen pkg-config
scripts/build-libntfs3g.sh
xcodegen generate
open NTFSDarwin.xcodeproj
```

1. 在 Xcode 为宿主和扩展选择开发者 Team。使用自己可注册的 Bundle ID，扩展 ID 需位于宿主 ID 的命名空间下。为扩展开启 FSKit Module capability，并使用包含 `com.apple.developer.fskit.fsmodule` 的描述文件签名。
2. 构建 `NTFSDarwin` scheme，将包含 `Contents/Extensions/NTFSExtension.appex` 的 App 放入“应用程序”并打开。
3. 进入系统设置 → 通用 → 登录项与扩展，启用 NTFS-Darwin 文件系统扩展。安全弹出后重新连接可清空的 NTFS 测试盘。
4. 用 `mount` 或菜单栏确认挂载类型是 `ntfsdarwin`。已有 NTFS 驱动时，请在无其他第三方 NTFS 驱动的测试环境验证接管。首次验证请使用备用盘，避免使用存有重要数据的卷。
5. 在 Finder 测试复制、改名、删除和卸载。重新连接到 Windows，核对文件内容和哈希，并运行只检查模式的 `chkdsk`。

[Apple FSKit 文档](https://developer.apple.com/documentation/fskit) · [FSKit Module 权限](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.fskit.fsmodule)

## 镜像测试

```sh
scripts/build-libntfs3g.sh
scripts/check.sh
```

检查脚本编译及链接扩展，并在项目的测试目录生成 512 B 和 4 KiB 块大小的临时 NTFS 镜像。测试覆盖 C 桥接的读写、目录和同步。镜像测试不加载系统扩展。

## 许可与来源

本项目采用 GPL-2.0-or-later。FSKit 扩展、C 桥接、依赖构建脚本和桥接测试基于 Vahid Zekic 的 ntfs4mac，保留其版权声明和许可。构建脚本下载并校验 Tuxera 的 NTFS-3G 2022.10.3 源码归档，libntfs-3g 静态链接进扩展。如果分发二进制，须按 GPL 随附对应源码或使用许可认可的提供方式。

[LICENSE](LICENSE) · [ntfs4mac 基础提交](https://github.com/vahidzekic/ntfs4mac/tree/dfadec7b4694f89c2e32c6a4be8b856349413e9f) · [NTFS-3G](https://github.com/tuxera/ntfs-3g)
