// SPDX-License-Identifier: MIT
// Discord's Social SDK behind a plain C ABI for ePhone. The licence notice is in discord_bridge.h.
// Adapted from ARMSX3's ios/discord/discord_bridge.cpp (MIT), Copyright (c) 2026 ARMSX2 contributors.

#include "discord_bridge.h"

#include <os/log.h>

#include <cstdlib>
#include <cstring>
#include <ctime>
#include <memory>
#include <optional>
#include <string>

// The wrapper's method bodies compile only where this is defined, in exactly one translation unit.
#define DISCORDPP_IMPLEMENTATION
#include <discordpp.h>

namespace
{
	constexpr uint64_t application_id = 1588691213157146686ULL;

	constexpr char field_sep = '\x1F';

	// Discord accepts details between 2 and 128 bytes. Leave room for "Running ".
	constexpr size_t max_system_bytes = 110;

	// Rich Presence asset key from the Discord Developer Portal (Rich Presence -> Art Assets).
	constexpr const char* large_image_key = "ephone_icon";

	struct activity_request
	{
		std::string system_name;
		int64_t started = 0;
	};

	// A sign-in is refreshed when it has less than this left, so a session never runs into the expiry.
	constexpr int64_t refresh_margin_seconds = 24 * 60 * 60;

	struct bridge_state
	{
		std::shared_ptr<discordpp::Client> client;
		// Bumped for every client, so a callback from a stopped one changes nothing.
		uint64_t generation = 0;
		int status = EPHONE_DISCORD_DISCONNECTED;
		bool ready = false;
		std::string refresh_token;
		// One refresh per client after a rejected connect; a second rejection means signing in again.
		bool refreshed = false;
		// Tokens for the app to keep, taken once.
		std::string fresh_tokens;
		std::string error;
		// A failed presence update, handed to the app once; repeated identical failures are dropped.
		std::string presence_error;
		std::string last_presence_error;
		// Replayed on every Ready, since a reconnect starts with no activity; nullopt with requested set means clear.
		bool requested = false;
		std::optional<activity_request> wanted;
	};

	bridge_state& state()
	{
		static bridge_state s;
		return s;
	}

	os_log_t log_handle()
	{
		static os_log_t handle = os_log_create("com.ephone.app", "Discord");
		return handle;
	}

	char* copy_out(const std::string& text)
	{
		char* out = static_cast<char*>(std::malloc(text.size() + 1));
		if (out)
		{
			std::memcpy(out, text.c_str(), text.size() + 1);
		}
		return out;
	}

	std::string from_c(const char* text)
	{
		return text ? std::string(text) : std::string();
	}

	// Cuts on a UTF-8 character boundary so Discord never receives a broken string.
	std::string limit_utf8(const std::string& text, size_t max_bytes)
	{
		if (text.size() <= max_bytes)
		{
			return text;
		}
		size_t end = max_bytes;
		while (end > 0 && (static_cast<unsigned char>(text[end]) & 0xC0) == 0x80)
		{
			--end;
		}
		return text.substr(0, end);
	}

	// Ready is the only state where presence and relationships work, so Connected still reads as connecting.
	int bridge_status(discordpp::Client::Status status)
	{
		switch (status)
		{
		case discordpp::Client::Status::Disconnected:
		case discordpp::Client::Status::Disconnecting:
			return EPHONE_DISCORD_DISCONNECTED;
		case discordpp::Client::Status::Connecting:
		case discordpp::Client::Status::Connected:
		case discordpp::Client::Status::Reconnecting:
		case discordpp::Client::Status::HttpWait:
			return EPHONE_DISCORD_CONNECTING;
		case discordpp::Client::Status::Ready:
			return EPHONE_DISCORD_CONNECTED;
		default:
			return EPHONE_DISCORD_FAILED;
		}
	}

	// Discord hands back an avatar hash; accounts without one get a default keyed off the id.
	std::string avatar_url(uint64_t user_id, const std::optional<std::string>& hash)
	{
		if (hash && !hash->empty())
		{
			return "https://cdn.discordapp.com/avatars/" + std::to_string(user_id) + "/" + *hash + ".png?size=128";
		}
		return "https://cdn.discordapp.com/embed/avatars/" + std::to_string((user_id >> 22) % 6) + ".png";
	}

	bool current(uint64_t generation)
	{
		return state().client && state().generation == generation;
	}

	void apply_activity(const activity_request& want)
	{
		discordpp::Activity activity{};
		activity.SetType(discordpp::ActivityTypes::Playing);
		activity.SetName("ePhone");

		std::string system = want.system_name;
		if (system.empty())
		{
			system = "a phone";
		}
		system = limit_utf8(system, max_system_bytes);
		activity.SetDetails(std::string("Running ") + system);
		activity.SetState(std::string("In ePhone"));

		discordpp::ActivityAssets assets{};
		assets.SetLargeImage(std::string(large_image_key));
		assets.SetLargeText(std::string("ePhone"));
		activity.SetAssets(assets);

		if (want.started > 0)
		{
			discordpp::ActivityTimestamps timestamps{};
			// Discord's timestamp is milliseconds, while the app passes Unix seconds.
			timestamps.SetStart(static_cast<uint64_t>(want.started) * 1000);
			activity.SetTimestamps(timestamps);
		}

		const uint64_t generation = state().generation;
		state().client->UpdateRichPresence(activity, [generation](discordpp::ClientResult result)
		{
			if (!current(generation))
			{
				return;
			}
			bridge_state& st = state();
			if (result.Successful())
			{
				st.last_presence_error.clear();
				return;
			}
			const std::string message = result.Error();
			os_log_error(log_handle(), "presence update failed: %{private}s", message.c_str());
			// One report per different failure; the app may retry the same status once.
			if (message != st.last_presence_error)
			{
				st.last_presence_error = message;
				st.presence_error = message;
			}
		});
	}

	void apply_wanted()
	{
		bridge_state& s = state();
		if (!s.requested || !s.client || !s.ready)
		{
			return;
		}
		if (s.wanted)
		{
			apply_activity(*s.wanted);
		}
		else
		{
			s.client->ClearRichPresence();
			s.last_presence_error.clear();
		}
	}

	void keep_tokens(const std::string& access, const std::string& refresh, int32_t expires_in)
	{
		bridge_state& s = state();
		s.refresh_token = refresh;
		const int64_t expires_at = static_cast<int64_t>(std::time(nullptr)) + expires_in;
		s.fresh_tokens = access + field_sep + refresh + field_sep + std::to_string(expires_at);
	}

	void connect_with(const std::string& access)
	{
		const uint64_t generation = state().generation;
		state().client->UpdateToken(discordpp::AuthorizationTokenType::Bearer, access, [generation](discordpp::ClientResult result)
		{
			if (!current(generation))
			{
				return;
			}
			if (result.Successful())
			{
				state().client->Connect();
			}
			else
			{
				// Only Discord refusing the token ends the saved sign-in; a network error is retried.
				const bool refused = result.Type() == discordpp::ErrorType::HTTPError && !result.Retryable();
				state().error = refused ? "token expired" : "connect failed";
			}
		});
	}

	// Without a refresh token, or when Discord refuses it, the user has to sign in again.
	void refresh_and_connect()
	{
		bridge_state& s = state();
		if (s.refresh_token.empty())
		{
			s.error = "token expired";
			return;
		}
		s.refreshed = true;
		const uint64_t generation = s.generation;
		s.client->RefreshToken(application_id, s.refresh_token,
			[generation](discordpp::ClientResult result, std::string access, std::string refresh, discordpp::AuthorizationTokenType, int32_t expires_in, std::string)
		{
			if (!current(generation))
			{
				return;
			}
			if (!result.Successful())
			{
				os_log_error(log_handle(), "refresh failed: %{private}s", result.Error().c_str());
				// Only Discord refusing the refresh token ends the sign-in; without a network the app tries again later.
				const bool refused = result.Type() == discordpp::ErrorType::HTTPError && !result.Retryable();
				state().error = refused ? "token expired" : "refresh failed";
				return;
			}
			state().error.clear();
			keep_tokens(access, refresh, expires_in);
			connect_with(access);
		});
	}
}

extern "C" {

void ephone_discord_start(const char* access_token, const char* refresh_token, int64_t expires_at)
{
	bridge_state& s = state();
	if (s.client)
	{
		return;
	}

	s.client = std::make_shared<discordpp::Client>();
	s.generation++;
	s.client->SetApplicationId(application_id);
	s.error.clear();
	s.presence_error.clear();
	s.last_presence_error.clear();
	s.refresh_token = from_c(refresh_token);
	s.refreshed = false;
	const uint64_t generation = s.generation;

	s.client->SetStatusChangedCallback([generation](discordpp::Client::Status status, discordpp::Client::Error, int32_t code)
	{
		if (!current(generation))
		{
			return;
		}
		bridge_state& st = state();
		st.status = bridge_status(status);
		st.ready = status == discordpp::Client::Status::Ready;
		if (st.ready)
		{
			st.error.clear();
			apply_wanted();
		}
		else if (status == discordpp::Client::Status::Disconnected && code != 0)
		{
			os_log_error(log_handle(), "disconnected (%d)", code);
			// An expired or revoked token surfaces here, not in UpdateToken.
			if (!st.refreshed)
			{
				refresh_and_connect();
			}
			else
			{
				st.error = "disconnected (" + std::to_string(code) + ")";
			}
		}
	});

	s.client->SetTokenExpirationCallback([generation]()
	{
		if (current(generation))
		{
			state().refreshed = false;
			refresh_and_connect();
		}
	});

	const std::string access = from_c(access_token);
	if (access.empty())
	{
		return;
	}
	if (!s.refresh_token.empty() && expires_at - static_cast<int64_t>(std::time(nullptr)) < refresh_margin_seconds)
	{
		refresh_and_connect();
	}
	else
	{
		connect_with(access);
	}
}

void ephone_discord_authorize(void)
{
	bridge_state& s = state();
	if (!s.client)
	{
		return;
	}
	s.error.clear();
	const uint64_t generation = s.generation;

	// PKCE, so a second app claiming the scheme cannot redeem the code.
	auto verifier = s.client->CreateAuthorizationCodeVerifier();

	discordpp::AuthorizationArgs args{};
	args.SetClientId(application_id);
	args.SetScopes(discordpp::Client::GetDefaultPresenceScopes());
	args.SetCodeChallenge(verifier.Challenge());

	s.client->Authorize(args, [generation, verifier](discordpp::ClientResult result, std::string code, std::string redirect_uri)
	{
		if (!current(generation))
		{
			return;
		}
		if (!result.Successful())
		{
			state().error = result.Error();
			return;
		}
		state().client->GetToken(application_id, code, verifier.Verifier(), redirect_uri,
			[generation](discordpp::ClientResult token_result, std::string access, std::string refresh, discordpp::AuthorizationTokenType, int32_t expires_in, std::string)
		{
			if (!current(generation))
			{
				return;
			}
			if (!token_result.Successful())
			{
				state().error = token_result.Error();
				return;
			}
			state().refreshed = false;
			keep_tokens(access, refresh, expires_in);
			connect_with(access);
		});
	});
}

char* ephone_discord_take_token(void)
{
	std::string out;
	out.swap(state().fresh_tokens);
	return copy_out(out);
}

int ephone_discord_status(void)
{
	return state().status;
}

char* ephone_discord_error(void)
{
	return copy_out(state().error);
}

char* ephone_discord_take_presence_error(void)
{
	std::string out;
	out.swap(state().presence_error);
	return copy_out(out);
}

void ephone_discord_set_activity(const char* system_name, int64_t started)
{
	bridge_state& s = state();
	const activity_request next{from_c(system_name), started};
	if (!s.wanted || s.wanted->system_name != next.system_name || s.wanted->started != next.started)
	{
		s.last_presence_error.clear();
	}
	s.wanted = next;
	s.requested = true;
	// Before Ready the request waits for the status callback, which replays it.
	apply_wanted();
}

void ephone_discord_clear_activity(void)
{
	bridge_state& s = state();
	s.wanted.reset();
	s.last_presence_error.clear();
	s.requested = true;
	apply_wanted();
}

char* ephone_discord_self(void)
{
	bridge_state& s = state();
	if (!s.client || !s.ready)
	{
		return copy_out("");
	}
	const auto me = s.client->GetCurrentUserV2();
	if (!me)
	{
		return copy_out("");
	}
	return copy_out(me->DisplayName() + field_sep + avatar_url(me->Id(), me->Avatar()));
}

void ephone_discord_free(char* text)
{
	std::free(text);
}

void ephone_discord_pump(void)
{
	discordpp::RunCallbacks();
}

void ephone_discord_stop(void)
{
	bridge_state& s = state();
	if (!s.client)
	{
		return;
	}
	s.client->Disconnect();
	s.client.reset();
	s.ready = false;
	s.status = EPHONE_DISCORD_DISCONNECTED;
	s.refresh_token.clear();
	s.fresh_tokens.clear();
	s.presence_error.clear();
	s.last_presence_error.clear();
	s.requested = false;
	s.wanted.reset();
}

}
