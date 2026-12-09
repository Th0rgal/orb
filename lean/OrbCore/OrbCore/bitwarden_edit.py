"""Embedded Core helper. Its one-line stdin request contains all confidential input."""
import fcntl
import json
import os
import sys
import tomllib
from pathlib import Path
from uuid import UUID


def edit(secrets, secret_id, fields):
    current = secrets.get(secret_id).data
    project = fields.get("project_id", current.project_id)
    projects = [UUID(str(project))] if project is not None else []
    result = secrets.update(
        current.organization_id, current.id, fields.get("key", current.key),
        fields.get("value", current.value), fields.get("note", current.note),
        projects,
    ).data.to_dict()
    result.pop("value", None)
    return result


def server_settings(token):
    # Match the existing bws reader's server override and profile selection.
    base = os.environ.get("BWS_SERVER_URL")
    profile = {}
    if not base:
        explicit_path = os.environ.get("BWS_CONFIG_FILE")
        path = Path(explicit_path) if explicit_path else Path.home() / ".config/bws/config"
        profiles = {}
        if explicit_path or path.exists():
            with path.open("rb") as config:
                profiles = tomllib.load(config).get("profiles", {})
        name = os.environ.get("BWS_PROFILE")
        # bws parses the access-token UUID before using its canonical form as a profile key.
        if name is not None:
            profile = profiles[name]
        else:
            token_id = str(UUID(token.split(".", 2)[1]))
            profile = profiles.get(token_id, profiles.get("default"))
        if profile is None:
            return None
        base = profile.get("server_base", "")
    base = base.rstrip("/")
    api = profile.get("server_api") or (base and base + "/api")
    identity = profile.get("server_identity") or (base and base + "/identity")
    if not api or not identity:
        raise ValueError("incomplete server configuration")
    return {"apiUrl": api, "identityUrl": identity}


def main():
    sys.path.insert(0, "/usr/local/lib/orb/bitwarden-sdk-2.1.0")
    from bitwarden_sdk import BitwardenClient, DeviceType, client_settings_from_dict

    request = json.loads(sys.stdin.readline())
    endpoints = server_settings(request["token"])
    settings = client_settings_from_dict({
        **endpoints, "deviceType": DeviceType.SDK, "userAgent": "Orb",
    }) if endpoints else None
    client = BitwardenClient(settings)
    client.auth().login_access_token(request["token"])
    # The SDK requires a full update. Serialize the read/modify/write across Core
    # workers so concurrent partial updates submitted to this instance compose.
    fd = os.open(request["lock_dir"], os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        result = edit(client.secrets(), request["id"], request["fields"])
    finally:
        os.close(fd)
    print(json.dumps(result))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        # SDK errors and tracebacks may contain the request or provider response.
        sys.exit(1)
