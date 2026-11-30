/* Fuzz how xdg-desktop-portal identifies the calling app (shared/xdp-app-info*.c):
 *   byte0 % 3 == 0: the app's flatpak-info metadata keyfile (/.flatpak-info, written
 *                   by the sandbox the app controls), parsed by xdp_app_info_flatpak_new()
 *                   incl. its [USB Devices] and entitlement lists, then queried through
 *                   the XdpAppInfo / XdpEntitlements API the portals use;
 *   byte0 % 3 == 1: /proc/PID/cgroup text, parsed by _xdp_app_info_snap_parse_cgroup_file();
 *   byte0 % 3 == 2: a systemd unit name (app-<id>-<random>.scope set by the launcher),
 *                   parsed by _xdp_app_info_host_parse_app_id_from_unit_name().
 * The last two are the test hooks upstream exports for tests/test-xdp-utils.c.
 *
 * The flatpak metadata is delivered through upstream's own test hook
 * (XDG_DESKTOP_PORTAL_TEST_APP_INFO_KIND=flatpak + ..._TEST_FLATPAK_METADATA), which
 * skips the /proc/PID/root lookup the daemon does for a real peer and then parses the
 * same keyfile groups. */
#include "config.h"

#include <gio/gio.h>
#include <glib/gstdio.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "xdp-app-info.h"
#include "xdp-app-info-flatpak-private.h"
#include "xdp-app-info-host-private.h"
#include "xdp-app-info-snap-private.h"
#include "xdp-entitlements.h"
#include "xdp-usb-query.h"
#include "xdp-utils.h"

#include <gio/gdesktopappinfo.h>

/* Desktop files the testing hook can resolve (it sets XDP_APP_INFO_FLAG_REQUIRE_GAPPINFO and,
 * unlike the daemon's real path, dereferences the NULL it gets when no desktop file exists;
 * the pytest suite always installs one). Written once, read-only afterwards. */
static const char *known_apps[] = { "org.example.App", "org.gnome.Platform", "org.fuzz.App", NULL };

static char *metadata_path;

int
LLVMFuzzerInitialize (int *argc, char ***argv)
{
  const char *base = getenv ("TMPDIR");
  char *tmpl = g_build_filename (base && *base ? base : "/tmp", "fuzz-appinfo-XXXXXX", NULL);
  char *dir = g_mkdtemp (tmpl);
  if (dir == NULL)
    abort ();
  metadata_path = g_build_filename (dir, "flatpak-info", NULL);
  {
    g_autofree char *apps = g_build_filename (dir, "share", "applications", NULL);
    g_autofree char *share = g_build_filename (dir, "share", NULL);
    if (g_mkdir_with_parents (apps, 0700) != 0)
      abort ();
    for (int i = 0; known_apps[i]; i++)
      {
        g_autofree char *name = g_strconcat (known_apps[i], ".desktop", NULL);
        g_autofree char *path = g_build_filename (apps, name, NULL);
        g_autofree char *content =
          g_strdup_printf ("[Desktop Entry]\nType=Application\nName=%s\nExec=true\n", known_apps[i]);
        if (!g_file_set_contents (path, content, -1, NULL))
          abort ();
      }
    g_setenv ("XDG_DATA_HOME", share, TRUE);
    g_setenv ("XDG_DATA_DIRS", share, TRUE);
  }
  g_setenv ("XDG_DESKTOP_PORTAL_TEST_APP_INFO_KIND", "flatpak", TRUE);
  g_setenv ("XDG_DESKTOP_PORTAL_TEST_FLATPAK_METADATA", metadata_path, TRUE);
  return 0;
}

/* xdp_app_info_flatpak_new_testing() g_assert()s that the metadata loads and carries a
 * valid [Application|Runtime] name and an [Instance] instance-id, and needs a desktop file
 * for that id (the daemon's real path returns an error for all of these cases), so inputs
 * violating that contract are rejected. */
static gboolean
meets_testing_contract (const char *data, size_t len)
{
  g_autoptr(GKeyFile) kf = g_key_file_new ();
  g_autofree char *id = NULL;
  g_autofree char *instance = NULL;
  const char *group = "Application";

  if (!g_key_file_load_from_data (kf, data, len, G_KEY_FILE_NONE, NULL))
    return FALSE;
  if (g_key_file_has_group (kf, "Runtime"))
    group = "Runtime";
  id = g_key_file_get_string (kf, group, "name", NULL);
  instance = g_key_file_get_string (kf, "Instance", "instance-id", NULL);
  if (id == NULL || !xdp_is_valid_app_id (id) || instance == NULL)
    return FALSE;
  {
    g_autofree char *desktop_id = g_strconcat (id, ".desktop", NULL);
    g_autoptr(GDesktopAppInfo) info = g_desktop_app_info_new (desktop_id);
    return info != NULL;
  }
}

static int
fuzz_flatpak (const char *data, size_t len)
{
  g_autoptr(XdpAppInfo) app_info = NULL;
  g_autoptr(GError) error = NULL;
  XdpEntitlements *ent;
  int pidfd = -1;

  if (!meets_testing_contract (data, len))
    return -1;
  if (!g_file_set_contents (metadata_path, data, len, NULL))
    abort ();

  app_info = xdp_app_info_flatpak_new (":1.42", 0, &pidfd, &error);
  if (app_info == NULL)
    return 0;

  (void) xdp_app_info_get_id (app_info);
  (void) xdp_app_info_get_instance (app_info);
  (void) xdp_app_info_get_engine (app_info);
  (void) xdp_app_info_has_network (app_info);
  (void) xdp_app_info_is_host (app_info);
  (void) xdp_app_info_is_valid_sub_app_id (app_info, "org.example.App.Sub");

  ent = xdp_app_info_get_entitlements (app_info);
  if (ent)
    {
      const GPtrArray *queries = xdp_entitlements_get_usb_queries (ent);
      for (guint i = 0; queries && i < queries->len; i++)
        {
          XdpUsbQuery *q = g_ptr_array_index (queries, i);
          (void) q->rules->len;
        }
    }

  return 0;
}

static int
fuzz_cgroup (const char *data, size_t len)
{
  gboolean is_snap = FALSE;
  FILE *f;

  if (len == 0)
    return -1;
  f = fmemopen ((void *) data, len, "r");
  if (f == NULL)
    abort ();
  _xdp_app_info_snap_parse_cgroup_file (f, &is_snap);
  fclose (f);
  return 0;
}

static int
fuzz_unit_name (const char *data, size_t len)
{
  g_autofree char *unit = g_strndup (data, len);
  g_autofree char *app_id = NULL;

  /* Contract: the caller only passes units of the "app-" namespace (g_assert in the parser). */
  if (!g_str_has_prefix (unit, "app-"))
    return -1;
  app_id = _xdp_app_info_host_parse_app_id_from_unit_name (unit);
  return 0;
}

int
LLVMFuzzerTestOneInput (const uint8_t *data, size_t size)
{
  if (size < 1)
    return -1;
  switch (data[0] % 3)
    {
    case 0:
      return fuzz_flatpak ((const char *) data + 1, size - 1);
    case 1:
      return fuzz_cgroup ((const char *) data + 1, size - 1);
    default:
      return fuzz_unit_name ((const char *) data + 1, size - 1);
    }
}
