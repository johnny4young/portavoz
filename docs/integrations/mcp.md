# MCP Client Setup Recipes

Portavoz includes a local [Model Context Protocol (MCP)](https://modelcontextprotocol.io) server (`portavoz-cli mcp`) so AI assistants on your Mac can query your meetings, transcripts, summaries, and action items. Audio is never returned; what a tool does return follows your client's own data rules (see [Privacy and access scope](#privacy-and-access-scope)).

To check Portavoz's local-first behavior yourself, see the [5-Minute Privacy Verification Guide](../VERIFY-PRIVACY.md).

## Prerequisites and binary path

`portavoz-cli` ships inside the app and reads the same library (`~/Library/Application Support/Portavoz/portavoz.sqlite`) and model cache:

- **Homebrew cask** (`brew install --cask johnny4young/tap/portavoz`): links `portavoz-cli` onto your Homebrew `PATH`.
- **DMG install**: open **Settings › Automations › Command-line tool & MCP** and click **Install…** to link `/Applications/Portavoz.app/Contents/Helpers/portavoz-cli` as `~/.local/bin/portavoz-cli`. If your shell cannot find it:

  ```sh
  export PATH="$HOME/.local/bin:$PATH"
  ```

- **Built from source**: `swift build --product portavoz-cli` produces `.build/debug/portavoz-cli`.

To serve a different SQLite file (a copied backup or scratch database), pass `--db <path>`:

```sh
portavoz-cli mcp --db "/path/to/portavoz.sqlite"
```

## Client configurations

The same Settings pane copies the Claude Code command and the JSON below with the right path for your install.

### Claude Code

```sh
claude mcp add portavoz -- portavoz-cli mcp
```

If `portavoz-cli` is not on your `PATH`, register the bundled helper directly:

```sh
claude mcp add portavoz -- /Applications/Portavoz.app/Contents/Helpers/portavoz-cli mcp
```

### Claude Desktop, Cursor, and Windsurf

Add this block to the client's configuration file. Desktop apps often start without your shell `PATH`, so use the full executable path.

```json
{
  "mcpServers": {
    "portavoz": {
      "command": "/Applications/Portavoz.app/Contents/Helpers/portavoz-cli",
      "args": ["mcp"]
    }
  }
}
```

| Client | Configuration file |
|---|---|
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Cursor | `~/.cursor/mcp.json` (global) or `.cursor/mcp.json` (per project) |
| Windsurf | `~/.codeium/windsurf/mcp_config.json` |

## Available tools

Every tool is **read-only**: nothing can create, edit, or delete meetings.

### Frozen v1 tools

| Tool | Arguments | Behavior |
|---|---|---|
| `list_meetings` | `limit` (default `20`, max `200`) | Recent meetings with UUIDs, ISO-8601 start timestamps, and titles. |
| `search_meetings` | `query` (required), `limit` (default `20`, max `50`) | Full-text search across transcripts; returns snippets, meeting IDs, and timestamps. |
| `get_transcript` | `meeting_id` (required UUID), `offset` (default `0`), `limit` (default `200`, max `500`) | Accepted speaker-attributed transcript, without your corrections, paginated by segment; the header reports the range and next `offset`. |
| `get_summary` | `meeting_id` (required UUID) | Latest General summary (Markdown) and its action items. |
| `ask` | `question` (required) | Local hybrid retrieval over the whole library with citations, plus an on-device answer when available. |
| `get_action_items` | `limit` (default `50`, max `200`) | Unchecked action items across all meetings, newest first. |

### Correction-aware `portavoz-reading/2` tools

Each response opens with a content-free `portavoz-reading/2` header line that says which reading you got.

| Tool | Arguments | Behavior |
|---|---|---|
| `get_transcript_v2` | `meeting_id` (required UUID), `offset` (default `0`), `limit` (default `200`, max `500`) | Serves your corrected transcript when it composes safely; otherwise the accepted one with `reading=accepted composed=pending`. |
| `get_summary_v2` | `meeting_id` (required UUID) | Latest summary, marked `composed=current` or `composed=pending` against your current corrections. |
| `get_action_items_v2` | `meeting_id` (required UUID) | That summary's action items, with the same marker. |

### Opt-in live recording tool

| Tool | Arguments | Behavior |
|---|---|---|
| `get_active_meeting_snapshot` | `lastMinutes` (`1`–`30`, default `15`), `markersOnly` (default `false`) | Recent unrefined turns plus `[Decision]` / `[Action]` / `[Question]` / `[Note]` markers from the active recording (`portavoz-live-window/1`). |

This tool is **off by default**. Turn on **Settings › Automations › Command-line tool & MCP › Allow MCP clients to read active recording** (needs Portavoz Pro or a remaining Pro taste). While off, calls return a disabled notice without querying meeting tables.

## Example prompts

1. *"Prepare me for my 1:1 with Ana — pull her recent meetings and any open action items."*
2. *"What open commitments did I make this week?"*
3. *"Summarize decisions about SQLite WAL with citations."*
4. *"Read the corrected transcript of yesterday's architecture sync from the start."*
5. *"Catch me up on the last 10 minutes of the active recording."*

## Privacy and access scope

- **Local stdio only:** `portavoz-cli mcp` speaks newline-delimited JSON-RPC 2.0 (`protocolVersion` `2024-11-05`) over standard input and output. It opens no network listener and opens the database read-only.
- **System index exclusions do not hide meetings from MCP:** excluding a meeting from Spotlight and Siri only stops macOS indexing. A connected MCP client can still read your full library.
- **Third-party client boundary:** anything a tool returns to an AI client enters that client's context and provider pipeline.
