/*
 * Tells whether the system keeps this program from every network
 *
 * Copyright 2026 the BrokeMyArm contributors
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with this library; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301, USA
 */

#ifndef __WINE_WINE_OFFLINE_H
#define __WINE_WINE_OFFLINE_H

#include <string.h>
#include <winsock2.h>

/* TRUE in a sandbox without internet. The Mac's adapters are up and have addresses there, but the system
 * refuses every connection, so for the program it's the same as if the cable was out.
 *
 * This only asks for a route to an address that nobody has (RFC 5737). Connecting a UDP socket sends nothing. */
static inline BOOL is_network_refused(void)
{
    struct sockaddr_in addr;
    BOOL refused = FALSE;
    WSADATA data;
    SOCKET s;

    if (WSAStartup( MAKEWORD( 2, 2 ), &data )) return FALSE;
    if ((s = socket( AF_INET, SOCK_DGRAM, 0 )) != INVALID_SOCKET)
    {
        memset( &addr, 0, sizeof(addr) );
        addr.sin_family = AF_INET;
        addr.sin_port = htons( 9 );
        addr.sin_addr.S_un.S_addr = htonl( 0xc0000201 ); /* 192.0.2.1 */
        refused = connect( s, (struct sockaddr *)&addr, sizeof(addr) ) && WSAGetLastError() == WSAEACCES;
        closesocket( s );
    }
    WSACleanup();
    return refused;
}

#endif /* __WINE_WINE_OFFLINE_H */
