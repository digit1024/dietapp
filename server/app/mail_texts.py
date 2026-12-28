"""The words of every mail, in English and Polish.

Plain text plus the same words as simple HTML: no images, no tracking, no remote
content. The only link is the server's own public address.
"""

import html

LANGUAGES = ("en", "pl")

# kind -> language -> (subject, paragraphs). "{code}" alone is shown large.
_TEXTS = {
    "signup": {
        "en": ("Your Diet Tracker code: {code}", [
            "Hello {username},",
            "enter this code in Diet Tracker to finish creating your account:",
            "{code}",
            "It works for {minutes} minutes, once.",
            "You did not sign up? Then ignore this message. Without the code the account"
            " is deleted within a day.",
        ]),
        "pl": ("Twój kod do Diet Tracker: {code}", [
            "Cześć {username},",
            "wpisz ten kod w Diet Tracker, aby dokończyć zakładanie konta:",
            "{code}",
            "Kod działa przez {minutes} minut i tylko raz.",
            "To nie Ty? Zignoruj tę wiadomość. Bez kodu konto zostanie usunięte w ciągu"
            " doby.",
        ]),
    },
    "already_registered": {
        "en": ("You already have a Diet Tracker account", [
            "Hello {username},",
            "someone, probably you, tried to use this email address for another Diet"
            " Tracker account. It already belongs to yours. Your username is {username}.",
            "To get back in, sign in with that username. If you forgot your password,"
            " choose \"Forgot password?\" on the sign-in screen.",
            "If it was not you, there is nothing to do. Nothing has changed.",
        ]),
        "pl": ("Masz już konto w Diet Tracker", [
            "Cześć {username},",
            "ktoś, prawdopodobnie Ty, próbował użyć tego adresu e-mail do innego konta w"
            " Diet Tracker. Adres jest już przypisany do Twojego konta. Twoja nazwa"
            " użytkownika to {username}.",
            "Aby wrócić do aplikacji, zaloguj się tą nazwą. Jeśli nie pamiętasz hasła,"
            " wybierz „Forgot password?” na ekranie logowania.",
            "Jeśli to nie Ty, nie musisz nic robić. Nic się nie zmieniło.",
        ]),
    },
    "reset": {
        "en": ("Your Diet Tracker password code: {code}", [
            "Hello {username},",
            "enter this code in Diet Tracker to choose a new password:",
            "{code}",
            "It works for {minutes} minutes, once.",
            "You did not ask for this? Then ignore this message. Your password stays the"
            " same. Never give the code to anyone.",
        ]),
        "pl": ("Twój kod do zmiany hasła w Diet Tracker: {code}", [
            "Cześć {username},",
            "wpisz ten kod w Diet Tracker, aby ustawić nowe hasło:",
            "{code}",
            "Kod działa przez {minutes} minut i tylko raz.",
            "To nie Ty? Zignoruj tę wiadomość. Hasło pozostanie bez zmian. Nigdy nie"
            " podawaj nikomu tego kodu.",
        ]),
    },
    "password_changed": {
        "en": ("Your Diet Tracker password was changed", [
            "Hello {username},",
            "your password was just changed with a code sent to this address. All devices"
            " were signed out, and API tokens and connected assistants were disconnected.",
            "If it was not you, someone can read your mail. Secure your mailbox first,"
            " then set a new password with \"Forgot password?\".",
        ]),
        "pl": ("Hasło do Diet Tracker zostało zmienione", [
            "Cześć {username},",
            "Twoje hasło zostało właśnie zmienione za pomocą kodu wysłanego na ten adres."
            " Wszystkie urządzenia wylogowano, a tokeny API i połączonych asystentów"
            " odłączono.",
            "Jeśli to nie Ty, ktoś ma dostęp do Twojej poczty. Najpierw zabezpiecz"
            " skrzynkę, a potem ustaw nowe hasło przez „Forgot password?”.",
        ]),
    },
    "change": {
        "en": ("Confirm your email for Diet Tracker: {code}", [
            "Hello {username},",
            "enter this code in Diet Tracker to use this email address for your account:",
            "{code}",
            "It works for {minutes} minutes, once.",
            "You did not ask for this? Then ignore this message.",
        ]),
        "pl": ("Potwierdź e-mail w Diet Tracker: {code}", [
            "Cześć {username},",
            "wpisz ten kod w Diet Tracker, aby używać tego adresu e-mail na swoim koncie:",
            "{code}",
            "Kod działa przez {minutes} minut i tylko raz.",
            "To nie Ty? Zignoruj tę wiadomość.",
        ]),
    },
    "email_changed": {
        "en": ("Your Diet Tracker email address was changed", [
            "Hello {username},",
            "your account now uses a different email address. This one no longer works for"
            " resetting your password.",
            "If it was not you, someone knows your password. Write to the contact on the"
            " privacy page below at once.",
        ]),
        "pl": ("Adres e-mail w Diet Tracker został zmieniony", [
            "Cześć {username},",
            "Twoje konto używa teraz innego adresu e-mail. Ten adres nie służy już do"
            " resetowania hasła.",
            "Jeśli to nie Ty, ktoś zna Twoje hasło. Napisz od razu na adres podany na"
            " stronie prywatności poniżej.",
        ]),
    },
    "test": {
        "en": ("Diet Tracker test mail", [
            "Hello {username},", "sending mail from your Diet Tracker server works.",
        ]),
        "pl": ("Wiadomość testowa Diet Tracker", [
            "Cześć {username},", "wysyłanie poczty z Twojego serwera Diet Tracker działa.",
        ]),
    },
}

_FOOTER = {
    "en": "Diet Tracker sent this automatically. Privacy and contact: {url}",
    "pl": "Wiadomość wysłana automatycznie przez Diet Tracker. Prywatność i kontakt: {url}",
}


def language(*candidates: str | None) -> str:
    """The first supported language; tags such as "pl-PL" count."""
    for candidate in candidates:
        short = (candidate or "").lower().replace("_", "-").split("-")[0]
        if short in LANGUAGES:
            return short
    return "en"


def render(kind: str, lang: str, base_url: str, **values) -> tuple[str, str, str]:
    """(subject, plain text, HTML)."""
    subject, paragraphs = _TEXTS[kind][lang]
    url = f"{base_url}/privacy"
    filled = [(p == "{code}", p.format(**values)) for p in paragraphs]
    footer = _FOOTER[lang].format(url=url)
    text = "\n\n".join([p for _, p in filled] + ["--\n" + footer]) + "\n"

    parts = []
    for is_code, paragraph in filled:
        style = ("font-size:28px;font-weight:700;letter-spacing:6px" if is_code
                 else "font-size:16px")
        parts.append(f'<p style="{style}">{html.escape(paragraph)}</p>')
    link = html.escape(url)
    parts.append('<p style="font-size:12px;color:#52645a">'
                 + html.escape(footer).replace(link, f'<a href="{link}">{link}</a>') + "</p>")
    body = (
        f'<!doctype html><html lang="{lang}"><head><meta charset="utf-8"></head>'
        '<body style="font-family:sans-serif;line-height:1.5;color:#14211a;'
        f'max-width:32rem;margin:0 auto;padding:16px">{"".join(parts)}</body></html>'
    )
    return subject.format(**values), text, body
