# Local BSC test cluster

Three validators run on chain ID `714` by default. Use an isolated test host
and disposable accounts. RPC listens on all interfaces.

## Prerequisites

`create-validator` requires Go 1.24+. Use Python 3.12 for genesis generation.

| Tools | macOS reference versions |
| --- | --- |
| BSC geth | 1.8.2 (`ce9badd0`) |
| Go | 1.27.4 |
| Node.js / npm | 26.14.0 / 11.21.3 |
| Python / Poetry | 3.12.16 / 2.5.2 |
| Foundry / forge-std | 1.7.1 / 1.7.3 (fetched by `reset`) |
| Solidity | 0.6.4 and 0.8.17 (tested with `solc-js`) |
| Bash / Git / GNU Make | 3.2.57 / 2.50.1 / 3.81 |
| jq / curl | 1.7.1 / 8.7.1 |
| `openssl` CLI | LibreSSL 3.3.6 |

## Quick start

```bash
git clone https://github.com/bnb-chain/node-deploy.git
cd node-deploy
(cd create-validator && go build)
```

Place the BSC executable at `bin/geth` or set `useLatestBscClient=true` in `.env`
to build it during reset. Building requires Make and the Go version in the
client's `go.mod` (1.25.0 for `ce9badd0`).

> **Reset deletes all of `.local/`, including wallets and chain data.**
> It generates fresh keys and starts the cluster. Use `restart` to keep your keys.

```bash
./bsc_cluster.sh reset
```

## Verify block production

Check validator 0 twice, five seconds apart. If the second height is no higher,
check `.local/node0/bsc.log` and `.local/node0/bsc-node.log`.

```bash
bsc_block_height() {
  local height
  height=$(curl -fsS --max-time 5 http://127.0.0.1:8545 \
    -H 'Content-Type: application/json' \
    -d '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' |
    jq -er '.result // error(.error.message)') || return 1
  printf '%d\n' "$height"
}
bsc_block_height && sleep 5 && bsc_block_height
```

## Send test transactions

Run either command from the repository root. The funded account in `.local/holder/`
sends self-transfers until you press Ctrl+C.

```bash
(cd txbot && go run .)    # Normal transactions
(cd txblob && go run .)   # Blob transactions
```

Both tools ignore `.env` and default to `127.0.0.1:8545` on chain `714`.
Use `--endpoint` to change RPC. Only `txbot` honors `--chainId`.

## Manage nodes

Use `./bsc_cluster.sh start`, `stop` or `restart` for validators, sentries and the
built-in full node. Append a zero-based index to target one validator.
Standalone full and snap nodes keep running during `stop` and `restart`.
Only `reset` stops them and deletes their data with the rest of `.local/`.

## Full and snap sync

Let validators produce a few hundred blocks before testing snap sync.

```bash
./bsc_fullnode.sh reset 0 full
./bsc_fullnode.sh reset 1 snap
```

On port `8600 + index`, check that `eth_syncing` returns `false` and block hashes
match a validator at the same height. Logs are in `.local/fullnode/`.
Replace `reset` with `restart`, `stop` or `clean` to manage a node.

## Configuration

Override [defaults](.env.example) in `.env` and edit [config.toml](config.toml) before reset.

- Setting `INIT_HOLDER` to a public address skips wallet generation.
  Pass `--keystore <file> --password-file <file>` after `go run .`.
- MEV defaults to the generated holder. Use `[[Eth.Miner.Mev.Builders]]` for a custom list.
- Under `[Eth.Miner.Mev]`, `Builders = []` disables automatic access and
  `GRPCPort` sets the base port (default `18545` on supported clients).

## Upgrade an existing cluster

Treat keys from Git history as exposed. Keep wallets, passwords and `.env` out of Git.

- **Keep the chain.** Before `restart`, remove the old builder from saved configs
  under `.local/`. For snap sync, set `SnapshotCache = 64` under `[Eth]` on validators
  with a zero cache. If `.local/holder/` is missing, fund a new test account and
  pass both wallet flags.
- **Rotate keys.** Clear `INIT_HOLDER` and run `reset`. Update scripts to read
  `.local/node<N>/` instead of `keys/` and refresh address and node ID allowlists.
