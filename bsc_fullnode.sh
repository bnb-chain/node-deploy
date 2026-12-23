#!/usr/bin/env bash

# Exit script on error
set -e


basedir=$(cd `dirname $0`; pwd)
workspace=${basedir}
source "${workspace}/.env.example"
if [[ -f "${workspace}/.env" ]]; then
    source "${workspace}/.env"
fi

stateScheme="path"
syncmode="full"
gcmode="full"
index=0
extraflags=""

src=${workspace}/.local/node0
if [ ! -d "$src" ] ;then
	echo "you must startup validator firstly..."
	exit 1
fi

if [ ! -z "$2" ] ;then
	index=$2
fi

if [ ! -z "$3" ] ;then
	syncmode=$3
fi

if [ ! -z "$4" ] ;then
	extraflags=$4
fi

if [[ ! "$index" =~ ^(0|[1-9][0-9]*)$ || ( "$syncmode" != full && "$syncmode" != snap ) ]]; then
  echo "Expected a non-negative node index and full or snap sync mode" >&2
  exit 1
fi

node=node$index
dst=${workspace}/.local/fullnode/${node}
rpcPort=$((8600 + index))
hardforkfile=${workspace}/.local/node0/hardforkTime.txt
rialtoHash=`cat $src/init.log|grep "Successfully wrote genesis state"|awk -F"hash=" '{print $NF}'|awk '{print $1}'`
PassedForkTime=`cat ${workspace}/.local/node0/hardforkTime.txt|grep passedHardforkTime|awk -F" " '{print $NF}'`
LastHardforkTime=$(expr ${PassedForkTime} + ${LAST_FORK_MORE_DELAY})

mkdir -pv $dst/

function init() {
  cp "$src/config.toml" "$src/genesis.json" "$dst/"
  ${workspace}/bin/geth init --state.scheme ${stateScheme} --datadir ${dst}/ ${dst}/genesis.json
}

function rpc_ready() {
  local response
  response=$(curl --noproxy '*' -fs --max-time 2 -H 'Content-Type: application/json' \
    --data '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' \
    "http://127.0.0.1:$rpcPort") || return 1
  jq -se '.[0].result // "" | startswith("0x")' <<< "$response" >/dev/null 2>&1
}

function start() {
  local geth="$dst/geth-$index-$syncmode" pid attempt
  local mevFlags=()
  if rpc_ready; then
    echo "RPC port $rpcPort is already in use" >&2
    return 1
  fi
  cp "${workspace}/bin/geth" "$geth"
  # This node inherits validator 0's port but does not need to accept bids.
  if "$geth" --help | grep -q -- '--mev.grpc.disable'; then
    mevFlags+=(--mev.grpc.disable)
  fi
  nohup "$geth" --config "$dst/config.toml" --port $(( 31000 + index )) "${mevFlags[@]}" \
  --datadir "$dst" --rpc.allow-unprotected-txs --allow-insecure-unlock \
  --ws.addr 0.0.0.0 --ws.port "$rpcPort" --http --http.addr 0.0.0.0 --http.port "$rpcPort" --http.corsdomain "*" \
  --metrics --metrics.addr 0.0.0.0 --metrics.port $(( 6100 + $index )) \
  --gcmode $gcmode --syncmode $syncmode --state.scheme ${stateScheme} $extraflags \
  --rialtohash ${rialtoHash} --override.passedforktime ${PassedForkTime} --override.lorentz ${PassedForkTime} --override.maxwell ${PassedForkTime} \
  --override.fermi ${PassedForkTime} --override.osaka ${PassedForkTime} --override.mendel ${PassedForkTime} --override.pasteur ${PassedForkTime} --override.jenner ${LastHardforkTime} \
  --override.immutabilitythreshold ${FullImmutabilityThreshold} --override.breatheblockinterval ${BreatheBlockInterval} \
  --override.minforblobrequest ${MinBlocksForBlobRequests} --override.defaultextrareserve ${DefaultExtraReserveForBlobRequests} \
  >> "$dst/bsc-node.log" 2>&1 &
  pid=$!
  echo "$pid" > "$dst/pid"
  for ((attempt=0; attempt<60; attempt++)); do
    sleep 1
    if ! kill -0 "$pid" 2>/dev/null; then
      rm -f "$dst/pid"
      echo "$node exited during startup. See $dst/bsc-node.log" >&2
      return 1
    fi
    if rpc_ready; then
      echo "$node RPC ready on port $rpcPort"
      return 0
    fi
  done
  echo "$node RPC did not become ready. See $dst/bsc-node.log" >&2
  stop
  return 1
}

function stop() {
  local pid attempt
  [[ -f "$dst/pid" ]] || return 0
  pid=$(cat "$dst/pid")
  if [[ "$pid" =~ ^[1-9][0-9]*$ && "$(ps -p "$pid" -o command=)" == "$dst/geth-$index-"* ]]; then
    kill "$pid"
    for ((attempt=0; attempt<30; attempt++)); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 1
    done
    if kill -0 "$pid" 2>/dev/null; then
      echo "$node is still running" >&2
      return 1
    fi
  fi
  rm -f "$dst/pid"
}

function clean() {
  stop
  rm -rf "$dst"/*
}

CMD=$1
if [[ "$CMD" == reset || "$CMD" == restart ]]; then
  if ! command -v curl >/dev/null || ! command -v jq >/dev/null; then
    echo "Full node startup requires curl and jq" >&2
    exit 1
  fi
fi
case ${CMD} in
reset)
    echo "===== reset ===="
    clean
    init
    start
    echo "===== end ===="
    ;;
stop)
    echo "===== stop ===="
    stop
    echo "===== end ===="
    ;;
restart)
    echo "===== restart ===="
    stop
    start
    echo "===== end ===="
    ;;
clean)
    echo "===== clean ===="
    clean
    echo "===== end ===="
    ;;
*)
    echo "Usage: bsc_fullnode.sh reset|stop|restart|clean nodeIndex syncmode"
    echo "like: bsc_fullnode.sh reset 1 snap, it will startup a snapsync node1"
    ;;
esac
