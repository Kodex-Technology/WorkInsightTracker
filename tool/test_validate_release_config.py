import tempfile
import unittest
from pathlib import Path

from validate_release_config import validate

VALID = """APP_ENV=production
API_BASE_URL=https://api.example.com/api/
S3_SIGNING_API_BASE_URL=https://uploads.example.com/api/
APP_DOWNLOAD_URL=
"""


class ReleaseConfigTest(unittest.TestCase):
    def test_release_config_guards(self) -> None:
        cases = [
            (VALID, None),
            (VALID.replace("production", "development"), "APP_ENV"),
            (VALID.replace("https://", "http://"), "API_BASE_URL"),
            (VALID.replace("https://api.example.com/api/", ""), "API_BASE_URL"),
            (VALID.replace("https://uploads.example.com/api/", ""), "S3_SIGNING"),
            (VALID.replace("APP_DOWNLOAD_URL=", "APP_DOWNLOAD_URL=http://downloads.example.com"), "APP_DOWNLOAD_URL"),
            (VALID.replace("APP_DOWNLOAD_URL=", "APP_DOWNLOAD_URL=https://downloads.example.com/latest"), None),
            (VALID.replace("api.example.com", "user:pass@api.example.com"), "API_BASE_URL"),
        ]
        for key in ["SECRET", "DB_PASSWORD", "AUTH_TOKEN", "AWS_REGION",
                    "PRIVATE_KEY", "ACCESS_KEY_ID", "lowercase_token"]:
            cases.append((VALID + f"{key}=do-not-print-me\n", "Secret-looking"))
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / ".env.production"
            with self.assertRaisesRegex(ValueError, "required"):
                validate(path)
            for content, error in cases:
                with self.subTest(error=error, content=content):
                    path.write_text(content, encoding="utf-8")
                    if error is None:
                        validate(path)
                    else:
                        with self.assertRaisesRegex(ValueError, error) as raised:
                            validate(path)
                        self.assertNotIn("do-not-print-me", str(raised.exception))


if __name__ == "__main__":
    unittest.main()
