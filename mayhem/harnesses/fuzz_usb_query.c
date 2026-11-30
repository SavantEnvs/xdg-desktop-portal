/* Fuzz the USB device query parser applied to app-supplied device lists
 * (flatpak metadata [USB Devices] enumerable/hidden-devices, the Usb portal). */
#include <glib.h>
#include <stdint.h>
#include <string.h>

#include "shared/xdp-usb-query.h"

int
LLVMFuzzerTestOneInput (const uint8_t *data, size_t size)
{
  g_autofree char *str = NULL;
  XdpUsbQueryType type;
  XdpUsbQuery *query;

  if (size < 1)
    return -1;
  type = (data[0] & 1) ? XDP_USB_QUERY_TYPE_ENUMERABLE : XDP_USB_QUERY_TYPE_HIDDEN;
  /* The parser takes a NUL-terminated C string (from a GKeyFile value). */
  str = g_strndup ((const char *) data + 1, size - 1);

  query = xdp_usb_query_from_string (type, str);
  if (query)
    {
      g_assert (query->rules != NULL);
      xdp_usb_query_free (query);
    }
  return 0;
}
