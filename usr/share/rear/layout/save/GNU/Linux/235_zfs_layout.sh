# Save OpenZFS pool and dataset layout.
#
# This script is the ZFS counterpart of 230_filesystem_layout.sh (block-device
# filesystems) and 220_lvm_layout.sh (LVM pool/volume hierarchy).
#
# It writes the following new keywords into disklayout.conf:
#
#   zpool  <pool_name> <vdev_topology> [ashift=N] [options=<devices>]
#
#   zdataset  <pool_name> <dataset_path> <mountpoint> \
#             [canmount=on|off|noauto] [compression=<alg>] \
#             [encryption=<alg>] [keylocation=<loc>] [keyformat=<fmt>] \
#             [quota=<size>] [reservation=<size>]
#
#   zvol  <pool_name> <vol_path> <size> \
#         [volblocksize=<bs>] [compression=<alg>]
#
# The vdev_topology field for a zpool line is a single-word summary of the top
# level vdev type: stripe, mirror, raidz1, raidz2, raidz3, draid1, draid2,
# draid3, or spare.  The member devices are recorded in the options= field as
# a comma-separated list of full /dev/... paths.
#
# Design note: ZFS datasets are NOT recorded as 'fs' lines because they are
# managed by the zpool/zfs tools, not by mkfs/mount.  The recreate script
# (layout/prepare/GNU/Linux/132_include_zfs_code.sh) uses 'zpool create' and
# 'zfs create' instead of mkfs.*, and uses the pool's altroot (-R) to mount
# everything under TARGET_FS_ROOT rather than individual 'mount' calls.

# Nothing to do when the zpool binary is absent.
has_binary zpool || return 0
has_binary zfs   || return 0

Log "Begin saving ZFS layout"

# When disklayout.conf contains at least one 'zpool' entry the ZFS user-space
# tools must be present in the recovery system.
REQUIRED_PROGS+=( zpool zfs )
PROGS+=( zdb mount.zfs )

# Carry the pool cache and vdev id hints into the rescue system so that
# 'zpool import' can find pools whose labels reference the original device paths.
test -f /etc/zfs/zpool.cache  && COPY_AS_IS+=( /etc/zfs/zpool.cache )
test -f /etc/zfs/vdev_id.conf && COPY_AS_IS+=( /etc/zfs/vdev_id.conf )

# Directory that holds one file per pool with the full 'zpool get all' output.
# Analogous to $LAYOUT_XFS_OPT_DIR for XFS.
LAYOUT_ZFS_OPT_DIR="$VAR_DIR/layout/zfs"
rm -rf "$LAYOUT_ZFS_OPT_DIR"
mkdir -p "$LAYOUT_ZFS_OPT_DIR" || Error "Cannot create ZFS layout directory $LAYOUT_ZFS_OPT_DIR"

# ── helpers ──────────────────────────────────────────────────────────────────

# Return the first token of the top-level vdev type (stripe/mirror/raidz*/draid*).
#
# 'zpool status' output has a 'config:' section.  The standard format is:
#
#   pool: datapool
#   state: ONLINE
#   config:                        <-- NO leading whitespace
#
#           NAME        STATE  ...
#           datapool    ONLINE ...  <-- pool name row (2 levels of indent)
#             mirror-0  ONLINE ...  <-- vdev-type row (3 levels)
#               /dev/vdb1 ONLINE   <-- leaf device row (4 levels)
#
# We detect "config:" at the start of a line (zero or more leading blanks),
# skip the pool-name row, and return the first alphanumeric token of the
# immediately following vdev-type row.
#
# For a simple stripe pool there is no vdev-type row; the leaf device paths
# appear immediately after the pool-name row.  In that case the first token
# starts with /dev/ and we return "stripe".
function zfs_pool_topology() {
    local pool="$1"
    zpool status -P "$pool" 2>/dev/null \
        | awk -v pool="$pool" '
            /^[[:blank:]]*config:/ { in_config=1; next }
            in_config && $1 == pool { found_pool=1; next }
            found_pool && /[[:alnum:]]/ {
                # Skip the column header line.
                if ($1 == "NAME") next
                # When the first token starts with /dev/ this is a stripe pool:
                # leaf devices follow the pool-name row directly.
                if (substr($1, 1, 5) == "/dev/") { print "stripe"; exit }
                print $1
                exit
            }
        '
}

# Return a comma-separated list of leaf vdev member devices for a pool.
# Uses 'zpool status -P' which prints full /dev/... paths for leaf devices.
#
# Leaf device lines appear at the deepest indentation level inside the config
# block.  They always start with /dev/ when -P is given.  We also handle the
# case where the entire pool is a simple stripe (no named vdev group): in that
# case the /dev/ lines appear immediately below the pool-name row.
function zfs_pool_members() {
    local pool="$1"
    zpool status -P "$pool" 2>/dev/null \
        | awk '
            /^[[:blank:]]*config:/ { in_config=1; next }
            in_config && /^[[:blank:]]*\/dev\// {
                # Print the first whitespace-free token which is the full /dev/... path.
                print $1
            }
        ' \
        | tr '\n' ',' \
        | sed 's/,$//'
}

# Return the value of a single zpool property, empty string on error.
function zfs_pool_prop() {
    local pool="$1" prop="$2"
    zpool get -H -o value "$prop" "$pool" 2>/dev/null | tr -d '[:space:]'
}

# Return the value of a single zfs dataset property, empty string on error.
function zfs_dataset_prop() {
    local dataset="$1" prop="$2"
    zfs get -H -o value "$prop" "$dataset" 2>/dev/null | tr -d '[:space:]'
}

# ── main loop ─────────────────────────────────────────────────────────────────

{
    echo "# ZFS pools and datasets."
    echo "# Format: zpool <pool_name> <vdev_topology> [ashift=N] [options=<devices>]"
    echo "# Format: zdataset <pool_name> <dataset_path> <mountpoint> [canmount=...] [compression=...] [encryption=...] [keylocation=...] [keyformat=...] [quota=...] [reservation=...]"
    echo "# Format: zvol <pool_name> <vol_path> <size> [volblocksize=...] [compression=...]"

    # Iterate over all imported pools.
    while IFS= read -r pool_name ; do
        test "$pool_name" || continue
        Log "Saving ZFS pool: $pool_name"

        # Save full pool property dump for reference and manual recovery.
        zpool get all "$pool_name" > "$LAYOUT_ZFS_OPT_DIR/${pool_name}.zpool" 2>/dev/null
        zfs   get all "$pool_name" > "$LAYOUT_ZFS_OPT_DIR/${pool_name}.zfs"   2>/dev/null

        # ── zpool line ──────────────────────────────────────────────────────

        topology=$( zfs_pool_topology "$pool_name" )
        # Normalise topology: 'zpool status' appends a numeric instance suffix
        # (e.g. mirror-0, raidz1-0) which is not meaningful for recreation.
        topology="${topology%%-[0-9]*}"
        if ! test "$topology" ; then
            LogPrintError "Cannot determine vdev topology for ZFS pool $pool_name - defaulting to 'stripe'"
            topology="stripe"
        fi

        # ashift=0 means "auto" (choose from device sector size) which is the
        # default; do not record it.
        ashift=$( zfs_pool_prop "$pool_name" ashift )
        [ "$ashift" = "0" ] && ashift=""

        members=$( zfs_pool_members "$pool_name" )
        if ! test "$members" ; then
            LogPrintError "Cannot determine member devices for ZFS pool $pool_name - pool line will have no devices (manual edit of $DISKLAYOUT_FILE required)"
        fi

        echo -n "zpool $pool_name $topology"
        test "$ashift"  && echo -n " ashift=$ashift"
        # Encode member device list as options=<csv> so the recreate script
        # can split on commas to build the 'zpool create' vdev specification.
        test "$members" && echo -n " options=$members"
        echo

        # ── zdataset / zvol lines ───────────────────────────────────────────

        # List all filesystems and volumes that belong to this pool.
        # 'zfs list -H' uses tabs as field separators.
        while IFS=$'\t' read -r ds_name ds_type ds_mp ds_canmount \
                                     ds_compress ds_encrypt ds_keyloc \
                                     ds_keyfmt ds_quota ds_reserv ; do

            Log "Saving ZFS dataset: $ds_name (type=$ds_type)"

            if [ "$ds_type" = "filesystem" ] ; then
                echo -n "zdataset $pool_name $ds_name ${ds_mp:-none}"
                # canmount: record only when explicitly set (not "on" which is default)
                test "$ds_canmount" && [ "$ds_canmount" != "-" ] && echo -n " canmount=$ds_canmount"
                # compression: skip "off" (default) and "-" (inherited marker)
                test "$ds_compress" && [ "$ds_compress" != "off" ] && [ "$ds_compress" != "-" ] \
                    && echo -n " compression=$ds_compress"
                # encryption: skip "off" and "-"
                if test "$ds_encrypt" && [ "$ds_encrypt" != "off" ] && [ "$ds_encrypt" != "-" ] ; then
                    echo -n " encryption=$ds_encrypt"
                    test "$ds_keyloc" && [ "$ds_keyloc" != "-" ] && echo -n " keylocation=$ds_keyloc"
                    test "$ds_keyfmt" && [ "$ds_keyfmt" != "-" ] && echo -n " keyformat=$ds_keyfmt"
                fi
                # quota / reservation: skip "none" and "-"
                test "$ds_quota"  && [ "$ds_quota"  != "none" ] && [ "$ds_quota"  != "-" ] \
                    && echo -n " quota=$ds_quota"
                test "$ds_reserv" && [ "$ds_reserv" != "none" ] && [ "$ds_reserv" != "-" ] \
                    && echo -n " reservation=$ds_reserv"
                echo

            elif [ "$ds_type" = "volume" ] ; then
                ds_volsize=$( zfs_dataset_prop "$ds_name" volsize )
                ds_volblk=$(  zfs_dataset_prop "$ds_name" volblocksize )
                echo -n "zvol $pool_name $ds_name ${ds_volsize:-0}"
                test "$ds_volblk" && [ "$ds_volblk" != "-" ] \
                    && echo -n " volblocksize=$ds_volblk"
                test "$ds_compress" && [ "$ds_compress" != "off" ] && [ "$ds_compress" != "-" ] \
                    && echo -n " compression=$ds_compress"
                echo
            fi

        done < <(
            zfs list -H -r -t filesystem,volume \
                -o name,type,mountpoint,canmount,compression,encryption,keylocation,keyformat,quota,reservation \
                "$pool_name" 2>/dev/null
        )

    done < <( zpool list -H -o name 2>/dev/null )

} >> "$DISKLAYOUT_FILE"

Log "End saving ZFS layout"
unset -f zfs_pool_topology zfs_pool_members zfs_pool_prop zfs_dataset_prop
