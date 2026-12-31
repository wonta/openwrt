# CKB01 RAM 候选固件 — GitHub Actions

## 状态 / Status

**第二轮已通过完整编译及 FIT/RAM 离线验证，尚未实机验证。请勿刷机。** 目标是 SoftBank Air Terminal 5 (OPPO CKB01) 的 5GHz STA，无线中继；仅修补候选 160MHz 空间流能力问题，并提供 LuCI 英文、简体中文（默认）、繁体中文、日语。新生成无线设备使用 JP 国家码，默认热点禁用。所有结果以实际硬件验证为准。

这是一个独立可重建构建项目。不会把另一台路由器的现成固件当作已修复版本，不会在 CI 中访问或修改任何设备。完整 OpenWrt、设备适配源码和 feeds 按 source-lock.json 的公开 Git commit 获取。没有把设备独有 ART、原厂备份、用户配置、密码或私钥提交到本仓。公共 BDF 只按固定公开 URL 和 SHA 拉取到一次性 runner；板级归档不提交到源码仓或下载缓存。

## 构建方式

1. Actions → CKB01 RAM candidate → Run workflow (main)。仅允许手动触发，不在 push、pull_request 或 schedule 自动编译。
2. 标准 GitHub-hosted ubuntu-24.04；不使用自托管设备或付费大型 runner。先检查磁盘余量；每次最多 350 分钟。此数字是超时上限，不是预计耗时。
3. 静态检查；按 SHA 拉取完整公开设备适配仓、OpenWrt 树和五个 feeds，并验证实际 HEAD。
4. 只用公开 BDF 固定归档并验证哈希。组装 RAM 文件白名单、MHI/heartbeat/只读校准；禁止自动持久层挂载、恢复/保存、USB storage/vfat 等可写路径。
5. 在未加候选补丁的 prepared 内核树上作零 fuzz dry-run，复核修改后 mac.c 字节哈希；只引入对应 ath11k 最小补丁。若有冲突则停止，不宽容跳过或更换版本。
6. 构建完整 initramfs、再构建 hybrid RAM 镜像。从实际最终 FIT 内解出 kernel 与 DTB，核对 0x41000000、CKB01 只读分区、实际嵌入 CPIO 清单与 /init 内容、squashfs SHA、禁止的持久化脚本及9个翻译文件。
7. 生成 manifest、配置、实际 feeds 锁和审计报告，ITB 的 SHA-256 单独保存。编译完整日志 gzip 与版本/提交/运行号记录一并留存；即使构建失败也保留日志。未验证的结果明示。
8. 完整编译和实际 FIT 离线检查通过后，校验15个交付文件及14个 SHA-256 清单条目，并上传 RAM 候选 ITB、SHA-256、manifest 和实际验证报告，不上传独立 BDF 归档或任何私有设备资料。固定通用 BDF 的公开再分发许可尚未独立核实；来源记录见 source-lock.json，许可事实说明不作为 CI 发布条件，不把此说明当作授权。
9. 以独立新标签 candidate-<run_id>-<attempt> 创建 prerelease，明确不设 Latest。正式发布只允许人工把已实测的同一标签、同一字节产物提升为正式，不重新编译覆盖既有候选。

源文件与 GitHub Action 引用已固定提交。OpenWrt 下载源码按其 Makefile 里的 hash 核验。GitHub-hosted Ubuntu 的宿主依赖版本会随 runner 镜像变化，因此记录 dpkg 包清单而不宣称可以做到逐字节可复现。缓存仅使用固定源码锁对应的 OpenWrt 公开下载目录 dl，不导入未精确匹配的旧缓存。保存前核对常规文件、名称、固定公开源码中列出的下载哈希、板级数据排除哈希和3GB上限；未列明或不合格的下载不保存缓存；不缓存板级归档/生成数据、编译产物、设备数据或凭据。缓存安全检查不阻碍固件编译及发布。

## 持久化统一候选

持久化目标使用独立构建脚本 `scripts/build-persistent.sh` 和工作流 `.github/workflows/ckb01-persistent.yml`。当前分支加入了统一安装器：先把两份已知原厂备份复制并校验到 U 盘，再释放 `/data` 空间，并将现有96MiB overlay 扩至160MiB。对应步骤和回退边界见 [PERSISTENT.md](PERSISTENT.md)。

本分支源码尚未经过完整 GitHub Actions 预检、编译和最终 FIT 验收，也没有实机写入验证。不得把源码修改当作已生成固件或已修好路由器。只有同一提交的工作流全部通过后，才可把生成的候选 ITB 用于下一步验收。

## 仅在获得许可后进行的实机对照

本项目不执行实机启动或写入。候选不是生产固件，不应使用现成固件自动持久化路径试跑。启动方式、完整原固件备份及恢复操作须单独核验和批准。需要在有线管理、2.4GHz可用回退和恢复准备齐全的前提下，核定候选 RAM-only 启动实际无 SDX55/SPI 写入后，才开展真实 HE80/160 验证。先验证能力表、实际宽度、网关与公网定向传输，再验 5GHz STA 与 AP 共存、终端吞吐、重启恢复和24小时稳定性。未完成这些，不能宣布修复。

## Sources

- CKB01 public adaptation: https://github.com/Chibiaoiro/openwrt-ckb01/tree/337b82ca64a8bb2847b89776756602931738ccf5 (MIT for project scripts; OpenWrt source licensing remains separate)
- Underlying OpenWrt CKB01 branch: https://github.com/musashino-build/openwrt/tree/41de77d1a07edf6e62cec1418aaac201734e07f9
- Candidate NSS fix: https://github.com/openwrt/openwrt/pull/25807 and https://github.com/openwrt/openwrt/pull/26161 (draft, not merged as of 2026-12-30)
- Public BDF source (not included in this repository; redistribution permission unverified): https://github.com/oldcat618/ckb01/tree/3b54a997783dac7b490a3af446a3da14c5bdeafe
