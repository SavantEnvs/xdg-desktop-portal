/* Hand-written stand-in for meson's generated config.h (only the keys the
 * fuzzed sources read). Used by mayhem/build.sh; see mayhem/build.sh. */
#pragma once
#define _GNU_SOURCE 1
#define G_LOG_DOMAIN "xdg-desktop-portal"
#define GETTEXT_PACKAGE "xdg-desktop-portal"
#define PACKAGE_STRING "xdg-desktop-portal mayhem"
#define DATADIR "/usr/share"
#define LIBEXECDIR "/usr/libexec"
#define LOCALEDIR "/usr/share/locale"
#define SYSCONFDIR "/etc"
#define HAVE_SYS_STATFS_H 1
#define HAVE_SYS_VFS_H 1
#define HAVE_SYS_MOUNT_H 1
#define HAVE_SYS_XATTR_H 1
#define HAVE_LIBSYSTEMD 1
