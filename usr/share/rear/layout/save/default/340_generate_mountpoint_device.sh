# Generate the $VAR_DIR/recovery/mountpoint_device file
# This is needed by several backup mechanisms (DP, NBU, NETFS)

# TODO: rework other scripts to use LAYOUT_FILE directly

# Find all mountpoints excluded using EXCLUDE_BACKUP
# EXCLUDE_RECREATE is handled automatically (commented out in LAYOUT_FILE)
excluded_mountpoints=()
while read fs device mountpoint junk ; do
    if IsInArray "$fs:$mountpoint" "${EXCLUDE_BACKUP[@]}" ; then
        excluded_mountpoints+=( "$mountpoint" )
    fi
    for component in $(get_parent_components "$fs:$mountpoint" | sort -u) ; do
        if IsInArray "$component" "${EXCLUDE_BACKUP[@]}" ; then
            excluded_mountpoints+=( "$mountpoint" )
        fi
    done
done < <(grep -E '^(fs|btrfsmountedsubvol)' "$LAYOUT_FILE")

# Same check for ZFS datasets (zdataset <pool> <dataset_path> <mountpoint> ...)
while read keyword pool ds_path mountpoint junk ; do
    test "$mountpoint" && [ "$mountpoint" != "none" ] && [ "$mountpoint" != "legacy" ] || continue
    if IsInArray "zdataset:$mountpoint" "${EXCLUDE_BACKUP[@]}" ; then
        excluded_mountpoints+=( "$mountpoint" )
    fi
    for component in $(get_parent_components "zdataset:$ds_path" | sort -u) ; do
        if IsInArray "$component" "${EXCLUDE_BACKUP[@]}" ; then
            excluded_mountpoints+=( "$mountpoint" )
        fi
    done
done < <(grep '^zdataset ' "$LAYOUT_FILE")

# Generate the list of mountpoints and devices to include in the backup
# via backup/NETFS/default/400_create_include_exclude_files.sh
# except those where the mountpoint is in excluded_mountpoints:
{
    while read fs device mountpoint junk ; do
        if IsInArray "$mountpoint" "${excluded_mountpoints[@]}" ; then
            continue
        fi
        echo "$mountpoint $device"
    done < <(grep -E '^(fs|btrfsmountedsubvol)' "$LAYOUT_FILE")

    # Include ZFS dataset mountpoints.
    # 'zdataset' lines: zdataset <pool> <dataset_path> <mountpoint> [key=value ...]
    # There is no single backing block device for a ZFS dataset so we record the
    # pool name as the "device" token; backup scripts that need a real block device
    # will need to handle ZFS datasets separately.
    while read keyword pool ds_path mountpoint junk ; do
        test "$mountpoint" && [ "$mountpoint" != "none" ] && [ "$mountpoint" != "legacy" ] || continue
        if IsInArray "$mountpoint" "${excluded_mountpoints[@]}" ; then
            continue
        fi
        echo "$mountpoint $pool"
    done < <(grep '^zdataset ' "$LAYOUT_FILE")
} | unique_unsorted > "$VAR_DIR/recovery/mountpoint_device"
