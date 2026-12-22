# OpenZFS Support

Relax-and-Recover (ReaR) provides basic support for OpenZFS pools and datasets
beginning with version 3.0. This allows systems using ZFS as their primary or
secondary storage to be backed up and recovered successfully.

## Overview

ZFS is a combined file system and volume manager that provides features like
copy-on-write, snapshots, data integrity verification, and RAID-like redundancy.
ReaR's ZFS support covers the essential recovery scenario: recreating ZFS pools
and datasets during system recovery and restoring their contents from backup.

### What is Supported

- ZFS pools with the following vdev topologies:
  - Stripe (single disk or multiple disks without redundancy)
  - Mirror
  - RAID-Z (raidz, raidz1, raidz2, raidz3)
  - dRAID (draid1, draid2, draid3)

- ZFS datasets (filesystems) with properties:
  - `mountpoint`
  - `canmount`
  - `compression`
  - `quota`
  - `reservation`

- ZFS volumes (zvols)

- Encrypted datasets (with some manual steps, see below)

### What is Not Supported

- ZFS root filesystem (booting from ZFS) - the root filesystem must be on a
  traditional filesystem like ext4 or xfs
- ZFS pool features that require specific `-o` options during pool creation
  beyond `ashift`
- Complex vdev layouts (log, cache, spare devices)
- ZFS snapshots (they are not backed up; recreate data from backup)
- ZFS send/receive as a backup method

## Prerequisites

### Install ZFS Packages

Ensure the ZFS user-space tools are installed on the original system:

```
# Ubuntu/Debian
sudo apt install zfsutils-linux

# RHEL/CentOS/Rocky
sudo dnf install zfs

# SLES/openSUSE
sudo zypper install zfs
```

The `zpool` and `zfs` binaries must be available in the rescue system. ReaR
automatically includes them when ZFS pools are detected.

### Verify ZFS Pool Status

Before creating a backup, verify your ZFS pool is healthy:

```
# zpool status
  pool: datapool
 state: ONLINE
config:

        NAME        STATE     READ WRITE CKSUM
        datapool    ONLINE       0     0     0
          mirror-0  ONLINE       0     0     0
            /dev/sdb1  ONLINE   0     0     0
            /dev/sdc1  ONLINE   0     0     0

errors: No known data errors
```

## How ReaR Handles ZFS

### During `savelayout`

When `rear savelayout` runs, it detects ZFS pools and datasets and records
them in `/var/lib/rear/layout/disklayout.conf`. Example output:

```
# ZFS pools and datasets.
# Format: zpool <pool_name> <vdev_topology> [ashift=N] [options=<devices>]
# Format: zdataset <pool_name> <dataset_path> <mountpoint> [canmount=...] [compression=...] [encryption=...] [keylocation=...] [keyformat=...] [quota=...] [reservation=...]
# Format: zvol <pool_name> <vol_path> <size> [volblocksize=...] [compression=...]
zpool datapool raidz2 options=/dev/sdb1,/dev/sdc1,/dev/sdd1,/dev/sde1,/dev/sdf1,/dev/sdg1
zdataset datapool datapool /datapool canmount=on compression=on
zdataset datapool datapool/backups /datapool/backups canmount=on compression=on
```

The vdev topology field (`raidz2` in the example) determines how the pool is
recreated. The member devices are extracted from the `options=` field.

### During `mkrescue`

When `rear mkrescue` builds the recovery system, ZFS support adds the `zpool`
and `zfs` commands as required programs, along with `zdb` and `mount.zfs`.
It also includes `/etc/zfs/zpool.cache` and `/etc/zfs/vdev_id.conf` when those
files exist. This lets the rescue environment work with ZFS pools and their
device naming hints during recovery. The saved pool and dataset layout is
stored with the recovery data for `rear recover` to recreate the ZFS storage.

### During `mkbackup`

ZFS dataset mountpoints are included in the backup automatically. The file
`/var/lib/rear/recovery/mountpoint_device` lists them alongside traditional
filesystems:

```
/ /dev/sda4
/boot /dev/sda3
/tmp /dev/sda2
/datapool datapool
/datapool/backups datapool
```

Your backup method (Borg, tar, rsync, etc.) will back up the contents of
`/datapool` and `/datapool/backups` along with the rest of the system.

### During `recover`

The recovery process recreates the ZFS pool and datasets before the backup
restore:

1. **Partition creation**: Member device partitions (e.g., `/dev/sdb1`) are
   created with the correct partition type (`zfs_member`).

2. **Pool creation**: The `zpool create` command is issued with:
   - `-f` to force creation on devices that may have existing data
   - `-R $TARGET_FS_ROOT` to set the altroot, ensuring datasets mount under
     `/mnt/local` during recovery

3. **Dataset creation**: Datasets are created with their recorded properties.
   The pool root dataset already exists after pool creation, so only properties
   are applied to it.

4. **Backup restore**: The backup is extracted into `/mnt/local`, populating
   the ZFS datasets along with other filesystems.

### During `mountonly`

For the `mountonly` workflow (mounting the existing system without recreating
it), ReaR imports the ZFS pool with the correct altroot:

```
zpool import -R /mnt/local datapool
```

This makes all datasets with `canmount=on` mount automatically under
`/mnt/local/datapool`, `/mnt/local/datapool/backups`, etc.

## Configuration

### Automatic Disk Exclusion

ZFS pool member disks are automatically protected from the `AUTOEXCLUDE_DISKS`
mechanism. Even though ZFS member partitions have no traditional filesystem
(`fs` entry in `disklayout.conf`), their disks are recognized as "used" and
will not be excluded from the recovery layout.

You do not need to add any special configuration for this.

### Manual Exclusion of ZFS Components

To exclude a ZFS pool or dataset from backup and recovery, add the full
component name to `EXCLUDE_COMPONENTS` in `/etc/rear/local.conf`.

The component names follow the format `type:name`:

- ZFS pools: `zpool:<pool_name>`
- ZFS datasets: `zdataset:<dataset_path>`
- ZFS volumes: `zvol:<vol_path>`

Examples:

```
# Exclude an entire ZFS pool:
EXCLUDE_COMPONENTS+=( 'zpool:datapool' )

# Exclude a specific ZFS dataset:
EXCLUDE_COMPONENTS+=( 'zdataset:datapool/backups' )

# Exclude a ZFS volume:
EXCLUDE_COMPONENTS+=( 'zvol:datapool/swap' )
```

When you exclude a ZFS pool:
- The `zpool` line in `disklayout.conf` is commented out (the pool is not created during recovery)
- All dependent datasets are also excluded
- The pool's member disk partitions and disks are also excluded and will not be wiped or recreated

When you exclude a ZFS dataset:
- The `zdataset` line is commented out
- The pool is still created, but this dataset is not
- Child datasets (if any) are also excluded

To exclude a ZFS dataset's mountpoint from the backup (but still recreate the
empty dataset during recovery), use `EXCLUDE_MOUNTPOINTS`:

```
EXCLUDE_MOUNTPOINTS=( /datapool/backups )
```

This keeps the dataset definition in `disklayout.conf` but excludes its
contents from the backup.

### Encrypted Datasets

ZFS native encryption is partially supported. During `savelayout`, encryption
properties are recorded:

```
zdataset datapool datapool/encrypted /encrypted encryption=aes-256-gcm keylocation=prompt keyformat=passphrase
```

During recovery, datasets with `keylocation=prompt` require manual intervention.
The recovery will pause and prompt for the passphrase when creating the
encrypted dataset. Have your encryption passphrase available during recovery.

For unattended recovery, consider using `keylocation=file://` and backing up
the key file separately, or document the passphrase for manual entry.

## Recovery Workflow

### Standard Recovery

1. Boot from ReaR rescue media
2. Run `rear recover`
3. Confirm disk mappings when prompted
4. Confirm the disk layout (ZFS pools will be shown)
5. Wait for pool creation and backup restore
6. Confirm restored files and reboot

### Verifying ZFS After Recovery

After booting the recovered system, verify ZFS is healthy:

```
# Check pool status
sudo zpool status

# List datasets
sudo zfs list

# Verify mountpoints
df -h | grep zfs
```

### Troubleshooting

#### Pool Import Fails

If the pool fails to import during recovery:

```
# Try forcing import
zpool import -f datapool

# Check for missing devices
zpool import
```

#### Datasets Not Mounted

If datasets exist but are not mounted:

```
# Mount all datasets
zfs mount -a

# Or mount specific dataset
zfs mount datapool/backups
```

#### Wrong Mountpoint

If a dataset has the wrong mountpoint after recovery:

```
# Check current mountpoint
zfs get mountpoint datapool

# Fix it
zfs set mountpoint=/datapool datapool
```

## Layout File Format Reference

### zpool Line

```
zpool <pool_name> <topology> [ashift=N] [options=<device1>,<device2>,...]
```

- `<pool_name>`: Name of the ZFS pool
- `<topology>`: One of `stripe`, `mirror`, `raidz`, `raidz1`, `raidz2`,
  `raidz3`, `draid`, `draid1`, `draid2`, `draid3`
- `ashift=N`: (optional) Ashift value for pool creation
- `options=`: Comma-separated list of member device paths

Example:
```
zpool datapool raidz2 ashift=12 options=/dev/sdb1,/dev/sdc1,/dev/sdd1
```

### zdataset Line

```
zdataset <pool_name> <dataset_path> <mountpoint> [key=value ...]
```

- `<pool_name>`: Name of the parent pool
- `<dataset_path>`: Full dataset path (pool/dataset)
- `<mountpoint>`: Mount point path, `none`, or `legacy`
- Properties: `canmount`, `compression`, `encryption`, `keylocation`,
  `keyformat`, `quota`, `reservation`

Example:
```
zdataset datapool datapool/backups /datapool/backups canmount=on compression=lz4
```

### zvol Line

```
zvol <pool_name> <vol_path> <size> [volblocksize=N] [compression=alg]
```

- `<pool_name>`: Name of the parent pool
- `<vol_path>`: Full volume path (pool/volume)
- `<size>`: Volume size in bytes
- `volblocksize`: Block size for the volume
- `compression`: Compression algorithm

Example:
```
zvol datapool datapool/swap 4294967296 volblocksize=4096
```

## Known Limitations

1. **ZFS Root Not Supported**: Systems with `/` on ZFS cannot be recovered
   with this implementation. The root filesystem must be on ext4, xfs, or
   another traditional filesystem.

2. **No ZFS Snapshot Backup**: ZFS snapshots are not preserved or backed up.
   Use a ZFS-aware backup tool if you need snapshot history.

3. **Pool Properties Limited**: Only `ashift` is recorded. Other pool
   properties like `comment`, `failmode`, or feature flags are not preserved.

4. **No vdev Addition/Removal**: The vdev topology is fixed at pool creation.
   Adding or removing vdevs during recovery requires manual intervention.

5. **Legacy Mountpoints**: Datasets with `mountpoint=legacy` require manual
   mounting after recovery. Their `/etc/fstab` entries are preserved by the
   backup, but ReaR does not automatically mount them during recovery.

## Example: Recovery of a System with ZFS

Original system layout:
```
/dev/sda  - System disk (ext4 on /, /boot, /tmp)
/dev/sdb  - ZFS pool member
/dev/sdc  - ZFS pool member
/dev/sdd  - ZFS pool member

ZFS pool: datapool (raidz on sdb1, sdc1, sdd1)
Datasets:
  datapool           /datapool
  datapool/backups   /datapool/backups
```

Recovery steps:

1. Boot ReaR rescue media
2. `rear recover`
3. Confirm disk mapping (sda→sda, sdb→sdb, etc.)
4. Confirm layout file shows:
   ```
   zpool datapool raidz options=/dev/sdb1,/dev/sdc1,/dev/sdd1
   zdataset datapool datapool /datapool canmount=on
   zdataset datapool datapool/backups /datapool/backups canmount=on
   ```
5. Wait for:
   - Partitions created on sdb, sdc, sdd
   - Pool `datapool` created
   - Datasets created and mounted under /mnt/local/datapool
   - Backup restored
6. Reboot

After reboot, verify:
```
# zpool status datapool
# zfs list
# ls /datapool/backups
```
