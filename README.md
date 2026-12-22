# Local BSC test cluster

By default, three validators run on chain ID `714`. The first node serves RPC at
`http://127.0.0.1:8545`. Use an isolated test host with disposable accounts.

## Quick start

Install Go 1.24+, Node.js with npm, Python 3.12, Poetry, Foundry, jq and OpenSSL.

```bash
git clone https://github.com/bnb-chain/node-deploy.git
cd node-deploy
(cd create-validator && go build)
```

Place the BSC `geth` binary in `bin/geth` or set `useLatestBscClient=true` in
`.env` to build it during reset. Override [defaults](.env.example) in `.env`
and edit [config.toml](config.toml) for node settings. On supported clients,
MEV gRPC ports start at `18545` unless you set `GRPCPort` under `[Eth.Miner.Mev]`.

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

## Manage nodes

Append a zero-based validator index to target one node.

```bash
./bsc_cluster.sh stop
./bsc_cluster.sh start
./bsc_cluster.sh restart 0   # Restart only validator 0
```

For full or snap sync, let the validators produce blocks first. Full node logs
are in `.local/fullnode/`.

```bash
./bsc_fullnode.sh reset 0 full
./bsc_fullnode.sh reset 1 snap
```

Replace `reset` with `restart`, `stop` or `clean` to manage a full node.
