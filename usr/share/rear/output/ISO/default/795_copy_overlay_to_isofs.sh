# Copy overlay squashfs to ISO filesystem if present
# (created by pack/GNU/Linux/500_create_rear_overlay.sh)

test -f "$TMP_DIR/rear-overlay.sqsh" || return 0

Log "Adding overlay squashfs to ISO files"
ISO_FILES+=( "$TMP_DIR/rear-overlay.sqsh" )
