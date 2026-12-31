# 5-Minute Privacy Verification Guide

You do not have to take Portavoz's privacy claims on faith. Everything below runs with standard macOS tools (`lsof`, `sqlite3`, `jq`, `grep`) and Portavoz's own CLI (`portavoz-cli`) in about five minutes.

For security design commitments and vulnerability reporting, see [SECURITY.md](../SECURITY.md). For MCP client setup, see [MCP Client Setup Recipes](integrations/mcp.md).

## 1. Check open network sockets (`lsof -i`)

Portavoz runs transcription, diarization, local search, local summaries, and the MCP server on your Mac. During idle operation, recording, local processing, or an active `portavoz-cli mcp` session, neither the app nor the CLI opens a listening port or holds unexpected remote connections.

Check currently open sockets for any Portavoz process:

```sh
lsof -i -n -P | grep -i portavoz
```

To watch socket activity every 2 seconds while you start a recording, transcribe locally, or run `portavoz-cli ask` / `portavoz-cli mcp`:

```sh
lsof -r 2 -i -n -P | grep -i portavoz
```

**Expected result:** empty output once local models are already downloaded and when using on-device engines. If you use macOS Firewall or an outbound monitor such as Little Snitch or LuLu, you should see zero outbound connection prompts during normal local recording, playback, search, and MCP queries.

## 2. Inspect the local SQLite database and egress ledgers

Your library lives in a single WAL-mode SQLite database at:

```text
~/Library/Application Support/Portavoz/portavoz.sqlite
```

You can inspect meetings safely through the read-only CLI commands:

```sh
portavoz-cli meetings list
portavoz-cli meetings show <meeting-uuid>
```

Portavoz records every policy-checked meeting-content transfer attempt in two content-free SQLite tables *before* handing bytes to `URLSession` (if the receipt cannot be stored, the transfer does not start):

- `dataEgressEvent` — per-meeting transfer attempts (e.g., BYOK summaries, Apuntador BYOK questions, GitHub Gist/Issues, Linear Issues).
- `globalDataEgressEvent` — cross-library attempts that cannot be attributed to a single meeting (local Ask generation or direct public Web retrieval in macOS Ask).

Query both tables in read-only SQLite URI mode (`?mode=ro`) to confirm no hidden transfer rows or meeting text exist:

```sh
sqlite3 "file:$HOME/Library/Application%20Support/Portavoz/portavoz.sqlite?mode=ro" \
  "SELECT id, meetingID, operation, destinationScope, destinationHost, dataClassification, consentSource, providerID, modelID, attemptedAt FROM dataEgressEvent ORDER BY attemptedAt DESC LIMIT 20;"

sqlite3 "file:$HOME/Library/Application%20Support/Portavoz/portavoz.sqlite?mode=ro" \
  "SELECT id, operation, destinationScope, destinationHost, dataClassification, consentSource, providerID, modelID, attemptedAt FROM globalDataEgressEvent ORDER BY attemptedAt DESC LIMIT 20;"
```

Notice that both tables store only operational metadata (`operation`, `destinationScope`, `destinationHost`, `dataClassification`, `consentSource`, `providerID`, `modelID`, `attemptedAt`) — never transcript text, summaries, prompts, or secrets.

You can also inspect local voiceprint and model verification state:

- Encrypted voiceprints stay on disk in `~/Library/Application Support/Portavoz/voiceprint.enc` and `~/Library/Application Support/Portavoz/voice-gallery.enc`, encrypted with keys stored in the local this-device-only Keychain. Check enrollment status without touching audio:

  ```sh
  portavoz-cli voice status
  ```

- Verify every installed local model against its pinned SHA-256 checksums:

  ```sh
  portavoz-cli models verify
  ```

- Integration tokens (GitHub, Linear, BYOK API keys) and license records live in the local Keychain rather than SQLite or `UserDefaults`.

## 3. Check the Activity chip in Meeting Detail

Open any meeting in Portavoz and click the **Activity** chip beside the meeting date line:

- **No remote service used** (or **No third-party service used** if synced to your private iCloud database) — all tracked processing stayed on your Mac.
- **No remote transfer recorded** — shown on meetings created before receipt schema v7 was enabled on an upgraded library; the popover displays the exact date tracking began instead of guessing about earlier activity.
- **Remote transfer attempted** — lists each recorded attempt's purpose, destination host, and timestamp without displaying meeting text.

The popover also discloses:

- Whether **Spotlight and Siri** can see the meeting (based on your **Settings › Data & privacy** tier or per-meeting exclusion).
- Whether the meeting's client-encrypted text was acknowledged by your **private iCloud** database (if opt-in sync is enabled).

## 4. Export and audit support diagnostics

Portavoz's support export uses an allowlisted, redacted schema and never uploads anything automatically:

1. Open **Settings › Data & privacy › Support diagnostics**.
2. Click **Export redacted support file…** and save `portavoz-support.json` (for example, to `~/Desktop/portavoz-support.json`).
3. Inspect the JSON directly and search for a distinctive word from any real meeting:

```sh
jq . ~/Desktop/portavoz-support.json
grep -i "<unique-word-from-a-meeting>" ~/Desktop/portavoz-support.json
```

**Expected result:** `grep` finds nothing. The file contains only app/macOS versions, model readiness states, host resource state, schema/migration status, and opaque meeting references — never transcript text, summaries, prompts, secrets, full URLs, or file paths.

## 5. Complete inventory of optional outbound endpoints

When Portavoz does make a network request, it is limited to the explicit categories below:

| Feature / Trigger | Destination | What is sent & conditions |
|---|---|---|
| **Local model downloads** (first use or `portavoz-cli models download`) | `https://huggingface.co/...` | Downloads pinned Core ML / MLX weights verified against SHA-256 checksums into `~/Library/Application Support/com.johnny4young.local-models`. Models never phone home after download. |
| **Sparkle signed updates** (packaged app only) | `https://github.com/johnny4young/portavoz/releases/latest/download/appcast.xml` | Periodic or manual update check for the EdDSA-signed `appcast.xml` feed and notarized `.dmg` archive. |
| **Pro license checks** (only when a Pro license key is entered) | `https://api.polar.sh` | Calls `/v1/customer-portal/license-keys/activate`, `/validate`, or `/deactivate` with the license key, organization ID, activation ID, and an anonymous device label (`Portavoz Mac · XXXX`). Free users without a key never contact `api.polar.sh`. |
| **OpenAI-compatible BYOK summaries or Apuntador** (opt-in) | User-configured endpoint URL | Sends only declared summary material or the explicit Apuntador question through `DataEgressGateway` after pre-transport receipt logging. Local Ollama (`http://localhost:11434/v1`) stays on loopback, and Ollama cloud models are refused. |
| **GitHub Gist & GitHub Issues** (explicit action) | `https://api.github.com/gists` and `https://api.github.com/repos/{owner}/{repo}/issues` | Requires explicit user confirmation and a Keychain token; pre-transport receipt logged first; HTTP redirects blocked. |
| **Linear Issues** (explicit action) | `https://api.linear.app/graphql` | Requires explicit user confirmation and a Keychain token; pre-transport receipt logged first; HTTP redirects blocked. |
| **Direct public Web retrieval in macOS Ask** (opt-in per request) | User-approved public HTTP/HTTPS page | Body-free `GET` request gated by explicit per-request consent and recorded in `globalDataEgressEvent` (host-only journal receipt). |
| **Private iCloud sync** (opt-in; next release pending field validation) | Apple CloudKit private database | Client-encrypted meeting text and portable metadata only. Audio files, local paths, voiceprints, secrets, and embeddings never sync. |

### macOS containment boundary

Portavoz is Developer-ID signed, Hardened Runtime-enabled, and notarized, and is intentionally **not App Sandbox-enabled** so the macOS app, `portavoz-cli`, and `portavoz-cli mcp` can share your local SQLite library and downloaded model cache (see [SECURITY.md](../SECURITY.md)). It never requests Accessibility or Input Monitoring permissions and installs no global keystroke taps.
