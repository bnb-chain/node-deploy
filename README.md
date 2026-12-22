# Local BSC test cluster

By default, three validators run on chain ID `714`. The first node serves RPC at
`http://127.0.0.1:8545`. Use an isolated test host with disposable accounts.

## Quick start

Install Go 1.24+, Node.js with npm, Python 3.12, Poetry, Foundry, jq, curl and OpenSSL.

```bash
git clone https://github.com/bnb-chain/node-deploy.git
cd node-deploy
(cd create-validator && go build)
```

Place the BSC `geth` binary in `bin/geth` or set `useLatestBscClient=true` in
`.env` to build it during reset. Override [defaults](.env.example) in `.env`
and edit [config.toml](config.toml) for node settings. On supported clients,
MEV gRPC ports start at `18545` unless you set `GRPCPort` under `[Eth.Miner.Mev]`.
Only the generated holder gets automatic MEV builder access. Use
`[[Eth.Miner.Mev.Builders]]` for a custom list or `Builders = []` to authorize none.

> **Reset deletes all of `.local/`, including wallets and chain data.**
> It generates fresh keys and starts the cluster. Use `restart` to keep your keys.

```bash
./bsc_cluster.sh reset
```

## Send test transactions

Run either command from the repository root. Each tool uses the funded account
in `.local/holder/` to send self-transfers until you press Ctrl+C.

```bash
(cd txbot && go run .)    # Normal transactions
(cd txblob && go run .)   # Blob transactions
```

Setting `INIT_HOLDER` to a public address skips holder wallet generation. In that case,
pass `--keystore <file> --password-file <file>` after `go run .`.
Keep `.env`, wallets and passwords out of Git. Treat keys from earlier commits as exposed.

## Upgrade an existing cluster

- **Keep the chain** with `restart`. Remove the old builder from saved node configs
  under `.local/` first. For snap sync, set `SnapshotCache = 64` under `[Eth]` on
  validators with a zero cache. Restart keeps validator and P2P keys. If there is
  no `.local/holder/`, fund a new test account and pass both wallet flags above.
- **Rebuild with fresh keys** using `reset` on a disposable cluster. Omit the old
  `INIT_HOLDER` from `.env` for automatic wallet generation. Update scripts using
  `keys/` to read `.local/node<N>/` and refresh any address or node ID allowlists.

## Manage nodes

Append a zero-based validator index to target one node.

```bash
./bsc_cluster.sh stop
./bsc_cluster.sh start
./bsc_cluster.sh restart 0   # Restart only validator 0
```

Let the validators produce a few hundred blocks to exercise snap sync. The script
waits for RPC on port `8600 + index`. Check `eth_syncing` and compare block hashes
with a validator to confirm sync. Logs are in `.local/fullnode/`.

```bash
./bsc_fullnode.sh reset 0 full
./bsc_fullnode.sh reset 1 snap
```

Replace `reset` with `restart`, `stop` or `clean` to manage a full node.
