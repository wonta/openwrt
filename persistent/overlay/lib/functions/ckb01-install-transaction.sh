# One explicit command only; this file is sourced by ckb01-persist install.
# No boot hook calls these functions. No generic remote shell is exposed.
# All device operations are isolated behind install_* functions for fixtures.
ckb01_install_transaction() {
    # Fail closed. A failed/ambiguous operation is never automatically retried.
    install_verify_input "$@" || return 1
    install_discover_storage || return 1
    if install_already_active; then
        install_message "ALREADY_INSTALLED; no storage changes"
        return 0
    fi
    install_check_capacity || return 1
    install_backup || return 1
    install_checkpoint BACKUP_VERIFIED || return 1
    install_prepare_volume || return 1
    install_checkpoint VOLUME_VERIFIED || return 1
    install_prepare_namespace || return 1
    install_checkpoint NAMESPACE_VERIFIED || return 1
    install_stage_boot || return 1
    install_checkpoint CANDIDATE_STAGED || return 1
    # Only verified backup, volume, and inactive marker precede commit.
    install_commit_boot
    case "$?" in
      0) ;;
      2) install_checkpoint ROLLBACK_VERIFIED || :; return 1 ;;
      3) install_checkpoint PRECOMMIT_REFUSED || :; return 1 ;;
      *) install_checkpoint COMMIT_UNCERTAIN || :; return 2 ;;
    esac
    install_verify_boot || { install_checkpoint READBACK_UNCERTAIN || :; return 2; }
    install_checkpoint INSTALLED_NO_REBOOT || return 2
    install_finish || return 2
    install_message "INSTALLED_NO_REBOOT; power off, remove installation USB, power on"
}

