# Local BSC test cluster

Three validators on chain `714` by default. RPC binds to all interfaces. Use an isolated host and test keys.

## Quick start

Install the [dependencies](#dependencies). From the repo root, put BSC geth at `bin/geth` or set
`useLatestBscClient=true` in `.env` to build it on reset.

**`reset` deletes `.local/`, including keys and chain data.** Use `restart` to keep them.

```bash
(cd create-validator && go build) && ./bsc_cluster.sh reset
```

### Verify block production

```bash
height() { ./bin/geth attach --exec eth.blockNumber http://127.0.0.1:8545; }
height && sleep 5 && height
```

The second height should be higher. Otherwise check `.local/node0/bsc.log` and `.local/node0/bsc-node.log`.

### Test transactions

Run one at a time. Both send self-transfers from the funded `.local/holder/` account until Ctrl+C.

```bash
(cd txbot && go run .)    # Normal
(cd txblob && go run .)   # Blob
```

Both ignore `.env` and default to `--endpoint http://127.0.0.1:8545` on chain `714`.
Only `txbot` honors `--chainId`.

## Nodes

Use `./bsc_cluster.sh restart`, `start` or `stop` with an optional zero-based validator index.
`stop`, `restart` and `reset` can affect other geth processes.

```bash
./bsc_fullnode.sh reset 0 full  # RPC 8600
./bsc_fullnode.sh reset 1 snap  # RPC 8601, after a few hundred blocks
```

Check that `eth_syncing` returns `false` and block hashes match a validator at the same height.
Use `restart`, `stop` or `clean` in place of `reset`. Logs are in `.local/fullnode/`.

### Stop a QA test

From the controller, run `./bsc_cluster.sh remote_stop` to stop validators, sentries and the full node.
Add `--clean` to also delete each stopped host's chain database and trie cache.
Keys, configs, logs, EFS and the controller's `.local/` are preserved.

## Configuration

Before reset, override [.env.example](.env.example) in `.env` or edit [config.toml](config.toml).

- A public address in `INIT_HOLDER` skips holder generation. Pass `--keystore <file> --password-file <file>` after `go run .`.
- MEV defaults to the generated holder. Set `Builders = []` under `[Eth.Miner.Mev]` to disable this or define `[[Eth.Miner.Mev.Builders]]`.
  The base `GRPCPort` defaults to `18545` on supported clients.

## Upgrade an existing cluster

Treat keys in Git history as exposed. Never commit wallets, passwords or `.env`.

- **Keep the chain.** Remove the old MEV builder from saved configs in `.local/` before `restart`.
  For snap sync, set `SnapshotCache = 64` under `[Eth]` on validators with zero cache.
  If `.local/holder/` is missing, fund a new test account and pass both wallet flags.
- **Rotate keys.** Clear `INIT_HOLDER` and run `reset`. Switch scripts from `keys/` to `.local/node<N>/` and refresh address and node ID allowlists.

## Dependencies

Use Go 1.24+ and Python 3.12. Building geth requires Make and the Go version in its `go.mod` (1.25.0 for `ce9badd0`).

| Tools | macOS reference versions |
| --- | --- |
| BSC geth / Go | 1.8.2 (`ce9badd0`) / 1.27.4 |
| Node.js / npm | 26.14.0 / 11.21.3 |
| Python / Poetry | 3.12.16 / 2.5.2 |
| Foundry / forge-std | 1.7.1 / 1.7.3 (`reset` fetches forge-std) |
| Solidity | 0.6.4 and 0.8.17 (batched `solc-js` builds) |
| Bash / Git / GNU Make | 3.2.57 / 2.50.1 / 3.81 |
| jq / curl / `openssl` | 1.7.1 / 8.7.1 / LibreSSL 3.3.6 |
