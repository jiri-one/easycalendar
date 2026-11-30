import base64
import hashlib
import json
import socket
import ssl
import sys

from email import policy
from email.parser import BytesParser


def receive(listener, context, mode):
    with listener.accept()[0] as raw:
        raw.settimeout(8)
        client = context.wrap_socket(raw, server_side=True) if mode == "tls" else raw
        reader = client.makefile("rb")

        def send(response):
            client.sendall(response + b"\r\n")

        send(b"220 local test sink")
        data = []
        while line := reader.readline():
            line = line.rstrip(b"\r\n")
            if data or line.startswith(b"From:"):
                if line == b".":
                    send(b"250 captured in memory" if mode == "tls" else b"252 p\xc5\x99ijato")
                    break
                data.append(line)
            elif line.startswith(b"EHLO"):
                if mode == "starttls" and client is raw:
                    send(b"250-local test sink\r\n250 STARTTLS")
                else:
                    send(b"250-local test sink\r\n250 AUTH PLAIN LOGIN")
            elif line == b"STARTTLS":
                send(b"220 switch")
                reader.close()
                client = context.wrap_socket(raw, server_side=True)
                reader = client.makefile("rb")
            elif line.startswith(b"AUTH PLAIN "):
                auth = base64.b64decode(line.split()[-1])
                assert auth == b"\x00test-user\x00test-password"
                send(b"235 authenticated")
            elif line in (
                b"MAIL FROM:<attendee@example.invalid>",
                b"RCPT TO:<organizer@example.invalid>",
            ):
                send(b"250 OK")
            elif line == b"DATA":
                send(b"354 send it")
            else:
                raise AssertionError("Unexpected SMTP command")
        if not data:
            return
        message = BytesParser(policy=policy.default).parsebytes(b"\r\n".join(data))
        parts = [
            dict(
                type=part.get_content_type(),
                method=part.get_param("method"),
                charset=part.get_content_charset(),
                filename=part.get_filename(),
                data=base64.b64encode(part.get_payload(decode=True)).decode(),
            )
            for part in message.walk()
            if not part.is_multipart()
        ]
        print(json.dumps({
            "subject": str(message["Subject"]),
            "root": message.get_content_type(),
            "alternative": message.get_payload(0).get_content_type(),
            "parts": parts,
        }), flush=True)


def main(cert, key, mode):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    with open(cert, encoding="ascii") as stream:
        fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(stream.read())).hexdigest()
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        listener.settimeout(10)
        print(json.dumps({"port": listener.getsockname()[1], "fingerprint": fingerprint}), flush=True)
        receive(listener, context, mode)


if __name__ == "__main__":
    main(*sys.argv[1:])
