"""Email the A1 server details through Gmail SMTP.

Reads the details from $DETAILS_FILE and the login from repository secrets
SMTP_USERNAME (your Gmail address), SMTP_PASSWORD (a Gmail app password) and
NOTIFY_EMAIL (where to send it). Prints nothing from the email itself.
Exits non-zero if it can't send, so the workflow stays on and tries again.
"""
import os
import smtplib
import ssl
import sys
from email.message import EmailMessage


def main() -> int:
    missing = [n for n in ("SMTP_USERNAME", "SMTP_PASSWORD", "NOTIFY_EMAIL") if not os.environ.get(n)]
    if missing:
        print(f"::error::Repository secret(s) missing: {', '.join(missing)}. The email was not sent.")
        return 1
    path = os.environ.get("DETAILS_FILE", "")
    if not path or not os.path.isfile(path):
        print("::error::No server details were written, so there is nothing to email.")
        return 1
    with open(path, encoding="utf-8") as f:
        body = f.read()

    msg = EmailMessage()
    msg["Subject"] = "Your free Oracle A1 server is ready"
    msg["From"] = os.environ["SMTP_USERNAME"]
    msg["To"] = os.environ["NOTIFY_EMAIL"]
    msg.set_content(body)

    try:
        with smtplib.SMTP_SSL("smtp.gmail.com", 465, context=ssl.create_default_context(), timeout=30) as s:
            s.login(os.environ["SMTP_USERNAME"], os.environ["SMTP_PASSWORD"])
            s.send_message(msg)
    except smtplib.SMTPAuthenticationError:
        print("::error::Gmail refused the login. Check SMTP_USERNAME and that SMTP_PASSWORD is an app password.")
        return 1
    except (smtplib.SMTPException, OSError) as e:
        print(f"::error::Could not send the email ({type(e).__name__}). It will be tried again next run.")
        return 1
    print("Email sent.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
