#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

bin_dir="$(cd -P "$(dirname "$0")" && pwd)"
driver="$bin_dir/ntfsdarwin-nfs"
part_pattern='^disk[0-9]+s[0-9]+$'
fail() { printf '%s\n' "$*" >&2; exit 1; }

read_field() {
    /usr/bin/plutil -extract "$1" raw -o - -
}

external_partition() {
    /usr/sbin/diskutil list external physical |
        /usr/bin/awk -v disk="$1" '$NF == disk { found = 1 } END { exit !found }'
}

is_our_mount() {
    /sbin/mount | /usr/bin/awk -v label="$1" -v path="$2" '
        $1 ~ /^<.*\/openmacfuse\.[[:alnum:]]+\/s>:\// &&
        substr($1, length($1) - length(label)) == "/" label &&
        $2 == "on" && $3 == path && $4 ~ /^\(nfs[,)]/ { found = 1 }
        END { exit !found }
    '
}

printf '\nNTFS-Darwin · 本机 NFS\n\n'
/usr/sbin/diskutil list external physical
printf '\n当前 NTFS-Darwin 挂载\n'
/sbin/mount | /usr/bin/awk '$1 ~ /^<.*\/openmacfuse\.[[:alnum:]]+\/s>:\/NTFS-Darwin-disk[0-9]+s[0-9]+$/ && $4 ~ /^\(nfs[,)]/'
printf '\n输入 m 挂载可写 NTFS，输入 u 卸载，按回车退出。\n'
read -r -p '> ' action
[[ -n "$action" ]] || exit 0
[[ "$action" == m || "$action" == u ]] || fail "无效操作。"
read -r -p '分区标识（例如 disk5s1）> ' part
[[ "$part" =~ $part_pattern ]] || fail "请选择磁盘分区，例如 disk5s1。"

label="NTFS-Darwin-$part"
mount_point="/Volumes/$label"
if [[ "$action" == u ]]; then
    is_our_mount "$label" "$mount_point" || fail "该位置没有 NTFS-Darwin 挂载。"
    /usr/bin/sudo /sbin/umount "$mount_point"
    printf '已卸载 NFS 卷。请等待原挂载窗口报告已关闭，再弹出移动盘。\n'
    exit 0
fi

[[ -x "$driver" ]] || fail "找不到内置 NTFS 驱动。"
external_partition "$part" || fail "该分区不属于外接物理盘。"
info="$(/usr/sbin/diskutil info -plist "$part")"
kind="$(printf '%s' "$info" | read_field FilesystemType || true)"
case "$(printf '%s' "$kind" | /usr/bin/tr '[:upper:]' '[:lower:]')" in
    *ntfs*) ;;
    *) fail "系统没有识别出该分区是 NTFS。";;
esac
[[ ! -e "$mount_point" && ! -L "$mount_point" ]] || fail "挂载点已存在，请先卸载。"

printf '将先卸载 %s，再以读写方式挂载。只使用有备份的测试盘。\n' "$part"
read -r -p "输入 $part 确认 > " confirmation
[[ "$confirmation" == "$part" ]] || exit 0
/usr/bin/sudo -v
external_partition "$part" || fail "外接盘已断开。"
# Refuse a different disk if the BSD name was reused while the password dialog was open.
[[ "$(/usr/sbin/diskutil info -plist "$part")" == "$info" ]] ||
    fail "设备状态已变，请重新选择分区。"
/usr/sbin/diskutil unmount "$part"
external_partition "$part" || fail "外接盘已断开。"
/usr/bin/sudo /bin/mkdir -m 0755 "$mount_point"
remove_mount_point() { /usr/bin/sudo -n /bin/rmdir "$mount_point" 2>/dev/null || true; }
trap remove_mount_point EXIT

printf '挂载成功后，请从菜单栏 App 在 Finder 中打开卷。请保持此窗口打开。\n'
opts="rw,no_detach,norecover,windows_names,no_def_opts,silent,nosuid,nodev,noexec,openmacfuse_xattr=appledouble,openmacfuse_adclean=0,volname=$label,uid=$(/usr/bin/id -u),gid=$(/usr/bin/id -g),umask=077"
# Exclusive access to the raw partition is requested by ntfs-3g. The server
# is local and inherits no caller-controlled OpenMacFUSE environment options.
/usr/bin/sudo /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    OPENMACFUSE_TRANSPORT=unix "$driver" "/dev/r$part" "$mount_point" -o "$opts"
printf '驱动已关闭。现在可以从磁盘工具弹出移动盘。\n'
