#!/bin/bash
# Upgrade Debian 12 (Bookworm) to Debian 13 (Trixie).
# This script has not been tested in production. Use it at your own risk.
# IT-Connect guide: https://www.it-connect.fr/linux-mise-a-niveau-de-debian-12-bookworm-vers-debian-13-trixie/
# Debian release notes: https://www.debian.org/releases/trixie/release-notes/upgrading.html
set -euo pipefail

STATE_FILE="/var/lib/debian-dist-upgrade-12-13.state"

if [ "${EUID}" -ne 0 ]; then
    echo "Run this script as root, for example with sudo." >&2
    exit 1
fi

if [ ! -r /etc/os-release ]; then
    echo "Cannot identify the operating system: /etc/os-release is unavailable." >&2
    exit 1
fi

. /etc/os-release
CURRENT_VERSION="${VERSION_ID:-}"
CURRENT_CODENAME="${VERSION_CODENAME:-}"

confirm() {
    local prompt="$1"
    local answer

    read -rp "${prompt} [yes/no] " answer
    if [[ ! "${answer}" =~ ^([yY][eE][sS]|[yY])$ ]]; then
        echo "Operation cancelled."
        exit 1
    fi
}

require_release() {
    local expected_version="$1"
    local expected_codename="$2"

    if [ "${CURRENT_VERSION}" != "${expected_version}" ] || [ "${CURRENT_CODENAME}" != "${expected_codename}" ]; then
        echo "This phase requires Debian ${expected_version} (${expected_codename}); detected ${PRETTY_NAME:-unknown}." >&2
        exit 1
    fi
}

write_phase() {
    mkdir -p "$(dirname "${STATE_FILE}")"
    printf '%s\n' "$1" > "${STATE_FILE}"
}

show_pre_upgrade_checks() {
    echo
    echo "Held packages:"
    apt-mark showhold

    echo
    echo "Installed packages that may come from third-party sources:"
    apt list '?narrow(?installed, ?not(?origin(Debian)))' 2>/dev/null || true

    echo
    echo "Configured APT source files:"
    grep -RInE '^[[:space:]]*(deb[[:space:]]|URIs:|Suites:)' \
        /etc/apt/sources.list /etc/apt/sources.list.d 2>/dev/null || true

    echo
    echo "Installed Linux kernel packages (check that a suitable kernel metapackage is present):"
    dpkg -l 'linux-image*' | awk '$1 == "ii" { print $2, $3 }'
}

configure_remote_backup() {
    local auth_choice
    local remote_check

    read -rp "Remote SSH target (user@host): " REMOTE_TARGET
    if [[ ! "${REMOTE_TARGET}" =~ ^[A-Za-z0-9._-]+@[A-Za-z0-9.-]+$ ]]; then
        echo "Enter a remote target in user@host form." >&2
        exit 1
    fi

    read -rp "Remote backup directory (absolute path, without spaces; it will be created if needed): " REMOTE_DIRECTORY
    if [[ ! "${REMOTE_DIRECTORY}" =~ ^/[A-Za-z0-9._/-]+$ ]]; then
        echo "Enter an absolute directory using letters, numbers, dots, underscores, dashes, and slashes." >&2
        exit 1
    fi

    read -rp "SSH port [22]: " SSH_PORT
    SSH_PORT="${SSH_PORT:-22}"
    if [[ ! "${SSH_PORT}" =~ ^[0-9]+$ ]]; then
        echo "The SSH port must be a number between 1 and 65535." >&2
        exit 1
    fi
    SSH_PORT="$((10#${SSH_PORT}))"
    if (( SSH_PORT < 1 || SSH_PORT > 65535 )); then
        echo "The SSH port must be a number between 1 and 65535." >&2
        exit 1
    fi

    SSH_OPTIONS=(-p "${SSH_PORT}" -o ConnectTimeout=10)
    read -rp "SSH authentication: 1) default SSH authentication 2) private key file [1]: " auth_choice
    case "${auth_choice:-1}" in
        1)
            echo "SSH will handle agent, password, and passphrase prompts."
            ;;
        2)
            read -rp "Private key file path (absolute path): " SSH_KEY_FILE
            if [[ "${SSH_KEY_FILE}" != /* || ! -r "${SSH_KEY_FILE}" ]]; then
                echo "The private key path must be absolute and readable by root." >&2
                exit 1
            fi
            SSH_OPTIONS+=(-i "${SSH_KEY_FILE}" -o IdentitiesOnly=yes)
            ;;
        *)
            echo "Choose authentication option 1 or 2." >&2
            exit 1
            ;;
    esac

    if ! command -v rsync >/dev/null 2>&1; then
        echo "rsync is not installed on this server." >&2
        exit 1
    fi

    echo "Checking SSH access and remote rsync, then creating the backup directory if needed."
    remote_check="command -v rsync >/dev/null 2>&1 && mkdir -p '${REMOTE_DIRECTORY}'"
    ssh "${SSH_OPTIONS[@]}" "${REMOTE_TARGET}" "${remote_check}"

    RSYNC_RSH="ssh -p ${SSH_PORT}"
    if [[ -n "${SSH_KEY_FILE:-}" ]]; then
        local quoted_key_file
        printf -v quoted_key_file '%q' "${SSH_KEY_FILE}"
        RSYNC_RSH+=" -i ${quoted_key_file} -o IdentitiesOnly=yes"
    fi
}

create_pre_upgrade_backup() {
    local timestamp
    local packages_file
    local backup_archive
    local backup_directory
    local backup_mode
    local backup_work_dir=""
    local archive_name
    local packages_name

    read -rp "Backup destination: 1) local directory 2) remote server via rsync over SSH [1]: " backup_mode
    backup_mode="${backup_mode:-1}"
    timestamp="$(date +%F_%H-%M-%S)"
    packages_name="packages-before-upgrade-${timestamp}.list"

    case "${backup_mode}" in
        1)
            read -rp "Local directory for the backup (absolute path): " backup_directory
            if [[ "${backup_directory}" != /* ]]; then
                echo "The local backup directory must be an absolute path." >&2
                exit 1
            fi
            mkdir -p "${backup_directory}"
            backup_archive="${backup_directory%/}/backup-before-upgrade-${timestamp}.tar.gz"
            packages_file="${backup_directory%/}/${packages_name}"
            ;;
        2)
            configure_remote_backup
            backup_work_dir="$(mktemp -d /var/tmp/debian-dist-upgrade-12-13.XXXXXX)"
            backup_archive="${backup_work_dir}/backup-before-upgrade-${timestamp}.tar.gz"
            packages_file="${backup_work_dir}/${packages_name}"
            ;;
        *)
            echo "Choose backup destination 1 or 2." >&2
            exit 1
            ;;
    esac

    echo "Saving the package selection to ${packages_file}."
    dpkg --get-selections '*' > "${packages_file}"

    echo "Creating the backup archive at ${backup_archive}. This may require substantial free disk space."
    tar --ignore-failed-read -czf "${backup_archive}" \
        --exclude='/home/*/.cache' \
        --exclude='/home/*/.local/share/Trash' \
        --exclude='/var/cache' \
        --exclude='/var/tmp' \
        --exclude='/tmp' \
        --exclude="${backup_archive}" \
        /etc /home /root /var/spool/cron /var/lib/dpkg /var/lib/apt/extended_states

    archive_name="$(basename "${backup_archive}")"
    if [ "${backup_mode}" = "2" ]; then
        echo "Sending the backup to ${REMOTE_TARGET}:${REMOTE_DIRECTORY}/."
        rsync -av --protect-args -e "${RSYNC_RSH}" -- \
            "${backup_archive}" "${packages_file}" "${REMOTE_TARGET}:${REMOTE_DIRECTORY}/"
        ssh "${SSH_OPTIONS[@]}" "${REMOTE_TARGET}" \
            "test -s '${REMOTE_DIRECTORY}/${archive_name}' && test -s '${REMOTE_DIRECTORY}/${packages_name}'"
        echo "Remote backup and package list verified in ${REMOTE_TARGET}:${REMOTE_DIRECTORY}/."
        rm -f -- "${packages_file}" "${backup_archive}"
        rmdir "${backup_work_dir}"
    else
        echo "Backup created at ${backup_archive}. Review it before continuing."
        echo "Package selection saved at ${packages_file}."
        confirm "Have you verified that the backup is accessible at this location?"
    fi
}

reboot_for_next_phase() {
    echo "The current phase is saved. Reboot the server, then run this script again to continue."
    read -rp "Reboot now? [yes/no] " answer
    if [[ "${answer}" =~ ^([yY][eE][sS]|[yY])$ ]]; then
        systemctl reboot
    else
        echo "Reboot the server manually, then run this script again."
    fi
}

prepare_bookworm() {
    require_release "12" "bookworm"

    cat <<'EOF'
This script performs a major distribution upgrade. Services will be interrupted.
If you are connected remotely, make sure you have console or out-of-band recovery access.
Review Debian's release notes and confirm that your third-party packages support Trixie.
EOF

    echo "Root filesystem free space:"
    df -h /
    echo "System architecture: $(dpkg --print-architecture)"
    if [ "$(dpkg --print-architecture)" = "i386" ]; then
        echo "Debian 13 has limited i386 support. Review the architecture notes before continuing." >&2
        confirm "Have you verified that this i386 system can run Debian 13?"
    fi

    show_pre_upgrade_checks
    confirm "Have you reviewed held packages, third-party packages, and the APT sources?"
    confirm "Are you ready to create a full local backup before upgrading?"
    create_pre_upgrade_backup

    echo "Updating the current Debian 12 system. Review the simulated package changes before proceeding."
    apt-get update
    apt-get -s dist-upgrade
    confirm "Proceed with the Debian 12 package upgrade? Review removals, especially linux-image, grub, and shim packages."
    apt-get dist-upgrade -y

    write_phase "switch-sources"
    reboot_for_next_phase
}

switch_sources_to_trixie() {
    local timestamp
    local source_backup
    local source_file
    local backup_directory
    local backup_mode
    local backup_work_dir=""
    local source_backup_name
    local found_bookworm=0
    local source_files=(/etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources)

    require_release "12" "bookworm"

    echo "Before continuing, ensure every third-party repository you intend to keep provides packages for Debian 13 (Trixie)."
    show_pre_upgrade_checks
    confirm "Have you rebooted after updating Debian 12 and checked third-party repository compatibility?"

    for source_file in "${source_files[@]}"; do
        if [ -f "${source_file}" ] && grep -q 'bookworm' "${source_file}"; then
            found_bookworm=1
        fi
    done

    if [ "${found_bookworm}" -ne 1 ]; then
        echo "No explicit Bookworm entries were found in the APT source files." >&2
        echo "Review and configure the Debian 13 sources manually, then inspect the files before continuing." >&2
        exit 1
    fi

    timestamp="$(date +%F_%H-%M-%S)"
    source_backup_name="apt-sources-before-trixie-${timestamp}"
    read -rp "APT sources backup destination: 1) local directory 2) remote server via rsync over SSH [1]: " backup_mode
    backup_mode="${backup_mode:-1}"

    case "${backup_mode}" in
        1)
            read -rp "Local directory for the APT sources backup (absolute path): " backup_directory
            if [[ "${backup_directory}" != /* ]]; then
                echo "The local backup directory must be an absolute path." >&2
                exit 1
            fi
            source_backup="${backup_directory%/}/${source_backup_name}"
            ;;
        2)
            configure_remote_backup
            backup_work_dir="$(mktemp -d /var/tmp/debian-dist-upgrade-12-13.XXXXXX)"
            source_backup="${backup_work_dir}/${source_backup_name}"
            ;;
        *)
            echo "Choose backup destination 1 or 2." >&2
            exit 1
            ;;
    esac

    mkdir -p "${source_backup}"
    if [ -f /etc/apt/sources.list ]; then
        cp -a /etc/apt/sources.list "${source_backup}/"
    fi
    if [ -d /etc/apt/sources.list.d ]; then
        cp -a /etc/apt/sources.list.d "${source_backup}/"
    fi
    if [ "${backup_mode}" = "2" ]; then
        echo "Sending the APT sources backup to ${REMOTE_TARGET}:${REMOTE_DIRECTORY}/."
        rsync -av --protect-args -e "${RSYNC_RSH}" -- \
            "${source_backup}" "${REMOTE_TARGET}:${REMOTE_DIRECTORY}/"
        ssh "${SSH_OPTIONS[@]}" "${REMOTE_TARGET}" \
            "test -d '${REMOTE_DIRECTORY}/${source_backup_name}'"
        echo "Remote APT sources backup verified at ${REMOTE_TARGET}:${REMOTE_DIRECTORY}/${source_backup_name}."
        rm -rf -- "${backup_work_dir}"
    else
        echo "APT sources backed up to ${source_backup}."
        confirm "Have you verified that the APT sources backup is accessible at this location?"
    fi

    for source_file in "${source_files[@]}"; do
        if [ -f "${source_file}" ] && grep -q 'bookworm' "${source_file}"; then
            sed -i 's/bookworm/trixie/g' "${source_file}"
        fi
    done

    echo "Updated APT source files:"
    grep -RInE '^[[:space:]]*(deb[[:space:]]|URIs:|Suites:)' \
        /etc/apt/sources.list /etc/apt/sources.list.d 2>/dev/null || true

    if grep -RIn 'bookworm' /etc/apt/sources.list /etc/apt/sources.list.d 2>/dev/null; then
        echo "Some APT source files still contain 'bookworm'. Review them before continuing." >&2
        exit 1
    fi

    write_phase "upgrade-trixie"
}

upgrade_to_trixie() {
    require_release "12" "bookworm"

    echo "Debian recommends a minimal package upgrade before the full distribution upgrade."
    confirm "Have you confirmed that a suitable Debian kernel metapackage is installed, or that this VM intentionally uses a custom kernel?"

    echo "Refreshing package lists for Debian 13 and reviewing the minimal upgrade."
    apt-get update
    apt-get -s upgrade
    confirm "Proceed with the minimal Debian 13 package upgrade? Review removals, especially linux-image, grub, and shim packages."
    apt-get upgrade -y

    echo "Reviewing the full Debian 13 distribution upgrade."
    apt-get -s dist-upgrade
    confirm "Proceed with the full Debian 12 to Debian 13 upgrade? Review removals, especially linux-image, grub, and shim packages."
    apt-get dist-upgrade -y

    write_phase "verify-trixie"
    reboot_for_next_phase
}

cleanup_trixie() {
    require_release "13" "trixie"

    echo "Debian 13 is detected. Review each cleanup action before confirming it."
    echo "Simulating removal of automatically installed packages that are no longer needed:"
    apt-get -s autoremove --purge
    confirm "Proceed with the autoremove and purge plan shown above? Review kernel and bootloader packages carefully."
    apt-get autoremove --purge -y

    echo "Simulating removal of packages no longer available from configured repositories:"
    apt-get -s purge '~o'
    read -rp "Purge the packages listed above? [yes/no] " answer
    if [[ "${answer}" =~ ^([yY][eE][sS]|[yY])$ ]]; then
        apt-get purge '~o'
    else
        echo "Skipping removal of obsolete packages."
    fi

    apt-get autoclean

    read -rp "Run 'apt modernize-sources' to convert legacy APT source files to deb822 format? [yes/no] " answer
    if [[ "${answer}" =~ ^([yY][eE][sS]|[yY])$ ]]; then
        apt modernize-sources
    fi

    rm -f "${STATE_FILE}"
    echo "Debian 12 to Debian 13 upgrade workflow completed."
}

PHASE="prepare-bookworm"
if [ -f "${STATE_FILE}" ]; then
    PHASE="$(cat "${STATE_FILE}")"
fi

case "${PHASE}" in
    prepare-bookworm)
        prepare_bookworm
        ;;
    switch-sources)
        switch_sources_to_trixie
        upgrade_to_trixie
        ;;
    upgrade-trixie)
        upgrade_to_trixie
        ;;
    verify-trixie)
        cleanup_trixie
        ;;
    *)
        echo "Unknown upgrade phase '${PHASE}' in ${STATE_FILE}. Inspect the file and APT configuration before continuing." >&2
        exit 1
        ;;
esac
