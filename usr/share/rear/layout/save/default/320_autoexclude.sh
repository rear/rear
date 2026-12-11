# Automatically exclude multipath devices
if is_true "$AUTOEXCLUDE_MULTIPATH" ; then
    while read multipath device devices junk ; do
        DebugPrint "Automatically excluding multipath device $device"
        mark_as_done "$device"
        mark_tree_as_done "$device"
    done < <(grep ^multipath "$LAYOUT_FILE")
fi

# Automatically exclude filesystems with mountpoints that are sub-directories
# of the directories that are specified in the AUTOEXCLUDE_PATH array.
# Filesystems with mountpoints in the AUTOEXCLUDE_PATH array are not excluded.
# This should automatically exclude temporarily mounted things (e.g. USB devices).
if [[ "$AUTOEXCLUDE_PATH" ]] ; then
    for exclude in "${AUTOEXCLUDE_PATH[@]}" ; do
        while read fs device mountpoint junk ; do
            if [[ "${mountpoint#${exclude%/}/}" != "$mountpoint" ]] ; then
                DebugPrint "Automatically excluding filesystem $mountpoint (belongs to $exclude in AUTOEXCLUDE_PATH)"
                mark_as_done "fs:$mountpoint"
                mark_tree_as_done "fs:$mountpoint"
                ### by excluding the filesystem, the device will be excluded by the
                ### automatic exclusion of disks without mounted filesystems.
            fi
        done < <(grep ^fs "$LAYOUT_FILE")
    done
fi

# Automatically exclude filesystems mounted from USB devices found in OUTPUT_URL or BACKUP_URL
if [[ "$AUTOEXCLUDE_USB_PATH" ]] ; then
    for exclude in "${AUTOEXCLUDE_USB_PATH[@]}" ; do
        while read fs device mountpoint junk ; do
            if [[ "$exclude" = "$mountpoint" ]] ; then
                DebugPrint "Automatically excluding filesystem $mountpoint (USB or disk device $device)"
                mark_as_done "fs:$mountpoint"
                mark_tree_as_done "fs:$mountpoint"
                ### by excluding the filesystem, the device will also be excluded
            fi
        done < <(grep ^fs "$LAYOUT_FILE")
    done
fi

# Automatically exclude disks that do not have filesystems mounted.
# [multipath case]: 
#   multipath device (like: /dev/mapper/maptha) must be considered as 
#   a disk because it is the base (or parent) of device like "partition",
#   "LVM physical volume" or "Filesystem".
if is_true "$AUTOEXCLUDE_DISKS" ; then 
    used_disks=()
    # List disks used by swap devices
    while read swap device uuid label junk ; do

        if grep -q "^done swap:$device " "$LAYOUT_TODO" ; then
            continue
        fi

        disks=$(find_disk_and_multipath swap:$device)
        for disk in $disks ; do
            if ! IsInArray "$disk" "${used_disks[@]}" ; then
                used_disks+=( "$disk" )
            fi
        done

    done < <(grep ^swap "$LAYOUT_FILE")

    # List disks used by mountpoints
    while read fs device mountpoint junk ; do

        if IsInArray "$mountpoint" "${EXCLUDE_MOUNTPOINTS[@]}" ; then
            # Excluded mountpoints can lead to disks that aren't needed
            continue
        fi

        # is a filesystem is already marked as done, it's not used
        if grep -q "^done fs:$mountpoint " "$LAYOUT_TODO" ; then
            continue
        fi

        # looking for parent in disk AND multipath device for a given fs:mountpoint
        disks=$(find_disk_and_multipath fs:$mountpoint)
        for disk in $disks ; do
            if ! IsInArray "$disk" "${used_disks[@]}" ; then
                used_disks+=( "$disk" )
            fi
        done
    done < <(grep ^fs "$LAYOUT_FILE")

    # List disks used by ZFS pools.
    # A ZFS pool member device (e.g. /dev/sdb1) has no 'fs' or 'swap' entry
    # so disks with only ZFS on them would be falsely autoexcluded
    # (all their 'part' lines plus the 'zpool' and 'zdataset' lines
    # would be commented out in disklayout.conf) unless the disks
    # that back a ZFS pool are also treated as used disks.
    # Skip pools where all datasets are excluded via EXCLUDE_MOUNTPOINTS
    # or where the pool itself is excluded via EXCLUDE_COMPONENTS:
    while read keyword pool_name junk ; do

        # Skip this pool entirely if it has been marked as done (excluded)
        if grep -q "^done zpool:$pool_name " "$LAYOUT_TODO" ; then
            DebugPrint "ZFS pool $pool_name is excluded, not adding its disks to used_disks"
            continue
        fi

        pool_is_used="no"
        any_dataset="no"
        while read zds_keyword zds_pool zds_path zds_mountpoint junk ; do
            any_dataset="yes"
            test "$zds_mountpoint" && [ "$zds_mountpoint" != "none" ] && [ "$zds_mountpoint" != "legacy" ] || continue
            if ! IsInArray "$zds_mountpoint" "${EXCLUDE_MOUNTPOINTS[@]}" ; then
                pool_is_used="yes"
                break
            fi
        done < <(grep "^zdataset $pool_name " "$LAYOUT_FILE")

        # A pool with no datasets at all (no mounted datasets) is still kept
        # because an explicit 'zpool' entry in disklayout.conf means it
        # must be recreated (also when it contains only zvols):
        test "$any_dataset" = "no" && pool_is_used="yes"

        # Also keep the pool when it contains zvols
        # (a zvol needs no mountpoint but its pool must be recreated):
        grep -q "^zvol $pool_name " "$LAYOUT_FILE" && pool_is_used="yes"

        test "$pool_is_used" = "yes" || continue

        # The member devices are recorded in the zpool line as options=<csv>:
        members_csv=$( grep "^zpool $pool_name " "$LAYOUT_FILE" | grep -o 'options=[^ ]*' | cut -d= -f2 )
        for member in $( echo "$members_csv" | tr ',' ' ' ) ; do
            disks=$(find_disk_and_multipath "$member")
            for disk in $disks ; do
                if ! IsInArray "$disk" "${used_disks[@]}" ; then
                    used_disks+=( "$disk" )
                fi
            done
        done
    done < <(grep ^zpool "$LAYOUT_FILE")

    # Find out which disks were not in the list and remove them.
    while read disk name junk ; do
        if ! IsInArray "$name" "${used_disks[@]}" ; then
            DebugPrint "Automatically excluding disk $name (not used by any mounted filesystem)"
            mark_as_done "$name"
            # If this was a self-encrypting disk, remove its entry, too.
            Debug "Also automatically excluding opaldisk $name if exists"
            mark_as_done "opaldisk:$name"
            mark_tree_as_done "$name"
        fi
    # looping over each disk or multipath device in layout file.
    done < <(grep -E "^disk|^multipath" "$LAYOUT_FILE")

fi

### Prevent partitioning of the underlying devices on multipath
while read multipath device dm_size label slaves junk ; do
    local -a devices=()

    OIFS=$IFS
    IFS=","
    for slave in $slaves ; do
        devices+=( "$slave" )
    done
    IFS=$OIFS

    for slave in "${devices[@]}" ; do
        DebugPrint "Automatically excluding multipath slave $slave"
        mark_as_done "$slave"
        ### the slave can have partitions, also exclude them
        while read child parent junk ; do
            if [[ "$child" != "$device" ]] ; then
                DebugPrint "Automatically excluding multipath child $child"
                mark_as_done "$child"
            fi
        done < <(grep "$slave$" "$LAYOUT_DEPS")
    done
done < <(grep ^multipath "$LAYOUT_FILE")

### Automatically exclude autofs devices
if [[ -n "$AUTOEXCLUDE_AUTOFS" ]] ; then
    while read name mountpoint junk ; do
        DebugPrint "Automatically excluding autofs filesystem $mountpoint"
        BACKUP_PROG_EXCLUDE+=( "$mountpoint" )
    done < <(grep " autofs " /proc/mounts)
fi
