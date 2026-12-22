# Deployment tools of BSC


## Installation
Before proceeding to the next steps, please ensure that the following packages and softwares are well installed in your local machine: 
- nodejs: v16.15.0
- npm: 6.14.6
- go: 1.24+
- foundry
- python3 3.12.x
- poetry
- jq
- openssl


## Quick Start
1. Clone this repository
```bash
git clone https://github.com/bnb-chain/node-deploy.git
cd node-deploy
```

2. For the first time, please execute the following command
```bash
pip3 install -r requirements.txt
```

3. build `create-validator`

```bash
# This tool is used to register the validators into StakeHub.
(cd create-validator && go build)
```

4. Configure the local test cluster

The scripts load defaults from `.env.example`. To override them, create a local
`.env` and set only the values you want to change. Put a BSC build of `geth`
in `bin/geth` or set `useLatestBscClient=true` to build it during reset.
You can also edit `config.toml`, `genesis/genesis-template.json` and
`genesis/scripts/init_holders.template`.

**Reset deletes the entire `.local/` directory and generates fresh keys.**
Each validator gets its own account, BLS wallet and password. Geth generates
each node's P2P identity. By default, reset also creates a funded account in
`.local/holder/` for the transaction tools. Set `INIT_HOLDER` to a public
address in `.env` to use your own account instead. Start and restart reuse
the existing keys.

For BSC clients with MEV gRPC support, reset assigns each node a separate
port starting at `18545`. To choose another starting port, set `GRPCPort`
under `[Eth.Miner.Mev]` in `config.toml`.

Use disposable test accounts only. The local password files are stored next
to the wallets. Keep `.env`, `.local/` and any backups out of Git. Treat all
keys and passwords from earlier commits as exposed.

5. Setup all nodes.
two different ways, choose as you like.
```bash
bash ./bsc_cluster.sh reset # will reset the cluster and start
# The 'vidx' parameter is optional. If provided, its value must be in the range [0, ${BSC_CLUSTER_SIZE}). If omitted, it affects all clusters.
bash ./bsc_cluster.sh stop [vidx] # Stops the cluster
bash ./bsc_cluster.sh start [vidx] # only start the cluster
bash ./bsc_cluster.sh restart [vidx] # start the cluster after stopping it
```

6. Setup a full node.
If you want to run a full node to test snap/full syncing, you can run:

> Attention: it relies on the validator cluster, so you should set up validators by `bsc_cluster.sh` firstly.

```bash
# reset a full sync node0
bash +x ./bsc_fullnode.sh reset 0 full
# reset a snap sync node1
bash +x ./bsc_fullnode.sh reset 1 snap
# restart the snap sync node1
bash +x ./bsc_fullnode.sh restart 1 snap
# stop the snap sync node1
bash +x ./bsc_fullnode.sh stop 1 snap
# clean the snap sync node1
bash +x ./bsc_fullnode.sh clean 1 snap
# reset a full sync node as fast node
bash +x ./bsc_fullnode.sh reset 2 full "--tries-verify-mode none"
# reset a snap sync node with prune ancient
bash +x ./bsc_fullnode.sh reset 3 snap "--pruneancient"
```

You can see the logs in `.local/fullnode`.

Generally, you need to wait for the validator to produce a certain amount of blocks before starting the full/snap syncing test, such as 1000 blocks.

## Background transactions

After a default reset, both tools read the generated account from
`.local/holder/keystore/` and its password from `.local/holder/password.txt`.
Run either example from the repository root. Each tool sends transactions
to the signing account itself.

```bash
# Normal transactions
(cd txbot && go build)
./txbot/air-drops

# Blob transactions
(cd txblob && go build)
./txblob/txblob
```

You can also run `go run .` from `txbot/` or `txblob/`. Use `--keystore` or
`--password-file` to override either path. If you set `INIT_HOLDER` before
reset, no holder wallet is generated. Supply both flags for your own account.
