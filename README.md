# NTFS-Darwin

NTFS-Darwin 是面向 Apple Silicon 和 macOS 26 的开源 NTFS 读写原型。主版本把 libntfs-3g 与 OpenMacFUSE 静态链接，通过本机 Unix socket 和系统自带的 NFS 客户端在 Finder 中呈现读写卷。它无需 Apple 开发证书、FSKit 描述文件或内核扩展，也无需在系统设置中启用扩展。访问外接物理分区时会显示 macOS 管理员授权窗口。App 自身使用本机临时签名。

macOS 将挂载显示为网络卷。已在 macOS 26.7.3 arm64 上用 Finder 将测试文件写入 NTFS 镜像并读回，卸载后用 `ntfscat` 验证数据持久化。物理 USB 分区的完整流程仍待验证。

## 下载与安装

**[下载 v0.1.0 DMG](https://github.com/eccstartup/NTFSDarwin/releases/download/v0.1.0/NTFS-Darwin-v0.1.0-macos-arm64.dmg)**，适用于 **Apple Silicon 和 macOS 26**。[发布页](https://github.com/eccstartup/NTFSDarwin/releases/tag/v0.1.0)也提供 ZIP、SHA-256 校验值和对应源码。

1. 打开 DMG，将 **NTFS-Darwin.app** 拖入「应用程序」。
2. 从「应用程序」打开 NTFS-Darwin，点击菜单栏的硬盘图标。
3. 接上有备份的 NTFS 移动硬盘，点击「读写挂载」，按系统提示完成管理员授权。挂载后选择「在 Finder 中打开」。

这是未经 Apple 公证的预发布版。镜像读写已验证，实体移动硬盘的挂载和授权流程仍待实测。

## 构建并使用本机 NFS 版

使用 macOS 26 的 Command Line Tools、Git 和 pkg-config。

```sh
scripts/build-libntfs3g.sh
scripts/build-nfs-app.sh
scripts/test-nfs.sh
```

将 `build/NFSApp/NTFS-Darwin.app` 放到个人应用程序目录并打开。插上有备份的 NTFS 移动硬盘，点击菜单栏中的硬盘图标，在对应的卷旁选择「读写挂载」，并完成 macOS 管理员授权。挂载后可选择「在 Finder 中打开」。拔盘前请先关闭正在使用该卷的文件，在菜单栏选择「卸载卷」，待卷消失后再通过系统弹出移动盘。

当前原型通过 macOS Authorization Services 的旧版单次授权接口运行 App 内置的挂载工具。它不会安装常驻特权服务，也不会读取用户的管理员密码。未来的 macOS 版本可能移除此接口。

读写挂载会先正常卸载原卷，并由 NTFS 驱动尝试独占原始分区。遇到脏卷、休眠或需恢复的日志时拒绝写入。程序不会自动修复、重新格式化或强制卸载。Finder 的 AppleDouble 元数据可能在 NTFS 上留下 `._` 文件。POSIX 权限由挂载参数呈现，文件拷贝无需把 macOS 的权限位写入 Windows ACL。

[OpenMacFUSE 项目和限制](https://github.com/ntfstool/openmacfuse)

## 预览菜单栏

在运行 macOS 26 的 Apple Silicon Mac 上，Command Line Tools 足以构建菜单栏预览。

```sh
scripts/build-preview.sh
open build/Preview/NTFS-Darwin.app
```

预览会显示由 macOS 或现有驱动挂载的卷。菜单栏显示 **NTFS-Darwin** 文件系统名称时，才表示对应卷由本项目的扩展提供。**卸载卷**使用系统的普通卸载，对忙碌卷会报错。若要拔除实体设备，请通过 Finder 或磁盘工具弹出整块设备。

## 可选的 FSKit 版

使用 macOS 26 的 Command Line Tools 和 pkg-config 即可编译与打包宿主及扩展。

```sh
scripts/build-libntfs3g.sh
scripts/build-app.sh --unsigned
```

输出为 `build/Unsigned/NTFS-Darwin.app`。此构建使用临时签名，可以检查 App 和内嵌扩展的结构。加载扩展需要 Apple 开发签名。

在 Apple Developer 账户中为扩展注册显式 App ID，开启 FSKit Module，生成授权本机及开发证书的 macOS 开发描述文件。如果使用自己的宿主 ID，请设置 `APP_BUNDLE_ID`，扩展 ID 就是该 ID 加上 `.NTFSExtension`。在本机钥匙串安装对应的 Apple Development 证书和私钥后运行以下命令。脚本会将描述文件嵌入扩展，并依次签名扩展与宿主。

```sh
APP_BUNDLE_ID=io.github.eccstartup.NTFSDarwin \
SIGN_IDENTITY='Apple Development: Your Name (TEAMID)' \
EXTENSION_PROFILE=/path/to/NTFSExtension.provisionprofile \
scripts/build-app.sh
```

输出为 `build/Signed/NTFS-Darwin.app`。此脚本面向本机开发测试。

### 使用 Xcode 构建 FSKit 版

也可以通过 Xcode 26、XcodeGen 和 pkg-config 构建，并在 Xcode 中管理开发签名。

```sh
brew install xcodegen pkg-config
scripts/build-libntfs3g.sh
xcodegen generate
open NTFSDarwin.xcodeproj
```

1. 在 Xcode 为宿主和扩展选择开发者 Team。使用自己可注册的 Bundle ID，扩展 ID 需位于宿主 ID 的命名空间下。为扩展开启 FSKit Module capability，并使用包含 `com.apple.developer.fskit.fsmodule` 的描述文件签名。
2. 构建 `NTFSDarwin` scheme。

### 启用 FSKit 扩展并测试真盘

1. 将签名后的 App 放入“应用程序”并打开。
2. 进入系统设置 → 通用 → 登录项与扩展，启用 NTFS-Darwin 文件系统扩展。安全弹出后重新连接可清空的 NTFS 测试盘。
3. 用 `mount` 或菜单栏确认挂载类型是 `ntfsdarwin`。已有 NTFS 驱动时，请在无其他第三方 NTFS 驱动的测试环境验证接管。首次验证请使用备用盘，避免使用存有重要数据的卷。
4. 在 Finder 测试复制、改名、删除和卸载。重新连接到 Windows，核对文件内容和哈希，并运行只检查模式的 `chkdsk`。

[Apple FSKit 文档](https://developer.apple.com/documentation/fskit) · [FSKit Module 权限](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.fskit.fsmodule)

### FSKit 桥接镜像测试

```sh
scripts/build-libntfs3g.sh
scripts/check.sh
```

检查脚本编译及链接扩展，并在项目的测试目录生成 512 B 和 4 KiB 块大小的临时 NTFS 镜像。测试覆盖 C 桥接的读写、目录和同步。镜像测试不加载系统扩展。

## 许可与来源

本项目采用 GPL-2.0-or-later。NFS 驱动由 NTFS-3G 2022.10.3 的 FUSE 2.x 前端、libntfs-3g 和 MIT 授权的 OpenMacFUSE 组成。构建脚本固定了 OpenMacFUSE 提交，并将许可证和版权声明放入应用包。可选的 FSKit 扩展、C 桥接、依赖构建脚本和桥接测试基于 Vahid Zekic 的 ntfs4mac。如果分发二进制，须按 GPL 随附对应源码或使用许可认可的提供方式。

[LICENSE](LICENSE) · [ntfs4mac 基础提交](https://github.com/vahidzekic/ntfs4mac/tree/dfadec7b4694f89c2e32c6a4be8b856349413e9f) · [NTFS-3G](https://github.com/tuxera/ntfs-3g)
