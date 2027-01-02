// SPDX-License-Identifier: MIT
// The C ABI of ePhoneDiscord.framework, which links Discord's Social SDK.
// The GPL app only dlopens this framework, so the app never links the SDK.
//
// Adapted from ARMSX3's ios/discord/discord_bridge.h (MIT).
// Copyright (c) 2026 ARMSX2 contributors
// Copyright (c) 2026 ePhone contributors
//
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
// documentation files (the "Software"), to deal in the Software without restriction, including without limitation
// the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and
// to permit persons to whom the Software is furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all copies or substantial portions
// of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
// WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
// COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
// OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Every call comes from the main thread, which also pumps. Returned strings are malloc'd; free them with
// ephone_discord_free.

// Status values.
enum {
	EPHONE_DISCORD_DISCONNECTED = 1,
	EPHONE_DISCORD_CONNECTING = 3,
	EPHONE_DISCORD_CONNECTED = 4,
	EPHONE_DISCORD_FAILED = 5,
};

// A saved sign-in connects at once, refreshing first when it expires within a day; an empty access token only creates
// the client and waits for ephone_discord_authorize. expires_at is Unix seconds.
void ephone_discord_start(const char* access_token, const char* refresh_token, int64_t expires_at);
void ephone_discord_authorize(void);
// Tokens a sign-in or a refresh just produced, once: access \x1F refresh \x1F expiry in Unix seconds; "" otherwise.
char* ephone_discord_take_token(void);
int ephone_discord_status(void);
// The last error, or "". A sign-in Discord no longer accepts, even after a refresh, reads "token expired".
char* ephone_discord_error(void);
// A failed Rich Presence update since the previous call, or "". Each different error is returned once.
char* ephone_discord_take_presence_error(void);
// Shows ePhone on Discord. system_name is the running phone system; started is the Unix time in seconds it started.
void ephone_discord_set_activity(const char* system_name, int64_t started);
void ephone_discord_clear_activity(void);
// The signed-in user: name \x1F avatar URL, or "" before Ready.
char* ephone_discord_self(void);
void ephone_discord_free(char* text);
void ephone_discord_pump(void);
void ephone_discord_stop(void);

#ifdef __cplusplus
}
#endif
