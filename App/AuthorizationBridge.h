// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef NTFSDARWIN_AUTHORIZATION_BRIDGE_H
#define NTFSDARWIN_AUTHORIZATION_BRIDGE_H

#include <Security/Authorization.h>
#include <stdio.h>

OSStatus ntfsdarwin_execute_authorized(AuthorizationRef authorization, const char *helper,
                                       char *const *arguments, FILE **output);

#endif
