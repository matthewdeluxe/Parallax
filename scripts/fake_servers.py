#!/usr/bin/env python3
"""Local SFTP, WebDAV and S3 servers for Parallax's server self-tests, so CI covers them without accounts.

    python3 scripts/fake_servers.py sftp|webdav|s3 <port> <folder>

Every server takes the user "px" with the password "secret" (S3: access key "px", secret "secret"; moto accepts
any key) and serves <folder>. They're real implementations, not mocks: asyncssh for SFTP, WsgiDAV for WebDAV and
moto for S3, installed from scripts/fakes-requirements.txt by scripts/server_selftest.sh. Prints "READY" once
listening.
"""
import os, sys

USER, PASSWORD = "px", "secret"


def sftp(port, root):
    import asyncio, asyncssh

    class Server(asyncssh.SSHServer):
        def begin_auth(self, username): return True
        def password_auth_supported(self): return True
        def validate_password(self, username, password): return username == USER and password == PASSWORD

    async def main():
        key = asyncssh.generate_private_key("ssh-ed25519")
        await asyncssh.listen("127.0.0.1", port, server_host_keys=[key], server_factory=Server,
                              sftp_factory=lambda chan: asyncssh.SFTPServer(chan, chroot=root.encode()),
                              allow_scp=False)
        print("READY", key.export_public_key().decode().strip(), flush=True)
        await asyncio.Future()

    asyncio.run(main())


def webdav(port, root):
    from cheroot import wsgi
    from wsgidav.wsgidav_app import WsgiDAVApp

    app = WsgiDAVApp({
        "host": "127.0.0.1", "port": port,
        "provider_mapping": {"/": root},
        "simple_dc": {"user_mapping": {"*": {USER: {"password": PASSWORD}}}},
        "http_authenticator": {"accept_basic": True, "accept_digest": False, "default_to_digest": False,
                               "trusted_auth_header": None},
        "verbose": 1, "logging": {"enable": False},
        "property_manager": True, "lock_storage": True,
    })
    server = wsgi.Server(("127.0.0.1", port), app)
    print("READY", flush=True)
    server.start()


def s3(port, root):
    # moto keeps buckets in memory; `root` is unused but accepted for a uniform command line.
    from moto.server import ThreadedMotoServer
    server = ThreadedMotoServer(ip_address="127.0.0.1", port=port)
    server.start()
    print("READY", flush=True)
    import threading
    threading.Event().wait()


if __name__ == "__main__":
    kind, port, root = sys.argv[1], int(sys.argv[2]), os.path.abspath(sys.argv[3])
    os.makedirs(root, exist_ok=True)
    {"sftp": sftp, "webdav": webdav, "s3": s3}[kind](port, root)
