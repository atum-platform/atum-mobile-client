"""Disposable two-origin HTTP fixture for ProviderDirectIntakeTests."""

import datetime
import json
import socket
import sys
import threading
import urllib.request
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

WIRE = json.loads(Path(__file__).with_name("provider-direct-intake-v1.json").read_text())
RECOVERY = WIRE["room_pending_recovery"]
PROFILE = WIRE["authority_request"]["profile"]
BINDING = WIRE["authority_response"]["binding"]
VERSION = BINDING["app_version_id"]
INITIATION = BINDING["initiation_id"]
PRELINKED = "22222222-2222-4222-8222-222222222223"
RELINKED = "22222222-2222-4222-8222-222222222224"
CONFIRM_RETRY = "22222222-2222-4222-8222-222222222225"
ROOM = WIRE["room_response"]["room_id"]
ACCOUNT = "fixture-atum-account"
PROVIDER_SERVICE = "fixture-provider-server"
GRANTS = {slug: f"{index:x}" * 42 + "A" for index, slug in enumerate(
    ("moon", "novel", "expired", "wrong-origin", "wrong-binding", "unknown-schema",
     "redirect", "refresh-drift", "platform-origin", "prelinked", "manifest-mismatch", "noncanonical-token"))}
GRANTS["moon"] = WIRE["authority_response"]["token"]
RECEIPT = WIRE["provider_complete"]["receipt"]
ATUM = "/api/matrix/v1/apps"
PROVIDER = "/api/atum/native-intake/v1"
LOCALE = "vi"
TERMINAL_START = "--terminal-start" in sys.argv
CONFIRM_RECOVERY = "--confirm-recovery" in sys.argv
FIELDS = WIRE["moon_form"]["fields"]
NOVEL = WIRE["alternate_form"]


def bot(slug):
    guest = slug == "skinexa"
    active = slug == "moon"
    return dict(v=1, user_id=f"@app-{slug}:atumplatform.com", handle=f"{slug}_bot", display_name=slug,
                avatar=dict(url="https://example.invalid/bot.png", sha256="0" * 64), device_generation=1,
                device=dict(device_id="FIXTURE", ed25519="A" * 43, curve25519="B" * 43) if active else None,
                state="active" if active else "starting", groups=False, consent="required",
                disclosure_version={"moon": 3, "andy": 2}.get(slug, 1),
                open_route_id="chat", open_shared_memory=False, purchase_route_id="purchase",
                transport_mode="bot_api" if active else "legacy_turn", guest_enabled=guest,
                direct_profile="atum.turn-memory/2" if guest else "atum.turn-memory/1")


def draft(slug):
    registered_ids = {"moon": "00000000-0000-4000-8000-000000000002",
                      "andy": "00000000-0000-4000-8000-000000000003",
                      "skinexa": "337ead93-5add-4977-b4c9-88a6cdc531bc"}
    app_id = registered_ids.get(slug, str(uuid.uuid5(uuid.NAMESPACE_DNS, slug)))
    app = dict(app=slug, app_id=app_id, app_version_id=version(slug), name={"en": slug}, subtitle=None,
               description=None, icon=None, accent=None, affiliation=None, verified=True, availability="available",
               roster_default=True, roster_order=1, supported_modes=["direct"], has_surface=True,
               link=dict(mode="external_account", state="never_linked"))
    if slug not in {"moon", "andy"}:
        app["terms_url"] = f"https://{slug}.example.invalid/terms"
    if slug in GRANTS:
        app["intake_profile"] = PROFILE
    if slug in registered_ids:
        app["bot"] = bot(slug)
    return app


def version(slug):
    return NOVEL["binding"]["app_version_id"] if slug == "novel" else VERSION


def locale(slug):
    return NOVEL["locale"] if slug == "novel" else LOCALE


def stamp(value):
    return value.isoformat(timespec="milliseconds").replace("+00:00", "Z")


class Wire(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.route()

    def do_POST(self):
        self.route()

    def route(self):
        length = int(self.headers.get("Content-Length", 0))
        try:
            assert self.headers.get("Cookie") is None
            assert self.headers.get("Proxy-Authorization") is None
            assert not self.path.partition("?")[2]
            body = json.loads(self.rfile.read(length)) if length else None
            auth = self.headers.get("Authorization")
            if self.server is atum:
                self.atum(body, auth)
            else:
                self.provider(body, auth)
        except (AssertionError, ValueError) as failure:
            errors.append(str(failure) or self.path)
            self.reply(400, {"error": "invalid_request"})

    def reply(self, status, data, **headers):
        encoded = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(encoded)))
        self.send_header("Cache-Control", "no-store")
        for key, value in headers.items():
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(encoded)

    def lose_response(self):
        self.close_connection = True
        self.connection.shutdown(socket.SHUT_RDWR)

    def atum(self, body, auth):
        global moon_consent, moon_connecting, moon_linked, moon_room_bound, moon_waiting, moon_connect_id
        if self.path == "/fixture/evidence":
            return self.reply(200, dict(errors=errors, requests=atum_requests, provider_requests=provider_requests,
                                        moon_writes=moon_writes, completion_attempts=completion_attempts,
                                        provider_backchannel=backchannel_count, legacy_posts=legacy_posts,
                                        start_requests=start_requests))
        if self.path in {"/api/platform/apps/intake/verify", "/api/platform/apps/intake/complete"}:
            return self.backchannel(body, auth, self.path.endswith("/complete"))

        assert auth == f"Bearer {ACCOUNT}", "platform authorization"
        assert body is None or "values" not in body, "form body reached platform"
        atum_requests.append(f"{self.command} {self.path}")
        if self.path == ATUM:
            assert self.command == "GET" and body is None
            return self.reply(200, dict(profile="atum.app-catalog/1",
                              apps=[draft(slug) for slug in [*GRANTS, "andy", "skinexa"]]
                              + [dict(draft("unknown"), intake_profile="atum.app-intake-direct/99")]))
        slug, _, path = self.path.removeprefix(ATUM + "/").partition("/")
        if path == "bot":
            assert self.command == "GET" and body is None and slug in {"moon", "andy", "skinexa"}
            descriptor = bot(slug)
            linked = slug == "moon" and moon_linked
            accepted = slug == "moon" and moon_consent
            status = dict(profile="atum.app-bot-status/1", bot=descriptor, room_id=ROOM if linked and moon_room_bound else None,
                consent=dict(state="accepted" if accepted else "required",
                             disclosure_version=descriptor["disclosure_version"], locale=LOCALE if accepted else None,
                             accepted_at="2026-12-04T00:00:00Z" if accepted else None),
                link=dict(state="linked" if linked else "never_linked", ready=linked, available=True))
            if slug == "skinexa":
                status["guest"] = dict(enabled=True, state="start_required")
            return self.reply(200, status)
        if path == "bot/consent":
            assert self.command == "POST" and slug == "moon" and body == {"disclosure_version": 3, "locale": LOCALE}
            moon_consent = True
            return self.reply(200, dict(profile="atum.app-bot-status/1", bot=bot(slug), room_id=None,
                consent=dict(state="accepted", disclosure_version=3, locale=LOCALE,
                             accepted_at="2026-12-04T00:00:00Z"),
                link=dict(state="never_linked", ready=False, available=True)))
        if path == "connect":
            assert self.command == "POST" and moon_consent and set(body) == {"redirect_uri"}
            assert body["redirect_uri"].startswith("https://api.atumplatform.com/atum/app-link/")
            moon_connecting = True
            if CONFIRM_RECOVERY and f"POST {self.path}/confirm" in atum_requests:
                moon_connect_id = CONFIRM_RETRY
            return self.reply(200, dict(authorize_url="https://api.atumplatform.com/link/start", initiation_id=moon_connect_id))
        if path == "connect/confirm":
            assert self.command == "POST" and moon_connecting and body["initiation_id"] == moon_connect_id
            assert body["confirmation"] and body["return_code"] == "C" * 43
            if CONFIRM_RECOVERY and moon_connect_id == INITIATION:
                return self.reply(503, {"error": "matrix_503"})
            moon_linked = True
            moon_waiting = True
            if CONFIRM_RECOVERY:
                return self.lose_response()
            return self.reply(200, dict(status="confirmed"))
        if path == "bot/intake/setup":
            assert self.command == "GET" and body is None and slug in GRANTS
            connect, waiting, ready = WIRE["setup_responses"]
            if slug == "moon":
                if not moon_linked:
                    return self.reply(200, connect)
                if moon_waiting:
                    moon_waiting = False
                    return self.reply(200, waiting)
            initiation = current_initiation(slug)
            return self.reply(200, dict(ready, app_version_id=version(slug), initiation_id=initiation))
        if path == "bot/start":
            assert self.command == "POST" and slug == "moon" and backchannel_count == 1
            request_id = body["requestId"]
            assert request_id == str(uuid.UUID(request_id)) and request_id != INITIATION
            start_requests.append(request_id)
            core = dict(requestId=request_id, appVersion=VERSION)
            if TERMINAL_START:
                if request_id == start_requests[0]:
                    assert body == dict(RECOVERY["first_start"], requestId=request_id, appVersion=VERSION)
                    return self.reply(200, RECOVERY["terminal_start_response"])
                assert request_id == start_requests[1], "ambiguous Start must reuse its UUID"
                if len(start_requests) == 2:
                    assert body == dict(RECOVERY["new_start"], requestId=request_id, appVersion=VERSION)
                    return self.lose_response()
                if body == core:
                    assert body == dict(RECOVERY["ambiguous_start_retry"], requestId=request_id, appVersion=VERSION)
            else:
                assert request_id == start_requests[0], "Start continuation must reuse its UUID"
            if body == core:
                return self.reply(200, RECOVERY["start_response"])
            assert body == dict(RECOVERY["start_continuation"], requestId=request_id, appVersion=VERSION)
            moon_room_bound = True
            return self.reply(200, RECOVERY["start_ready_response"])
        if path == "connection":
            assert self.command == "GET" and body is None
            return self.reply(200, dict(connection=dict(state="linked", connectionRequired=False,
                available=True, readiness="ready"), initiation=dict(step="consumed", initiation_id=INITIATION),
                app=dict(slug=slug)))
        if path == "manifest":
            assert self.command == "GET" and body is None and slug in GRANTS
            origin = "https://api.atumplatform.com" if slug == "platform-origin" else provider_origin
            manifest = dict(profile="atum.remote-app-manifest/1", app=dict(slug=slug, app_version_id=version(slug)),
                            launch=None, routes=[])
            if self.headers.get("Atum-App-Intake-Profile") == PROFILE:
                manifest["intake_profile"] = PROFILE if slug != "manifest-mismatch" else "atum.app-intake-direct/9"
            return self.reply(200, dict(profile="atum.app-workspace/1",
                descriptor=dict(app=slug, app_version_id=version(slug)), manifest=manifest,
                web_origin=origin, network_origins=[]))
        if path == "bot/intake/authority":
            assert self.command == "POST" and slug in GRANTS
            assert slug != "moon" or moon_linked, "intake requires a consumed link"
            initiation = current_initiation(slug)
            if body["initiation_id"] != initiation:
                return self.reply(403, {"error": "intake_authority_invalid"})
            assert body == dict(WIRE["authority_request"], app_version_id=version(slug),
                                initiation_id=initiation, locale=locale(slug))
            now = datetime.datetime.now(datetime.timezone.utc)
            issued = now - datetime.timedelta(seconds=120 if slug == "expired" else 1)
            expires = issued + datetime.timedelta(seconds=60)
            origin = "https://unregistered.example.invalid" if slug == "wrong-origin" else provider_origin
            answer = dict(WIRE["authority_response"], origin=origin, token=GRANTS[slug],
                          issued_at=stamp(issued), expires_at=stamp(expires))
            if slug == "novel":
                answer["binding"] = NOVEL["binding"]
            if slug == "prelinked":
                answer["binding"] = dict(BINDING, initiation_id=initiation, link_epoch=3 if initiation == PRELINKED else 4)
            if slug == "noncanonical-token":
                answer["token"] = "A" * 42 + "B"
            if slug == "refresh-drift" and atum_requests.count(f"POST {self.path}") > 1:
                answer["binding"] = dict(BINDING, link_epoch=13)
            return self.reply(200, answer)
        if path == "bot/intake/complete":
            return self.complete(body, slug)
        if path == "bot/intake":
            if self.command == "POST" and slug == "legacy":
                legacy_posts.append(auth)
                return self.reply(401, {"error": "matrix_401"})
            if self.command == "POST" and slug == "cutover":
                return self.reply(409, {"error": "direct_intake_required", "action": "upgrade_client"})
            assert self.command == "GET" and body is None and slug in {"andy", "skinexa"}
            return self.reply(200, dict(complete=True, missing=[], fields=[]))
        raise AssertionError("unexpected platform route")

    def backchannel(self, body, auth, attest):
        global backchannel_count
        assert auth == f"Bearer {PROVIDER_SERVICE}" and self.command == "POST"
        assert body == WIRE["provider_request"]
        if not attest:
            return self.reply(200, dict(WIRE["provider_verification"], origin=provider_origin))
        backchannel_count += 1
        return self.reply(200, WIRE["provider_attestation"])

    def complete(self, body, slug):
        global completion_attempts
        assert self.command == "POST" and slug == "moon"
        assert body == RECOVERY["redeem_after_start"]
        if backchannel_count != 1:
            return self.reply(403, {"error": "intake_authority_invalid"})
        completion_attempts += 1
        if completion_attempts == 1 and not TERMINAL_START:
            return self.lose_response()
        if not moon_room_bound:
            return self.reply(409, WIRE["room_pending"])
        return self.reply(200, WIRE["room_response"])

    def provider(self, body, auth):
        global moon_writes
        assert self.path == PROVIDER, "provider path"
        slug = next((key for key, value in GRANTS.items() if auth == f"Bearer {value}"), None)
        assert slug is not None, "provider authorization"
        assert self.headers.get("Accept-Language") == locale(slug)
        provider_requests.append(f"{self.command} {slug}")
        if slug == "wrong-binding":
            return self.reply(200, dict(WIRE["moon_form"], binding=dict(BINDING, link_epoch=13)))
        if slug == "unknown-schema":
            return self.reply(200, dict(WIRE["moon_form"], fields=[dict(FIELDS[0], type="html")]))
        if slug == "redirect":
            return self.reply(307, {}, Location="https://api.atumplatform.com/fixture/redirect-target")
        if slug == "novel":
            if self.command == "GET":
                return self.reply(200, NOVEL)
            assert body == dict(profile=PROFILE, schema_revision="alternate-1", values={"focus": "study"})
            changed = [dict(NOVEL["fields"][0], label="Choose your focus", options=[dict(value="work", label="Work")]),
                       dict(name="due_date", type="date", label="Due date", required=True)]
            return self.reply(409, dict(NOVEL, schema_revision="alternate.2", fields=changed))
        assert slug == "moon"
        self.call_backchannel(attest=False)
        if self.command == "GET":
            if backchannel_count:
                return self.reply(200, WIRE["provider_complete"])
            return self.reply(200, WIRE["moon_form"])
        invalid = dict(WIRE["provider_submission"], values=dict(WIRE["provider_submission"]["values"], dob="1900-01-01"))
        if body == invalid:
            return self.reply(400, WIRE["provider_validation_error"])
        assert body == WIRE["provider_submission"]
        moon_writes += 1
        self.call_backchannel(attest=True)
        return self.lose_response()

    def call_backchannel(self, attest):
        action = "complete" if attest else "verify"
        request = urllib.request.Request(
            f"http://127.0.0.1:{atum.server_port}/api/platform/apps/intake/{action}",
            headers={"Authorization": f"Bearer {PROVIDER_SERVICE}", "Content-Type": "application/json"},
            data=json.dumps(WIRE["provider_request"]).encode(),
            method="POST")
        with urllib.request.urlopen(request, timeout=5) as response:
            expected = WIRE["provider_attestation"] if attest else dict(WIRE["provider_verification"], origin=provider_origin)
            assert json.load(response) == expected


def current_initiation(slug):
    if slug == "moon":
        return moon_connect_id
    if slug != "prelinked":
        return INITIATION
    reads = atum_requests.count(f"GET {ATUM}/prelinked/bot/intake/setup")
    return PRELINKED if reads < 2 else RELINKED


errors, atum_requests, provider_requests, legacy_posts, start_requests = [], [], [], [], []
moon_writes, completion_attempts, backchannel_count = 0, 0, int(TERMINAL_START)
moon_consent, moon_connecting, moon_linked = TERMINAL_START, False, TERMINAL_START
moon_waiting, moon_room_bound = False, False
moon_connect_id = INITIATION
atum = ThreadingHTTPServer(("127.0.0.1", 0), Wire)
provider = ThreadingHTTPServer(("127.0.0.1", 0), Wire)
provider_origin = f"https://provider.example.invalid:{provider.server_port}"
threading.Thread(target=provider.serve_forever, daemon=True).start()
print(json.dumps(dict(atum=atum.server_port, provider=provider.server_port)), flush=True)
atum.serve_forever()
