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
source "${workspace}/qa-env-resource/machines_meta.sh"
validator_ips=(${validator_ips_comma//,/ })
size=${#validator_ips[@]}
if [[ "$size" == 0 && ( "$1" == reset || "$1" == remote_* || "$1" == register_stakehub ) ]]; then
    echo "Set validator_ips_comma in qa-env-resource/machines_meta.sh first" >&2
    exit 1
fi
stateScheme="hash"
dbEngine="leveldb"
gcmode="full"
sleepBeforeStart=15
sleepAfterStart=10
copyDir="bsc-qa"

# stop geth client
function exit_previous() {
    ValIdx=$1
    ps -ef  | grep geth$ValIdx | grep config |awk '{print $2}' | xargs kill
    sleep ${sleepBeforeStart}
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
    done
    rm -f ${workspace}/.local/hardforkTime.txt

    cd ${workspace}/genesis/
    git checkout HEAD contracts
    sed -i -e  's/alreadyInit = true;/turnLength = 16;alreadyInit = true;/' ${workspace}/genesis/contracts/BSCValidatorSet.sol
    sed -i -e  's/public onlyCoinbase onlyZeroGasPrice {/public onlyCoinbase onlyZeroGasPrice {if (block.number < 2000) return;/' ${workspace}/genesis/contracts/BSCValidatorSet.sol

    python3 -m scripts.generate generate-validators
    python3 -m scripts.generate generate-init-holders "${initHolders}"
    python3 -m scripts.generate dev \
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

# Render the QA service files without copying the machine inventory to the nodes.
function prepare_qa_node() (
    cd "$1"
    cp "${workspace}"/qa-env-resource/{chaind.sh,init.sh,bsc.service} .
    if [[ "$2" == validator ]]; then
        local address
        address=$(jq -er .address keystore/*)
        sed -i -e "s/{{validatorAddr}}/0x${address}/g" chaind.sh
    else
        cp "${workspace}/.local/node0/hardforkTime.txt" .
        sed -i -e '/--mine/d' chaind.sh
    fi
    if [[ "$2" == sentry ]]; then
        sed -i -e 's/workdir="validator"/workdir="sentry"/g
            s/bin="bsc"/bin="sentry"/g
            s/portInc=0/portInc=2/g' chaind.sh init.sh
        sed -e 's/validator/sentry/g' -e 's/bsc/sentry/g' bsc.service > sentry.service
        rm -f bsc.service
    fi

    [[ "$CMD" != remote_reset_config ]] || return 0
    local scheme=path engine=pebble
    if [[ "$1" == "${workspace}/.local/node0" ]]; then
        scheme=$stateScheme
        engine=$dbEngine
    fi
    "${workspace}/bin/geth" --datadir "$1" init --state.scheme "$scheme" --db.engine "$engine" \
        "${workspace}/genesis/genesis.json" > init.log 2>&1
    rm -f ./*bsc.log*
)

function initNetwork() {
    cd ${workspace}
    # Keep the template unchanged. Never implicitly trust an external INIT_HOLDER.
    local networkConfig="${workspace}/.local/config.toml"
    cp "${workspace}/qa-env-resource/config.toml" "$networkConfig"
    if [[ -d "${workspace}/.local/holder" ]] &&
        ! grep -Eq '^[[:space:]]*(\[\[Eth\.Miner\.Mev\.Builders\]\]|Builders[[:space:]]*=)' "$networkConfig"; then
        local holder
        holder=$(jq -er .address "${workspace}/.local/holder/keystore/"*)
        printf '\n[[Eth.Miner.Mev.Builders]]\nAddress = "0x%s"\n' "$holder" >> "$networkConfig"
    fi

    # geth init-network generates a nodekey in each node's data directory.
    init_extra_args=""
    if [ ${EnableSentryNode} = true ]; then
        init_extra_args="--init.sentrynode-size ${size} --init.sentrynode-ips ${sentry_ips_comma}"
    fi
    if [ ${EnableFullNode} = true ]; then
        init_extra_args="${init_extra_args} --init.fullnode-size 1 --init.fullnode-ips ${fullnode_ips_comma}"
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
    local genesis="${workspace}/genesis/genesis.json"
    if [[ "$CMD" == remote_reset_config ]]; then
        genesis="${workspace}/.local/genesis.json"
        cp "${workspace}/.local/node0/genesis.json" "$genesis"
    fi
    "${workspace}/bin/geth" init-network --init.dir "${workspace}/.local" --init.size="${size}" \
        --init.ips "${validator_ips_comma}" --config "$networkConfig" ${init_extra_args} "$genesis"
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
        prepare_qa_node "${workspace}/.local/node${i}" validator
        local node_config="${workspace}/.local/node${i}/config.toml"
        local private_ip="${validator_ips[i]}"
        # Use the public IP when configured, otherwise use the private IP.
        local sentry_ip="${ips2publicips[$private_ip]:-${private_ip}}"

        if ! grep -q '^SentryURL[[:space:]]*=' "${node_config}"; then
            echo "Error: missing SentryURL in ${node_config}" >&2
            exit 1
        fi
        sed -i -e \
            "s|^SentryURL[[:space:]]*=.*|SentryURL = \"http://${sentry_ip}:8546\"|" \
            "${node_config}"

        if [ ${EnableSentryNode} = true ]; then
            sed -i -e 's/:30311/:30611/g' ${workspace}/.local/node${i}/config.toml
            sed -i -e 's/:30411/:30311/g' ${workspace}/.local/node${i}/config.toml

            sed -i -e '/"<nil>"/d' ${workspace}/.local/sentry${i}/config.toml
            sed -i -e 's/:30311/:30611/g' ${workspace}/.local/sentry${i}/config.toml
            sed -i -e 's/:30411/:30311/g' ${workspace}/.local/sentry${i}/config.toml
            prepare_qa_node "${workspace}/.local/sentry${i}" sentry
        fi
    done
    if [ ${EnableFullNode} = true ]; then
        sed -i -e '/"<nil>"/d' ${workspace}/.local/fullnode0/config.toml
        sed -i -e 's/:30411/:30311/g' ${workspace}/.local/fullnode0/config.toml
        sed -i -e 's/:30511/:30311/g' ${workspace}/.local/fullnode0/config.toml
        sed -i -e 's/EnableEVNFeatures = true/EnableEVNFeatures = false/g' ${workspace}/.local/fullnode0/config.toml
        prepare_qa_node "${workspace}/.local/fullnode0" full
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

    if [ ${EnableSentryNode} = true ]; then
        sleep 10
        for ((i=0; i<size; i++)); do
            datadir="${workspace}/.local/sentry${i}"
            cp ${workspace}/bin/geth ${datadir}/geth${i}

            base=$((8545 + i*2))
            start_node "sentry" $i $datadir "${datadir}/geth${i}" "" \
                $((base+1)) $((base+1)) $((6060+i*2+1)) $((7060+i*2+1))
        done
    fi

    if [ ${EnableFullNode} = true ]; then
        datadir="${workspace}/.local/fullnode0"
        cp ${workspace}/bin/geth ${datadir}/geth0

        start_node "full" 0 $datadir "${datadir}/geth0" "" \
            8645 8645 6160 7160
    fi

    sleep ${sleepAfterStart}
}

function register_stakehub(){
    local datadir
    for ((i = 0; i < size; i++));do
        datadir="${workspace}/.local/node${i}"
        "${workspace}/create-validator/create-validator" --consensus-key-dir "${datadir}" --vote-key-dir "${datadir}" \
            --password-path "${datadir}/password.txt" --amount 20001 --validator-desc "Val${i}" --rpc-url "${RPC_URL}"
    done
}

function remote_reset_config() {
    local dir
    for dir in "${qa_nodes[@]}"; do
        cp "${workspace}/.local/$dir/"{config.toml,chaind.sh} "/mnt/efs/${copyDir}/clusterNetwork/$dir/"
    done
    ips=(${validator_ips_comma//,/ })
    for ((i=0;i<${#ips[@]};i++));do
        dst_id=${ips2ids[${ips[i]}]}
        if [ ${EnableSentryNode} = true ]; then
            aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript"   --parameters commands="sudo \cp -f /mnt/efs/${copyDir}/clusterNetwork/sentry${i}/config.toml /server/sentry/"
	    aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript"   --parameters commands="sudo \cp -f /mnt/efs/${copyDir}/clusterNetwork/sentry${i}/chaind.sh /server/sentry/"
        fi
        aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript"   --parameters commands="sudo \cp -f /mnt/efs/${copyDir}/clusterNetwork/node${i}/config.toml /server/validator/"
	aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript"   --parameters commands="sudo \cp -f /mnt/efs/${copyDir}/clusterNetwork/node${i}/chaind.sh /server/validator/"
    done
     if [ ${EnableFullNode} = true ]; then
        fullnode_ips=(${fullnode_ips_comma//,/ })
        dst_id=${ips2ids[${fullnode_ips[0]}]}
        aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript"   --parameters commands="sudo \cp -f /mnt/efs/${copyDir}/clusterNetwork/fullnode0/config.toml /server/validator/"
	aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript"   --parameters commands="sudo \cp -f /mnt/efs/${copyDir}/clusterNetwork/fullnode0/chaind.sh /server/validator/"
    fi
}

function remote_start() {
    rm -rf /mnt/efs/${copyDir}/clusterNetwork
    # Keep the funded holder and its password on the deployment host.
    mkdir -p "/mnt/efs/${copyDir}/clusterNetwork"
    local dir
    for dir in "${qa_nodes[@]}"; do
        cp -r "${workspace}/.local/$dir" "/mnt/efs/${copyDir}/clusterNetwork/"
    done
    for dst_id in ${ips2ids[@]}; do
        # Always stop sentry nodes, regardless of the target setup.
        aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript"   --parameters commands="sudo service sentry stop"
        aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript"   --parameters commands="sudo service bsc stop"
    done
    sleep 80
    cp ${workspace}/bin/geth /mnt/efs/${copyDir}/clusterNetwork/
    ips=(${validator_ips_comma//,/ })
    for ((i=0;i<${#ips[@]};i++));do
        dst_id=${ips2ids[${ips[i]}]}
        aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript"   --parameters commands="sudo cp /mnt/efs/${copyDir}/clusterNetwork/geth /tmp/geth && sudo bash -x /mnt/efs/${copyDir}/clusterNetwork/node${i}/init.sh"
    done
    if [ ${EnableSentryNode} = true ]; then
        sleep 20
        for ((i=0;i<${#ips[@]};i++));do
            dst_id=${ips2ids[${ips[i]}]}
            aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript"   --parameters commands="sudo cp /mnt/efs/${copyDir}/clusterNetwork/geth /tmp/geth && sudo bash -x /mnt/efs/${copyDir}/clusterNetwork/sentry${i}/init.sh"
        done
    fi
    if [ ${EnableFullNode} = true ]; then
        fullnode_ips=(${fullnode_ips_comma//,/ })
        dst_id=${ips2ids[${fullnode_ips[0]}]}
        aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript"   --parameters commands="sudo cp /mnt/efs/${copyDir}/clusterNetwork/geth /tmp/geth && sudo bash -x /mnt/efs/${copyDir}/clusterNetwork/fullnode0/init.sh"
    fi
}

function remote_stop() {
    if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --clean ) ]]; then
        echo "Usage: ./bsc_cluster.sh remote_stop [--clean]" >&2
        return 1
    fi

    # Sentries share validator hosts. The full node also runs as bsc.
    local -a hosts=("${validator_ips[@]}")
    local -A instances=()
    local ip id command_id failed=0
    if [[ "$EnableFullNode" == true ]]; then
        hosts+=("${fullnode_ips_comma%%,*}")
    fi
    for ip in "${hosts[@]}"; do
        if [[ -z "$ip" || -z "${ips2ids[$ip]}" ]]; then
            echo "Missing QA instance mapping for ${ip:-fullnode}" >&2
            return 1
        fi
        instances["${ips2ids[$ip]}"]=1
    done

    local commands='set -e
if [ -d /server/sentry ]; then
    sudo systemctl stop bsc sentry
else
    sudo systemctl stop bsc
fi'
    if [[ "$1" == --clean ]]; then
        commands+='
for data in /server/validator/geth /server/sentry/geth; do
    sudo rm -rf -- "$data/chaindata" "$data/triedb" "$data/triecache"
done'
    fi

    command_id=$(aws ssm send-command --instance-ids "${!instances[@]}" \
        --document-name AWS-RunShellScript --max-errors "100%" \
        --parameters "$(jq -nc --arg cmd "$commands" '{commands:[$cmd]}')" \
        --query 'Command.CommandId' --output text)
    echo "Waiting for remote_stop on ${#instances[@]} host(s) (SSM $command_id)"
    for id in "${!instances[@]}"; do
        if ! aws ssm wait command-executed --command-id "$command_id" --instance-id "$id"; then
            echo "Could not confirm remote_stop on $id (SSM $command_id)" >&2
            failed=1
        fi
    done
    return "$failed"
}

function remote_upgrade() {
    cp ${workspace}/bin/geth /mnt/efs/${copyDir}/clusterNetwork/
    if [ ${EnableSentryNode} = true ]; then
        cp ${workspace}/qa-env-resource/upgrade-single-sentry.sh /mnt/efs/${copyDir}/clusterNetwork/
    fi
    cp ${workspace}/qa-env-resource/upgrade-single-validator.sh /mnt/efs/${copyDir}/clusterNetwork/
    for dst_id in ${ips2ids[@]}; do
        if [ ${EnableSentryNode} = true ]; then
            aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript" \
            --parameters commands="sudo cp /mnt/efs/${copyDir}/clusterNetwork/geth /tmp/geth && sudo cp /mnt/efs/${copyDir}/clusterNetwork/upgrade-single-sentry.sh /tmp/ && sudo bash -x /tmp/upgrade-single-sentry.sh"
        fi
        aws ssm send-command --instance-ids "${dst_id}" --document-name "AWS-RunShellScript" \
            --parameters commands="sudo cp /mnt/efs/${copyDir}/clusterNetwork/geth /tmp/geth && sudo cp /mnt/efs/${copyDir}/clusterNetwork/upgrade-single-validator.sh /tmp/ && sudo bash -x /tmp/upgrade-single-validator.sh"
    done
}

CMD=$1
ValidatorIdx=$2
if [[ "$CMD" == remote_reset || "$CMD" == remote_reset_config ]]; then
    qa_nodes=()
    for ((i=0; i<size; i++)); do
        qa_nodes+=("node$i")
        if [[ "$EnableSentryNode" == true ]]; then
            qa_nodes+=("sentry$i")
        fi
    done
    if [[ "$EnableFullNode" == true ]]; then
        qa_nodes+=(fullnode0)
    fi
fi
case ${CMD} in
reset|remote_reset)
    if [[ -n "${INIT_HOLDER}" && ! "${INIT_HOLDER}" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
        echo "INIT_HOLDER must be a public address or empty" >&2
        exit 1
    fi
    prepare_bsc_client
    if [[ ! -x "${workspace}/bin/geth" ]] || ! command -v openssl >/dev/null || ! command -v jq >/dev/null; then
        echo "Cluster reset requires the BSC client at bin/geth, openssl and jq" >&2
        exit 1
    fi
    if [[ "$CMD" == reset ]]; then
        exit_previous
    fi
    create_accounts
    reset_genesis
    prepare_config
    initNetwork
    if [[ "$CMD" == remote_reset ]]; then
        remote_start
        sleep 50
    else
        native_start
        sleep 45
    fi
    register_stakehub
    ;;
stop)
    exit_previous $ValidatorIdx
    ;;
start)
    native_start $ValidatorIdx
    ;;
restart)
    exit_previous $ValidatorIdx
    native_start $ValidatorIdx
    ;;
remote_stop)
    remote_stop "${@:2}"
    ;;
remote_reset_config)
    # init-network generates missing P2P keys. Only refresh the deployed identities.
    for dir in "${qa_nodes[@]}"; do
        key="${workspace}/.local/$dir/geth/nodekey"
        if [[ ! -s "$key" ]] || ! cmp -s "$key" "/mnt/efs/${copyDir}/clusterNetwork/$dir/geth/nodekey"; then
            echo "Missing or mismatched $dir nodekey. Restore the deployed .local directory first." >&2
            exit 1
        fi
    done
    initNetwork
    remote_reset_config
    ;;
remote_upgrade)
    remote_upgrade
    ;;
register_stakehub)
    register_stakehub
    ;;
*)
    echo "Usage: bsc_cluster.sh | reset | stop [vidx]| start [vidx]| restart [vidx]| remote_reset | remote_reset_config | remote_stop [--clean] | remote_upgrade | register_stakehub"
    ;;
esac
