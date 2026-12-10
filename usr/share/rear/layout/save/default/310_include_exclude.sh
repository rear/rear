# Include/Exclude components

# Available configuration options:
# EXCLUDE_MOUNTPOINTS
# EXCLUDE_MD
# EXCLUDE_VG
# INCLUDE_VG

# Uses the LAYOUT_TODO and LAYOUT_DEPS files to mark excluded files as done.

# If a filesystem is excluded (for backup) we still may need to perform an
# mkfs on the filesystem as it may be referenced in fstab and mounted
# automatically, or is needed for a separate restore.
#
# If you somehow need this functionality, it's advised to exclude the
# device or volume group
#for mountpoint in "${EXCLUDE_MOUNTPOINTS[@]}" ; do
#    LogPrint "Excluding mountpoint $mountpoint in EXCLUDE_MOUNTPOINTS"
#    mark_as_done "fs:$mountpoint"
#    mark_tree_as_done "fs:$mountpoint"
#done

# check if in MANUAL_INCLUDE mode. If YES, mark all filesystems
# NOT included in BACKUP_PROG_INCLUDE as done
if [ "${MANUAL_INCLUDE:-NO}" == "YES" ] ; then
    while read fs device mountpoint junk ; do
        if ! IsInArray "$mountpoint" "${BACKUP_PROG_INCLUDE[@]}" ; then
            LogPrint "Excluding mountpoint $mountpoint not in BACKUP_PROG_INCLUDE (MANUAL_INCLUDE mode)"
            mark_as_done "fs:$mountpoint"
            mark_tree_as_done "fs:$mountpoint"
        fi
    done < <(grep ^fs $LAYOUT_FILE)
fi

for md in "${EXCLUDE_MD[@]}" ; do
    LogPrint "Excluding RAID $md in EXCLUDE_MD"
    mark_as_done "/dev/$md"
    mark_tree_as_done "/dev/$md"
done

for vg in "${EXCLUDE_VG[@]}" ; do
    LogPrint "Excluding Volume Group $vg in EXCLUDE_VG"
    mark_as_done "/dev/$vg"
    mark_tree_as_done "/dev/$vg"
done

if [ ${#ONLY_INCLUDE_VG[@]} -gt 0 ] ; then
    while read lvmgrp name junk ; do
        if ! IsInArray "${name#/dev/}" "${ONLY_INCLUDE_VG[@]}" ; then
            LogPrint "Excluding Volume Group ${name#/dev/} not in ONLY_INCLUDE_VG"
            mark_as_done "$name"
            mark_tree_as_done "$name"
        fi
    done < <(grep ^lvmgrp $LAYOUT_FILE)
fi

for component in "${EXCLUDE_COMPONENTS[@]}" ; do
    LogPrint "Excluding component $component in EXCLUDE_COMPONENTS"
    # Try the component name as-is first
    if mark_as_done "$component" ; then
        mark_tree_as_done "$component"
        # For ZFS pools, also mark member devices as done so they are not wiped
        local comp_type
        comp_type=$( get_component_type "$component" )
        if [[ "$comp_type" = "zpool" ]] ; then
            DebugPrint "Excluding ZFS pool $component - marking member devices as done"
            mark_parent_devices_as_done "$component"
        fi
    else
        # If not found, try adding ZFS prefixes for convenience
        # This allows users to specify 'datapool' instead of 'zpool:datapool'
        case "$component" in
            zpool:*|zdataset:*|zvol:*)
                # Already has proper prefix, component not found
                Debug "Component '$component' has proper prefix but was not found in $LAYOUT_TODO"
                ;;
            *)
                # Try as zpool: prefix first (for pool names)
                if mark_as_done "zpool:$component" ; then
                    mark_tree_as_done "zpool:$component"
                    DebugPrint "Matched 'zpool:$component' for component '$component'"
                    LogPrint "Matched 'zpool:$component' for component '$component'"
                    # For ZFS pools, also mark member devices as done so they are not wiped
                    DebugPrint "Excluding ZFS pool zpool:$component - marking member devices as done"
                    mark_parent_devices_as_done "zpool:$component"
                # Then try as zdataset: prefix (for dataset paths)
                elif mark_as_done "zdataset:$component" ; then
                    mark_tree_as_done "zdataset:$component"
                    DebugPrint "Matched 'zdataset:$component' for component '$component'"
                    LogPrint "Matched 'zdataset:$component' for component '$component'"
                else
                    Debug "Component '$component' not found with any known prefix"
                fi
                ;;
        esac
    fi
done

for component in "${EXCLUDE_RECREATE[@]}" ; do
    LogPrint "Excluding component $component in EXCLUDE_RECREATE"
    mark_as_done "$component"
    mark_tree_as_done "$component"
done
