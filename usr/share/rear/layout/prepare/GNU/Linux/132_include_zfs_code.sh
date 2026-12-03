# Code to recreate OpenZFS pools and datasets.
#
# This script is sourced during the 'layout/prepare' stage.  It defines:
#
#   create_zpool   – called by create_device() for a 'zpool' component
#   create_zdataset – called by create_device() for a 'zdataset' component
#   create_zvol    – called by create_device() for a 'zvol' component
#
# The functions append shell commands to $LAYOUT_CODE (diskrestore.sh).
#
# ZFS pools are created with the '-R $TARGET_FS_ROOT' (altroot) flag so that
# all dataset mountpoints are automatically placed under the recovery target
# root – the same mechanism used by the official ZFS installer guides.
#
# Encryption: when a dataset has encryption=<alg> and keylocation=prompt the
# code emits a 'zfs load-key' call with an interactive prompt via LogUserOutput,
# matching the LUKS pattern in 160_include_luks_code.sh.

# Skip when ZFS is not being used.
grep -q '^zpool '    "$LAYOUT_FILE" || \
grep -q '^zdataset ' "$LAYOUT_FILE" || \
grep -q '^zvol '     "$LAYOUT_FILE" || return 0

has_binary zpool || return 0
has_binary zfs   || return 0

# ── zpool ─────────────────────────────────────────────────────────────────────

function create_zpool() {
    Log "Begin create_zpool( $* )"
    local device_arg="$1"
    # Strip the 'zpool:' prefix that create_device() prepends.
    local pool_name="${device_arg#zpool:}"

    if ! grep -q "^zpool $pool_name " "$LAYOUT_FILE" ; then
        LogPrintError "Skip recreating ZFS pool $pool_name (no 'zpool $pool_name' entry in $LAYOUT_FILE)"
        return 1
    fi

    local keyword name topology options_str
    local ashift="" members="" zpool_create_opts=""

    read keyword name topology options_str \
        < <( grep "^zpool $pool_name " "$LAYOUT_FILE" )

    # Parse key=value tokens that follow the positional topology field.
    # Recognised tokens: ashift=N, options=<csv-device-list>
    local key value token
    for token in $options_str ; do
        key="${token%%=*}"
        value="${token#*=}"
        case "$key" in
            (ashift)
                ashift="$value"
                ;;
            (options)
                # options=<csv list of member devices>
                members="$( echo "$value" | tr ',' ' ' )"
                ;;
            (*)
                Log "Ignoring unknown zpool token '$token' for pool $pool_name"
                ;;
        esac
    done

    test "$ashift" && zpool_create_opts+=" -o ashift=$ashift"

    if ! test "$members" ; then
        LogPrintError "Skip recreating ZFS pool $pool_name: no member devices recorded in $LAYOUT_FILE"
        return 1
    fi

    # Build vdev specification: for stripe there is no topology keyword before
    # the device list; for all others the topology word precedes the devices.
    local vdev_spec
    case "$topology" in
        (stripe)
            vdev_spec="$members"
            ;;
        (mirror|raidz|raidz1|raidz2|raidz3|draid|draid1|draid2|draid3|draid1:*|draid2:*|draid3:*|spare)
            vdev_spec="$topology $members"
            ;;
        (*)
            LogPrintError "Unknown ZFS vdev topology '$topology' for pool $pool_name, using stripe"
            vdev_spec="$members"
            ;;
    esac

    {
    echo ""
    echo "# Recreate ZFS pool $pool_name"
    echo "LogPrint \"Creating ZFS pool $pool_name ($topology) on $members\""
    # Destroy the pool if it already exists (e.g. from an interrupted previous
    # 'rear recover' run) so that 'zpool create' succeeds.
    echo "zpool destroy $pool_name 2>/dev/null || true"
    # -f  forces creation even when devices contain existing data/labels
    # -R  sets the pool's altroot so all datasets mount under TARGET_FS_ROOT
    echo "zpool create -f$zpool_create_opts -R \"\$TARGET_FS_ROOT\" $pool_name $vdev_spec"
    echo ""
    } >> "$LAYOUT_CODE"

    Log "End create_zpool( $* )"
}

# ── zdataset ──────────────────────────────────────────────────────────────────

function create_zdataset() {
    Log "Begin create_zdataset( $* )"
    local device_arg="$1"
    local ds_key="${device_arg#zdataset:}"   # pool_name/dataset/path

    if ! grep -q "^zdataset [^ ]* $ds_key " "$LAYOUT_FILE" ; then
        # Try matching the pool-root dataset whose path equals the pool name.
        if ! grep -q "^zdataset $ds_key " "$LAYOUT_FILE" ; then
            LogPrintError "Skip recreating ZFS dataset $ds_key (no matching 'zdataset' entry in $LAYOUT_FILE)"
            return 1
        fi
    fi

    local keyword pool_name ds_path mountpoint options_str
    read keyword pool_name ds_path mountpoint options_str \
        < <( grep "^zdataset [^ ]* $ds_key " "$LAYOUT_FILE" )

    if ! test "$pool_name" ; then
        read keyword pool_name options_str \
            < <( grep "^zdataset $ds_key " "$LAYOUT_FILE" )
        ds_path="$pool_name"
    fi

    local canmount="" compression="" encryption="" keylocation="" keyformat=""
    local quota="" reservation="" zfs_create_opts=""

    local key value
    for token in $options_str ; do
        key="${token%%=*}"
        value="${token#*=}"
        case "$key" in
            (canmount)      canmount="$value"     ;;
            (compression)   compression="$value"  ;;
            (encryption)    encryption="$value"   ;;
            (keylocation)   keylocation="$value"  ;;
            (keyformat)     keyformat="$value"    ;;
            (quota)         quota="$value"        ;;
            (reservation)   reservation="$value"  ;;
            (*)
                Log "Ignoring unknown zdataset token '$token' for dataset $ds_path"
                ;;
        esac
    done

    test "$compression" && zfs_create_opts+=" -o compression=$compression"
    test "$canmount"    && zfs_create_opts+=" -o canmount=$canmount"
    test "$quota"       && zfs_create_opts+=" -o quota=$quota"
    test "$reservation" && zfs_create_opts+=" -o reservation=$reservation"

    # Encryption options.
    local encryption_opts=""
    if test "$encryption" && [ "$encryption" != "off" ] ; then
        encryption_opts="-o encryption=$encryption"
        test "$keyformat"  && encryption_opts+=" -o keyformat=$keyformat"
        test "$keylocation" && encryption_opts+=" -o keylocation=$keylocation"
    fi

    # The pool root dataset ($ds_path == $pool_name) is created implicitly by
    # 'zpool create'; we only need to set properties on it, not 'zfs create' it.
    local is_pool_root="no"
    [ "$ds_path" = "$pool_name" ] && is_pool_root="yes"

    # Mountpoint under the altroot.  When mountpoint is 'none' or 'legacy' keep
    # it as-is; otherwise ZFS prepends the altroot automatically.
    local mp_opt=""
    if test "$mountpoint" && [ "$mountpoint" != "none" ] ; then
        mp_opt="-o mountpoint=$mountpoint"
    elif [ "$mountpoint" = "none" ] ; then
        mp_opt="-o mountpoint=none"
    fi

    {
    echo ""
    echo "# Recreate ZFS dataset $ds_path"
    echo "LogPrint \"Creating ZFS dataset $ds_path (mountpoint: $mountpoint)\""

    if is_false "$is_pool_root" ; then
        # Only create non-root datasets; the pool root already exists.
        if test "$encryption_opts" ; then
            # Encrypted dataset: emit key-loading call first.
            if [ "$keylocation" = "prompt" ] || [ -z "$keylocation" ] ; then
                echo "LogUserOutput \"Enter the encryption key/passphrase for ZFS dataset $ds_path:\""
                echo "zfs create $zfs_create_opts $encryption_opts $mp_opt $ds_path"
            else
                echo "zfs create $zfs_create_opts $encryption_opts $mp_opt $ds_path"
            fi
        else
            echo "zfs create $zfs_create_opts $mp_opt $ds_path"
        fi
    else
        # Pool root: apply any extra properties via 'zfs set'.
        test "$compression" && echo "zfs set compression=$compression $ds_path"
        test "$canmount"    && echo "zfs set canmount=$canmount $ds_path"
        test "$quota"       && echo "zfs set quota=$quota $ds_path"
        test "$reservation" && echo "zfs set reservation=$reservation $ds_path"
        if test "$encryption_opts" && [ "$keylocation" != "prompt" ] && test "$keylocation" ; then
            echo "# Encrypted pool root – key already loaded during 'zpool create'"
        fi
    fi
    echo ""
    } >> "$LAYOUT_CODE"

    Log "End create_zdataset( $* )"
}

# ── mountonly support ─────────────────────────────────────────────────────────
#
# During 'rear mountonly' the do_mount_device() function in
# lib/layout-functions.sh calls open_<type> and mount_<type> functions
# (instead of the create_<type> functions used by 'rear recover').
# Without these functions the generated diskrestore.sh contains empty
# 'if create_component ... fi' blocks for the ZFS components so that
# no ZFS pool gets imported and 'zfs list' shows "no datasets available".

# open_zpool <zpool:NAME>
# Import the pool with the recovery target root as altroot (-R) so that
# all its datasets with canmount=on are mounted automatically below
# $TARGET_FS_ROOT (e.g. /mnt/local/datapool) during the import.
function open_zpool() {
    Log "Begin open_zpool( $* )"
    local device_arg="$1"
    # Strip the 'zpool:' prefix that do_mount_device() passes.
    local pool_name="${device_arg#zpool:}"

    if ! grep -q "^zpool $pool_name " "$LAYOUT_FILE" ; then
        LogPrintError "Skip importing ZFS pool $pool_name (no 'zpool $pool_name' entry in $LAYOUT_FILE)"
        return 1
    fi

    {
    echo ""
    echo "# Import ZFS pool $pool_name so that its datasets get mounted below $TARGET_FS_ROOT"
    echo "LogPrint \"Importing ZFS pool $pool_name (altroot $TARGET_FS_ROOT)\""
    # The fallback with -f is needed when the pool is in an unclean state
    # (e.g. the original system crashed or was powered off without export):
    echo "zpool import -R $TARGET_FS_ROOT $pool_name || zpool import -f -R $TARGET_FS_ROOT $pool_name"
    echo ""
    } >> "$LAYOUT_CODE"

    Log "End open_zpool( $* )"
}

# mount_zdataset <zdataset:POOL/PATH>
# The import in open_zpool() normally mounts all datasets already.
# This is a safety net that mounts a single dataset when it is not mounted,
# e.g. when its mountpoint was 'none' at save time but is needed now.
mount_zdataset() {
    Log "Begin mount_zdataset( $* )"
    local device_arg="$1"
    local ds_key="${device_arg#zdataset:}"   # pool_name/dataset/path

    local keyword pool_name ds_path mountpoint rest
    read keyword pool_name ds_path mountpoint rest \
        < <( grep "^zdataset [^ ]* $ds_key " "$LAYOUT_FILE" )

    if ! test "$ds_path" ; then
        LogPrintError "Skip mounting ZFS dataset $ds_key (no matching 'zdataset' entry in $LAYOUT_FILE)"
        return 1
    fi

    {
    echo ""
    echo "# Make sure ZFS dataset $ds_path is mounted below $TARGET_FS_ROOT"
    case "$mountpoint" in
        (none)
            # Dataset intentionally not mounted (canmount=off):
            echo "# Dataset $ds_path has mountpoint 'none' - nothing to mount"
            ;;
        (legacy)
            # A 'legacy' mountpoint must be mounted via the regular 'mount'
            # but the real mount path is not recorded in disklayout.conf
            # (it lives in the original /etc/fstab):
            echo "LogPrintError \"ZFS dataset $ds_path uses mountpoint 'legacy' - mount it manually if needed (see original /etc/fstab)\""
            ;;
        (*)
            # 'zfs mount' fails (nonzero exit code) when the dataset is mounted
            # already so the failure is deliberately ignored here
            # (the diskrestore.sh runs with 'set -e' which would abort otherwise):
            echo "zfs mount $ds_path 2>/dev/null || true"
            ;;
    esac
    echo ""
    } >> "$LAYOUT_CODE"

    Log "End mount_zdataset( $* )"
}

# ── zvol ──────────────────────────────────────────────────────────────────────

function create_zvol() {
    Log "Begin create_zvol( $* )"
    local device_arg="$1"
    local vol_key="${device_arg#zvol:}"

    if ! grep -q "^zvol [^ ]* $vol_key " "$LAYOUT_FILE" ; then
        LogPrintError "Skip recreating ZFS volume $vol_key (no matching 'zvol' entry in $LAYOUT_FILE)"
        return 1
    fi

    local keyword pool_name vol_path vol_size options_str
    read keyword pool_name vol_path vol_size options_str \
        < <( grep "^zvol [^ ]* $vol_key " "$LAYOUT_FILE" )

    local volblocksize="" compression="" zfs_vol_opts=""

    local key value
    for token in $options_str ; do
        key="${token%%=*}"
        value="${token#*=}"
        case "$key" in
            (volblocksize)  volblocksize="$value" ;;
            (compression)   compression="$value"  ;;
            (*)
                Log "Ignoring unknown zvol token '$token' for volume $vol_path"
                ;;
        esac
    done

    test "$volblocksize" && zfs_vol_opts+=" -b $volblocksize"
    test "$compression"  && zfs_vol_opts+=" -o compression=$compression"

    if ! test "$vol_size" || [ "$vol_size" = "0" ] ; then
        LogPrintError "Skip recreating ZFS volume $vol_path: no size recorded in $LAYOUT_FILE"
        return 1
    fi

    {
    echo ""
    echo "# Recreate ZFS volume $vol_path"
    echo "LogPrint \"Creating ZFS volume $vol_path (size: $vol_size)\""
    echo "zfs create -V $vol_size$zfs_vol_opts $vol_path"
    echo ""
    } >> "$LAYOUT_CODE"

    Log "End create_zvol( $* )"
}
