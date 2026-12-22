#!/usr/bin/env bash

# Exit script on error
set -e
umask 077

basedir=$(
    cd $(dirname $0)
    pwd
)
workspace=${basedir}
source "${workspace}/.env.example"
if [[ -f "${workspace}/.env" ]]; then
    source "${workspace}/.env"
fi
size=$((BSC_CLUSTER_SIZE))
stateScheme="hash"
dbEngine="leveldb"
gcmode="full"
sleepAfterStart=10

# Older clusters have no PID files. Identify the processes by their exact
# executable, config and data paths, including the workspace they belong to.
function stop_cluster_nodes() {
    local action=$1 target=$2 root="${workspace}/.local"
    local processes pid cmd relative dir binary index deadline
    local -a pids=()

    processes=$(ps -axww -o pid= -o command=)
    while read -r pid cmd; do
        [[ "$cmd" == "$root/"* ]] || continue
        relative=${cmd#"$root/"}
        if [[ "$relative" =~ ^(node|sentry|fullnode)([0-9]+)/ ]]; then
            index=${BASH_REMATCH[2]}
            dir="$root/${BASH_REMATCH[1]}$index"
            [[ -z "$target" || "$dir" == "$root/node$target" ]] || continue
            binary="$dir/geth$index"
        elif [[ "$action" == reset && "$relative" =~ ^fullnode/node([0-9]+)/geth-[0-9]+-(full|snap)[[:space:]] ]]; then
            # Only reset deletes the standalone nodes' data under .local/.
            index=${BASH_REMATCH[1]}
            dir="$root/fullnode/node$index"
            binary="$dir/geth-$index-${BASH_REMATCH[2]}"
        else
            continue
        fi
        [[ "$cmd" == "$binary --config $dir/config.toml "* && " $cmd " == *" --datadir $dir "* ]] || continue
        # The process may have exited or its PID may have been reused.
        [[ "$(ps -ww -p "$pid" -o command=)" == "$cmd" ]] || continue
        kill "$pid"
        pids+=("$pid")
    done <<< "$processes"

    # Wait for the databases to close before starting or replacing nodes.
    deadline=$((SECONDS + 30))
    for pid in "${pids[@]}"; do
        while kill -0 "$pid" 2>/dev/null; do
            if (( SECONDS >= deadline )); then
                echo "Timed out waiting for geth PID $pid to stop" >&2
                return 1
            fi
            sleep 1
        done
    done
}

function create_accounts() {
    local geth="${workspace}/bin/geth"
    local root="${workspace}/.local"
    local datadir
    rm -rf "${root}"
    mkdir "${root}"

    if [[ -z "${INIT_HOLDER}" ]]; then
        mkdir "${root}/holder"
        openssl rand -hex 32 > "${root}/holder/password.txt"
        "${geth}" --datadir "${root}/holder" account new --password "${root}/holder/password.txt"
        INIT_HOLDER="0x$(jq -er .address "${root}/holder/keystore/"*)"
    fi

    for ((i = 0; i < size; i++)); do
        datadir="${root}/node${i}"
        mkdir "${datadir}"
        openssl rand -hex 32 > "${datadir}/password.txt"
        "${geth}" --datadir "${datadir}" account new --password "${datadir}/password.txt"
        "${geth}" --datadir "${datadir}" bls account new --blspassword "${datadir}/password.txt"
    done
}

function prepare_bsc_client() {
    if [ ${useLatestBscClient} = true ]; then
        if [ ! -f "${workspace}/bsc/Makefile" ]; then
            cd ${workspace}
            git clone https://github.com/bnb-chain/bsc.git
        fi
        cd ${workspace}/bsc && git pull && make geth && mv -f ${workspace}/bsc/build/bin/geth ${workspace}/bin/
    fi
}
# reset genesis, but keep edited genesis-template.json
function reset_genesis() {
    if [ ! -f "${workspace}/genesis/genesis-template.json" ]; then
        cd ${workspace} && git submodule update --init --recursive genesis
        cd ${workspace}/genesis && git reset --hard ${GENESIS_COMMIT}
    fi
    cd ${workspace}/genesis
    cp genesis-template.json genesis-template.json.bk
    cp scripts/init_holders.template scripts/init_holders.template.bk
    git stash
    cd ${workspace} && git submodule update --remote --recursive genesis && cd ${workspace}/genesis
    git reset --hard ${GENESIS_COMMIT}
    mv genesis-template.json.bk genesis-template.json
    mv scripts/init_holders.template.bk scripts/init_holders.template

    poetry install --no-root
    npm install
    rm -rf lib/forge-std
    git clone --depth 1 --branch v1.7.3 --recurse-submodules --shallow-submodules \
        https://github.com/foundry-rs/forge-std.git lib/forge-std
}

function prepare_config() {
    rm -f ${workspace}/genesis/validators.conf

    # The Solidity templates require a checksummed address literal.
    cd "${workspace}/genesis"
    INIT_HOLDER=$(node -p 'require("web3").utils.toChecksumAddress(process.argv[1])' "${INIT_HOLDER}")

    passedHardforkTime=$(expr $(date +%s) + ${PASSED_FORK_DELAY})
    echo "passedHardforkTime "${passedHardforkTime} > ${workspace}/.local/hardforkTime.txt
    initHolders=${INIT_HOLDER}
    for ((i = 0; i < size; i++)); do
        targetDir=${workspace}/.local/node${i}
        cd "${targetDir}"
        cons_addr="0x$(jq -er .address keystore/*)"
        initHolders="${initHolders},${cons_addr}"
        fee_addr=${cons_addr}
        cp ${workspace}/.local/hardforkTime.txt ./
        bbcfee_addrs=${fee_addr}
        powers="0x000001d1a94a2000" #2000000000000
        vote_addr="0x$(jq -er .pubkey bls/keystore/*json)"
        echo "${cons_addr},${bbcfee_addrs},${fee_addr},${powers},${vote_addr}" >> ${workspace}/genesis/validators.conf
        if [ ${EnableSentryNode} = true ]; then
            mkdir -p ${workspace}/.local/sentry${i}
        fi
    done
    if [ ${EnableFullNode} = true ]; then
        mkdir -p ${workspace}/.local/fullnode0
    fi
    rm -f ${workspace}/.local/hardforkTime.txt

    cd ${workspace}/genesis/
    git checkout HEAD contracts
    sed -i -e  's/alreadyInit = true;/turnLength = 16;alreadyInit = true;/' ${workspace}/genesis/contracts/BSCValidatorSet.sol
    sed -i -e  's/public onlyCoinbase onlyZeroGasPrice {/public onlyCoinbase onlyZeroGasPrice {if (block.number < 2000) return;/' ${workspace}/genesis/contracts/BSCValidatorSet.sol
    
    poetry run python -m scripts.generate generate-validators
    poetry run python -m scripts.generate generate-init-holders "${initHolders}"
    poetry run python -m scripts.generate dev \
      --dev-chain-id "${CHAIN_ID}" \
      --init-burn-ratio "1000" \
      --init-felony-slash-scope "60" \
      --breathe-block-interval "10 minutes" \
      --block-interval "3 seconds" \
      --stake-hub-protector "${INIT_HOLDER}" \
      --unbond-period "2 minutes" \
      --downtime-jail-time "2 minutes" \
      --felony-jail-time "3 minutes" \
      --misdemeanor-threshold "50" \
      --felony-threshold "150" \
      --init-voting-period "2 minutes / BLOCK_INTERVAL" \
      --init-min-period-after-quorum "uint64(1 minutes / BLOCK_INTERVAL)" \
      --governor-protector "${INIT_HOLDER}" \
      --init-minimal-delay "1 minutes" \
      --token-recover-portal-protector "${INIT_HOLDER}"
    cp genesis-dev.json genesis.json
}

function initNetwork() {
    cd ${workspace}
    # Keep the template unchanged. Never implicitly trust an external INIT_HOLDER.
    local networkConfig="${workspace}/.local/config.toml"
    cp "${workspace}/config.toml" "$networkConfig"
    if [[ -d "${workspace}/.local/holder" ]] &&
        ! grep -Eq '^[[:space:]]*(\[\[Eth\.Miner\.Mev\.Builders\]\]|Builders[[:space:]]*=)' "$networkConfig"; then
        printf '\n[[Eth.Miner.Mev.Builders]]\nAddress = "%s"\n' "$INIT_HOLDER" >> "$networkConfig"
    fi

    # geth init-network generates a nodekey in each node's data directory.
    init_extra_args=""
    if [ ${EnableSentryNode} = true ]; then
        init_extra_args="--init.sentrynode-size ${size} --init.sentrynode-ports 30411"
    fi
    if [ ${EnableFullNode} = true ]; then
        init_extra_args="${init_extra_args} --init.fullnode-size 1 --init.fullnode-ports 30511"
    fi
    if [ "${RegisterNodeID}" = true ]; then
        if [ "${EnableSentryNode}" = true ]; then
            init_extra_args="${init_extra_args} --init.evn-sentry-register"
        else
            init_extra_args="${init_extra_args} --init.evn-validator-register"
        fi
    fi
    if [ "${EnableEVNWhitelist}" = true ]; then
        if [ "${EnableSentryNode}" = true ]; then
            init_extra_args="${init_extra_args} --init.evn-sentry-whitelist"
        else
            init_extra_args="${init_extra_args} --init.evn-validator-whitelist"
        fi
    fi
    ${workspace}/bin/geth init-network --init.dir ${workspace}/.local --init.size=${size} --config "$networkConfig" ${init_extra_args} ${workspace}/genesis/genesis.json
    # Newer clients start a MEV gRPC server on the same port for every node.
    # Older clients reject GRPCPort in their TOML config.
    if "${workspace}/bin/geth" --help | grep -q -- '--mev.grpc.disable'; then
        local config grpcPort
        grpcPort=$(awk '/^GRPCPort = / {print $3; exit}' "${workspace}/.local/node0/config.toml")
        grpcPort=${grpcPort:-18545}
        for config in "${workspace}"/.local/{node,sentry,fullnode}*/config.toml; do
            [[ -f "$config" ]] || continue
            awk -v port="$grpcPort" '
                /^GRPCPort = / {next}
                {print}
                /^\[Eth\.Miner\.Mev\]$/ {print "GRPCPort = " port}
            ' "$config" > "$config.tmp"
            mv "$config.tmp" "$config"
            grpcPort=$((grpcPort + 1))
        done
    fi
    rm -f ${workspace}/*bsc.log*
    for ((i = 0; i < size; i++)); do
        sed -i -e '/"<nil>"/d' ${workspace}/.local/node${i}/config.toml
        # init genesis
        initLog=${workspace}/.local/node${i}/init.log
        if  [ $i -eq 0 ] ; then
            ${workspace}/bin/geth --datadir ${workspace}/.local/node${i} init --state.scheme ${stateScheme} --db.engine ${dbEngine} ${workspace}/genesis/genesis.json  > "${initLog}" 2>&1
        else
            ${workspace}/bin/geth --datadir ${workspace}/.local/node${i} init --state.scheme path --db.engine pebble ${workspace}/genesis/genesis.json  > "${initLog}" 2>&1
        fi
        rm -f ${workspace}/.local/node${i}/*bsc.log*

        if [ ${EnableSentryNode} = true ]; then
            sed -i -e '/"<nil>"/d' ${workspace}/.local/sentry${i}/config.toml
            initLog=${workspace}/.local/sentry${i}/init.log
            ${workspace}/bin/geth --datadir ${workspace}/.local/sentry${i} init --state.scheme path --db.engine pebble ${workspace}/genesis/genesis.json  > "${initLog}" 2>&1
            rm -f ${workspace}/.local/sentry${i}/*bsc.log*
        fi
    done
    if [ ${EnableFullNode} = true ]; then
        sed -i -e '/"<nil>"/d' ${workspace}/.local/fullnode0/config.toml
        sed -i -e 's/EnableEVNFeatures = true/EnableEVNFeatures = false/g' ${workspace}/.local/fullnode0/config.toml
        initLog=${workspace}/.local/fullnode0/init.log
        ${workspace}/bin/geth --datadir ${workspace}/.local/fullnode0 init --state.scheme path --db.engine pebble ${workspace}/genesis/genesis.json  > "${initLog}" 2>&1
        rm -f ${workspace}/.local/fullnode0/*bsc.log*
    fi
}

function start_node() {
    local type=$1       # node | sentry | full
    local idx=$2        # index (validator/sentry)，full default 0
    local datadir=$3
    local geth_bin=$4
    local cons_addr=$5
    local http_port=$6
    local ws_port=$7
    local metrics_port=$8
    local pprof_port=$9

    # update `config` in genesis.json
    # ${workspace}/.local/node${i}/geth${i} dumpgenesis --datadir ${workspace}/.local/node${i} | jq . > ${workspace}/.local/node${i}/genesis.json
    nohup ${geth_bin} --config ${datadir}/config.toml \
        --datadir ${datadir} \
        --nodekey ${datadir}/geth/nodekey \
        --rpc.allow-unprotected-txs --allow-insecure-unlock \
        --ws --ws.addr 0.0.0.0 --ws.port ${ws_port} \
        --http --http.addr 0.0.0.0 --http.port ${http_port} --http.corsdomain "*" \
        --metrics --metrics.addr localhost --metrics.port ${metrics_port} \
        --pprof --pprof.addr localhost --pprof.port ${pprof_port} \
        --gcmode ${gcmode} --syncmode full --monitor.maliciousvote \
        --rialtohash ${rialtoHash} \
        --override.passedforktime ${PassedForkTime} \
        --override.lorentz ${PassedForkTime} \
        --override.maxwell ${PassedForkTime} \
        --override.fermi ${PassedForkTime} \
        --override.osaka ${PassedForkTime} \
        --override.mendel ${PassedForkTime} \
        --override.pasteur ${PassedForkTime} \
        --override.jenner ${LastHardforkTime} \
        --override.immutabilitythreshold ${FullImmutabilityThreshold} \
        --override.breatheblockinterval ${BreatheBlockInterval} \
        --override.minforblobrequest ${MinBlocksForBlobRequests} \
        --override.defaultextrareserve ${DefaultExtraReserveForBlobRequests} \
        $( [ "${type}" = "node" ] && echo "--mine --vote --unlock ${cons_addr} --miner.etherbase ${cons_addr} --password ${datadir}/password.txt --blspassword ${datadir}/password.txt" ) \
        >> ${datadir}/bsc-node.log 2>&1 &
}

function native_start() {
    PassedForkTime=`cat ${workspace}/.local/node0/hardforkTime.txt|grep passedHardforkTime|awk -F" " '{print $NF}'`
    LastHardforkTime=$(expr ${PassedForkTime} + ${LAST_FORK_MORE_DELAY})
    rialtoHash=`cat ${workspace}/.local/node0/init.log|grep "Successfully wrote genesis state"|awk -F"hash=" '{print $NF}'|awk '{print $1}'`

    for ((i=0; i<size; i++)); do
        datadir="${workspace}/.local/node${i}"

        # optional: ValIdx filtering
        if [ ! -z "$1" ] && [ $i -ne $1 ]; then
            continue
        fi

        # get validator address
        cons_addr="0x$(jq -r .address ${datadir}/keystore/*)"

        cp ${workspace}/bin/geth ${datadir}/geth${i}

        base=$((8545 + i*2))
        start_node "node" $i $datadir "${datadir}/geth${i}" "${cons_addr}" \
            $base $base $((6060+i*2)) $((7060+i*2))
    done

    if [[ -z "$1" && "${EnableSentryNode}" == true ]]; then
        sleep 10
        for ((i=0; i<size; i++)); do
            datadir="${workspace}/.local/sentry${i}"
            cp ${workspace}/bin/geth ${datadir}/geth${i}

            base=$((8545 + i*2))
            start_node "sentry" $i $datadir "${datadir}/geth${i}" "" \
                $((base+1)) $((base+1)) $((6060+i*2+1)) $((7060+i*2+1))
        done
    fi

    if [[ -z "$1" && "${EnableFullNode}" == true ]]; then
        datadir="${workspace}/.local/fullnode0"
        cp ${workspace}/bin/geth ${datadir}/geth0

        start_node "full" 0 $datadir "${datadir}/geth0" "" \
            8645 8645 6160 7160
    fi

    sleep ${sleepAfterStart}
}

function register_stakehub(){
    local datadir
    # wait feynman enable
    sleep 45
    for ((i = 0; i < size; i++));do
        datadir="${workspace}/.local/node${i}"
        "${workspace}/create-validator/create-validator" --consensus-key-dir "${datadir}" --vote-key-dir "${datadir}" \
            --password-path "${datadir}/password.txt" --amount 20001 --validator-desc "Val${i}" --rpc-url "${RPC_URL}"
    done
}

CMD=$1
ValidatorIdx=$2
if [[ -n "$ValidatorIdx" && "$CMD" != reset ]] &&
    [[ ! "$ValidatorIdx" =~ ^(0|[1-9][0-9]*)$ || "$ValidatorIdx" -ge "$size" ]]; then
    echo "Invalid validator index: $ValidatorIdx" >&2
    exit 1
fi
case ${CMD} in
reset)
    if [[ -n "${INIT_HOLDER}" && ! "${INIT_HOLDER}" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
        echo "INIT_HOLDER must be a public address or empty" >&2
        exit 1
    fi
    prepare_bsc_client
    if [[ ! -x "${workspace}/bin/geth" ]] || ! command -v openssl >/dev/null || ! command -v jq >/dev/null; then
        echo "Cluster reset requires the BSC client at bin/geth, openssl and jq" >&2
        exit 1
    fi
    stop_cluster_nodes reset ""
    create_accounts
    reset_genesis
    prepare_config
    initNetwork
    native_start
    register_stakehub
    ;;
stop)
    stop_cluster_nodes stop "$ValidatorIdx"
    ;;
start)
    native_start "$ValidatorIdx"
    ;;
restart)
    stop_cluster_nodes restart "$ValidatorIdx"
    native_start "$ValidatorIdx"
    ;;
*)
    echo "Usage: bsc_cluster.sh | reset | stop [vidx]| start [vidx]| restart [vidx]"
    ;;
esac
