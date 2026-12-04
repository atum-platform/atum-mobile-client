"""Disposable two-origin HTTP fixture for ProviderDirectIntakeTests."""

import datetime
import json
import socket
import threading
import urllib.request
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PROFILE = "atum.app-intake-direct/1"
VERSION = "00000000-0000-4000-8000-000000000001"
INITIATION = "00000000-0000-4000-8000-000000000002"
SESSION = "00000000-0000-4000-8000-000000000003"
BINDING = dict(app_version_id=VERSION, initiation_id=INITIATION, link_epoch=12, session_id=SESSION)
ROOM = "!intake:example.invalid"
ACCOUNT = "fixture-atum-account"
PROVIDER_SERVICE = "fixture-provider-server"
GRANTS = {slug: str(index) * 43 for index, slug in enumerate(
    ("moon", "novel", "expired", "wrong-origin", "wrong-binding", "unknown-schema",
     "redirect", "refresh-drift", "platform-origin"), 1)}
RECEIPT = "R" * 43
ATUM = "/api/matrix/v1/apps"
PROVIDER = "/api/atum/native-intake/v1"
LOCALE = "vi"
FIELDS = [
    dict(name="preferred_name", type="text", label="Tên gọi của bạn", required=True),
    dict(name="dob", type="date", label="Ngày sinh", required=True),
    dict(name="birth_time", type="time", label="Giờ sinh", required=True),
    dict(name="birth_city", type="text", label="Thành phố sinh", required=True),
    dict(name="gender", type="select", label="Giới tính", required=True, options=[
        dict(value="female", label="Nữ"), dict(value="male", label="Nam")]),
]
MOON_ANSWERS = dict(preferred_name="Fixture Moon", dob="1990-06-02", birth_time="08:10",
                    birth_city="Mẫu Hà Nội", gender="female")
NOVEL_FIELDS = [
    dict(name="thread_color", type="select", label="Màu chỉ", required=True, options=[
        dict(value="teal", label="Xanh lam"), dict(value="gold", label="Vàng")]),
    dict(name="collection_notes", type="text", label="Ghi chú của bạn", required=False),
]


def bot(slug):
    guest = slug == "skinexa"
    return dict(v=1, user_id=f"@app-{slug}:atumplatform.com", handle=f"{slug}_bot", display_name=slug,
                avatar=dict(url="https://example.invalid/bot.png", sha256="0" * 64), device_generation=1,
                device=None, state="starting", groups=False, consent="required",
                disclosure_version={"moon": 3, "andy": 2}.get(slug, 1),
                open_route_id="chat", open_shared_memory=False, purchase_route_id="purchase",
                transport_mode="legacy_turn", guest_enabled=guest,
                direct_profile="atum.turn-memory/2" if guest else "atum.turn-memory/1")


def draft(slug):
    registered_ids = {"moon": "00000000-0000-4000-8000-000000000002",
                      "andy": "00000000-0000-4000-8000-000000000003",
                      "skinexa": "337ead93-5add-4977-b4c9-88a6cdc531bc"}
    app_id = registered_ids.get(slug, str(uuid.uuid5(uuid.NAMESPACE_DNS, slug)))
    app = dict(app=slug, app_id=app_id, app_version_id=VERSION, name={"en": slug}, subtitle=None,
               description=None, icon=None, accent=None, affiliation=None, verified=True, availability="available",
               roster_default=True, roster_order=1, supported_modes=["direct"], has_surface=True,
               link=dict(mode="external_account", state="never_linked"))
    if slug in GRANTS:
        app["intake_profile"] = PROFILE
    if slug in registered_ids:
        app["bot"] = bot(slug)
    return app


def envelope(**data):
    return dict(profile=PROFILE, binding=BINDING, **data)


def form(fields, revision):
    return envelope(state="form", fields=fields, schema_revision=revision, locale=LOCALE)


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
        global moon_consent, moon_connecting, moon_linked
        if self.path == "/fixture/evidence":
            return self.reply(200, dict(errors=errors, requests=atum_requests, provider_requests=provider_requests,
                                        moon_writes=moon_writes, completion_attempts=completion_attempts,
                                        provider_backchannel=backchannel_count))
        if self.path == "/fixture/provider-completion":
            return self.backchannel(body, auth)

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
            status = dict(profile="atum.app-bot-status/1", bot=descriptor, room_id=ROOM if linked else None,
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
            return self.reply(200, dict(authorize_url="https://api.atumplatform.com/link/start", initiation_id=INITIATION))
        if path == "connect/confirm":
            assert self.command == "POST" and moon_connecting and body["initiation_id"] == INITIATION
            assert body["confirmation"] and body["return_code"] == "C" * 43
            moon_linked = True
            return self.reply(200, dict(status="confirmed"))
        if path == "connection":
            assert self.command == "GET" and body is None
            return self.reply(200, dict(connection=dict(state="linked", connectionRequired=False,
                available=True, readiness="ready"), initiation=dict(step="consumed", initiation_id=INITIATION),
                app=dict(slug=slug)))
        if path == "manifest":
            assert self.command == "GET" and body is None and slug in GRANTS
            origin = "https://api.atumplatform.com" if slug == "platform-origin" else provider_origin
            return self.reply(200, dict(profile="atum.app-workspace/1",
                descriptor=dict(app=slug, app_version_id=VERSION),
                manifest=dict(profile="atum.remote-app-manifest/1", app=dict(slug=slug, app_version_id=VERSION),
                              launch=None, routes=[]),
                web_origin=origin, network_origins=[]))
        if path == "bot/intake/authority":
            assert self.command == "POST" and slug in GRANTS
            assert slug != "moon" or moon_linked, "intake requires a consumed link"
            assert body == dict(profile=PROFILE, app_version_id=VERSION, initiation_id=INITIATION, locale=LOCALE)
            now = datetime.datetime.now(datetime.timezone.utc)
            issued = now - datetime.timedelta(seconds=120 if slug == "expired" else 1)
            expires = issued + datetime.timedelta(seconds=60)
            origin = "https://unregistered.example.invalid" if slug == "wrong-origin" else provider_origin
            answer = envelope(origin=origin, token=GRANTS[slug], issued_at=stamp(issued), expires_at=stamp(expires))
            if slug == "refresh-drift" and atum_requests.count(f"POST {self.path}") > 1:
                answer["binding"] = dict(BINDING, link_epoch=13)
            return self.reply(200, answer)
        if path == "bot/intake/complete":
            return self.complete(body, slug)
        if path == "bot/intake":
            assert self.command == "GET" and body is None and slug in {"andy", "skinexa"}
            return self.reply(200, dict(complete=True, missing=[], fields=[]))
        raise AssertionError("unexpected platform route")

    def backchannel(self, body, auth):
        global backchannel_count
        assert auth == f"Bearer {PROVIDER_SERVICE}" and self.command == "POST"
        assert body == dict(profile=PROFILE, binding=BINDING, grant=GRANTS["moon"])
        backchannel_count += 1
        return self.reply(200, {"receipt": RECEIPT})

    def complete(self, body, slug):
        global completion_attempts
        assert self.command == "POST" and slug == "moon"
        assert body == dict(profile=PROFILE, binding=BINDING, receipt=RECEIPT)
        if backchannel_count != 1:
            return self.reply(403, {"error": "matrix_403"})
        completion_attempts += 1
        if completion_attempts == 1:
            return self.lose_response()
        return self.reply(200, envelope(room_id=ROOM))

    def provider(self, body, auth):
        global moon_writes
        assert self.path == PROVIDER, "provider path"
        assert self.headers.get("Accept-Language") == LOCALE
        slug = next((key for key, value in GRANTS.items() if auth == f"Bearer {value}"), None)
        assert slug is not None, "provider authorization"
        provider_requests.append(f"{self.command} {slug}")
        if slug == "wrong-binding":
            return self.reply(200, dict(form(FIELDS, "moon-1"), binding=dict(BINDING, link_epoch=13)))
        if slug == "unknown-schema":
            return self.reply(200, form([dict(FIELDS[0], type="html")], "unsupported"))
        if slug == "redirect":
            return self.reply(307, {}, Location="https://api.atumplatform.com/fixture/redirect-target")
        if slug == "novel":
            if self.command == "GET":
                return self.reply(200, form(NOVEL_FIELDS, "woven-1"))
            assert body == dict(profile=PROFILE, schema_revision="woven-1", values={"thread_color": "teal"})
            changed = [dict(NOVEL_FIELDS[0], label="Màu chỉ mới", options=[dict(value="plum", label="Mận")]),
                       dict(name="due_date", type="date", label="Ngày hẹn", required=True)]
            return self.reply(409, form(changed, "woven-2"))
        assert slug == "moon"
        if self.command == "GET":
            if backchannel_count:
                return self.reply(200, envelope(state="complete", receipt=RECEIPT))
            return self.reply(200, form(FIELDS, "moon-1"))
        assert set(body) == {"profile", "schema_revision", "values"}
        assert body["profile"] == PROFILE and body["schema_revision"] == "moon-1"
        if body["values"] == dict(MOON_ANSWERS, birth_city="Fixture invalid city"):
            return self.reply(400, envelope(state="invalid", field="birth_city"))
        assert body["values"] == MOON_ANSWERS
        moon_writes += 1
        request = urllib.request.Request(
            f"http://127.0.0.1:{atum.server_port}/fixture/provider-completion",
            headers={"Authorization": f"Bearer {PROVIDER_SERVICE}", "Content-Type": "application/json"},
            data=json.dumps(dict(profile=PROFILE, binding=BINDING, grant=GRANTS["moon"])).encode(),
            method="POST")
        with urllib.request.urlopen(request, timeout=5) as response:
            assert json.load(response) == {"receipt": RECEIPT}
        return self.lose_response()


errors, atum_requests, provider_requests = [], [], []
moon_writes, completion_attempts, backchannel_count = 0, 0, 0
moon_consent, moon_connecting, moon_linked = False, False, False
atum = ThreadingHTTPServer(("127.0.0.1", 0), Wire)
provider = ThreadingHTTPServer(("127.0.0.1", 0), Wire)
provider_origin = f"https://provider.example.invalid:{provider.server_port}"
threading.Thread(target=provider.serve_forever, daemon=True).start()
print(json.dumps(dict(atum=atum.server_port, provider=provider.server_port)), flush=True)
atum.serve_forever()
