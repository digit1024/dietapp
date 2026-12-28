"""A local SMTP server for tests: STARTTLS or implicit TLS, sign-in, and a list of
what arrived. Its certificate is signed by a throwaway CA, so the client's normal
certificate check stays switched on in the tests as well."""

import base64
import datetime
import ipaddress
import socketserver
import ssl
import threading
import time
from email import message_from_bytes, policy

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

USERNAME, PASSWORD = "resend", "fake-smtp-password"


def make_cert(directory):
    """(path of cert + key, path of the certificate to trust), for 127.0.0.1."""
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "fake smtp")])
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (
        x509.CertificateBuilder().subject_name(name).issuer_name(name)
        .public_key(key.public_key()).serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(days=1))
        .not_valid_after(now + datetime.timedelta(days=1))
        .add_extension(x509.SubjectAlternativeName(
            [x509.IPAddress(ipaddress.ip_address("127.0.0.1"))]), critical=False)
        .add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
        .add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()),
                       critical=False)
        .add_extension(x509.KeyUsage(
            digital_signature=True, key_cert_sign=True, crl_sign=True,
            content_commitment=False, key_encipherment=False, data_encipherment=False,
            key_agreement=False, encipher_only=False, decipher_only=False), critical=True)
        .sign(key, hashes.SHA256())
    )
    pem = cert.public_bytes(serialization.Encoding.PEM)
    trust, both = directory / "ca.pem", directory / "server.pem"
    trust.write_bytes(pem)
    both.write_bytes(pem + key.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption()))
    return both, trust


class _Session(socketserver.StreamRequestHandler):
    def _say(self, line):
        self.wfile.write(line.encode() + b"\r\n")

    def handle(self):
        fake = self.server.fake
        fake.connections += 1
        secure = fake.implicit
        signed_in = False
        self._say("220 fake")
        while line := self.rfile.readline():
            verb, _, rest = line.decode().strip().partition(" ")
            verb = verb.upper()
            if verb == "EHLO":
                self._say("250-fake")
                if not secure and fake.offer_tls:
                    self._say("250-STARTTLS")
                self._say("250 AUTH PLAIN")
            elif verb == "STARTTLS":
                self._say("220 go")
                self.request = fake.context.wrap_socket(self.request, server_side=True)
                self.setup()
                secure = True
            elif verb == "AUTH":
                fake.auth_was_encrypted.append(secure)
                given = base64.b64decode(rest.split()[1]).decode().split("\0")
                signed_in = given[1:] == [USERNAME, PASSWORD]
                self._say("235 ok" if signed_in else f"535 bad login for {given[1]}")
            elif verb == "MAIL":
                self._say("250 ok" if signed_in else "530 sign in first")
            elif verb == "RCPT":
                self._say(fake.rcpt_reply or "250 ok")
            elif verb == "DATA":
                self._say("354 send")
                data = b""
                while not data.endswith(b"\r\n.\r\n"):
                    data += self.rfile.readline()
                time.sleep(fake.delay)
                reply = fake.data_replies.pop(0) if fake.data_replies else "250 ok"
                if reply.startswith("250"):
                    fake.messages.append(message_from_bytes(data[:-5], policy=policy.default))
                self._say(reply)
            elif verb == "QUIT":
                self._say("221 bye")
                return
            else:
                self._say("250 ok")


class FakeSmtp:
    def __init__(self, cert_file, *, implicit=False):
        self.implicit = implicit
        self.offer_tls = True
        self.delay = 0
        self.rcpt_reply = None
        self.data_replies = []  # used up one per message, then "250 ok"
        self.messages = []
        self.connections = 0
        self.auth_was_encrypted = []
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.load_cert_chain(cert_file)
        fake = self

        class Server(socketserver.ThreadingTCPServer):
            allow_reuse_address = True
            daemon_threads = True

            def get_request(self):
                sock, address = super().get_request()
                if implicit:
                    sock = fake.context.wrap_socket(sock, server_side=True)
                return sock, address

            def handle_error(self, request, client_address):
                pass  # a client that hangs up on a bad certificate is expected

        self._server = Server(("127.0.0.1", 0), _Session)
        self._server.fake = self
        self.port = self._server.server_address[1]
        threading.Thread(target=self._server.serve_forever, daemon=True).start()

    def close(self):
        self._server.shutdown()
        self._server.server_close()

    def wait(self, count, seconds=8):
        """The messages, once there are ``count`` of them."""
        until = time.monotonic() + seconds
        while len(self.messages) < count and time.monotonic() < until:
            time.sleep(0.02)
        assert len(self.messages) == count, f"{len(self.messages)} mails, wanted {count}"
        return self.messages
