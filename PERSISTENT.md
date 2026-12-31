# CKB01 独立持久化候选

此目标不替换已经实机验证的 RAM 候选，也不是把 RAM ITB 改名。它仍使用相同锁定的 OpenWrt、CKB01 设备适配、ath11k 160MHz NSS 修复、公开通用 BDF 和四种语言。默认地区 JP、简中、无线未配置不自行开启。正式候选增加 iperf3 命令，默认不启动测速服务器。

## 兼容范围

- 沿用已安装 askbox v1.0.0 的 SDX55 35MiB FAT 启动卷和既有 96MiB ext4 镜像 `/data/ckb01-overlay.img`。只识别同一 SCSI target 上符合容量、标识和标签的 LUN0/LUN1。
- 旧SDX55 modem以原公开askbox已使用的 `wc -c` 核对既有镜像大小，IPQ仍独立验证容量、ext4魔数/label、同一SCSI target与启动卷SHA。
- 原 `upper/`、`work/`、`.reset`、`.ckb01-release` 保留，不把旧内核模块和程序覆盖到新系统。新上层位于 `wonta-persistent/v1/<build-id>/upper/<dir>` 与 `work/<dir>`。
- 旧 OEM 通用通信运行库只从固定 SHA256 的**公开** askbox v1.0.0 ITB 提取13项精确白名单。原设备私有备份、设备专属 ART、IMEI、密码不进入构建或仓库。再分发权没有独立确认，不宣称已获授权。
- 新固件只在现有 marker 与当前候选 ID、实际 LUN0 ITB SHA256 一致时打开 ext4 写入；未激活或身份/清洁状态/容量不符时退回 RAM。挂载卷为 `/mnt/ckb01-persist`，不覆盖 hybrid RAM 的 `/overlay`。
- 无自动建立、格式化、修复、擦除镜像，无自动更新启动卷。首次验证可能在 SDX55 上短时重绑易失 USB gadget，以便读取已有 LUN1，不写入镜像文件。
- 清洁检查是只读的 `e2fsck -fn`；不正常断电后的脏卷可能导致 RAM 回退。这是待实机验证边界，不是已经验证或自动修复的功能。
- 某个目录挂载失败时逆序撤回；若不能撤回，阻止继续正常启动并提示通过串口恢复，不能当作成功 RAM 回退。

## 首启与LAN

CKB01 独立板级 LAN2 静态地址 192.168.2.1，DHCP 服务器保留；LAN1 恢复旧 askbox 的 WAN 角色，使用独立单口 br-wan DHCP，不与 LAN2 合桥。分支变更不修改其它型号的板级默认。需要在真实设备测试端口与 DHCP。没有猜测设备 MAC、改动 FDT fixup、关闭 DFS 或改主路由。HE80 设置并非 STA 的强制关联带宽；继续以 `iw` 的实际关联数据为准。

## 升级流程（须独立授权与验收）

1. 新候选只有在编译和离线检查完成后才发布为待实机验证预发布。验证完整 SHA、备份当前可工作 ITB、启动卷与配置。不要把候选作为 USB 根目录中的 `*.itb` 放入仍运行旧 askbox 的设备。
2. 正式候选首次启动未激活时仍为 RAM 模式。用 LAN2/UART 验证 DHCP、配置、网络、恢复办法。
3. 只有用户明确同意安装，且实际验证当前 askbox 安装器、设备剩余容量和备份之后，才使用现有 askbox 的 ITB 升级机制。此仓不会自动安装。
4. 在已确认运行新候选、且 LUN0 真实 ITB 与下载的候选 SHA 一致后，在设备本地明确运行 `ckb01-persist activate <下载候选的SHA256> --fresh`。它创建独立命名空间与 marker，不自动重启。可选 `--legacy` 或 `--current` **只导入 system 与 luci 两个 UCI 文件**，不导入网络、无线、DHCP、防火墙、旧程序、密码或 SSH 密钥；这些配置应现场重新核对并设置。
5. 人工重启后用 `ckb01-persist status` 检查 PERSISTENT_ACTIVE，核对 ext4 挂载、先设置管理密码，再验证 LAN/无线/写入保存、断电重启至少一次、24小时稳定性。当前实现没有重新实现安装器；通用 sysupgrade 和启动卷写入命令仍禁用。保留可工作的旧固件与 UART/U盘应急恢复。
6. 上述现场验证未完成以前，不把此候选称作可用正式固件，不覆盖旧数据。

## 仍未证实的问题

有线 MAC 缺失或重复的真实来源、LAN1 实机收发、FDT fixup 警告具体节点、DFS 实际频率与 CAC 状态、HTT event 48 的含义、strings broken pipe 原始调用。现有无线改动在 RAM 候选上得到实测；暂不盲改射频固件、BDF 或内核其他路径。

## 离线快速预检和诊断保全

预检使用固定SHA的已公开同锁RAM候选提取真实根文件系统，并通过与生产构建相同的板级/网络配置变更，以runner ARM binfmt执行八组DHCP正反例、重复执行和命名空间实际UCI检查；验证真实BusyBox空白处理等行为。完整候选仍必须从实际最终FIT再次执行这些门禁，并检查stat/od、iperf3、e2fsck -fn及合成卷字节不变。
如果静态最终FIT已通过、之后未成功上传正常候选，尽量将相同FIT保存为独立诊断Artifact（NOT_FOR_INSTALL、STATIC_FINAL_FIT_CHECKPOINT_DIAGNOSTIC_ONLY）；它不是Release候选，不能刷写。正常候选上传成功时不另传此诊断，Release和SHA门限不变。runner被取消或失联时不保证有诊断产物。
