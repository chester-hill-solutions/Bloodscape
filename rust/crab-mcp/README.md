# crab-mcp — stdio MCP client for a CrabScape browser

An MCP host (opencode, Claude Desktop, …) cannot open a Unix socket or speak to
a browser directly. It spawns a command and talks MCP over that process's
stdin/stdout. `crab-mcp` is that command: it finds the browser's published
endpoint, connects to the `0600` Unix socket — or to the authenticated TCP
bridge — and copies newline-delimited JSON-RPC in both directions.

This is the Rust replacement for the retired Swift `Sources/CrabMCP` proxy. The
wire contract is unchanged: the host sees the browser's own MCP server, with the
same discovery record, tool catalogue, errors and audit.

Install it from the `v0.1.0` release asset when the source checkout is not
wanted:

```sh
curl -fLO https://github.com/chester-hill-solutions/crab-browser/releases/download/v0.1.0/crab-mcp-0.1.0-linux-amd64.tar.gz
curl -fLO https://github.com/chester-hill-solutions/crab-browser/releases/download/v0.1.0/crab-mcp-0.1.0-linux-amd64.tar.gz.sha256
sha256sum -c crab-mcp-0.1.0-linux-amd64.tar.gz.sha256
tar -xzf crab-mcp-0.1.0-linux-amd64.tar.gz
```

Or install from the workspace:

```sh
cargo install --path rust/crab-mcp
```

## Point a host at a running browser

### Desktop CrabScape (real CEF browser, macOS)

Launch the app with the interaction grant:

```sh
dist/CrabScape.app/Contents/MacOS/crabscape --agent-interaction
```

The app publishes `~/Library/Application Support/CrabScape Rust/rust-agent-interaction.json`.
Configure the MCP host to spawn the client:

```json
{
  "mcp": {
    "crab": {
      "type": "local",
      "command": ["crab-mcp"],
      "environment": {
        "CRAB_SUPPORT_DIR": "~/Library/Application Support/CrabScape Rust"
      },
      "timeout": 60000
    }
  }
}
```

The desktop endpoint executes the state reads plus owned-tab navigation, page
text, handles and interaction; it is the person's real browser/profile and is
macOS-only.

### Headless service (container, VM, or a scripted local process)

```sh
crab-headless --agent --support-dir /data --url about:blank
```

```json
{
  "mcp": {
    "crab": {
      "type": "local",
      "command": ["crab-mcp"],
      "environment": { "CRAB_SUPPORT_DIR": "/data" },
      "timeout": 60000
    }
  }
}
```

This is the 28-tool own-tab surface over a disposable agent profile: it does not
touch a person's tabs, cookies or profile, and sensitive origins that need
interactive confirmation are refused rather than silently approved.

### Remote browser over the TCP bridge

Start the bridge with token authentication (the server refuses a non-loopback
bind without both switches):

```sh
head -c 32 /dev/urandom | base64 > /data/tcp.token && chmod 600 /data/tcp.token
crab-headless --agent --support-dir /data \
  --tcp 127.0.0.1:7777 --tcp-token-file /data/tcp.token
```

Reach it through an SSH tunnel (or an equivalent private transport such as
`cloudflared access tcp` / `wstunnel`) and give the client the same token:

```sh
ssh -L 7777:127.0.0.1:7777 vm
crab-mcp --tcp 127.0.0.1:7777 --token-file ~/.config/crab/tcp.token
```

```json
{
  "mcp": {
    "crab": {
      "type": "local",
      "command": [
        "crab-mcp",
        "--tcp", "127.0.0.1:7777",
        "--token-file", "/Users/me/.config/crab/tcp.token"
      ]
    }
  }
}
```

Do not publish the browser bridge on a public interface. The service has no TLS
of its own; put it behind an authenticated tunnel or terminate TLS in front of
it, and keep the token out of argv where the host records commands — a
`0600` file is the supported path.

## Options

| Option | Meaning |
|---|---|
| `--support-dir DIR` | Where to look for `rust-agent-*.json` (default: `CRAB_SUPPORT_DIR`, then `~/Library/Application Support/CrabScape Rust`, then `/data`) |
| `--discovery PATH` | Use one discovery file instead of scanning |
| `--socket PATH` | Connect to a Unix socket directly |
| `--tcp ADDR` | Connect to a TCP bridge instead of the socket |
| `--token-file PATH` | Send `AUTH <token>` to a `--tcp` bridge |
| `--check` | Print whether an endpoint is reachable, then exit |

Discovery preference: the newest of `rust-agent-headless.json`,
`rust-agent-interaction.json`, `rust-agent-journey.json` and
`rust-agent-read.json`, so a stale file from a crashed run cannot shadow a
running browser.

## Contract

- stdout carries the browser's bytes and nothing else; every diagnostic goes to
  stderr. A stray log line on stdout corrupts the MCP session.
- The proxy does not parse or rewrite MCP messages, and adds no handshake of its
  own on the Unix path.
- The upload thread is not joined: when the browser closes the endpoint, the
  process exits instead of waiting on a host-blocked stdin.
- Exit code `0` for a normal session; `1` for usage, discovery or connection
  errors.

## Test

```sh
cargo +1.99.1 test --manifest-path rust/Cargo.toml -p crab-mcp
```

The integration tests run the real binary against a fake endpoint and assert
one-line request/response framing, a live `--check`, and that a stale socket
fails without writing to stdout.
