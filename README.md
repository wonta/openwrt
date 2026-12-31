# CKB01 OpenWrt

SoftBank Air Terminal 5 (OPPO CKB01) independent OpenWrt firmware and GitHub Actions build project.

## Current unified installation candidate

The same complete candidate ITB is designed for both devices without an existing persistent volume and devices with a verified compatible CKB01 storage layout. The single-file installer revision uses one ITB in the USB root and one explicit local install command; it does not automatically install simply because a USB drive is connected. Earlier published candidates retain their original installer requirements.

- [Installation and persistence guide (中文)](PERSISTENT.md)
- [Upgrade and recovery boundaries](UPGRADE.md)
- [Manual build and fast preflight](https://github.com/wonta/openwrt/actions/workflows/ckb01-persistent.yml)
- [Candidate releases](https://github.com/wonta/openwrt/releases)

**Hardware installation, cold boot, recovery and 24-hour stability remain to be tested.** The earlier RAM-only and persistent-candidate releases remain unchanged. The previous RAM-only candidate is not an installation image.

The candidate retains the 5 GHz ath11k 160 MHz spatial-stream fix and English, Simplified Chinese, Traditional Chinese and Japanese in LuCI. Only pinned public upstream sources and generic public build inputs are used; no personal router configuration, credentials, per-device calibration or stock backup is included.

Candidates are published as non-Latest prereleases only after their required offline checks. Generic board-data source and hashes are pinned in `source-lock.json`; redistribution permission has not been independently verified. No claim of a redistribution grant is made.
