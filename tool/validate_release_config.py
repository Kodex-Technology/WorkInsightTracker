"""Reject missing, insecure, or secret-bearing macOS release configuration."""

from __future__ import annotations

import re
import sys
from pathlib import Path
from urllib.parse import urlsplit


def validate(path: Path) -> None:
    if not path.is_file():
        raise ValueError(f"{path.name} is required (non-secret production config).")
    values: dict[str, str] = {}
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        key, separator, value = line.partition("=")
        key = key.strip()
        if not separator or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
            raise ValueError(f"Invalid config assignment on line {number}.")
        if re.search(r"SECRET|PASSWORD|TOKEN|AWS_|PRIVATE|ACCESS_KEY", key, re.I):
            raise ValueError(f"Secret-looking key on line {number}; config must be non-secret.")
        if key in values:
            raise ValueError(f"Duplicate config key on line {number}.")
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        values[key] = value
    if values.get("APP_ENV") != "production":
        raise ValueError("APP_ENV must be production.")
    for key in ("API_BASE_URL", "S3_SIGNING_API_BASE_URL"):
        value = values.get(key, "")
        try:
            url = urlsplit(value)
            valid = (
                value.startswith("https://")
                and bool(url.hostname)
                and not url.username
                and not url.password
                and not url.query
                and not url.fragment
                and not any(character.isspace() for character in value)
            )
            # Accessing port also rejects malformed port numbers.
            url.port
        except ValueError:
            valid = False
        if not valid:
            raise ValueError(f"{key} must be an HTTPS URL without credentials, query, or fragment.")
    download_url = values.get("APP_DOWNLOAD_URL", "")
    if download_url:
        try:
            url = urlsplit(download_url)
            valid_download = (
                url.scheme == "https"
                and bool(url.hostname)
                and not url.username
                and not url.password
                and not any(character.isspace() for character in download_url)
            )
            url.port
        except ValueError:
            valid_download = False
        if not valid_download:
            raise ValueError("APP_DOWNLOAD_URL must be an HTTPS URL without credentials, query, or fragment.")


if __name__ == "__main__":
    try:
        validate(Path(sys.argv[1]))
    except (ValueError, OSError) as error:
        sys.exit(f"Release config error: {error}")
    print("Release config validated: production, HTTPS URLs, no secret-looking keys.")
