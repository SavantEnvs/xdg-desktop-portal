/* Fuzz the on-disk permission store database (GVDB file) as read by
 * xdg-permission-store / xdg-document-portal through permission_db_new(). */
#include "config.h"

#include <glib.h>
#include <glib/gstdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>

#include "document-portal/permission-db.h"

static char *tmpdir;

int
LLVMFuzzerInitialize (int *argc, char ***argv)
{
  const char *base = getenv ("TMPDIR");
  char *tmpl = g_build_filename (base && *base ? base : "/tmp", "fuzz-permdb-XXXXXX", NULL);
  tmpdir = g_mkdtemp (tmpl);
  if (tmpdir == NULL)
    abort ();
  return 0;
}

static void
exercise_entry (PermissionDbEntry *entry)
{
  g_autoptr(GVariant) data = permission_db_entry_get_data (entry);
  g_autofree const char **apps = permission_db_entry_list_apps (entry);
  g_autoptr(GString) s = g_string_new ("");

  if (data)
    g_free (g_variant_print (data, TRUE));

  for (int i = 0; apps && apps[i]; i++)
    {
      g_autofree const char **perms = permission_db_entry_list_permissions (entry, apps[i]);
      const char *want[] = { "read", NULL };
      permission_db_entry_has_permission (entry, apps[i], "read");
      permission_db_entry_has_permissions (entry, apps[i], want);
      (void) perms;
    }
  permission_db_entry_print_string (entry, s);
}

int
LLVMFuzzerTestOneInput (const uint8_t *data, size_t size)
{
  g_autofree char *path = g_build_filename (tmpdir, "db", NULL);
  g_autoptr(GError) error = NULL;
  g_autoptr(PermissionDb) db = NULL;

  if (!g_file_set_contents (path, (const char *) data, size, NULL))
    abort ();

  db = permission_db_new (path, TRUE, &error);
  if (db != NULL)
    {
      g_auto(GStrv) ids = permission_db_list_ids (db);
      g_auto(GStrv) apps = permission_db_list_apps (db);
      g_autofree char *printed = permission_db_print (db);

      for (int i = 0; ids && ids[i]; i++)
        {
          g_autoptr(PermissionDbEntry) entry = permission_db_lookup (db, ids[i]);
          if (entry)
            exercise_entry (entry);
        }
      for (int i = 0; apps && apps[i]; i++)
        {
          g_auto(GStrv) by_app = permission_db_list_ids_by_app (db, apps[i]);
          (void) by_app;
        }

      /* Modify and re-serialize, as the permission store does on every write. */
      if (ids && ids[0])
        {
          g_autoptr(PermissionDbEntry) entry = permission_db_lookup (db, ids[0]);
          if (entry)
            {
              const char *perms[] = { "read", "write", NULL };
              g_autoptr(PermissionDbEntry) e2 =
                permission_db_entry_set_app_permissions (entry, "org.fuzz.App", perms);
              permission_db_set_entry (db, ids[0], e2);
            }
        }
      permission_db_update (db);
      {
        /* Borrowed: permission_db_get_content() returns the db's own gvdb_contents without a
         * ref (permission-db.c), as permission_db_save_content() uses it. */
        GBytes *content = permission_db_get_content (db);
        (void) g_bytes_get_size (content);
      }
    }

  g_unlink (path);
  return 0;
}
