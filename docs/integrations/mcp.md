# MCP Client Setup Recipes

Portavoz includes a local [Model Context Protocol (MCP)](https://modelcontextprotocol.io) server (`portavoz-cli mcp`) so AI assistants on your Mac can query your meetings, transcripts, summaries, and action items without any audio or library data leaving your machine.

For an independent verification of Portavoz's local-only behavior, see the [5-Minute Privacy Verification Guide](../VERIFY-PRIVACY.md).

## Prerequisites and binary path

`portavoz-cli` ships inside the app and uses the same local library (`~/Library/Application Support/Portavoz/portavoz.sqlite`) and model cache as Portavoz:

- **Homebrew cask** (`brew install --cask johnny4young/tap/portavoz`): links `portavoz-cli` onto your Homebrew `PATH` automatically.
- **Direct DMG / `/Applications/Portavoz.app`**: open **Settings › Automations › Command-line tool & MCP** and click **Install…** to symlink `/Applications/Portavoz.app/Contents/Helpers/portavoz-cli` to `~/.local/bin/portavoz-cli`. If your shell cannot find `portavoz-cli`, add `~/.local/bin` to your `PATH`:

  ```sh
  export PATH="$HOME/.local/bin:$PATH"
  ```

- **Built from source**: `swift build --product portavoz-cli` produces `.build/debug/portavoz-cli`.

To point the server at a non-default SQLite file (for example, a copied backup or scratch database), pass `--db <path>`:

```sh
portavoz-cli mcp --db "/path/to/portavoz.sqlite"
```

## Client configurations

> **Note for GUI clients:** Desktop apps such as Claude Desktop, Cursor, and Windsurf often launch without your interactive shell `PATH`. Using the full executable path (`/Applications/Portavoz.app/Contents/Helpers/portavoz-cli` or `/Users/<you>/.local/bin/portavoz-cli`) avoids `ENOENT` startup errors.

### Claude Code

```sh
claude mcp add portavoz -- portavoz-cli mcp
```

If `~/.local/bin` is not on your `PATH`, register the bundled helper directly:

```sh
claude mcp add portavoz -- "/Applications/Portavoz.app/Contents/Helpers/portavoz-cli" mcp
```

### Claude Desktop

Add `portavoz` to `~/Library/Application Support/Claude/claude_desktop_config.json`:

```json
{
  "mcpServers": {
    "portavoz": {
      "command": "/Applications/Portavoz.app/Contents/Helpers/portavoz-cli",
      "args": [
        "mcp"
      ]
    }
  }
}
```

### Cursor

Add the same `mcpServers.portavoz` block to `~/.cursor/mcp.json` (global) or `.cursor/mcp.json` (per-project):

```json
{
  "mcpServers": {
    "portavoz": {
      "command": "/Applications/Portavoz.app/Contents/Helpers/portavoz-cli",
      "args": [
        "mcp"
      ]
    }
  }
}
```

### Windsurf

Add the same `mcpServers.portavoz` block to `~/.codeium/windsurf/mcp_config.json`:

```json
{
  "mcpServers": {
    "portavoz": {
      "command": "/Applications/Portavoz.app/Contents/Helpers/portavoz-cli",
      "args": [
        "mcp"
      ]
    }
  }
}
```

## Available tools

All tools exposed by `portavoz-cli mcp` are **read-only** — nothing can create, edit, or delete meetings.

### Frozen v1 tools

| Tool | Arguments | Behavior |
|---|---|---|
| `list_meetings` | `limit` (default `20`, max `200`) | Lists recent meetings with UUIDs, ISO-8601 start timestamps, and titles. |
| `search_meetings` | `query` (required), `limit` (default `20`, max `50`) | Full-text search across meeting transcripts; returns snippets, meeting IDs, and timestamps. |
| `get_transcript` | `meeting_id` (required UUID), `offset` (default `0`), `limit` (default `200`, max `500`) | Speaker-attributed transcript paginated by segment; header reports the range and next `offset`. |
| `get_summary` | `meeting_id` (required UUID) | Latest General summary snapshot (Markdown) and its action items. |
| `ask` | `question` (required) | Local hybrid RAG across the entire meeting library with citations (and an on-device answer when available). |
| `get_action_items` | `limit` (default `50`, max `200`) | Pending (unchecked) action items across all meetings, newest first. |

### Correction-aware `portavoz-reading/2` tools

When you edit transcript text or speaker assignments in Meeting Detail, these tools return a content-free `portavoz-reading/2` status header on the first line before the payload:

| Tool | Arguments | Behavior |
|---|---|---|
| `get_transcript_v2` | `meeting_id` (required UUID), `offset` (default `0`), `limit` (default `200`, max `500`) | Serves user-corrected rows when safely composable, or fails closed to accepted rows with `reading=accepted composed=pending`. |
| `get_summary_v2` | `meeting_id` (required UUID) | Latest summary with header metadata showing whether it matches current transcript corrections (`composed=current` vs `composed=pending`). |
| `get_action_items_v2` | `meeting_id` (required UUID) | Latest summary's action items with the same `composed=current` / `composed=pending` provenance header. |

### Opt-in live recording tool

| Tool | Arguments | Behavior |
|---|---|---|
| `get_active_meeting_snapshot` | `lastMinutes` (`1`–`30`, default `15`), `markersOnly` (default `false`) | Reads unrefined recent turns and anchored `[Decision]` / `[Action]` / `[Question]` / `[Note]` markers from an active recording (`portavoz-live-window/1`). |

`get_active_meeting_snapshot` is **disabled by default**. To enable it, open **Settings › Automations › Command-line tool & MCP** and turn on **Allow MCP clients to read active recording**. When disabled, calls return a content-free disabled notice without querying meeting tables.

## Example prompts

Once connected, try asking your assistant:

1. *"Prepare me for my 1:1 with Ana — pull her recent meetings and any open action items."*
2. *"What open commitments did I make this week?"*
3. *"Summarize decisions about SQLite WAL with citations."*
4. *"Read the corrected transcript of yesterday's architecture sync from the start."*
5. *"Catch me up on the last 10 minutes of the active recording (decisions and action markers only)."*

## Privacy and access scope

- **Local stdio only:** `portavoz-cli mcp` speaks newline-delimited JSON-RPC 2.0 (`protocolVersion` `2024-11-05`) strictly over standard input and standard output. It opens no TCP or UDP listener and opens the SQLite database in read-only mode (`readOnly: true`).
- **System index exclusions do not hide meetings from MCP:** Marking a meeting as excluded from Spotlight and Siri (`excludeFromSystemIndex`) stops macOS system indexing for that meeting. Any local MCP client you connect can still read your full meeting library.
- **Third-party client boundary:** Anything an MCP tool returns to an external AI client enters that client's own context and provider pipeline.
