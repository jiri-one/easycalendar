import asyncore
import json
import smtpd
import signal
from email import policy
from email.parser import BytesParser
from pathlib import Path
from uuid import uuid4


class Capture(smtpd.SMTPServer):
    def process_message(self, peer, mailfrom, rcpttos, data, **kwargs):
        capture = Path("/capture") / uuid4().hex
        capture.with_suffix(".eml").write_bytes(data)
        message = BytesParser(policy=policy.default).parsebytes(data)
        calendar = next(
            (part.get_content() for part in message.walk()
             if part.get_content_type() == "text/calendar"),
            None,
        )
        metadata = capture.with_suffix(".pending")
        metadata.write_text(json.dumps({
            "from": mailfrom,
            "to": rcpttos,
            "calendar": calendar,
        }))
        metadata.replace(capture.with_suffix(".json"))


Capture(("0.0.0.0", 2525), None)
signal.signal(signal.SIGTERM, lambda *_: asyncore.close_all())
asyncore.loop()
