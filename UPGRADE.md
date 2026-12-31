# CKB01 升级与持久化兼容门禁

**RAM 候选与持久化安装版必须独立构建、命名、验收。当前仍没有经持久化实机验收的正式安装版。**

独立的 persistent 候选源码已准备；见 [PERSISTENT.md](PERSISTENT.md)。其单独手动工作流可先选择 `preflight_only` 验证源码与合成卷，再进行完整编译。旧 RAM 目标、候选发布与产物均保持不变。早期 RAM 实机短时测试已取得 5GHz HE160 回程与热点共存结果；这不代表 persistent 冷启或24小时验证已完成。

## 现有 askbox 方案（公开设计）

已经使用 askbox 方案成功断电启动的设备进入“升级”阶段，不重新做首刷。按 [askbox README](https://github.com/askbox-net/OpenWrt-Softbank-Air-Terminal5) 的公开机制：

- SDX55 中 /usr/lib/oppo/ipqimage.bin 是持久启动卷 master，/run/ipqimage.bin 是运行时 LUN0 副本。启动卷使用 35MiB FAT，现有 ckb01-install-itb 对输入 ITB 另有更严的尺寸检查与 SHA256 检查。
- 96MiB /data/ckb01-overlay.img 由 SDX55 暴露为另一 LUN，已有 askbox initramfs 启动流程把 ext4 upper/work 重叠挂载于分目录。它不是标准 OpenWrt sysupgrade，也不是另一个项目的压缩设置归档。
- askbox 现有安装器采用默认 USB 旧 ITB 备份、modem master 的 first/prev 备份、写入后分别核验master与LUN0，成功不自动重启。安装器不能保证所有失败路径回滚；必须保留当前可工作的 ITB、master、有效配置及持久层逻辑备份，按现场实际检查位置和 SHA。不得跳过原厂唯一备份或覆盖它。

## 为什么不能将现 RAM 镜像直接当作升级版

本仓公开可重建基线 [Chibiaoiro/openwrt-ckb01](https://github.com/Chibiaoiro/openwrt-ckb01) 使用不同内核/驱动构建版本，原项目另有不同的设置存档/恢复路径；RAM候选已刻意剔除自动保存、旧OEM RPC、持久化挂载和刷写路径。若将该 RAM 镜像直接持久化，现有 overlay、配置、SSH 与升级能力不能保证保留。

askbox 的发布包含镜像、清单与 README，但其实际17个设备适配提交、完整配置和持久层实现源码未公开。当前无法仅凭发布文件重建完全一致、可公开再发布的持久化机制。不得凭猜测复制旧二进制或把未经许可的设备数据上传替代源码。

## 未来持久化版的必要条件

1. RAM候选真实启动，不触碰SDX55启动卷/overlay及SPI、原配置保留；实测 5GHz HE80/160 的双向链路、实际吞吐，终端经5GHz热点访问，并核查日志。
2. 获得可审计且授权的持久化实现：精确旧格式识别，兼容旧ext4 overlay；不得自动格式化、恢复、删除或覆盖原有数据。先用本地生成的无个人数据测试卷作迁移、故障注入与恢复测试。旧 upper 文件可能覆盖新内核模块或脚本，必须处理版本/目录不兼容，不能直接挂载就称支持。
3. 建立独立 persistent 配置和 ITB，保留同样合法地区和四种语言默认，并对最终 FIT、体积、签名/校验、版本清单、实际存储行为和启动恢复路径做独立门禁。绝不将 RAM ITB 改名充当安装版；未达成时 persistent-build-status.json 保持未构建。
4. 用户确认现场新版升级后，只使用已验证的原升级机制与合格体积/SHA。空间按当前安装器和实时剩余容量核算，不能沿用旧首次安装空间处理。不得通用 sysupgrade，不重做首刷，不自动安装，不更改主路由；U盘/UART只作为临时RAM或恢复手段。
5. 实机确认新版启动、管理、原配置/或已授权迁移、断电重启、24小时稳定性和实际Wi-Fi表现；只有以上全通过才人工允许持久化使用及候选同字节产物正式发布。

GitHub Actions 分别编译、离线审计并交付待实机验证的 RAM 和独立 persistent 候选，不访问设备。成功候选以非 Latest 的 prerelease 发布；不上传独立板级归档或任何设备专属资料，不将未实机验证的候选标作正式安装版。通用板级数据再分发许可未独立核实，不宣称已获授权。保留公开非敏感编译日志和清单。
