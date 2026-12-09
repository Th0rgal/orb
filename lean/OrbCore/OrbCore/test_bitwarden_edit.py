import os
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch
from uuid import UUID

from bitwarden_edit import edit, server_settings


class SecretUpdateTests(unittest.TestCase):
    def test_partial_update_preserves_every_omitted_field(self):
        old = SimpleNamespace(organization_id=UUID(int=1), id=UUID(int=2),
                              project_id=UUID(int=3), key="key", note="note", value="old")
        api = Mock()
        api.get.return_value.data = old
        api.update.return_value.data.to_dict.return_value = {"id": str(old.id), "value": "private"}
        self.assertNotIn("value", edit(api, str(old.id), {"value": " replacement\n"}))
        api.update.assert_called_once_with(old.organization_id, old.id, "key", " replacement\n", "note", [old.project_id])
        edit(api, str(old.id), {"project_id": str(UUID(int=4)), "note": ""})
        self.assertEqual(api.update.call_args.args, (old.organization_id, old.id, "key", "old", "", [UUID(int=4)]))

        edit(api, str(old.id), {"project_id": None})
        self.assertEqual(api.update.call_args.args[-1], [])

    def test_same_token_profile_and_server_override_as_bws(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "config"
            token_id = "a4e18a4a-92e1-4ad3-98a8-07ba2b9729c9"
            config.write_text(f'[profiles."{token_id}"]\nserver_identity="https://id.example"\nserver_api="https://api.example"\n')
            with patch.dict(os.environ, {"BWS_CONFIG_FILE": str(config)}, clear=True):
                self.assertEqual(server_settings(f"0.{token_id.upper()}.test:test"), {
                    "apiUrl": "https://api.example", "identityUrl": "https://id.example"})
            with patch.dict(os.environ, {"BWS_SERVER_URL": "https://bw.example/"}, clear=True):
                self.assertEqual(server_settings("0.token-id.test:test")["apiUrl"], "https://bw.example/api")


if __name__ == "__main__":
    unittest.main()
