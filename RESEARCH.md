# Apple Silicon 上的 NTFS 读写工具

## 技术选型

首版面向 macOS 26.x、arm64、外接 USB 存储上的普通 NTFS 数据分区，目标是在 Finder 和其他应用中使用标准文件操作。采用 SwiftUI 宿主 + Apple FSKit 文件系统 App 扩展 + C 桥接 + libntfs-3g。用户需要启用文件系统扩展，无需安装或更新内核扩展，也无需降低启动安全性。先按可开源原型规划，闭源分发前另行确定引擎授权。

[Apple FSKit](https://developer.apple.com/documentation/fskit) 提供用户态文件系统接入、卷生命周期和系统挂载集成。NTFS 的目录、文件数据和元数据操作由引擎实现。[Apple 示例](https://developer.apple.com/documentation/fskit/building-a-passthrough-file-system) 可用来学习扩展结构，示例本身不处理 NTFS 磁盘。

| 路线 | 适用场景 | 主要限制 |
|---|---|---|
| 原生 FSKit + [libntfs-3g](https://github.com/tuxera/ntfs-3g) | 对接 Finder，减少外部运行时依赖 | 要实现设备适配、卷操作和文件语义映射，核查 GPL 授权 |
| [macFUSE 5 的 FSKit 后端](https://github.com/macfuse/macfuse/wiki/FUSE-Backends) + 兼容的 NTFS-3G 前端 | 已有 FUSE 代码时做对照实验 | 默认 VFS 路线依赖内核扩展，需显式选择 backend=fskit，验证前端传参和原始设备权限，禁用失败后回退到 VFS |
| 仅 App 内文件管理 | 只需在应用内导入导出 | 无系统卷，物理分区仍要解决访问权限和独占问题 |

FSKit 从 15.4 开始公开可用。[NTFSTool](https://github.com/ntfstool/ntfstool) 报告 macOS 15 的物理盘仍由系统只读实现接管，26 起支持写入。其他实现报告的最低版本有差异。以 26 为首测基线，15.x 待独立验证。框架可用、镜像可写和 USB 真盘自动挂载是三项独立验收。

## 先验证系统能否把真盘交给扩展

1. 为宿主和扩展分别建立 Bundle ID。配置开发签名、描述文件和扩展的 [FSKit Module 权限](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.fskit.fsmodule)。用签名构建验证系统能识别和启用扩展。不要以 UI 能启动作为驱动加载成功的证据。
2. 在扩展 Info.plist 使用唯一 FSShortName，避免与系统 ntfs 重名。配置媒体匹配和探测顺序。GPT Microsoft Basic Data 和 MBR 0x07 仅作为候选，必须只读检查引导扇区、卷结构和边界。对 exFAT、加密卷和未知格式交还系统处理。
3. 由 Disk Arbitration 处理插盘和挂载。宿主监听卷变化，显示当前提供者、挂载点、只读原因及弹出结果。首次启用后提示安全弹出再插入。避免让沙盒宿主直接打开 /dev/rdisk*。[开发者实测](https://developer.apple.com/forums/thread/865585) 报告手动挂载真盘时遇到权限问题，不能承诺任意已挂载卷都能免授权原地切换。
4. 本机检查发现 macOS 26.7.3、arm64，当前开发者目录指向 Command Line Tools，SDK 有 FSKit 头文件。存在 /Library/Filesystems/ufsd_NTFS.fs 和 NTFS for Mac.app，未确认 Paragon 是否加载。优先在无其他 NTFS 驱动的测试系统做基准，保留本机作共存测试。用 mount、diskutil info 和扩展日志核对卷标识、挂载类型及实际回调。已有驱动占用时提示用户，避免强制卸载或并发写盘。

## 原型实现边界

- 宿主只做状态与控制。扩展使用 FSUnaryFileSystem 管理单分区单卷，FSVolume 实现查找、枚举、属性和读写等操作。先完成只读流程。
- 参考 [ntfs4mac](https://github.com/vahidzekic/ntfs4mac) 的 C 桥接。通过 libntfs-3g 的设备操作表，把偏移读写和同步接到 [FSBlockDeviceResource](https://developer.apple.com/documentation/fskit/fsblockdeviceresource)。按卷串行化初版请求，检查设备可写性、偏移溢出、块对齐、短读写和设备移除。同步时先清引擎缓存，再按实际使用的设备 API 刷新，逐层传播错误。
- 可写阶段先支持普通文件和目录的创建、写入、截断、改名、覆盖、删除、同步和卸载。优先测应用保存文件常用的临时文件替换。明确处理大小写、Unicode、Windows 保留名、时间戳和扩展属性。未实现的操作返回明确错误。
- 探测阶段禁止写盘。卷脏、休眠、日志需要恢复、硬件写保护或状态不明时，安全可读才只读挂载，否则拒绝。禁用自动修复、清日志或删除休眠文件。首版不支持 BitLocker 解锁、EFS 解密和格式化。对无法安全修改的压缩文件或重解析点拒绝修改。
- [NTFS-3G 上游](https://github.com/tuxera/ntfs-3g) 含多种许可文件。逐文件核对实际链接代码及分发义务，参考项目 ntfs4mac 标注 GPL-2.0-or-later。闭源产品优先取得适用的商业授权或换引擎。Apple 支持 FSKit 通过商店发布，具体组合仍须核查许可和审核要求。

## 验收顺序

| 阶段 | 测试 | 通过条件 |
|---|---|---|
| 只读 | Windows 创建的 NTFS 镜像副本及空白测试盘，另备 exFAT 对照 | 自家扩展确实接管 NTFS，中文目录可遍历，文件哈希一致，探测及只读路径零写入，未接管 exFAT |
| 镜像写入 | 512 B 与 4 KiB 扇区、跨块写、大于 4 GiB 文件、大量小文件、覆盖保存、空间耗尽 | 卸载重挂后内容、大小及目录正确，错误可见，Windows 读回哈希一致，chkdsk 只检查无新增错误 |
| USB 真盘 | 使用可清空的备用盘，标准账户插拔，Finder 复制、改名、删除、弹出，换 Windows 复查 | 不依赖其他 NTFS 驱动，不降低启动安全性，确认实际提供者，无新增卷错误 |
| 故障 | 在可丢弃副本上模拟脏卷、写失败、进程崩溃和中途断连 | 无静默报成功、无自动强写或修复，重新连接后按卷状态处理 |

以上是调研与测试方案，未实际编译、加载扩展或写入磁盘。开源项目的结果属于维护者报告。
