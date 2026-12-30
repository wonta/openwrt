# CKB01 OpenWrt

SoftBank Air Terminal 5 (OPPO CKB01) independent RAM test firmware source and GitHub Actions build project.

**Status: run 2 passed firmware compilation and offline FIT/RAM validation; hardware has not been tested. Do not flash.**

The RAM candidate targets the 5 GHz ath11k 160 MHz spatial-stream problem. It includes English, Simplified Chinese, Traditional Chinese and Japanese in LuCI. Only public upstream source and generic public build inputs are used; no personal router configuration, credentials, per-device calibration or stock backup is included.

Candidate builds are published as non-Latest prereleases only after all offline checks. The generic board-data source and hashes are pinned in `source-lock.json`; its redistribution permission has not been independently verified. No claim of a redistribution grant is made.
