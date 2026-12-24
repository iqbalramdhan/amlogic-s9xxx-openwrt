#!/bin/bash
#================================================================================================
#
# This file is licensed under the terms of the GNU General Public
# License version 2. This program is licensed "as is" without any
# warranty of any kind, whether express or implied.
#
# This file is a part of the OpenWrt Image Builder workflow
# https://github.com/ophub/amlogic-s9xxx-openwrt
#
# Description: Build OpenWrt firmware using the official Image Builder
# Copyright (C) 2021~ https://github.com/unifreq/openwrt_packit
# Copyright (C) 2021~ https://github.com/ophub/amlogic-s9xxx-openwrt
# Copyright (C) 2021~ https://downloads.openwrt.org/releases
# Copyright (C) 2023~ https://downloads.immortalwrt.org/releases
#
# Download from: https://downloads.openwrt.org/releases
#                https://downloads.openwrt.org/snapshots
#                https://downloads.immortalwrt.org/releases
#
# Documentation: https://openwrt.org/docs/guide-user/additional-software/imagebuilder
# Instructions:  Download the official OpenWrt Image Builder,
#                then use it to add packages, libraries, themes, apps, and i18n support.
#
# Command: ./config/imagebuilder/imagebuilder.sh <source:branch>
#          ./config/imagebuilder/imagebuilder.sh openwrt:24.10.4
#
#======================================== Functions list ========================================
#
# error_msg               : Output error message and abort
# github_api              : Query the GitHub API (uses GITHUB_TOKEN when available)
# download_asset          : Download a file using its URL basename
# download_imagebuilder   : Download and extract the OpenWrt Image Builder
# adjust_settings         : Adjust Image Builder .config settings
# custom_packages         : Download and add custom packages
# custom_config           : Load custom package configuration
# custom_files            : Add custom overlay files
# check_custom_package    : Verify that a required custom package file exists
# rebuild_firmware        : Build firmware using Image Builder
# custom_settings         : Apply post-build customizations
#
#================================ Set make environment variables ================================

make_path="${PWD}"
openwrt_dir="imagebuilder"
imagebuilder_path="${make_path}/${openwrt_dir}"
custom_files_path="${make_path}/config/imagebuilder/files"
custom_config_file="${make_path}/config/imagebuilder/config"
output_path="${make_path}/output"
tmp_path="${imagebuilder_path}/tmp"
unpack_path="${tmp_path}/unpacked_rootfs"

# Fallback download URLs, used only when the GitHub API cannot be reached (e.g. rate limit).
# Update these when a newer release is needed.
amlogic_fallback_url="https://github.com/ophub/luci-app-amlogic/releases/download/26.10.1501-js/luci-app-amlogic-26.10.1501-r2.apk"
nikki_fallback_url="https://github.com/nikkinikki-org/OpenWrt-nikki/releases/download/v1.26.2/nikki_aarch64_generic-SNAPSHOT.tar.gz"

# Log prefixes
STEPS="[\033[95m STEPS \033[0m]"
INFO="[\033[94m INFO \033[0m]"
SUCCESS="[\033[92m SUCCESS \033[0m]"
WARNING="[\033[93m WARNING \033[0m]"
ERROR="[\033[91m ERROR \033[0m]"

#================================================================================================

error_msg() {
    echo -e "${ERROR} ${1}"
    exit 1
}

github_api() {
    local api_url="${1}"
    if [[ -n "${GITHUB_TOKEN}" ]]; then
        curl -fsSL -H "Authorization: Bearer ${GITHUB_TOKEN}" "${api_url}" 2>/dev/null
    else
        curl -fsSL "${api_url}" 2>/dev/null
    fi
}

download_asset() {
    local url="${1}"
    local filename
    filename="$(basename "${url}")"

    if curl -fsSL -o "${filename}" "${url}"; then
        echo -e "${INFO} The [ ${filename} ] is downloaded successfully."
        return 0
    else
        echo -e "${WARNING} Failed to download [ ${url} ]."
        return 1
    fi
}

download_imagebuilder() {
    local download_host download_file archive_name

    cd "${make_path}" || error_msg "Failed to enter [ ${make_path} ]."
    echo -e "${STEPS} Downloading OpenWrt ImageBuilder..."

    if [[ "${op_source}" == "immortalwrt" ]]; then
        download_host="downloads.immortalwrt.org"
    else
        download_host="downloads.openwrt.org"
    fi

    if [[ "${op_branch}" == "snapshots" ]]; then
        download_file="https://${download_host}/snapshots/targets/armsr/armv8/${op_source}-imagebuilder-armsr-armv8.Linux-x86_64.tar.zst"
    else
        download_file="https://${download_host}/releases/${op_branch}/targets/armsr/armv8/${op_source}-imagebuilder-${op_branch}-armsr-armv8.Linux-x86_64.tar.zst"
    fi

    archive_name="$(basename "${download_file}")"
    curl -fsSL -o "${archive_name}" "${download_file}" \
        || error_msg "Failed to download: [ ${download_file} ]"

    # Extract cleanly and remove any leftover imagebuilder directory
    rm -rf "${imagebuilder_path}"
    tar -I zstd -xf "${archive_name}" -C . && sync && rm -f "${archive_name}"
    mv -f -- *-imagebuilder-* "${openwrt_dir}"

    # Create tmp early so make does not warn about a missing TMPDIR
    mkdir -p "${tmp_path}"

    sync && sleep 3
    echo -e "${INFO} [ ${make_path} ] directory contents:\n$(ls -lh . 2>/dev/null)"
}

adjust_settings() {
    cd "${imagebuilder_path}" || error_msg "Failed to enter [ ${imagebuilder_path} ]."
    echo -e "${STEPS} Adjusting ImageBuilder .config settings..."

    if [[ -s ".config" ]]; then
        # Disable unused rootfs archives and image formats
        sed -i "s|CONFIG_TARGET_ROOTFS_CPIOGZ=.*|# CONFIG_TARGET_ROOTFS_CPIOGZ is not set|g" .config
        sed -i "s|CONFIG_TARGET_ROOTFS_EXT4FS=.*|# CONFIG_TARGET_ROOTFS_EXT4FS is not set|g" .config
        sed -i "s|CONFIG_TARGET_ROOTFS_SQUASHFS=.*|# CONFIG_TARGET_ROOTFS_SQUASHFS is not set|g" .config
        sed -i "s|CONFIG_TARGET_IMAGES_GZIP=.*|# CONFIG_TARGET_IMAGES_GZIP is not set|g" .config
    else
        echo -e "${INFO} [ ${imagebuilder_path} ] directory contents:\n$(ls -lh . 2>/dev/null)"
        error_msg "No .config file found in [ ${imagebuilder_path} ]."
    fi

    sync && sleep 3
    echo -e "${INFO} [ ${imagebuilder_path} ] directory contents:\n$(ls -lh . 2>/dev/null)"
}

custom_packages() {
    local pkg_format
    local amlogic_api amlogic_json amlogic_latest_tag amlogic_url
    local nikki_api nikki_branch nikki_url nikki_archive
    local file new_file

    cd "${imagebuilder_path}" || error_msg "Failed to enter [ ${imagebuilder_path} ]."
    echo -e "${STEPS} Adding custom packages..."

    mkdir -p packages
    cd packages || error_msg "Failed to enter [ ${imagebuilder_path}/packages ]."

    # Detect the package format of the Image Builder: APK (new) or OPKG (ipk)
    if grep -q "CONFIG_USE_APK=y" ../.config; then
        pkg_format="apk"
    else
        pkg_format="ipk"
    fi

    # 1. luci-app-amlogic: latest "-js" release matching package format
    amlogic_api="https://api.github.com/repos/ophub/luci-app-amlogic/releases"
    amlogic_json="$(github_api "${amlogic_api}")"
    amlogic_latest_tag="$(echo "${amlogic_json}" | grep -oP '(?<="tag_name": ")[^"]+' | grep -- "-js$" | sort -Vr | head -n1)"
    amlogic_url=""
    if [[ -n "${amlogic_latest_tag}" ]]; then
        amlogic_url="$(echo "${amlogic_json}" | grep -oE "https://[^\"]*/${amlogic_latest_tag}/[^\"]*\.${pkg_format}" | head -n1)"
    fi
    if [[ -z "${amlogic_url}" && "${pkg_format}" == "apk" ]]; then
        echo -e "${WARNING} GitHub API did not return a luci-app-amlogic link, using the fallback URL."
        amlogic_url="${amlogic_fallback_url}"
    fi
    if [[ -n "${amlogic_url}" ]]; then
        download_asset "${amlogic_url}" || true
    else
        echo -e "${WARNING} No luci-app-amlogic [ .${pkg_format} ] link found for this build."
    fi

    # 2. Nikki (Mihomo Proxy) for OpenWrt
    echo -e "${INFO} Downloading Nikki..."
    nikki_api="https://api.github.com/repos/nikkinikki-org/OpenWrt-nikki/releases/latest"
    case "${op_branch}" in
        24.10*)    nikki_branch="openwrt-24.10" ;;
        25.12*)    nikki_branch="openwrt-25.12" ;;
        snapshots) nikki_branch="SNAPSHOT" ;;
        *)         nikki_branch="" ;;
    esac

    if [[ -n "${nikki_branch}" ]]; then
        nikki_url="$(github_api "${nikki_api}" | grep -oE "https://[^\"]*/nikki_aarch64_generic-${nikki_branch}\.tar\.gz" | head -n1)"
        if [[ -z "${nikki_url}" && "${nikki_branch}" == "SNAPSHOT" ]]; then
            echo -e "${WARNING} GitHub API did not return a Nikki link, using the fallback URL."
            nikki_url="${nikki_fallback_url}"
        fi

        if [[ -n "${nikki_url}" ]]; then
            if download_asset "${nikki_url}"; then
                nikki_archive="$(basename "${nikki_url}")"
                echo -e "${INFO} Extracting [ ${nikki_archive} ]..."
                tar -xzf "${nikki_archive}" && rm -f "${nikki_archive}"
            fi
        else
            echo -e "${WARNING} No Nikki download link found for branch [ ${nikki_branch} ]."
        fi
    else
        echo -e "${WARNING} Branch [ ${op_branch} ] has no Nikki asset mapping, skipped."
    fi

    # Clean up mismatched package formats and normalize APK commit-hash filenames
    if [[ "${pkg_format}" == "apk" ]]; then
        echo -e "${INFO} APK-based ImageBuilder detected. Removing .ipk files..."
        rm -f -- *.ipk

        # Image Builder expects "~" instead of "." before a 7-character commit hash
        for file in *.apk; do
            [[ -f "${file}" ]] || continue
            new_file="$(echo "${file}" | sed -E 's/\.([a-f0-9]{7}\.apk)/~\1/')"
            if [[ "${file}" != "${new_file}" ]]; then
                mv -f -- "${file}" "${new_file}" || true
                echo -e "${INFO} Renamed: ${file} -> ${new_file}"
            fi
        done
    else
        echo -e "${INFO} OPKG-based ImageBuilder detected. Removing .apk files..."
        rm -f -- *.apk
    fi

    sync && sleep 3
    echo -e "${INFO} [ packages ] directory contents:\n$(ls -lh . 2>/dev/null)"
}

custom_config() {
    cd "${imagebuilder_path}" || error_msg "Failed to enter [ ${imagebuilder_path} ]."
    echo -e "${STEPS} Loading custom package configuration..."

    config_list=""
    if [[ -s "${custom_config_file}" ]]; then
        config_list="$(sed -n 's/^CONFIG_PACKAGE_\(.*\)=y$/\1/p' "${custom_config_file}" | paste -sd' ' -)"
        echo -e "${INFO} Custom package list:\n$(sed -n 's/^CONFIG_PACKAGE_\(.*\)=y$/\1/p' "${custom_config_file}")"
    else
        echo -e "${INFO} No custom configuration file found, skipped."
    fi
}

custom_files() {
    cd "${imagebuilder_path}" || error_msg "Failed to enter [ ${imagebuilder_path} ]."
    echo -e "${STEPS} Adding custom files..."

    if [[ -d "${custom_files_path}" ]] && compgen -G "${custom_files_path}/*" >/dev/null; then
        mkdir -p files
        cp -rf "${custom_files_path}"/* files/

        sync && sleep 3
        echo -e "${INFO} [ files ] directory contents:\n$(ls -lh files/ 2>/dev/null)"
    else
        echo -e "${INFO} No custom files added, skipped."
    fi
}

check_custom_package() {
    local pkg_name="${1}"
    compgen -G "packages/${pkg_name}-[0-9]*.apk" >/dev/null 2>&1 && return 0
    compgen -G "packages/${pkg_name}-[0-9]*.ipk" >/dev/null 2>&1 && return 0
    compgen -G "packages/${pkg_name}_[0-9]*.ipk" >/dev/null 2>&1 && return 0
    error_msg "Custom package [ ${pkg_name} ] was not found in the [ packages ] directory."
}

rebuild_firmware() {
    local default_packages my_packages make_args

    cd "${imagebuilder_path}" || error_msg "Failed to enter [ ${imagebuilder_path} ]."
    echo -e "${STEPS} Building OpenWrt firmware with Image Builder..."

    # Ensure required custom packages exist before building
    check_custom_package "luci-app-amlogic"
    if [[ " ${config_list} " == *" nikki "* ]]; then
        check_custom_package "nikki"
        check_custom_package "luci-app-nikki"
    fi

    # NOTE: "-dnsmasq" replaces default dnsmasq with dnsmasq-full;
    #       "-usb-modeswitch" prevents usbmode from detaching cdc_mbim on DW5821e.
    default_packages=(
        # DNS replacement
        -dnsmasq dnsmasq-full

        # Core LuCI & system libraries
        cgi-io libiwinfo libiwinfo-data libiwinfo-lua liblua liblucihttp liblucihttp-lua
        libubus-lua lua luci luci-app-firewall luci-base luci-compat luci-lib-base
        luci-lib-ip luci-lib-jsonc luci-lib-nixio luci-mod-admin-full luci-mod-network
        luci-mod-status luci-mod-system luci-ssl px5g-mbedtls
        rpcd rpcd-mod-file rpcd-mod-iwinfo rpcd-mod-luci rpcd-mod-rrdns
        uhttpd uhttpd-mod-ubus

        # Hardware, STB HG680P & RTL8153 USB-to-LAN
        -usb-modeswitch kmod-usb2 kmod-usb-net-rtl8152 r8152-firmware
        luci-app-amlogic btrfs-progs coreutils-stat
        perlbase-essential perlbase-utf8 perlbase-file perlbase-time perlbase-xsloader

        # Utilities & proxy kernel dependencies
        openssh-sftp-server usbutils nano-full bash curl ca-bundle ip-full unzip zoneinfo-asia
        kmod-tun kmod-inet-diag kmod-nft-tproxy

        # ModemManager & Dell DW5821e (MBIM / QMI / AT)
        kmod-mii kmod-usb-net kmod-usb-wdm kmod-usb-net-cdc-ether
        kmod-usb-net-cdc-mbim kmod-usb-net-qmi-wwan
        kmod-usb-serial kmod-usb-serial-wwan kmod-usb-serial-option
        qmi-utils mbim-utils modemmanager modemmanager-rpcd luci-proto-modemmanager
    )

    my_packages="${default_packages[*]}"
    [[ -n "${config_list}" ]] && my_packages+=" ${config_list}"

    make_args=(PROFILE="" PACKAGES="${my_packages}")
    [[ -d "files" ]] && make_args+=(FILES="files")

    make image "${make_args[@]}" \
        || error_msg "Image Builder failed. Check the log above for the cause."

    sync && sleep 3
    echo -e "${INFO} [ ${openwrt_dir}/bin/targets/*/*/ ] directory contents:\n$(ls -lh bin/targets/*/*/ 2>/dev/null)"
    echo -e "${INFO} Firmware build completed successfully."
}

custom_settings() {
    local original_archive original_filename release_file

    cd "${imagebuilder_path}" || error_msg "Failed to enter [ ${imagebuilder_path} ]."
    echo -e "${STEPS} Applying post-build customizations..."

    mkdir -p "${tmp_path}" "${output_path}"
    rm -rf "${tmp_path:?}"/* "${output_path:?}"/*

    original_archive="$(find bin/targets -maxdepth 3 -type f -name '*rootfs.tar.gz' | head -n 1)"
    [[ -f "${original_archive}" ]] || error_msg "No rootfs.tar.gz archive found in build output."

    echo -e "${INFO} Found rootfs archive: ${original_archive}"
    original_filename="$(basename "${original_archive}")"

    echo -e "${INFO} Unpacking ${original_filename}..."
    mkdir -p "${unpack_path}"
    tar -xzpf "${original_archive}" -C "${unpack_path}"

    release_file="${unpack_path}/etc/openwrt_release"
    if [[ -f "${release_file}" ]]; then
        echo -e "${INFO} Updating etc/openwrt_release..."
        {
            echo "DISTRIB_SOURCEREPO='github.com/${op_source}/${op_source}'"
            echo "DISTRIB_SOURCECODE='${op_source}'"
            echo "DISTRIB_SOURCEBRANCH='${op_branch}'"
        } >>"${release_file}"
    else
        error_msg "${release_file} not found."
    fi

    # Force uid/gid 0 on repack so rpcd's rc_check_script() does not drop /etc/init.d entries
    echo -e "${INFO} Repacking into ${original_filename}..."
    (cd "${unpack_path}" && tar --numeric-owner --owner=0 --group=0 -czpf "${tmp_path}/${original_filename}" ./)

    echo -e "${INFO} Moving modified rootfs to output directory..."
    mv -f "${tmp_path}/${original_filename}" "${output_path}/"
    cp -f .config "${output_path}/config" || true

    sync && sleep 3
    cd "${make_path}" || error_msg "Failed to enter [ ${make_path} ]."
    rm -rf "${imagebuilder_path}"
    echo -e "${INFO} [ ${output_path} ] directory contents:\n$(ls -lh "${output_path}/" 2>/dev/null)"
    echo -e "${INFO} Post-build customizations applied successfully."
}

#========================================== Main ================================================

echo -e "${STEPS} Welcome to the OpenWrt Image Builder."
[[ -x "${0}" ]] || error_msg "Please grant execution permission: [ chmod +x ${0} ]"
[[ -z "${1}" ]] && error_msg "Please specify the OpenWrt source and branch, e.g. [ ${0} openwrt:24.10.4 ]"
[[ "${1}" =~ ^[a-z]{3,}:([0-9]+\.[0-9]+\.[0-9]+|[0-9]+\.[0-9]+|[0-9]+|snapshots)$ ]] \
    || error_msg "Invalid parameter format. Expected <source:branch>, e.g. openwrt:24.10.4 or openwrt:snapshots"

op_source="${1%:*}"
op_branch="${1#*:}"
echo -e "${INFO} Working directory: [ ${PWD} ]"
echo -e "${INFO} Source: [ ${op_source} ], Branch: [ ${op_branch} ]"
echo -e "${INFO} Server disk usage before build:\n$(df -hT "${make_path}")\n"

download_imagebuilder
adjust_settings
custom_packages
custom_config
custom_files
rebuild_firmware
custom_settings

echo -e "${SUCCESS} OpenWrt Image Builder completed successfully."
echo -e "${INFO} Server disk usage after build:\n$(df -hT "${make_path}")\n"
