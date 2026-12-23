# customize.sh - CMF Phone 1 Arch Installer (KernelSU / Magisk)
# Only installs the helper scripts. No downloads and no flashing happen here:
# the build (~40 GB) and the interactive fastboot steps are run later by you.

SKIPUNZIP=0

ui_print "- CMF Phone 1 Arch Installer"

set_perm "$MODPATH/install-cmf-arch.sh" 0 0 0755
set_perm "$MODPATH/system/bin/cmf-arch-install" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755

ui_print "- Nothing was downloaded or flashed."
ui_print " "
ui_print "  After reboot, run it interactively (it asks before every flash):"
ui_print "    Termux + root:      su -c cmf-arch-install"
ui_print "    Gentoo chroot:      bash /data/adb/modules/cmf_phone1_arch/install-cmf-arch.sh"
ui_print " "
ui_print "  Work dir: /data/local/tmp/cmf-arch (not /sdcard)."
ui_print "  The Action button shows checks and these commands."
